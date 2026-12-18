import CoreData
import Foundation

extension ClipStore {
    public func recent(limit: Int = 100, type: ClipContentType? = nil,
                       sourceBundleID: String? = nil, sort: ClipSort = .recentlyUsed) -> [ClipItemDTO] {
        let request = Self.historyRequest(type: type, sourceBundleID: sourceBundleID, sort: sort)
        request.fetchLimit = limit
        return ((try? context.fetch(request)) ?? []).map(CoreDataStack.dto(from:))
    }

    /// Apply metadata filters and the selected order before limiting the results.
    public func search(_ query: String, type: ClipContentType? = nil,
                       sourceBundleID: String? = nil, sort: ClipSort = .recentlyUsed, limit: Int = 100) -> [ClipItemDTO] {
        Self.query(query, type: type, sourceBundleID: sourceBundleID, sort: sort, limit: limit,
                   index: searchIndex, context: context)
    }

    /// Filters and sorts a collection's items consistently with the full history view,
    /// using the FTS5 index so CJK substrings, source app names, and external payloads match.
    public func queryCollection(_ collectionID: UUID, query: String = "",
                                type: ClipContentType? = nil, sourceBundleID: String? = nil,
                                sort: ClipSort = .recentlyUsed) -> [ClipItemDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingIDs: Set<UUID>? = trimmed.isEmpty ? nil : Set(searchIndex.search(trimmed, limit: nil))
        let filtered = items(in: collectionID).filter { item in
            if let type, item.type != type { return false }
            if let sourceBundleID, item.sourceBundleID != sourceBundleID { return false }
            if let matchingIDs, !matchingIDs.contains(item.id) { return false }
            return true
        }
        return filtered.sorted { lhs, rhs in
            switch sort {
            case .recentlyUsed:
                if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt > rhs.lastUsedAt }
            case .recentlyCreated:
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            case .mostUsed:
                if lhs.useCount != rhs.useCount { return lhs.useCount > rhs.useCount }
                if lhs.lastUsedAt != rhs.lastUsedAt { return lhs.lastUsedAt > rhs.lastUsedAt }
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    public func searchHistory(_ query: String, type: ClipContentType? = nil, sourceBundleID: String? = nil,
                              sort: ClipSort = .recentlyUsed, limit: Int = 500) async -> [ClipItemDTO] {
        let worker = stack.container.newBackgroundContext()
        let index = searchIndex
        return await worker.perform {
            guard !Task.isCancelled, let reader = try? index.reader() else { return [] }
            return Self.query(query, type: type, sourceBundleID: sourceBundleID, sort: sort, limit: limit,
                              index: reader, context: worker)
        }
    }

    private nonisolated static func query(_ query: String, type: ClipContentType?, sourceBundleID: String?,
                                          sort: ClipSort, limit: Int, index: SearchIndex,
                                          context: NSManagedObjectContext) -> [ClipItemDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0 else { return [] }
        let request = Self.historyRequest(type: type, sourceBundleID: sourceBundleID, sort: sort)
        request.fetchLimit = limit
        if trimmed.isEmpty { return ((try? context.fetch(request)) ?? []).map(CoreDataStack.dto(from:)) }
        // Row order is only a hint. Stop early ONLY if the complete first page
        // in the user's requested order is proven to match.
        let probeSize = 1024
        var ids = index.search(trimmed, limit: probeSize, newestFirst: true)
        guard !ids.isEmpty, !Task.isCancelled else { return [] }
        var first: [NSManagedObject] = []
        if ids.count == probeSize {
            first = (try? context.fetch(request)) ?? []
            let hits = Set(ids)
            if first.allSatisfy({ ($0.value(forKey: "id") as? UUID).map(hits.contains) == true }) {
                return first.map(CoreDataStack.dto(from:))
            }
            ids = index.search(trimmed, limit: nil)
        }

        // Limit the size of the SQL IN clause independently of the display limit.
        if ids.count <= 16_384 {
            let matches = NSPredicate(format: "id IN %@", ids as NSArray)
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [request.predicate, matches].compactMap { $0 })
            return ((try? context.fetch(request)) ?? []).map(CoreDataStack.dto(from:))
        }

        // Dense matches usually fill the first page. If not, stream the remaining
        // objects in one batched fetch instead of rescanning every earlier page.
        let matchingIDs = Set(ids)
        var result = first.filter { ($0.value(forKey: "id") as? UUID).map(matchingIDs.contains) == true }
        if result.count < limit, first.count == limit, !Task.isCancelled {
            request.fetchOffset = first.count
            request.fetchLimit = 0
            request.fetchBatchSize = 500
            for object in (try? context.fetch(request)) ?? [] {
                if Task.isCancelled { return [] }
                if let id = object.value(forKey: "id") as? UUID, matchingIDs.contains(id) {
                    result.append(object)
                    if result.count == limit { break }
                }
            }
        }
        return result.map(CoreDataStack.dto(from:))
    }

    private nonisolated static func historyRequest(type: ClipContentType?, sourceBundleID: String?, sort: ClipSort) -> NSFetchRequest<NSManagedObject> {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
        var predicates: [NSPredicate] = []
        if let type { predicates.append(NSPredicate(format: "type == %@", type.rawValue)) }
        if let sourceBundleID { predicates.append(NSPredicate(format: "sourceApp.bundleID == %@", sourceBundleID)) }
        request.predicate = predicates.isEmpty ? nil : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        request.sortDescriptors = [sort.sortDescriptor, NSSortDescriptor(key: "id", ascending: true)]
        return request
    }
}
