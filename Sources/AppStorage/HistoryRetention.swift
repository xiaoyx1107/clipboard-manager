import CoreData
import Foundation

extension ClipStore {
    /// A nil cap denotes explicit "clear all", including pinned records.
    @discardableResult
    public func pruneHistory(maxItems: Int?, olderThan: Date? = nil) async -> Set<UUID> {
        let cutoff = Date()
        let background = stack.container.newBackgroundContext()
        let ids = await background.perform { () -> [UUID] in
            let request = NSFetchRequest<NSDictionary>(entityName: "ClipItem")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["id"]
            func candidates() -> [UUID] {
                ((try? background.fetch(request)) ?? []).compactMap { $0["id"] as? UUID }
            }
            guard let maxItems else {
                request.predicate = NSPredicate(format: "createdAt <= %@", cutoff as NSDate)
                return candidates()
            }
            // Pinned items are exempt from retention; exclude them before counting and
            // taking fetchLimit so old pins never consume eviction slots.
            let unpinned = NSPredicate(format: "collectionItems.@count == 0")
            request.predicate = unpinned
            let count = (try? background.count(for: request)) ?? 0
            var result = Set<UUID>()
            if count > maxItems {
                request.sortDescriptors = [NSSortDescriptor(key: "lastUsedAt", ascending: true),
                                           NSSortDescriptor(key: "id", ascending: false)]
                request.fetchLimit = count - maxItems
                result.formUnion(candidates())
            }
            if let olderThan {
                request.fetchLimit = 0
                request.sortDescriptors = nil
                request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                    unpinned,
                    NSPredicate(format: "lastUsedAt < %@", olderThan as NSDate),
                ])
                result.formUnion(candidates())
            }
            return Array(result)
        }

        var deleted: Set<UUID> = []
        for start in stride(from: 0, to: ids.count, by: 128) {
            if Task.isCancelled { break }
            let batch = Array(ids[start..<min(start + 128, ids.count)])
            let request = NSFetchRequest<NSManagedObject>(entityName: "ClipItem")
            // Pinning and pasting may have happened during the background scan.
            if maxItems != nil {
                request.predicate = NSPredicate(format: "id IN %@ AND lastUsedAt <= %@ AND collectionItems.@count == 0",
                                                batch as NSArray, cutoff as NSDate)
            } else {
                request.predicate = NSPredicate(format: "id IN %@", batch as NSArray)
            }
            request.relationshipKeyPathsForPrefetching = ["payload", "collectionItems"]
            guard let objects = try? context.fetch(request) else { break }
            deleted.formUnion(delete(objects))
            await Task.yield()
        }
        return deleted
    }
}
