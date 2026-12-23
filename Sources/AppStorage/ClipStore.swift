import AppKit
import CoreData
import CryptoKit
import Foundation

/// High-level storage facade used by the UI and the clipboard monitor.
/// Metadata changes are serialized on the view context. File preparation,
/// search and retention scans can run independently of the UI.
@MainActor
public final class ClipStore {
    public let stack: CoreDataStack
    public let searchIndex: SearchIndex
    private var writesDuringRepair: Set<UUID>?

    /// Payloads larger than this are written to disk even when inline storage is possible.
    public nonisolated static let inlineTextLimit = 64 * 1024

    public init(directory: URL? = nil) throws {
        let dir = try directory ?? CoreDataStack.defaultDirectory()
        stack = try CoreDataStack(directory: dir)
        searchIndex = try SearchIndex.open(in: dir)
    }

    var context: NSManagedObjectContext { stack.viewContext }

    // MARK: - Insert / deduplicate

    public struct NewItem: Sendable {
        public let type: ClipContentType
        public let plainText: String?
        public let previewText: String
        public let payload: Data?
        public let payloadExtension: String?
        public let uti: String?
        public let sourceBundleID: String?
        public let sourceAppName: String?

        public init(type: ClipContentType, plainText: String?, previewText: String,
                    payload: Data? = nil, payloadExtension: String? = nil, uti: String? = nil,
                    sourceBundleID: String? = nil, sourceAppName: String? = nil) {
            self.type = type
            self.plainText = plainText
            self.previewText = previewText
            self.payload = payload
            self.payloadExtension = payloadExtension
            self.uti = uti
            self.sourceBundleID = sourceBundleID
            self.sourceAppName = sourceAppName
        }
    }

    private struct PreparedItem: Sendable {
        let item: NewItem
        let digest: String
        let file: URL?
        let size: Int
        let characterCount: Int?
        var hash: String { "\(item.type.rawValue):\(digest)" }

        init(_ item: NewItem, payloads: PayloadStore) throws {
            self.item = item
            self.characterCount = item.plainText?.count
            let data = item.payload ?? Data((item.plainText ?? item.previewText).utf8)
            size = data.count
            if item.payload != nil || size > ClipStore.inlineTextLimit {
                let ext = item.payload == nil ? "txt" : item.payloadExtension ?? "bin"
                (file, digest) = try payloads.store(data: data, fileExtension: ext)
            } else {
                digest = PayloadStore.sha256Hex(of: data)
                file = nil
            }
        }
    }

    @discardableResult
    public func recordItem(_ new: NewItem) throws -> ClipItemDTO {
        try save(PreparedItem(new, payloads: stack.payloads))
    }

    /// Keep hashing and large file writes off the pasteboard polling thread.
    public func recordCapture(_ new: NewItem) async throws {
        let payloads = stack.payloads
        let prepared = try await Task.detached { try PreparedItem(new, payloads: payloads) }.value
        // A deletion may have released the same file while the write was in flight.
        if let file = prepared.file, !FileManager.default.fileExists(atPath: file.path) {
            try recordItem(new)
        } else {
            _ = try save(prepared)
        }
    }

    private func match(_ prepared: PreparedItem) -> NSManagedObject? {
        if let found = fetchObject(contentHash: prepared.hash) { return found }
        // Older versions hashed bytes alone. An edit could leave a stale digest.
        guard let legacy = fetchObject(contentHash: prepared.digest),
              legacy.value(forKey: "type") as? String == prepared.item.type.rawValue else { return nil }
        if prepared.item.payload == nil, let text = legacy.value(forKey: "plainText") as? String,
           text != prepared.item.plainText { return nil }
        return legacy
    }

