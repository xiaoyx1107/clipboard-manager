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

/// Native AppKit pointer-drag & click handler used for collection tabs (non-activating panel)
/// and Settings drag handles (grouped Form). Avoids SwiftUI `Button` swallowing drag events
/// and tracks window coordinates so reordering siblings mid-drag never cancels or jumps.
struct ReorderDragOverlay: NSViewRepresentable {
    enum Axis { case horizontal, vertical }

    let axis: Axis
    let isReorderEnabled: Bool
    var hoverCursor: NSCursor? = nil
    var toolTip: String? = nil
    var onTap: (() -> Void)? = nil
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onDragCancelled: () -> Void

    func makeNSView(context: Context) -> DragTrackingView {
        let view = DragTrackingView()
        configure(view)
        return view
    }

    func updateNSView(_ view: DragTrackingView, context: Context) {
        configure(view)
    }

    private func configure(_ view: DragTrackingView) {
        let cursorChanged = view.isReorderEnabled != isReorderEnabled || view.hoverCursor !== hoverCursor
        view.axis = axis
        view.isReorderEnabled = isReorderEnabled
        view.hoverCursor = hoverCursor
        view.toolTip = toolTip
        view.onTap = onTap
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
        view.onDragCancelled = onDragCancelled
        if cursorChanged {
            view.window?.invalidateCursorRects(for: view)
        }
    }

    final class DragTrackingView: NSView {
        var axis: Axis = .horizontal
        var isReorderEnabled = false
        var hoverCursor: NSCursor?
        var onTap: (() -> Void)?
        var onDragChanged: ((CGFloat) -> Void)?
        var onDragEnded: (() -> Void)?
        var onDragCancelled: (() -> Void)?

        private var mouseDownInWindow: NSPoint?
        private var didStartDrag = false
        private var pushedClosedHand = false

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// Let right-click and Ctrl-click fall straight through to SwiftUI `.contextMenu`.
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let event = NSApp.currentEvent {
                switch event.type {
                case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
                    return nil
                case .leftMouseDown where event.modifierFlags.contains(.control):
                    return nil
                default:
                    break
                }
            }
            return super.hitTest(point)
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            if isReorderEnabled, let hoverCursor {
                addCursorRect(bounds, cursor: hoverCursor)
            }
        }

        override func mouseDown(with event: NSEvent) {
            mouseDownInWindow = event.locationInWindow
            didStartDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard isReorderEnabled, let start = mouseDownInWindow else { return }
            let current = event.locationInWindow
            let distance = hypot(current.x - start.x, current.y - start.y)
            if !didStartDrag {
                guard distance >= 5 else { return }
                didStartDrag = true
                if !pushedClosedHand {
                    NSCursor.closedHand.push()
                    pushedClosedHand = true
                }
            }
            let delta = axis == .horizontal ? (current.x - start.x) : (start.y - current.y)
            onDragChanged?(delta)
        }

        override func mouseUp(with event: NSEvent) {
            guard mouseDownInWindow != nil else { return }
            mouseDownInWindow = nil
            if didStartDrag {
                didStartDrag = false
                popCursorIfNeeded()
                onDragEnded?()
            } else {
                let local = convert(event.locationInWindow, from: nil)
                if bounds.contains(local) {
                    onTap?()
                }
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                cleanupIfDragging()
            }
        }

        private func cleanupIfDragging() {
            mouseDownInWindow = nil
            popCursorIfNeeded()
            if didStartDrag {
                didStartDrag = false
                onDragCancelled?()
            }
        }

        private func popCursorIfNeeded() {
            guard pushedClosedHand else { return }
            NSCursor.pop()
            pushedClosedHand = false
        }
    }
}
