import AppKit
import QuartzCore

// MARK: - Full-screen image viewer

/// Dims the whole screen and shows an image centered and as large as possible.
/// Pinch / ⌘-scroll / ⌘= ⌘- ⌘0 zoom, double-click toggles fit ↔ 100%, drag pans.
/// Esc, Space, the close button or a click on the backdrop dismisses it.
@MainActor
final class ImageLightboxController {
    private var panel: LightboxPanel?
    private var zoomView: ZoomableImageView?
    private var shadowView: NSView?
    private var infoLabel: NSTextField?
    private var onClose: (() -> Void)?

    var isVisible: Bool { panel?.isVisible == true }

    func containsScreenPoint(_ point: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return NSMouseInRect(point, panel.frame, false)
    }

    func show(image: NSImage, info: String, on screen: NSScreen?, onClose: @escaping () -> Void) {
        let screen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        if panel == nil { buildPanel() }
        guard let panel, let zoomView, let infoLabel else { return }
        self.onClose = onClose

        panel.setFrame(screen.frame, display: false)
        zoomView.image = image
        layout(in: screen, image: image)
        infoLabel.stringValue = info + "　·　双击或捏合缩放 · Esc 关闭"
        zoomView.zoomEnabled = true

        // Visible before it takes key, so the history panel doesn't treat the
        // focus change as "user left" and hide itself.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
    }

    func close(notify: Bool = true) {
        guard let panel, panel.isVisible else { return }
        let callback = onClose
        onClose = nil
        panel.orderOut(nil)
        zoomView?.image = nil
        if notify { callback?() }
    }

    /// Paste / Quick Look style: show the image at its real size (1 image pixel = 1 screen
    /// pixel) and only shrink it when it doesn't fit — never upscale, so it stays sharp.
    private func layout(in screen: NSScreen, image: NSImage) {
        guard let panel, let zoomView, let shadowView, let infoLabel, let root = panel.contentView else { return }
        root.frame = NSRect(origin: .zero, size: screen.frame.size)
        // Keep clear of the menu bar / Dock using the visible frame, in panel coordinates.
        let visible = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let area = visible.insetBy(dx: 60, dy: 56)

        let backing = screen.backingScaleFactor
        let pixelsWide = image.representations.map(\.pixelsWide).max() ?? 0
        let pixelsHigh = image.representations.map(\.pixelsHigh).max() ?? 0
        var natural = pixelsWide > 0 && pixelsHigh > 0
            ? NSSize(width: CGFloat(pixelsWide) / backing, height: CGFloat(pixelsHigh) / backing)
            : image.size
        if natural.width <= 0 || natural.height <= 0 { natural = NSSize(width: 400, height: 300) }
        let scale = min(1, area.width / natural.width, area.height / natural.height)
        let size = NSSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
        let imageRect = NSRect(
            x: (area.midX - size.width / 2).rounded(),
            y: (area.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
        zoomView.frame = imageRect
        shadowView.frame = imageRect
        shadowView.layer?.shadowPath = CGPath(
            roundedRect: shadowView.bounds, cornerWidth: 10, cornerHeight: 10, transform: nil
        )

        let infoY = max(visible.minY + 12, imageRect.minY - 32)
        infoLabel.frame = NSRect(x: visible.minX + 32, y: infoY, width: visible.width - 64, height: 20)
        if let closeButton = root.subviews.first(where: { $0 is LightboxCloseButton }) {
            closeButton.frame = NSRect(x: visible.maxX - 32 - 30, y: visible.maxY - 16 - 30, width: 30, height: 30)
        }
    }

    private func buildPanel() {
        let p = LightboxPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        p.isFloatingPanel = true
        // One above the item popover (dockWindow + 2).
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .darkAqua)

        let root = LightboxBackdropView()
        root.onClick = { [weak self] in self?.close() }
        p.contentView = root

        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.layer?.shadowColor = NSColor.black.cgColor
        shadow.layer?.shadowOpacity = 0.5
        shadow.layer?.shadowRadius = 24
        shadow.layer?.shadowOffset = CGSize(width: 0, height: -8)
        root.addSubview(shadow)

        let zoom = ZoomableImageView()
        zoom.cornerRadius = 10
        zoom.onBackgroundClick = { [weak self] in self?.close() }
        root.addSubview(zoom)

        let info = NSTextField(labelWithString: "")
        info.font = NSFont.systemFont(ofSize: 12)
        info.textColor = NSColor.white.withAlphaComponent(0.75)
        info.alignment = .center
        info.lineBreakMode = .byTruncatingTail
        root.addSubview(info)

        let closeButton = LightboxCloseButton(target: self, action: #selector(closeTapped))
        root.addSubview(closeButton)

        p.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
        // Focus moved elsewhere (another app / screen): just go away, don't grab focus back.
        p.onResignKey = { [weak self] in self?.close(notify: false) }

        panel = p
        zoomView = zoom
        shadowView = shadow
        infoLabel = info
    }

    @objc private func closeTapped() { close() }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 53, 49: close(); return true                         // Esc / Space
        case 13 where flags.contains(.command): close(); return true // ⌘W
        case 24 where flags.contains(.command), 69: zoomView?.zoom(by: 1.5); return true // ⌘= / keypad +
        case 27 where flags.contains(.command), 78: zoomView?.zoom(by: 1 / 1.5); return true // ⌘- / keypad -
        case 29 where flags.contains(.command): zoomView?.resetZoom(animated: true); return true // ⌘0
        default: return false
        }
    }
}

