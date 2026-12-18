import AppStorage
import Combine
import Foundation

/// Ordered paste queue ("Stack"): items are pasted one by one in order,
/// optionally reversed, and the queue closes when empty.
@MainActor
public final class StackEngine: ObservableObject {
    /// Items in paste order: `items.first` is pasted next.
    @Published public private(set) var items: [ClipItemDTO] = []
    @Published public var isReversed: Bool = false

    private let persistURL: URL?

    public init(persistURL: URL? = nil) {
        self.persistURL = persistURL
    }

    public var isEmpty: Bool { items.isEmpty }
    public var next: ClipItemDTO? { items.first }

    /// Appends items preserving the given selection order. Unknown duplicates are ignored.
    public func add(_ newItems: [ClipItemDTO]) {
        let existing = Set(items.map(\.id))
        items.append(contentsOf: newItems.filter { !existing.contains($0.id) })
        persist()
    }

    /// Removes the item (typically after it was pasted) and returns the next one.
    @discardableResult
    public func consume(id: UUID) -> ClipItemDTO? {
        remove(ids: [id])
        return items.first
    }

    public func remove(id: UUID) {
        remove(ids: [id])
    }

    public func remove(ids: Set<UUID>) {
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        items.removeAll { ids.contains($0.id) }
        persist()
    }

    public func replace(id: UUID, with item: ClipItemDTO) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if id != item.id, items.contains(where: { $0.id == item.id }) {
            items.remove(at: index)
        } else {
            items[index] = item
        }
        persist()
    }

    public func reverse() {
        isReversed.toggle()
        items.reverse()
        persist()
    }

    public func clear() {
        items.removeAll()
        isReversed = false
        persist()
    }

    // MARK: - Crash recovery (item IDs + direction)

    private struct PersistedState: Codable {
        let ids: [String]
        let isReversed: Bool
    }

    private func persist() {
        guard let persistURL else { return }
        let state = PersistedState(ids: items.map(\.id.uuidString), isReversed: isReversed)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: persistURL, options: .atomic)
        }
    }

    /// Restores queue state; items no longer present in history are dropped.
    public func restore(resolve: (UUID) -> ClipItemDTO?) {
        guard let persistURL,
              let data = try? Data(contentsOf: persistURL) else { return }
        let ids: [String]
        if let state = try? JSONDecoder().decode(PersistedState.self, from: data) {
            ids = state.ids
            isReversed = state.isReversed
        } else if let legacyIDs = try? JSONDecoder().decode([String].self, from: data) {
            ids = legacyIDs
            isReversed = false
        } else {
            return
        }
        items = ids.compactMap { raw in
            guard let uuid = UUID(uuidString: raw) else { return nil }
            return resolve(uuid)
        }
        if items.isEmpty { isReversed = false }
    }
}