    private func save(_ prepared: PreparedItem, editing original: NSManagedObject? = nil) throws -> ClipItemDTO {
        let new = prepared.item
        let existing = match(prepared)
        let item = existing ?? original ?? NSEntityDescription.insertNewObject(forEntityName: "ClipItem", into: context)
        let oldPath = original?.value(forKeyPath: "payload.filePath") as? String
        var mergedID: UUID?
        if let original, original != item {
            // Keep the existing destination and transfer any missing pins.
            let joins = item.value(forKey: "collectionItems") as? Set<NSManagedObject> ?? []
            let pinned = Set(joins.compactMap { $0.value(forKey: "collection") as? NSManagedObject })
            for join in original.value(forKey: "collectionItems") as? Set<NSManagedObject> ?? [] {
                if let board = join.value(forKey: "collection") as? NSManagedObject, !pinned.contains(board) {
                    join.setValue(item, forKey: "item")
                }
            }
            mergedID = original.value(forKey: "id") as? UUID
            context.delete(original)
        }

        item.setValue(prepared.hash, forKey: "contentHash")
        if existing != nil {
            touchObject(item)
        } else {
            if original == nil {
                let now = Date()
                item.setValue(UUID(), forKey: "id")
                item.setValue(now, forKey: "createdAt")
                item.setValue(now, forKey: "lastUsedAt")
                item.setValue(0, forKey: "useCount")
                if let bundleID = new.sourceBundleID {
                    item.setValue(upsertSourceApp(bundleID: bundleID, name: new.sourceAppName), forKey: "sourceApp")
                }
            }
            replaceContent(of: item, with: prepared)
        }

        do { try context.save() } catch {
            context.rollback()
            if let file = prepared.file { releaseFiles([file.path]) }
            throw error
        }
        if let mergedID { searchIndex.delete(itemID: mergedID) }
        if existing == nil {
            if let id = item.value(forKey: "id") as? UUID { writesDuringRepair?.insert(id) }
            index(object: item, inserting: original == nil, text: new.plainText)
        }
        if let oldPath { releaseFiles([oldPath]) }
        return CoreDataStack.dto(from: item)
    }

    private func replaceContent(of item: NSManagedObject, with prepared: PreparedItem) {
        let new = prepared.item
        if let old = item.value(forKey: "payload") as? NSManagedObject {
            item.setValue(nil, forKey: "payload")
            context.delete(old)
        }
        item.setValue(new.type.rawValue, forKey: "type")
        item.setValue(new.previewText, forKey: "previewText")
        item.setValue(prepared.characterCount.map { Int64($0) }, forKey: "characterCount")
        let inline = new.plainText.flatMap { $0.utf8.count <= Self.inlineTextLimit ? $0 : nil }
        item.setValue(inline, forKey: "plainText")
        if let file = prepared.file {
            let payload = NSEntityDescription.insertNewObject(forEntityName: "ClipPayload", into: context)
            payload.setValue(UUID(), forKey: "id")
            payload.setValue(file.path, forKey: "filePath")
            payload.setValue(Int64(prepared.size), forKey: "byteSize")
            payload.setValue(new.uti ?? (new.payload == nil ? "public.utf8-plain-text" : "public.data"), forKey: "uti")
            payload.setValue(prepared.digest, forKey: "sha256")
            item.setValue(payload, forKey: "payload")
        }
    }