private final class LightboxPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onResignKey: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}

private final class LightboxBackdropView: NSView {
    var onClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { onClick?() }
}

private final class LightboxCloseButton: NSButton {
    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭")?
            .withSymbolConfiguration(config)
        contentTintColor = .white
        toolTip = "关闭（Esc）"
        setAccessibilityLabel("关闭")
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Zoomable image view

/// Image view that fits its bounds and, when `zoomEnabled`, supports trackpad pinch,
/// ⌘-scroll zoom, double-click toggle between fit and actual pixels, and drag-to-pan.
final class ZoomableImageView: NSScrollView {
    private let imageContent = PannableImageView()

    /// Single click outside the drawn image (on the letterbox area).
    var onBackgroundClick: (() -> Void)?
    /// Double click while zoom is disabled (e.g. in the compact preview card).
    var onDoubleClickWhileDisabled: (() -> Void)?

    var image: NSImage? {
        get { imageContent.image }
        set {
            imageContent.image = newValue
            resetZoom(animated: false)
        }
    }

    var zoomEnabled = false {
        didSet {
            allowsMagnification = zoomEnabled
            if !zoomEnabled { resetZoom(animated: false) }
            window?.invalidateCursorRects(for: imageContent)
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
        maxMagnification = 8
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        imageContent.imageScaling = .scaleProportionallyUpOrDown
        imageContent.imageAlignment = .alignCenter
        imageContent.isEditable = false
        imageContent.owner = self
        documentView = imageContent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var canPan: Bool { zoomEnabled && magnification > 1.001 }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 0.5 || abs(newSize.height - frame.height) > 0.5
        super.setFrameSize(newSize)
        if changed { resetZoom(animated: false) }
    }

    func resetZoom(animated: Bool) {
        if animated, magnification > 1.001 {
            zoom(to: 1, centeredAt: NSPoint(x: imageContent.bounds.midX, y: imageContent.bounds.midY), animated: true)
            return
        }
        magnification = 1
        imageContent.frame = NSRect(origin: .zero, size: contentSize)
        // Cap at 2× actual pixels: beyond that it's just blur.
        maxMagnification = max(2, actualPixelsZoom * 2)
        window?.invalidateCursorRects(for: imageContent)
    }

    /// Zooms around the center of what's currently visible.
    func zoom(by factor: CGFloat) {
        guard zoomEnabled else { return }
        let visible = contentView.bounds
        zoom(to: magnification * factor, centeredAt: NSPoint(x: visible.midX, y: visible.midY), animated: true)
    }

    /// Where the image is drawn inside the (unmagnified) document, aspect-fit and centered.
    fileprivate var fittedImageRect: NSRect {
        let bounds = imageContent.bounds
        guard let image = imageContent.image, image.size.width > 0, image.size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// Zoom factor at which the image shows 1 screen pixel per image pixel.
    private var actualPixelsZoom: CGFloat {
        guard let image = imageContent.image, image.size.width > 0, image.size.height > 0 else { return 1 }
        let size = contentSize
        guard size.width > 0, size.height > 0 else { return 1 }
        let fitScale = min(size.width / image.size.width, size.height / image.size.height)
        let fittedWidth = image.size.width * fitScale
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
                    self.window?.invalidateCursorRects(for: self.imageContent)
                }
            }
        } else {
            setMagnification(clamped, centeredAt: point)
            window?.invalidateCursorRects(for: imageContent)
        }
    }

    fileprivate func handleDoubleClick(at documentPoint: NSPoint) {
        guard zoomEnabled else {
            onDoubleClickWhileDisabled?()
            return
        }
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
        let point = imageContent.convert(event.locationInWindow, from: nil)
        zoom(to: magnification * (1 + delta), centeredAt: point, animated: false)
    }

    override func magnify(with event: NSEvent) {
        guard zoomEnabled else { return }
        super.magnify(with: event)
        window?.invalidateCursorRects(for: imageContent)
    }
}

private final class PannableImageView: NSImageView {
    weak var owner: ZoomableImageView?
    private var lastDragPoint: NSPoint?
    private var didDrag = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        if owner?.canPan == true {
            addCursorRect(visibleRect, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        didDrag = false
        if event.clickCount == 2 {
            lastDragPoint = nil
            owner?.handleDoubleClick(at: convert(event.locationInWindow, from: nil))
            return
        }
        lastDragPoint = event.locationInWindow
        if owner?.canPan == true { NSCursor.closedHand.set() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let owner, owner.canPan, let last = lastDragPoint else { return }
        didDrag = true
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
        defer { lastDragPoint = nil }
        guard let owner, lastDragPoint != nil else { return }
        if owner.canPan { NSCursor.openHand.set() }
        guard !didDrag, event.clickCount == 1 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !owner.fittedImageRect.contains(point) {
            owner.onBackgroundClick?()
        }
    }
}
