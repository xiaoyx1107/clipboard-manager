import AppKit
import CoreData
import Foundation

/// High-level storage facade used by the UI and the clipboard monitor.
/// All calls run on the main actor via the view context; payloads and the
/// FTS index are kept in sync after every successful save.
@MainActor
public final class ClipStore {
    public let stack: CoreDataStack
    public let searchIndex: SearchIndex

    /// Payloads larger than this are written to disk even when inline storage is possible.
    public static let inlineTextLimit = 64 * 1024

    public init(directory: URL? = nil) throws {
        let dir = try directory ?? CoreDataStack.defaultDirectory()
        stack = try CoreDataStack(directory: dir)
        searchIndex = try SearchIndex(directory: dir)
    }

    private var context: NSManagedObjectContext { stack.viewContext }

    // MARK: - Insert / deduplicate

    public struct NewItem {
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

    /// Inserts an item, or refreshes usage when identical content already exists.
    @discardableResult
    public func recordItem(_ new: NewItem) throws -> ClipItemDTO {
        let hashInput = new.payload ?? Data((new.plainText ?? new.previewText).utf8)
        let hash = PayloadStore.sha256Hex(of: hashInput)

        if let existing = fetchObject(contentHash: hash) {
            touchObject(existing)
            try saveAndIndex()
            return CoreDataStack.dto(from: existing)
        }

        let item = NSEntityDescription.insertNewObject(forEntityName: "ClipItem", into: context)
        let now = Date()
        item.setValue(UUID(), forKey: "id")
        item.setValue(hash, forKey: "contentHash")
        item.setValue(new.type.rawValue, forKey: "type")
        item.setValue(new.previewText, forKey: "previewText")
        item.setValue(now, forKey: "createdAt")
        item.setValue(now, forKey: "lastUsedAt")
        item.setValue(0, forKey: "useCount")

        if let text = new.plainText, text.utf8.count <= ClipStore.inlineTextLimit {
            item.setValue(text, forKey: "plainText")
        } else if let text = new.plainText, let data = text.data(using: .utf8) {
            try attachPayload(data: data, extension: "txt", uti: new.uti ?? "public.utf8-plain-text", to: item)
        }

        if let payload = new.payload {
            try attachPayload(data: payload, extension: new.payloadExtension ?? "bin",
                              uti: new.uti ?? "public.data", to: item)
        }

        if let bundleID = new.sourceBundleID {
            item.setValue(upsertSourceApp(bundleID: bundleID, name: new.sourceAppName), forKey: "sourceApp")
        }

        try saveAndIndex()
        return CoreDataStack.dto(from: item)
    }

    private func attachPayload(data: Data, extension ext: String, uti: String, to item: NSManagedObject) throws {
        let (url, hash) = try stack.payloads.store(data: data, fileExtension: ext)
        let payload = NSEntityDescription.insertNewObject(forEntityName: "ClipPayload", into: context)
        payload.setValue(UUID(), forKey: "id")
        payload.setValue(url.path, forKey: "filePath")
        payload.setValue(Int64(data.count), forKey: "byteSize")
        payload.setValue(uti, forKey: "uti")
        payload.setValue(hash, forKey: "sha256")
        item.setValue(payload, forKey: "payload")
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

    public func recent(limit: Int = 100, type: ClipContentType? = nil,
                       sourceBundleID: String? = nil, sort: ClipSort = .recentlyUsed) -> [ClipItemDTO] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
        var predicates: [NSPredicate] = []
        if let type { predicates.append(NSPredicate(format: "type == %@", type.rawValue)) }
        if let sourceBundleID { predicates.append(NSPredicate(format: "sourceApp.bundleID == %@", sourceBundleID)) }
        request.predicate = predicates.isEmpty ? nil : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [sort.sortDescriptor]
        request.fetchLimit = limit
        return ((try? context.fetch(request)) ?? []).map(CoreDataStack.dto(from:))
    }

