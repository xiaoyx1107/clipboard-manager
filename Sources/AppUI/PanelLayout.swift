import AppKit

/// A horizontally scrolling grid, ordered from top to bottom in each column.
/// The strip has already had the toolbar and optional paste queue deducted.
@MainActor
package struct CardGridLayout: Equatable {
    static let rowSpacing: CGFloat = 20
    private static let minimumRowHeight: CGFloat = 280

    package let rows: Int
    package let cardSize: CGSize
    package let visibleColumns: Int
    package var pageSize: Int { rows * visibleColumns }

    package init(stripSize: CGSize, queueHeight: CGFloat = 0) {
        // Leave room for the selection glow, giving some margin back on short displays.
        let bottom = min(20, max(HistoryView.ringInset, stripSize.height / 10))
        let available = max(1, stripSize.height - bottom)
        let gap = Self.rowSpacing
        // Opening the queue must not move the selection into another column.
        rows = max(1, Int((available + queueHeight + gap) / (Self.minimumRowHeight + gap)))
        let height = floor((available + gap) / CGFloat(rows) - gap)
        // Keep compact cards square. Taller previews grow more slowly across the
        // screen so there are still several neighbors to browse at half height.
        let extra = max(0, height - HistoryView.cardSide)
        let width = max(140, (height - extra * 0.45).rounded())
        cardSize = CGSize(width: width, height: height)
        let usable = stripSize.width - 2 * HistoryView.inset + HistoryView.spacing
        visibleColumns = max(1, Int(usable / (width + HistoryView.spacing)))
    }

    /// Top-leading coordinates inside the grid, before scroll content padding.
    package func frame(at index: Int) -> CGRect {
        CGRect(x: CGFloat(index / rows) * (cardSize.width + HistoryView.spacing),
               y: CGFloat(index % rows) * (cardSize.height + Self.rowSpacing),
               width: cardSize.width, height: cardSize.height)
    }

    package func neighbor(of index: Int, column: Int, row: Int, count: Int) -> Int {
        let nextRow = index % rows + row
        let start = (index / rows + column) * rows
        guard (0..<rows).contains(nextRow), (0..<count).contains(start) else { return index }
        // An incomplete final column is still reachable from the lower rows.
        return min(start + nextRow, count - 1)
    }
}

@MainActor
final class PanelLayout {
    var grid = CardGridLayout(stripSize: .zero)
    var visibleCards: Int { grid.pageSize }
    let scrollMetrics = ScrollMetrics()
}

/// Scrolls by the known offset of each card and resolves card screen coordinates.
@MainActor
package final class ScrollMetrics {
    private weak var scrollView: NSScrollView?
    private nonisolated(unsafe) var boundsObserver: NSObjectProtocol?
    @MainActor var onScroll: (() -> Void)?

    package init() {}

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
    }

    @MainActor
    package func attach(_ scrollView: NSScrollView) {
        guard self.scrollView !== scrollView else { return }
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
            self.boundsObserver = nil
        }
        self.scrollView = scrollView
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onScroll?()
            }
        }
    }

    /// Screen-space rectangle of the card at `index` inside the horizontal strip.
    @MainActor
    func cardScreenRect(at index: Int, grid: CardGridLayout) -> NSRect? {
        guard let scrollView, let doc = scrollView.documentView, let window = scrollView.window else {
            return nil
        }
        var rectInDoc = grid.frame(at: index).offsetBy(dx: HistoryView.inset, dy: HistoryView.ringInset)
        if !doc.isFlipped { rectInDoc.origin.y = doc.bounds.height - rectInDoc.maxY }
        let rectInWindow = doc.convert(rectInDoc, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    /// Resets the strip to the first card at the leading edge.
    @MainActor
    package func scrollToStart() {
        guard let scrollView else { return }
        scroll(to: 0, in: scrollView)
    }

    /// Current horizontal scroll offset, exposed for tests.
    @MainActor
    package var currentOffset: CGFloat? {
        scrollView?.contentView.bounds.minX
    }

    /// Scrolls only if the selected card extends beyond the viewport.
    @MainActor
    func reveal(index: Int, grid: CardGridLayout) {
        guard let scrollView else { return }
        let card = grid.frame(at: index)
        let leading = HistoryView.inset + card.minX - HistoryView.ringInset
        let width = card.width + HistoryView.ringInset * 2
        let viewport = scrollView.contentView.bounds
        let trailing = leading + width
        let target: CGFloat
        if leading < viewport.minX - 1.5 {
            target = leading - (HistoryView.inset - HistoryView.ringInset)
        } else if trailing > viewport.maxX + 1.5 {
            target = trailing - viewport.width + (HistoryView.inset - HistoryView.ringInset)
        } else {
            return
        }

        HistoryView.scrollCount += 1
        scroll(to: target, in: scrollView)
    }

    /// A vertical mouse wheel browses the same strip as a horizontal trackpad gesture.
    @MainActor
    func scrollWithGesture(_ event: NSEvent) -> Bool {
        let delta = event.scrollingDeltaX == 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard let scrollView, event.window === scrollView.window,
              delta != 0,
              scrollView.bounds.contains(scrollView.convert(event.locationInWindow, from: nil)) else {
            return false
        }

        let unit = event.hasPreciseScrollingDeltas ? 1 : scrollView.horizontalLineScroll
        scroll(to: scrollView.contentView.bounds.minX - delta * unit,
               in: scrollView)
        return true
    }

    @MainActor
    private func scroll(to offset: CGFloat, in scrollView: NSScrollView) {
        let clip = scrollView.contentView
        let contentWidth = scrollView.documentView?.frame.width ?? 0
        let x = min(max(0, offset), max(0, contentWidth - clip.bounds.width))
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }
}
