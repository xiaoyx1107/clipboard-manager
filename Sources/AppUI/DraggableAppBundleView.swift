import AppKit
import SwiftUI

/// Native AppKit draggable chip representing the running `.app` bundle.
/// Supports first-mouse dragging (`acceptsFirstMouse = true`) so the user can drag
/// `ClipDeck.app` directly into System Settings → Accessibility even while System
/// Settings is the active frontmost app.
struct DraggableAppBundleView: NSViewRepresentable {
    let appURL: URL
    var onDragStarted: (() -> Void)?
    var onDragEnded: (() -> Void)?

    func makeNSView(context: Context) -> DraggableAppChipNSView {
        let view = DraggableAppChipNSView(appURL: appURL)
        view.onDragStarted = onDragStarted
        view.onDragEnded = onDragEnded
        return view
    }

    func updateNSView(_ nsView: DraggableAppChipNSView, context: Context) {
        nsView.appURL = appURL
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
    }
}

final class DraggableAppChipNSView: NSView, NSDraggingSource {
    var appURL: URL {
        didSet {
            guard oldValue != appURL else { return }
            refreshAppMetadata()
        }
    }
    var onDragStarted: (() -> Void)?
    var onDragEnded: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "按住拖进系统设置")
    private var trackingArea: NSTrackingArea?
    private var mouseDownEvent: NSEvent?
    private var isHovered = false { didSet { updateChrome() } }
    private var isPressed = false { didSet { updateChrome() } }
    private var isDragging = false { didSet { updateChrome() } }

    init(appURL: URL) {
        self.appURL = appURL
        super.init(frame: NSRect(x: 0, y: 0, width: 176, height: 54))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)

        subtitleLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        refreshAppMetadata()
        updateChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 176, height: 54) }

    /// Start dragging on the very first press even when System Settings is active.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Never let AppKit hijack a drag on this chip to move the Settings window.
    override var mouseDownCanMoveWindow: Bool { false }

    /// Treat the entire chip as a single drag handle so child views don't intercept clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }

    override func layout() {
        super.layout()
        let iconSide: CGFloat = 34
        iconView.frame = NSRect(
            x: 10,
            y: ((bounds.height - iconSide) / 2).rounded(),
            width: iconSide,
            height: iconSide
        )
        let textX: CGFloat = 52
        let gripReserve: CGFloat = 20
        let textWidth = max(40, bounds.width - textX - gripReserve)
        titleLabel.frame = NSRect(x: textX, y: bounds.midY + 1, width: textWidth, height: 16)
        subtitleLabel.frame = NSRect(x: textX, y: bounds.midY - 15, width: textWidth, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Draw a subtle 2x3 grip indicator on the trailing edge to signal draggability.
        let dotSize: CGFloat = 2.5
        let colSpacing: CGFloat = 4.5
        let rowSpacing: CGFloat = 4.5
        let totalHeight = dotSize * 3 + rowSpacing * 2
        let startX = bounds.width - 14
        let startY = ((bounds.height - totalHeight) / 2).rounded()
        let dotColor = (isHovered || isPressed ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor)
        dotColor.setFill()
        for row in 0..<3 {
            for col in 0..<2 {
                let rect = NSRect(
                    x: startX + CGFloat(col) * colSpacing,
                    y: startY + CGFloat(row) * rowSpacing,
                    width: dotSize,
                    height: dotSize
                )
                NSBezierPath(ovalIn: rect).fill()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateChrome()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: (isPressed || isDragging) ? .closedHand : .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        isPressed = true
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startEvent = mouseDownEvent, !isDragging else { return }
        let dx = event.locationInWindow.x - startEvent.locationInWindow.x
        let dy = event.locationInWindow.y - startEvent.locationInWindow.y
        guard hypot(dx, dy) >= 3 else { return }

        isDragging = true
        mouseDownEvent = nil

        let draggingItem = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        let rawIcon = appIconImage()
        let dragIcon = (rawIcon.copy() as? NSImage) ?? rawIcon
        let dragSide: CGFloat = 56
        dragIcon.size = NSSize(width: dragSide, height: dragSide)
        let cursor = convert(event.locationInWindow, from: nil)
        let dragFrame = NSRect(
            x: cursor.x - dragSide / 2,
            y: cursor.y - dragSide / 2,
            width: dragSide,
            height: dragSide
        )
        draggingItem.setDraggingFrame(dragFrame, contents: dragIcon)

        let session = beginDraggingSession(with: [draggingItem], event: startEvent, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        onDragStarted?()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownEvent = nil
        isPressed = false
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        // Never allow `.move` or `.delete` so the app bundle cannot be relocated out of /Applications.
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        isPressed = false
        window?.invalidateCursorRects(for: self)
        onDragEnded?()
    }

    // MARK: - Helpers

    private func appIconImage() -> NSImage {
        if FileManager.default.fileExists(atPath: appURL.path) {
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }
        return NSApp.applicationIconImage
    }

    private func refreshAppMetadata() {
        iconView.image = appIconImage()
        titleLabel.stringValue = appURL.lastPathComponent
        toolTip = "按住并拖到「系统设置」的辅助功能列表中即可添加 \(appURL.lastPathComponent)"
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("拖拽 \(appURL.lastPathComponent) 到系统设置列表以授予辅助功能权限")
    }

    private func updateChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isPressed || isDragging {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
            } else if isHovered {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
            } else {
                layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
                layer?.borderColor = NSColor.separatorColor.cgColor
            }
        }
        needsDisplay = true
    }
}
