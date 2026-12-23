import AppStorage
import Combine
import Foundation
import SwiftUI

@MainActor
public final class CollectionsController: ObservableObject {
    @Published public private(set) var collections: [CollectionDTO]
    /// The panel can request a switch to a newly created collection.
    let didChange = PassthroughSubject<UUID?, Never>()
    private let store: ClipStore

    /// Accent colours for collection indicator dots, ordered to keep the first six distinct.
    public static let dotColors: [Color] = [.red, .orange, .green, .blue, .purple, .pink]

    init(store: ClipStore) {
        self.store = store
        collections = store.collections()
    }

    func reload() {
        let updated = store.collections()
        if updated != collections { collections = updated }
    }

    private func publishChange(selecting id: UUID? = nil) {
        reload()
        didChange.send(id)
    }

    /// Stable color identity derived from creation order so a collection keeps its
    /// indicator dot color when dragged to a new position.
    public static func dotColor(for collection: CollectionDTO, in all: [CollectionDTO]) -> Color {
        let byCreation = all.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let rank = byCreation.firstIndex(where: { $0.id == collection.id }) ?? 0
        return dotColors[rank % dotColors.count]
    }

    @discardableResult
    public func create(name: String, select: Bool = false) -> CollectionDTO {
        let collection = store.createCollection(name: name)
        publishChange(selecting: select ? collection.id : nil)
        return collection
    }

    public func rename(id: UUID, name: String) {
        store.renameCollection(id: id, name: name)
        publishChange()
    }

    public func reorder(orderedIDs: [UUID]) {
        guard orderedIDs != collections.map(\.id) else { return }
        store.reorderCollections(orderedIDs: orderedIDs)
        publishChange()
    }

    public func move(id: UUID, by delta: Int) {
        var ids = collections.map(\.id)
        guard let index = ids.firstIndex(of: id) else { return }
        let target = max(0, min(ids.count - 1, index + delta))
        guard target != index else { return }
        let moved = ids.remove(at: index)
        ids.insert(moved, at: target)
        reorder(orderedIDs: ids)
    }

    public func delete(id: UUID) {
        store.deleteCollection(id: id)
        publishChange()
    }

    /// First pin creates the default collection and publishes both changes together.
    public func pin(itemID: UUID, to collection: CollectionDTO?) -> CollectionDTO {
        let target = collection ?? store.createCollection(name: "收藏")
        store.pin(itemID: itemID, to: target.id)
        publishChange()
        return target
    }

    public func unpin(itemID: UUID, from id: UUID) {
        store.unpin(itemID: itemID, from: id)
        publishChange()
    }
}
