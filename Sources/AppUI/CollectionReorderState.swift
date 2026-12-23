import AppKit
import AppStorage
import Combine
import SwiftUI

/// Drives live pointer-drag reordering for a single-axis list of collections
/// (horizontal toolbar tabs or vertical settings rows). Keeps all mutable state
/// out of SwiftUI `@State` for Command Line Tools compatibility.
@MainActor
public final class CollectionReorderState: ObservableObject {
    @Published public private(set) var draggingID: UUID?
    @Published public private(set) var displayOrder: [UUID] = []
    @Published public private(set) var dragOffset: CGFloat = 0

    public let spacing: CGFloat
    private let fallbackSize: CGFloat
    private var sizes: [UUID: CGFloat] = [:]
    private var initialSlotOrigin: CGFloat = 0
    private var orderChangedDuringDrag = false
    private var suppressNextClick = false

    public init(spacing: CGFloat, fallbackSize: CGFloat = 64) {
        self.spacing = spacing
        self.fallbackSize = fallbackSize
    }

    /// Records the measured width (horizontal) or height (vertical) of an item
    /// without publishing view invalidations.
    public func updateSize(_ size: CGFloat, for id: UUID) {
        guard size > 0 else { return }
        if let existing = sizes[id], abs(existing - size) < 0.5 { return }
        sizes[id] = size
    }

    /// Returns collections ordered by the live drag sequence while dragging,
    /// or the persisted sequence otherwise.
    public func orderedCollections(from collections: [CollectionDTO]) -> [CollectionDTO] {
        guard draggingID != nil, !displayOrder.isEmpty else { return collections }
        let byID = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) })
        var ordered: [CollectionDTO] = []
        ordered.reserveCapacity(collections.count)
        var seen: Set<UUID> = []
        for id in displayOrder {
            if let item = byID[id], seen.insert(id).inserted {
                ordered.append(item)
            }
        }
        for item in collections where seen.insert(item.id).inserted {
            ordered.append(item)
        }
        return ordered
    }

    /// Updates drag offset and performs zero-ping-pong neighbor swaps as the dragged
    /// item's leading/trailing edge crosses adjacent midpoints.
    public func updateDrag(id: UUID, translation: CGFloat, currentIDs: [UUID]) {
        guard currentIDs.count > 1 else { return }
        if draggingID == nil {
            guard currentIDs.contains(id) else { return }
            displayOrder = currentIDs
            draggingID = id
            initialSlotOrigin = slotOrigin(of: id, in: currentIDs)
            orderChangedDuringDrag = false
        }
        guard draggingID == id, var index = displayOrder.firstIndex(of: id) else { return }

        let draggedSize = itemSize(for: id)
        let total = totalLength(for: displayOrder)
        let maxOrigin = max(0, total - draggedSize)
        let visualMin = min(max(initialSlotOrigin + translation, -8), maxOrigin + 8)
        let hysteresis: CGFloat = 2

        while index + 1 < displayOrder.count {
            let nextID = displayOrder[index + 1]
            let nextMid = slotOrigin(ofIndex: index + 1, in: displayOrder) + itemSize(for: nextID) / 2
            if visualMin + draggedSize > nextMid + hysteresis {
                displayOrder.swapAt(index, index + 1)
                index += 1
                orderChangedDuringDrag = true
            } else {
                break
            }
        }

        while index > 0 {
            let prevID = displayOrder[index - 1]
            let prevMid = slotOrigin(ofIndex: index - 1, in: displayOrder) + itemSize(for: prevID) / 2
            if visualMin < prevMid - hysteresis {
                displayOrder.swapAt(index, index - 1)
                index -= 1
                orderChangedDuringDrag = true
            } else {
                break
            }
        }

        let currentSlotOrigin = slotOrigin(ofIndex: index, in: displayOrder)
        dragOffset = visualMin - currentSlotOrigin
    }

    public func endDrag(commit: ([UUID]) -> Void) {
        guard draggingID != nil else { return }
        let finalOrder = displayOrder
        let shouldCommit = orderChangedDuringDrag
        suppressNextClick = true
        DispatchQueue.main.async { [weak self] in
            self?.suppressNextClick = false
        }
        if shouldCommit {
            commit(finalOrder)
        }
        draggingID = nil
        dragOffset = 0
        orderChangedDuringDrag = false
        displayOrder = []
    }

    public func cancelDrag() {
        guard draggingID != nil else { return }
        draggingID = nil
        dragOffset = 0
        orderChangedDuringDrag = false
        displayOrder = []
    }

    /// Consumes the click suppression flag immediately following a drag release.
    public func consumeSuppressedClick() -> Bool {
        guard suppressNextClick else { return false }
        suppressNextClick = false
        return true
    }

    // MARK: - Layout math

    private func itemSize(for id: UUID) -> CGFloat {
        sizes[id] ?? fallbackSize
    }

    private func slotOrigin(of id: UUID, in ids: [UUID]) -> CGFloat {
        guard let idx = ids.firstIndex(of: id) else { return 0 }
        return slotOrigin(ofIndex: idx, in: ids)
    }

    private func slotOrigin(ofIndex targetIndex: Int, in ids: [UUID]) -> CGFloat {
        var offset: CGFloat = 0
        for idx in 0..<targetIndex {
            offset += itemSize(for: ids[idx]) + spacing
        }
        return offset
    }

    private func totalLength(for ids: [UUID]) -> CGFloat {
        guard !ids.isEmpty else { return 0 }
        let sum = ids.reduce(CGFloat(0)) { $0 + itemSize(for: $1) }
        return sum + spacing * CGFloat(ids.count - 1)
    }
}

/// Reports a view's width or height along one axis without triggering SwiftUI state macros.
struct AxisSizeReporter: View {
    enum Axis { case horizontal, vertical }
    let axis: Axis
    let onMeasure: (CGFloat) -> Void

    var body: some View {
        GeometryReader { proxy in
            let length = axis == .horizontal ? proxy.size.width : proxy.size.height
            Color.clear
                .onAppear { onMeasure(length) }
                .onChange(of: length) { _, newValue in onMeasure(newValue) }
        }
        .allowsHitTesting(false)
    }
}

/// Native AppKit cursor rect helper for drag handles (avoids unbalanced `NSCursor.push/pop`).
struct DragCursorOverlay: NSViewRepresentable {
    var isDragging: Bool

    func makeNSView(context: Context) -> CursorView {
        let view = CursorView()
        view.isDragging = isDragging
        return view
    }

    func updateNSView(_ view: CursorView, context: Context) {
        if view.isDragging != isDragging {
            view.isDragging = isDragging
            view.window?.invalidateCursorRects(for: view)
        }
    }

    final class CursorView: NSView {
        var isDragging = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
        }
    }
}
