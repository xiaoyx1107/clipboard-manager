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
        items.removeAll { $0.id == id }
        persist()
        return items.first
    }

    public func remove(id: UUID) {
        items.removeAll { $0.id == id }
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

    // MARK: - Crash recovery (item IDs only)

    private func persist() {
        guard let persistURL else { return }
        let ids = items.map(\.id.uuidString)
        if let data = try? JSONEncoder().encode(ids) {
            try? data.write(to: persistURL, options: .atomic)
        }
    }

    /// Restores queue state; items no longer present in history are dropped.
    public func restore(resolve: (UUID) -> ClipItemDTO?) {
        guard let persistURL,
              let data = try? Data(contentsOf: persistURL),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return }
        items = ids.compactMap { raw in
            guard let uuid = UUID(uuidString: raw) else { return nil }
            return resolve(uuid)
        }
    }
}
