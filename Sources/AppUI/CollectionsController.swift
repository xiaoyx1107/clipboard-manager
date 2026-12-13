import AppStorage
import Combine
import Foundation

@MainActor
public final class CollectionsController: ObservableObject {
    @Published public private(set) var collections: [CollectionDTO]
    /// The panel can request a switch to a newly created collection.
    let didChange = PassthroughSubject<UUID?, Never>()
    private let store: ClipStore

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

    @discardableResult
    func create(name: String, select: Bool = false) -> CollectionDTO {
        let collection = store.createCollection(name: name)
        publishChange(selecting: select ? collection.id : nil)
        return collection
    }

    func rename(id: UUID, name: String) {
        store.renameCollection(id: id, name: name)
        publishChange()
    }

    func delete(id: UUID) {
        store.deleteCollection(id: id)
        publishChange()
    }

    /// First pin creates the default collection and publishes both changes together.
    func pin(itemID: UUID, to collection: CollectionDTO?) -> CollectionDTO {
        let target = collection ?? store.createCollection(name: "收藏")
        store.pin(itemID: itemID, to: target.id)
        publishChange()
        return target
    }

    func unpin(itemID: UUID, from id: UUID) {
        store.unpin(itemID: itemID, from: id)
        publishChange()
    }
}
