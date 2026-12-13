import AppKit

@MainActor
final class PanelLayout {
    /// Full cards that fit in the strip; Page Up/Down move this many cards.
    var visibleCards = 1
    let scrollMetrics = ScrollMetrics()
}

/// Scrolls by the known offset of each card.
final class ScrollMetrics {
    private weak var scrollView: NSScrollView?

    func attach(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
    }

    /// Scrolls only if the selected card extends beyond the viewport.
    @MainActor
    func reveal(leading: CGFloat, width: CGFloat) {
        guard let scrollView else { return }
        let viewport = scrollView.contentView.bounds
        let trailing = leading + width
        let target: CGFloat
        if leading < viewport.minX - 1.5 {
            target = leading - HistoryView.spacing
        } else if trailing > viewport.maxX + 1.5 {
            target = trailing - viewport.width + HistoryView.spacing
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
