import AppKit

// MARK: - Zoomable image view

/// Renders an image at an exact display size (never upscaling small images even when the
/// surrounding viewport is wider for header/footer chrome), and supports trackpad pinch,
/// ⌘-scroll, double-click fit ↔ 100%, and drag-to-pan on first mouse without activating
/// the floating popover window.
@MainActor
final class ZoomableImageView: NSScrollView {
    private let canvas = PannableCanvasView()
    private let imageContent = NSImageView()
    private(set) var displaySize: NSSize = .zero

    var image: NSImage? { imageContent.image }

    var zoomEnabled = false {
        didSet {
            allowsMagnification = zoomEnabled
            if !zoomEnabled { resetZoom(animated: false) }
            window?.invalidateCursorRects(for: canvas)
        }
    }

    var cornerRadius: CGFloat = 6 {
        didSet { layer?.cornerRadius = cornerRadius }
    }

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = false
        minMagnification = 1
        maxMagnification = 4
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        imageContent.imageScaling = .scaleProportionallyUpOrDown
        imageContent.imageAlignment = .alignCenter
        imageContent.isEditable = false

        canvas.owner = self
        canvas.addSubview(imageContent)
        documentView = canvas
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var canPan: Bool { zoomEnabled && magnification > 1.001 }

    func setImage(_ image: NSImage, displaySize: NSSize) {
        imageContent.image = image
        self.displaySize = displaySize
        resetZoom(animated: false)
    }

    func updateDisplaySize(_ displaySize: NSSize) {
        self.displaySize = displaySize
        resetZoom(animated: false)
    }

    func clearImage() {
        imageContent.image = nil
        displaySize = .zero
        resetZoom(animated: false)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 0.5 || abs(newSize.height - frame.height) > 0.5
        super.setFrameSize(newSize)
        if changed { resetZoom(animated: false) }
    }

    func resetZoom(animated: Bool) {
        if animated, magnification > 1.001 {
            zoom(to: 1, centeredAt: NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), animated: true)
            return
        }
        magnification = 1
        let viewport = contentSize
        canvas.frame = NSRect(origin: .zero, size: viewport)
        let imgW = min(viewport.width, displaySize.width > 0 ? displaySize.width : viewport.width)
        let imgH = min(viewport.height, displaySize.height > 0 ? displaySize.height : viewport.height)
        imageContent.frame = NSRect(
            x: ((viewport.width - imgW) / 2).rounded(),
            y: ((viewport.height - imgH) / 2).rounded(),
            width: imgW,
            height: imgH
        )
        // Cap at 2× actual pixels (matches PasteUI.ZoomableImageView: maxMagnification = 2 * fitRatio).
        maxMagnification = max(2, actualPixelsZoom * 2)
        window?.invalidateCursorRects(for: canvas)
    }

    func zoom(by factor: CGFloat) {
        guard zoomEnabled else { return }
        let visible = contentView.bounds
        zoom(to: magnification * factor, centeredAt: NSPoint(x: visible.midX, y: visible.midY), animated: true)
    }

    /// Zoom factor at which the image shows 1 screen pixel per image pixel.
    private var actualPixelsZoom: CGFloat {
        guard let image = imageContent.image, image.size.width > 0, image.size.height > 0 else { return 1 }
        let fittedWidth = imageContent.frame.width
        guard fittedWidth > 0 else { return 1 }
        let pixelsWide = image.representations.map(\.pixelsWide).max() ?? 0
        let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let actualWidth = pixelsWide > 0 ? CGFloat(pixelsWide) / backing : image.size.width
        return max(1, actualWidth / max(1, fittedWidth))
    }

    private func zoom(to target: CGFloat, centeredAt point: NSPoint, animated: Bool) {
        let clamped = min(max(target, minMagnification), maxMagnification)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                animator().setMagnification(clamped, centeredAt: point)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.window?.invalidateCursorRects(for: self.canvas)
                }
            }
        } else {
            setMagnification(clamped, centeredAt: point)
            window?.invalidateCursorRects(for: canvas)
        }
    }

    fileprivate func handleDoubleClick(at documentPoint: NSPoint) {
        guard zoomEnabled else { return }
        let target: CGFloat = magnification > 1.01 ? 1 : max(2, actualPixelsZoom)
        zoom(to: target, centeredAt: documentPoint, animated: true)
    }

    override func scrollWheel(with event: NSEvent) {
        guard zoomEnabled, event.modifierFlags.contains(.command) else {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
        guard delta != 0 else { return }
        let point = canvas.convert(event.locationInWindow, from: nil)
        zoom(to: magnification * (1 + delta), centeredAt: point, animated: false)
    }

    override func magnify(with event: NSEvent) {
        guard zoomEnabled else { return }
        super.magnify(with: event)
        window?.invalidateCursorRects(for: canvas)
    }
}

private final class PannableCanvasView: NSView {
    weak var owner: ZoomableImageView?
    private var lastDragPoint: NSPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }

    override func resetCursorRects() {
        if owner?.canPan == true {
            addCursorRect(visibleRect, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            lastDragPoint = nil
            owner?.handleDoubleClick(at: convert(event.locationInWindow, from: nil))
            return
        }
        guard owner?.canPan == true else { return }
        lastDragPoint = event.locationInWindow
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let owner, owner.canPan, let last = lastDragPoint else { return }
        let clip = owner.contentView
        let current = event.locationInWindow
        let magnification = max(owner.magnification, 0.01)
        var origin = clip.bounds.origin
        origin.x -= (current.x - last.x) / magnification
        origin.y -= (current.y - last.y) / magnification
        lastDragPoint = current
        let constrained = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: constrained.origin)
        owner.reflectScrolledClipView(clip)
    }

    override func mouseUp(with event: NSEvent) {
        if lastDragPoint != nil {
            lastDragPoint = nil
            if owner?.canPan == true { NSCursor.openHand.set() }
        }
    }
}