    private func upsertSourceApp(bundleID: String, name: String?) -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: "SourceApp")
        request.predicate = NSPredicate(format: "bundleID == %@", bundleID)
        request.fetchLimit = 1
        if let found = try? context.fetch(request).first {
            if let name, !name.isEmpty { found.setValue(name, forKey: "displayName") }
            return found
        }
        let app = NSEntityDescription.insertNewObject(forEntityName: "SourceApp", into: context)
        app.setValue(bundleID, forKey: "bundleID")
        app.setValue(name ?? bundleID, forKey: "displayName")
        return app
    }

    // MARK: - Queries

    public func sourceApps() -> [SourceAppDTO] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "SourceApp")
        request.sortDescriptors = [NSSortDescriptor(key: "displayName", ascending: true)]
        return ((try? context.fetch(request)) ?? []).map {
            SourceAppDTO(bundleID: $0.value(forKey: "bundleID") as? String ?? "",
                         displayName: $0.value(forKey: "displayName") as? String ?? "")
        }
    }

    @discardableResult
    public func updateText(id: UUID, text: String) -> ClipItemDTO? {
        guard let object = fetchObject(id: id) else { return nil }
        let new = NewItem(type: Self.classify(text: text), plainText: text, previewText: String(text.prefix(500)))
        return try? save(PreparedItem(new, payloads: stack.payloads), editing: object)
    }

    // MARK: - Text classification (shared with the monitor)

    public static func isSingleLineURL(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains("\n"), !text.contains(" "), text.count < 4096 else { return false }
        guard let url = URL(string: text), let scheme = url.scheme else { return false }
        let known = ["http", "https", "ftp"].contains(scheme.lowercased()) && url.host != nil
        return known || scheme.lowercased() == "file"
    }

    public static func isHexColor(_ text: String) -> Bool {
        let pattern = #"^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8}|[0-9a-fA-F]{3})$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Refines plain text into link / colour when it matches.
    public static func classify(text: String) -> ClipContentType {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isSingleLineURL(trimmed) { return .link }
        if isHexColor(trimmed) { return .color }
        return .text
    }

    public func item(id: UUID) -> ClipItemDTO? {
        guard let object = fetchObject(id: id) else { return nil }
        return CoreDataStack.dto(from: object)
    }

    public func payloadData(for item: ClipItemDTO) -> Data? {
        guard let path = item.payloadPath else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    public func fullText(for item: ClipItemDTO) -> String? {
        guard let current = self.item(id: item.id) else { return nil }
        return Self.textContent(current)
    }

    private nonisolated static func textContent(_ item: ClipItemDTO) -> String? {
        if let text = item.plainText, !text.isEmpty { return text }
        guard item.type != .image else { return nil }
        guard let path = item.payloadPath else { return item.previewText.isEmpty ? nil : item.previewText }
        // Never substitute a truncated preview or a file count for a missing payload.
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if item.type == .richText, item.payloadUTI == "public.rtf" {
            return NSAttributedString(rtf: data, documentAttributes: nil)?.string
        }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Usage / deletion / pruning

    public func touch(id: UUID) {
        guard let object = fetchObject(id: id) else { return }
        touchObject(object)
        do { try context.save() } catch { context.rollback() }
    }

    private func touchObject(_ object: NSManagedObject) {
        object.setValue(Date(), forKey: "lastUsedAt")
        let count = (object.value(forKey: "useCount") as? NSNumber)?.intValue ?? 0
        object.setValue(count + 1, forKey: "useCount")
    }

    /// Shared paths can still be referenced by older records. Fail closed on a fetch error.
    private func releaseFiles(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        let request = NSFetchRequest<NSDictionary>(entityName: "ClipPayload")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["filePath"]
        request.predicate = NSPredicate(format: "filePath IN %@", Array(paths))
        guard let rows = try? context.fetch(request) else { return }
        let retained = Set(rows.compactMap { $0["filePath"] as? String })
        for path in paths.subtracting(retained) { stack.payloads.remove(path: path) }
    }

    public func delete(id: UUID) {
        _ = delete(ids: [id])
    }

    public func delete(ids: [UUID]) -> Set<UUID> {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
        request.predicate = NSPredicate(format: "id IN %@", ids as NSArray)
        return delete((try? context.fetch(request)) ?? [])
    }

    func delete(_ objects: [NSManagedObject]) -> Set<UUID> {
        guard !objects.isEmpty else { return [] }
        let ids = objects.compactMap { $0.value(forKey: "id") as? UUID }
        let paths = Set(objects.compactMap { $0.value(forKeyPath: "payload.filePath") as? String })
        objects.forEach(context.delete)
        do { try context.save() } catch {
            context.rollback()
            return []
        }
        searchIndex.delete(itemIDs: ids)
        releaseFiles(paths)
        return Set(ids)
    }

    // MARK: - Collections

    public func collections() -> [CollectionDTO] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Collection")
        request.sortDescriptors = [
            NSSortDescriptor(key: "sortIndex", ascending: true),
            NSSortDescriptor(key: "createdAt", ascending: true),
        ]
        return ((try? context.fetch(request)) ?? []).map { object in
            let items = object.value(forKey: "items") as? Set<NSManagedObject>
            return CollectionDTO(
                id: object.value(forKey: "id") as? UUID ?? UUID(),
                name: object.value(forKey: "name") as? String ?? "",
                itemCount: items?.count ?? 0,
                createdAt: object.value(forKey: "createdAt") as? Date ?? .distantPast
            )
        }
    }

    @discardableResult
    public func createCollection(name: String) -> CollectionDTO {
        let existing = fetchAllCollections()
        let nextSortIndex = (existing.compactMap { ($0.value(forKey: "sortIndex") as? NSNumber)?.int32Value }.max() ?? -1) + 1
        let object = NSEntityDescription.insertNewObject(forEntityName: "Collection", into: context)
        let id = UUID()
        let now = Date()
        object.setValue(id, forKey: "id")
        object.setValue(name, forKey: "name")
        object.setValue(nextSortIndex, forKey: "sortIndex")
        object.setValue(now, forKey: "createdAt")
        do { try context.save() } catch { context.rollback() }
        return CollectionDTO(id: id, name: name, itemCount: 0, createdAt: now)
    }

    public func renameCollection(id: UUID, name: String) {
        guard let object = fetchCollection(id: id) else { return }
        object.setValue(name, forKey: "name")
        do { try context.save() } catch { context.rollback() }
    }

    /// Persists a custom collection ordering. Any existing collections omitted from
    /// `orderedIDs` retain their relative order at the end.
    public func reorderCollections(orderedIDs: [UUID]) {
        let existing = fetchAllCollections()
        guard !existing.isEmpty else { return }
        var rank: [UUID: Int] = [:]
        for id in orderedIDs where rank[id] == nil {
            rank[id] = rank.count
        }
        let ordered = existing.enumerated().sorted { lhs, rhs in
            let lhsID = lhs.element.value(forKey: "id") as? UUID
            let rhsID = rhs.element.value(forKey: "id") as? UUID
            let lhsRank = lhsID.flatMap { rank[$0] } ?? (rank.count + lhs.offset)
            let rhsRank = rhsID.flatMap { rank[$0] } ?? (rank.count + rhs.offset)
            return lhsRank < rhsRank
        }.map(\.element)

        var changed = false
        for (index, object) in ordered.enumerated() {
            let target = Int32(index)
            let current = (object.value(forKey: "sortIndex") as? NSNumber)?.int32Value
            if current != target {
                object.setValue(target, forKey: "sortIndex")
                changed = true
            }
        }
        guard changed else { return }
        do { try context.save() } catch { context.rollback() }
    }

    /// Deleting a collection never deletes the underlying history items (cascade
    /// only removes the join rows).
    public func deleteCollection(id: UUID) {
        guard let object = fetchCollection(id: id) else { return }
        context.delete(object)
        let remaining = fetchAllCollections().filter { $0 !== object }
        for (index, item) in remaining.enumerated() {
            let target = Int32(index)
            if (item.value(forKey: "sortIndex") as? NSNumber)?.int32Value != target {
                item.setValue(target, forKey: "sortIndex")
            }
        }
        do { try context.save() } catch { context.rollback() }
    }

    /// Idempotent pin.
    public func pin(itemID: UUID, to collectionID: UUID) {
        guard let item = fetchObject(id: itemID), let collection = fetchCollection(id: collectionID) else { return }
        if let existing = item.value(forKey: "collectionItems") as? Set<NSManagedObject> {
            for join in existing where (join.value(forKey: "collection") as? NSManagedObject) == collection { return }
        }
        let join = NSEntityDescription.insertNewObject(forEntityName: "CollectionItem", into: context)
        join.setValue(UUID(), forKey: "id")
        join.setValue(Date(), forKey: "pinnedAt")
        join.setValue(item, forKey: "item")
        join.setValue(collection, forKey: "collection")
        try? context.save()
    }

    public func unpin(itemID: UUID, from collectionID: UUID) {
        guard let item = fetchObject(id: itemID), let collection = fetchCollection(id: collectionID) else { return }
        guard let joins = item.value(forKey: "collectionItems") as? Set<NSManagedObject> else { return }
        for join in joins where (join.value(forKey: "collection") as? NSManagedObject) == collection {
            context.delete(join)
        }
        try? context.save()
    }

    public func items(in collectionID: UUID) -> [ClipItemDTO] {
        guard let collection = fetchCollection(id: collectionID),
              let joins = collection.value(forKey: "items") as? Set<NSManagedObject> else { return [] }
        return joins
            .sorted { ($0.value(forKey: "pinnedAt") as? Date ?? .distantPast) > ($1.value(forKey: "pinnedAt") as? Date ?? .distantPast) }
            .compactMap { $0.value(forKey: "item") as? NSManagedObject }
            .map(CoreDataStack.dto(from:))
    }

    public func pinnedItemIDs() -> Set<UUID> {
        Set(collectionMembership().keys)
    }

    /// Maps each pinned item ID to the set of collection IDs it belongs to,
    /// prefetching relationships in one query to avoid N+1 faults.
    public func collectionMembership() -> [UUID: Set<UUID>] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CollectionItem")
        request.relationshipKeyPathsForPrefetching = ["item", "collection"]
        let joins = (try? context.fetch(request)) ?? []
        var membership: [UUID: Set<UUID>] = [:]
        for join in joins {
            guard let itemID = (join.value(forKey: "item") as? NSManagedObject)?.value(forKey: "id") as? UUID,
                  let collectionID = (join.value(forKey: "collection") as? NSManagedObject)?.value(forKey: "id") as? UUID else {
                continue
            }
            membership[itemID, default: []].insert(collectionID)
        }
        return membership
    }

    // MARK: - Reindex

    @discardableResult
    public func repairSearchIndex() async -> Bool {
        guard writesDuringRepair == nil else { return false }
        writesDuringRepair = []
        defer { writesDuringRepair = nil }

        let background = stack.container.newBackgroundContext()
        let searchIndex = searchIndex
        let plan = try? await background.perform {
            try background.setQueryGenerationFrom(.current)
            defer { try? background.setQueryGenerationFrom(nil) }
            let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
            request.fetchBatchSize = 500
            request.relationshipKeyPathsForPrefetching = ["sourceApp", "payload"]
            var expected: [UUID: SHA256.Digest] = [:]
            for object in try background.fetch(request) {
                guard let id = object.value(forKey: "id") as? UUID else { continue }
                expected[id] = Self.indexEntry(for: object).fingerprint
            }
            return try searchIndex.itemsNeedingRepair(expected: expected)
        }
        guard let plan, !Task.isCancelled else { return false }
        let changed = plan.changed.union(plan.missing)
        guard !changed.isEmpty else { return false }
        var deadline = ContinuousClock.now + .milliseconds(5)
        for id in changed {
            // The background snapshot may predate a copy, edit, or delete.
            guard writesDuringRepair?.contains(id) != true else { continue }
            if let object = fetchObject(id: id) {
                index(object: object, inserting: plan.missing.contains(id))
            } else if !plan.missing.contains(id) {
                searchIndex.delete(itemID: id)
            }
            if ContinuousClock.now >= deadline {
                do { try await Task.sleep(for: .milliseconds(2)) } catch { return false }
                deadline = ContinuousClock.now + .milliseconds(5)
            }
        }
        return true
    }

    // MARK: - Internals

    private func fetchObject(id: UUID) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    private func fetchObject(contentHash: String) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
        request.predicate = NSPredicate(format: "contentHash == %@", contentHash)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    private func fetchCollection(id: UUID) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Collection")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    private func fetchAllCollections() -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Collection")
        request.sortDescriptors = [
            NSSortDescriptor(key: "sortIndex", ascending: true),
            NSSortDescriptor(key: "createdAt", ascending: true),
        ]
        return ((try? context.fetch(request)) ?? []).filter { !$0.isDeleted }
    }

    private func index(object: NSManagedObject, inserting: Bool = false, text: String? = nil) {
        guard let id = object.value(forKey: "id") as? UUID else { return }
        let entry = Self.indexEntry(for: object, text: text)
        searchIndex.upsert(itemID: id, text: entry.text, app: entry.app, inserting: inserting)
    }

    private nonisolated static func indexEntry(for object: NSManagedObject, text: String? = nil) -> SearchIndex.Entry {
        let item = CoreDataStack.dto(from: object)
        let body = text?.isEmpty == false ? text : textContent(item)
        let content = [body, item.previewText].compactMap { $0 }.joined(separator: "\n")
        return SearchIndex.Entry(text: content, app: item.sourceAppName ?? "")
    }
}