    /// Full-text search, then client-side filters (FTS rows carry no metadata).
    public func search(_ query: String, type: ClipContentType? = nil,
                       sourceBundleID: String? = nil, sort: ClipSort = .recentlyUsed, limit: Int = 100) -> [ClipItemDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return recent(limit: limit, type: type, sourceBundleID: sourceBundleID, sort: sort) }
        let ids = searchIndex.search(trimmed, limit: max(limit, 200))
        var result: [ClipItemDTO] = []
        result.reserveCapacity(ids.count)
        for id in ids {
            guard let dto = item(id: id) else { continue }
            if let type, dto.type != type { continue }
            if let sourceBundleID, dto.sourceBundleID != sourceBundleID { continue }
            result.append(dto)
            if result.count >= limit { break }
        }
        return Self.sort(result, by: sort)
    }

    private static func sort(_ items: [ClipItemDTO], by sort: ClipSort) -> [ClipItemDTO] {
        switch sort {
        case .recentlyUsed: return items.sorted { $0.lastUsedAt > $1.lastUsedAt }
        case .recentlyCreated: return items.sorted { $0.createdAt > $1.createdAt }
        case .mostUsed: return items.sorted { $0.useCount > $1.useCount }
        }
    }

    public func sourceApps() -> [SourceAppDTO] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "SourceApp")
        request.sortDescriptors = [NSSortDescriptor(key: "displayName", ascending: true)]
        return ((try? context.fetch(request)) ?? []).map {
            SourceAppDTO(bundleID: $0.value(forKey: "bundleID") as? String ?? "",
                         displayName: $0.value(forKey: "displayName") as? String ?? "")
        }
    }

    /// Replaces an item's text content (used by the editor).
    public func updateText(id: UUID, text: String) {
        guard let object = fetchObject(id: id) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var type: ClipContentType = .text
        if let first = trimmed.split(separator: "\n").first, ClipStore.isSingleLineURL(String(first)) {
            type = .link
        } else if ClipStore.isHexColor(trimmed) {
            type = .color
        }
        object.setValue(type.rawValue, forKey: "type")
        object.setValue(text, forKey: "plainText")
        object.setValue(String(text.prefix(500)), forKey: "previewText")
        let newHash = PayloadStore.sha256Hex(of: Data(text.utf8))
        if fetchObject(contentHash: newHash) == nil {
            object.setValue(newHash, forKey: "contentHash")
        }
        try? context.save()
        index(object: object)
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
        if let object = fetchObject(id: item.id),
           let text = object.value(forKey: "plainText") as? String,
           item.type != .richText || !text.isEmpty {
            return text
        }
        if let data = payloadData(for: item) {
            switch item.type {
            case .richText where item.payloadUTI == "public.rtf":
                if let text = NSAttributedString(rtf: data, documentAttributes: nil)?.string, !text.isEmpty {
                    return text
                }
            case .text, .link, .richText:
                return String(data: data, encoding: .utf8)
            default:
                break
            }
        }
        return item.previewText.isEmpty ? nil : item.previewText
    }

    // MARK: - Usage / deletion / pruning

    public func touch(id: UUID) {
        guard let object = fetchObject(id: id) else { return }
        touchObject(object)
        try? saveAndIndex()
    }

    private func touchObject(_ object: NSManagedObject) {
        object.setValue(Date(), forKey: "lastUsedAt")
        let count = (object.value(forKey: "useCount") as? NSNumber)?.intValue ?? 0
        object.setValue(count + 1, forKey: "useCount")
    }

    public func delete(id: UUID) {
        guard let object = fetchObject(id: id) else { return }
        if let payload = object.value(forKey: "payload") as? NSManagedObject,
           let path = payload.value(forKey: "filePath") as? String {
            stack.payloads.remove(path: path)
        }
        context.delete(object)
        searchIndex.delete(itemID: id)
        try? context.save()
    }

    /// Removes unpinned items beyond the cap and (optionally) older than `olderThan`.
    /// Returns number removed. Pinned items are always kept.
    @discardableResult
    public func pruneHistory(maxItems: Int, olderThan: Date? = nil) -> Int {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
        request.sortDescriptors = [NSSortDescriptor(key: "lastUsedAt", ascending: false)]
        guard let all = try? context.fetch(request) else { return 0 }
        var removed = 0
        for (position, object) in all.enumerated() {
            let beyondCap = position >= maxItems
            let tooOld = olderThan.map { ((object.value(forKey: "lastUsedAt") as? Date) ?? .distantPast) < $0 } ?? false
            guard beyondCap || tooOld else { continue }
            let pins = object.value(forKey: "collectionItems") as? Set<NSManagedObject>
            if let pins, !pins.isEmpty { continue }
            remove(object: object)
            removed += 1
        }
        if removed > 0 { try? context.save() }
        return removed
    }

    private func remove(object: NSManagedObject) {
        let id = object.value(forKey: "id") as? UUID ?? UUID()
        if let payload = object.value(forKey: "payload") as? NSManagedObject,
           let path = payload.value(forKey: "filePath") as? String {
            stack.payloads.remove(path: path)
        }
        context.delete(object)
        searchIndex.delete(itemID: id)
    }

    // MARK: - Collections

    public func collections() -> [CollectionDTO] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Collection")
        request.sortDescriptors = [NSSortDescriptor(key: "sortIndex", ascending: true)]
        return ((try? context.fetch(request)) ?? []).map { object in
            let items = object.value(forKey: "items") as? Set<NSManagedObject>
            return CollectionDTO(
                id: object.value(forKey: "id") as? UUID ?? UUID(),
                name: object.value(forKey: "name") as? String ?? "",
                itemCount: items?.count ?? 0
            )
        }
    }

    @discardableResult
    public func createCollection(name: String) -> CollectionDTO {
        let object = NSEntityDescription.insertNewObject(forEntityName: "Collection", into: context)
        let id = UUID()
        object.setValue(id, forKey: "id")
        object.setValue(name, forKey: "name")
        object.setValue(Int32(collections().count), forKey: "sortIndex")
        object.setValue(Date(), forKey: "createdAt")
        try? context.save()
        return CollectionDTO(id: id, name: name, itemCount: 0)
    }

    public func renameCollection(id: UUID, name: String) {
        guard let object = fetchCollection(id: id) else { return }
        object.setValue(name, forKey: "name")
        try? context.save()
    }

    /// Deleting a collection never deletes the underlying history items (cascade
    /// only removes the join rows).
    public func deleteCollection(id: UUID) {
        guard let object = fetchCollection(id: id) else { return }
        context.delete(object)
        try? context.save()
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
        let request = NSFetchRequest<NSManagedObject>(entityName: "CollectionItem")
        let joins = (try? context.fetch(request)) ?? []
        return Set(joins.compactMap { join in
            (join.value(forKey: "item") as? NSManagedObject)?.value(forKey: "id") as? UUID
        })
    }

    // MARK: - Reindex

    public func rebuildSearchIndex() {
        searchIndex.clear()
        let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
        guard let all = try? context.fetch(request) else { return }
        for object in all { index(object: object) }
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

    private func saveAndIndex() throws {
        guard context.hasChanges else { return }
        let changed = context.insertedObjects.union(context.updatedObjects)
        try context.save()
        for object in changed where object.entity.name == "ClipItem" && !object.isDeleted {
            index(object: object)
        }
    }

    private func index(object: NSManagedObject) {
        guard let id = object.value(forKey: "id") as? UUID else { return }
        let text = [object.value(forKey: "plainText") as? String,
                    object.value(forKey: "previewText") as? String]
            .compactMap { $0 }.joined(separator: "\n")
        let app = (object.value(forKey: "sourceApp") as? NSManagedObject)?.value(forKey: "displayName") as? String ?? ""
        searchIndex.upsert(itemID: id, text: text, app: app)
    }
}
