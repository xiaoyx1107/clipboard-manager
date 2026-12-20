import AppKit

@MainActor
final class PanelLayout {
    /// Full cards that fit in the strip; Page Up/Down move this many cards.
    var visibleCards = 1
    /// Current rendered square side length of cards in the strip.
    var cardSide: CGFloat = HistoryView.cardSide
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
    func cardScreenRect(at index: Int, side: CGFloat) -> NSRect? {
        guard let scrollView, let doc = scrollView.documentView, let window = scrollView.window else {
            return nil
        }
        let stride = side + HistoryView.spacing
        let rectInDoc = NSRect(
            x: HistoryView.inset + CGFloat(index) * stride,
            y: HistoryView.ringInset,
            width: side,
            height: side
        )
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
    func reveal(leading: CGFloat, width: CGFloat) {
        guard let scrollView else { return }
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
