import AppCore
import AppKit
import AppStorage
import Carbon
import Combine
import QuartzCore

/// Paste-style floating card popover anchored directly above the selected clipboard card.
/// Supports quick preview (`Space`, follows `←`/`→` navigation while keeping the main strip focused)
/// and in-place editing (`⌘E`, `⌘N`, or clicking inside the preview text).
@MainActor
public final class ItemEditorController: NSObject, NSTextViewDelegate {
    public enum Mode: Equatable {
        case preview
        case edit
    }

    private let viewModel: HistoryViewModel
    public weak var panelController: PanelController? {
        didSet { attachScrollFollow() }
    }

    private var panel: AnchoredPopoverPanel?
    private var bubbleView: PopoverBubbleView?
    private var headerBar: PopoverHeaderView?
    private var scrollView: NSScrollView?
    private var textView: EditorTextView?
    private var imageView: ZoomableImageView?
    private var swatchView: SwatchPreviewView?
    private var footerLabel: NSTextField?
    private var hintLabel: NSTextField?

    private var actionLeadingButton: NSButton?
    private var actionMiddleButton: NSButton?
    private var actionPrimaryButton: NSButton?

    public private(set) var item: ClipItemDTO?
    public private(set) var mode: Mode = .preview
    private(set) var isActivatingPopover = false
    private var loadedText = ""
    private var currentImageDisplaySize: NSSize = .zero

    private var selectionSubscription: AnyCancellable?
    private var itemsSubscription: AnyCancellable?
    private var accessibilitySubscription: AnyCancellable?
    private var appearanceSubscription: AnyCancellable?

    private static let headerHeight: CGFloat = 40
    private static let footerHeight: CGFloat = 24
    private static let arrowHeight: CGFloat = 9
    private static let cornerRadius: CGFloat = 15

    private var activeAppearance: PanelAppearance {
        viewModel.environment.preferences.panelAppearance
    }

    private var activeTheme: PanelThemeStyle {
        activeAppearance.theme
    }

    public init(viewModel: HistoryViewModel, panelController: PanelController? = nil) {
        self.viewModel = viewModel
        self.panelController = panelController
        super.init()
        observeSelection()
        attachScrollFollow()
        accessibilitySubscription = DisplayAccessibilityState.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.isVisible else { return }
                self.applyThemeStyling()
            }
        }
        appearanceSubscription = viewModel.environment.preferences.$panelAppearance.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.panel != nil else { return }
                self.applyThemeStyling()
            }
        }
    }

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    package var isShowingImagePreview: Bool {
        isVisible && item?.type == .image
    }

    var isKeyOrActivating: Bool {
        isActivatingPopover || panel?.isKeyWindow == true
    }

    func containsScreenPoint(_ point: NSPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return NSMouseInRect(point, panel.frame, false)
    }

    /// Exposed for automated tests verifying prefilled text and frame bounds.
    package var displayedText: String {
        textView?.string ?? ""
    }

    package var currentPanelSize: NSSize? {
        panel?.frame.size
    }

    package var displayedImageSize: NSSize? {
        isShowingImagePreview ? currentImageDisplaySize : nil
    }

    package func renderSnapshot(appearance: NSAppearance.Name = .darkAqua) -> Data? {
        guard let panel, let content = panel.contentView else { return nil }
        panel.appearance = NSAppearance(named: appearance)
        content.layoutSubtreeIfNeeded()
        content.needsDisplay = true
        let size = content.bounds.size
        let scale = max(2.0, panel.backingScaleFactor)
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: Int(size.width * scale),
                  pixelsHigh: Int(size.height * scale),
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
              ),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: scale, y: scale)
        content.displayIgnoringOpacity(content.bounds, in: ctx)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Presentation

    /// Toggles quick preview above the selected card (`Space`).
    public func togglePreview(item: ClipItemDTO) {
        if isVisible, mode == .preview, self.item?.id == item.id {
            close()
            return
        }
        present(item: item, mode: .preview)
    }

    /// Opens an item for editing (`⌘E`), read-only preview for image/file, or new text (`item == nil`, `⌘N`).
    public func show(item: ClipItemDTO?) {
        if let item, item.type == .image || item.type == .fileURL {
            present(item: item, mode: .preview)
        } else {
            present(item: item, mode: .edit)
        }
    }

    /// Switches an open text/link/color preview directly into in-place edit mode.
    public func enterEditMode() {
        guard isVisible, isEditableItem(item) else { return }
        guard mode != .edit else {
            focusEditor()
            return
        }
        mode = .edit
        applyModeConfiguration(placeCaretAtEnd: true)
        focusEditor()
    }

    public func present(item: ClipItemDTO?, mode requestedMode: Mode) {
        ensurePanelBuilt()
        guard let panel else { return }

        let resolvedMode: Mode = isEditableItem(item) ? requestedMode : .preview
        self.item = item
        self.mode = resolvedMode

        populateContent(for: item)
        applyModeConfiguration(placeCaretAtEnd: true)
        positionPopover(animated: false)

        if let hostWindow = panelController?.window, hostWindow.isVisible {
            if panel.parent !== hostWindow {
                panel.parent?.removeChildWindow(panel)
                hostWindow.addChildWindow(panel, ordered: .above)
            }
        }

        if resolvedMode == .edit {
            focusEditor()
        } else {
            panel.orderFront(nil)
            // Keep key focus on the main strip so ←/→/Space/Return work seamlessly.
            panelController?.restoreKeyFocus()
        }
    }

    /// Exposed for automated tests verifying auto-save behavior on nonmodal dismissal.
    package func setDraftTextForTesting(_ text: String) {
        textView?.string = text
        updateFooter()
    }

    public func close(restorePanelFocus: Bool = true, commitIfEditing: Bool = false) {
        guard let panel, panel.isVisible else { return }
        if commitIfEditing, mode == .edit, currentText != loadedText,
           !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if commit() {
                viewModel.setStatus(.success, "已自动保存修改")
            }
        }
        imageView?.clearImage()
        currentImageDisplaySize = .zero
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if restorePanelFocus {
            panelController?.restoreKeyFocus()
        }
    }

    private func isEditableItem(_ candidate: ClipItemDTO?) -> Bool {
        guard let candidate else { return true } // nil == create new text item
        return candidate.type != .image && candidate.type != .fileURL
    }

    private func focusEditor() {
        guard let panel, let textView else { return }
        isActivatingPopover = true
        textView.markFocusedNow()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        isActivatingPopover = false
    }

    // MARK: - Follow selection & horizontal scroll

    private func observeSelection() {
        selectionSubscription = viewModel.selection.$selectedID.sink { [weak self] newID in
            guard let self, self.isVisible else { return }
            // Dispatch after `ScrollFollower` reveals the card in the scroll view.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible else { return }
                guard let newID, let nextItem = self.viewModel.items.first(where: { $0.id == newID }) else {
                    if self.item != nil { self.close() }
                    return
                }
                guard self.item?.id != nextItem.id else {
                    self.positionPopover(animated: false)
                    return
                }
                if self.mode == .preview {
                    self.present(item: nextItem, mode: .preview)
                } else if self.item != nil {
                    // Automatically save unsaved edits when dismissing a nonmodal popover (`popovers.md`).
                    self.close(restorePanelFocus: true, commitIfEditing: true)
                }
            }
        }

        itemsSubscription = viewModel.$items.sink { [weak self] updatedItems in
            guard let self, self.isVisible, let current = self.item else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible else { return }
                if let refreshed = updatedItems.first(where: { $0.id == current.id }) {
                    if self.mode == .preview, refreshed != current {
                        self.present(item: refreshed, mode: .preview)
                    } else {
                        self.positionPopover(animated: false)
                    }
                } else if self.mode == .preview {
                    if let selected = self.viewModel.selectedItem {
                        self.present(item: selected, mode: .preview)
                    } else {
                        self.close()
                    }
                }
            }
        }
    }

    private func attachScrollFollow() {
        panelController?.layout.scrollMetrics.onScroll = { [weak self] in
            guard let self, self.isVisible else { return }
            self.positionPopover(animated: false)
        }
    }

    // MARK: - Content population & sizing

    private func resolveFullText(for item: ClipItemDTO?) -> String {
        guard let item else { return "" }
        if let stored = viewModel.environment.store.fullText(for: item), !stored.isEmpty {
            return stored
        }
        if let plain = item.plainText, !plain.isEmpty {
            return plain
        }
        return item.type == .image ? "" : item.previewText
    }

    private func populateContent(for item: ClipItemDTO?) {
        guard let textView, let imageView, let scrollView, let swatchView, let headerBar else { return }

        let fontSize = CGFloat(viewModel.environment.preferences.cardPreviewFontSize)
        textView.font = item?.type == .color || item?.type == .link
            ? NSFont.monospacedSystemFont(ofSize: max(12, fontSize), weight: .regular)
            : NSFont.systemFont(ofSize: max(13, fontSize))

        headerBar.titleLabel.stringValue = headerTitle(for: item)
        applyThemeStyling()

        swatchView.isHidden = true

        if let item, item.type == .image {
            scrollView.isHidden = true
            imageView.isHidden = false
            imageView.zoomEnabled = true
            let image = viewModel.environment.store.payloadData(for: item).flatMap(NSImage.init(data:))
                ?? viewModel.media.thumbnailSlot(for: item.id).image
            if let image {
                imageView.setImage(image, displaySize: .zero)
            } else {
                imageView.clearImage()
            }
            loadedText = ""
            textView.string = ""
        } else {
            imageView.isHidden = true
            imageView.zoomEnabled = false
            imageView.clearImage()
            currentImageDisplaySize = .zero
            scrollView.isHidden = false
            let fullText = resolveFullText(for: item)
            loadedText = fullText
            textView.string = fullText

            if let item, item.type == .color {
                let hex = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let rgba = HexRGBA(hex: hex) {
                    swatchView.isHidden = false
                    swatchView.swatchColor = NSColor(
                        srgbRed: CGFloat(rgba.r) / 255,
                        green: CGFloat(rgba.g) / 255,
                        blue: CGFloat(rgba.b) / 255,
                        alpha: CGFloat(rgba.a) / 255
                    )
                }
            }
        }
        updateFooter()
    }

    private func applyModeConfiguration(placeCaretAtEnd: Bool) {
        guard let textView, let headerBar,
              let leading = actionLeadingButton,
              let middle = actionMiddleButton,
              let primary = actionPrimaryButton else { return }

        headerBar.titleLabel.stringValue = headerTitle(for: item)

        switch mode {
        case .preview:
            textView.isEditable = false
            textView.isSelectable = true
            textView.onClickInPreview = isEditableItem(item) ? { [weak self] in
                self?.enterEditMode()
            } : nil

            switch item?.type {
            case .image:
                leading.isHidden = true
                middle.title = "复制"
                middle.action = #selector(copyCurrent)
                middle.isHidden = false
                primary.title = "粘贴"
                primary.action = #selector(pasteCurrent)
                primary.isHidden = false
            case .fileURL:
                leading.isHidden = true
                middle.title = "访达"
                middle.action = #selector(revealFiles)
                middle.isHidden = false
                primary.title = "粘贴"
                primary.action = #selector(pasteCurrent)
                primary.isHidden = false
            case .link:
                leading.title = "打开"
                leading.action = #selector(openCurrentLink)
                leading.isHidden = false
                middle.title = "编辑"
                middle.action = #selector(switchToEdit)
                middle.isHidden = false
                primary.title = "粘贴"
                primary.action = #selector(pasteCurrent)
                primary.isHidden = false
            default:
                leading.isHidden = true
                middle.title = "编辑"
                middle.action = #selector(switchToEdit)
                middle.isHidden = false
                primary.title = "粘贴"
                primary.action = #selector(pasteCurrent)
                primary.isHidden = false
            }

            textView.scrollRangeToVisible(NSRange(location: 0, length: 0))

        case .edit:
            textView.isEditable = true
            textView.isSelectable = true
            textView.onClickInPreview = nil

            leading.title = "取消"
            leading.action = #selector(cancelTapped)
            leading.isHidden = false
            middle.title = "保存"
            middle.action = #selector(saveOnly)
            middle.isHidden = false
            primary.title = "粘贴"
            primary.action = #selector(saveAndPaste)
            primary.isHidden = false

            if placeCaretAtEnd {
                let length = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: length, length: 0))
                textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
            }
        }
        updateFooter()
        layoutContent()
    }

    /// Computes the anchored popover size and (for images) the exact 1:1 display size.
    /// Matches Paste's anchored popover model (`show(relativeTo:of:preferredEdge: .maxY)`
    /// + `ImageItemContentView.preferredSize`): images display at native pixel resolution
    /// without upscaling and shrink proportionally only when exceeding available screen space.
    private func desiredCardMetrics(
        anchorRect: NSRect,
        screen: NSScreen?,
        visibleFrame: NSRect
    ) -> (popoverSize: NSSize, imageDisplaySize: NSSize) {
        let card = anchorRect.size
        if let item, item.type == .image, let image = imageView?.image {
            let horizontalChrome: CGFloat = 24 // bodyRect inset (6) + image inset (6), both sides
            let verticalChrome = Self.headerHeight + 6 + Self.footerHeight + 2 + 8

            let backing = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            let pixelsWide = image.representations.map(\.pixelsWide).max() ?? 0
            let pixelsHigh = image.representations.map(\.pixelsHigh).max() ?? 0
            var natural = pixelsWide > 0 && pixelsHigh > 0
                ? NSSize(width: CGFloat(pixelsWide) / backing, height: CGFloat(pixelsHigh) / backing)
                : image.size
            if natural.width <= 0 || natural.height <= 0 {
                natural = card
            }

            // A top-row card in a tall panel can reach the menu bar. Allow
            // the popover to overlap it instead of shrinking below the thumbnail.
            let availableAbove = visibleFrame.maxY - anchorRect.maxY - 18
            let preferredHeight = visibleFrame.height * 0.55
            let availableHeight = availableAbove >= max(240, card.height)
                ? min(preferredHeight, availableAbove) : preferredHeight
            let maxWindowWidth = max(240, visibleFrame.width - PanelController.margin * 2)
            let maxContentWidth = max(
                200,
                min(maxWindowWidth - horizontalChrome, visibleFrame.width * 0.72)
            )
            let maxContentHeight = max(
                140,
                availableHeight - Self.arrowHeight - verticalChrome
            )
            let scale = min(1, maxContentWidth / natural.width, maxContentHeight / natural.height)
            let displaySize = NSSize(
                width: max(1, (natural.width * scale).rounded()),
                height: max(1, (natural.height * scale).rounded())
            )

            let width = min(maxWindowWidth, max(240, displaySize.width + horizontalChrome))
            let bodyHeight = max(160, displaySize.height + verticalChrome)
            return (
                NSSize(width: width.rounded(), height: (bodyHeight + Self.arrowHeight).rounded()),
                displaySize
            )
        }
        // Follow the selected card, keeping the editor usable on compact displays.
        let width = min(max(220, card.width) + 16, visibleFrame.width - 2 * PanelController.margin)
        let bodyHeight = min(max(220, card.height) + 20, visibleFrame.height - Self.arrowHeight - 16)
        return (NSSize(width: width, height: bodyHeight + Self.arrowHeight), .zero)
    }

    private func popoverAnchor() -> (anchor: NSRect, screen: NSScreen?, visibleFrame: NSRect) {
        let card = panelController?.layout.grid.cardSize ?? CGSize(width: HistoryView.cardSide, height: HistoryView.cardSide)
        let anchorRect: NSRect
        if let item,
           let index = viewModel.items.firstIndex(where: { $0.id == item.id }),
           let cardRect = panelController?.cardScreenRect(at: index) {
            anchorRect = cardRect
        } else if let firstRect = panelController?.cardScreenRect(at: 0) {
            anchorRect = firstRect
        } else if let hostFrame = panelController?.restingPanelFrame {
            anchorRect = NSRect(
                x: hostFrame.minX + PanelController.margin + HistoryView.inset,
                y: hostFrame.minY + 18,
                width: card.width,
                height: card.height
            )
        } else {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            anchorRect = NSRect(x: screen.midX - card.width / 2, y: screen.minY + 40, width: card.width, height: card.height)
        }

        let matchedScreen = NSScreen.screens.first { $0.frame.intersects(anchorRect) }
            ?? panelController?.window.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = matchedScreen?.visibleFrame
            ?? panelController?.currentScreenVisibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return (anchorRect, matchedScreen, visibleFrame)
    }

    func positionPopover(animated: Bool) {
        guard let panel, let bubbleView else { return }
        let (anchorRect, matchedScreen, screen) = popoverAnchor()
        let (size, imageDisplaySize) = desiredCardMetrics(
            anchorRect: anchorRect,
            screen: matchedScreen,
            visibleFrame: screen
        )
        currentImageDisplaySize = imageDisplaySize

        let rawX = (anchorRect.midX - size.width / 2).rounded()
        let clampedX = min(
            max(rawX, screen.minX + PanelController.margin),
            screen.maxX - PanelController.margin - size.width
        )
        // Sit right above the top edge of the selected card, clamped below the menu bar.
        let rawY = (anchorRect.maxY + 6).rounded()
        let clampedY = min(
            max(rawY, screen.minY + 8),
            screen.maxY - size.height - 8
        )

        let targetFrame = NSRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
        bubbleView.arrowX = min(max(anchorRect.midX - clampedX, 24), size.width - 24)

        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
        layoutContent()
    }

    private func layoutContent() {
        guard let panel, let bubbleView, let headerBar,
              let scrollView, let textView, let imageView, let swatchView,
              let footerLabel, let hintLabel else { return }

        let bounds = NSRect(origin: .zero, size: panel.frame.size)
        bubbleView.frame = bounds
        bubbleView.needsDisplay = true

        let cardRect = NSRect(
            x: 0,
            y: Self.arrowHeight,
            width: bounds.width,
            height: max(100, bounds.height - Self.arrowHeight)
        )
        bubbleView.containerView.frame = cardRect

        headerBar.frame = NSRect(
            x: 0,
            y: cardRect.height - Self.headerHeight,
            width: cardRect.width,
            height: Self.headerHeight
        )
        headerBar.layoutControls()

        let footerY: CGFloat = 0
        let horizontalInset: CGFloat = 10
        let usableWidth = max(40, cardRect.width - horizontalInset * 2)
        let hintNeeded = ceil(hintLabel.attributedStringValue.size().width) + 4
        let hintWidth = min(usableWidth * 0.58, hintNeeded)
        let footerWidth = max(40, usableWidth - hintWidth - 6)
        footerLabel.frame = NSRect(x: horizontalInset, y: footerY + 4, width: footerWidth, height: 16)
        hintLabel.frame = NSRect(
            x: cardRect.width - horizontalInset - hintWidth,
            y: footerY + 4,
            width: hintWidth,
            height: 16
        )

        var contentTop = cardRect.height - Self.headerHeight - 6
        let contentBottom = Self.footerHeight + 2

        if !swatchView.isHidden {
            let swatchHeight: CGFloat = 36
            swatchView.frame = NSRect(
                x: 10,
                y: contentTop - swatchHeight,
                width: cardRect.width - 20,
                height: swatchHeight
            )
            contentTop -= (swatchHeight + 6)
        }

        let bodyRect = NSRect(
            x: 6,
            y: contentBottom,
            width: max(80, cardRect.width - 12),
            height: max(60, contentTop - contentBottom)
        )

        imageView.frame = bodyRect.insetBy(dx: 6, dy: 4)
        if !imageView.isHidden {
            imageView.updateDisplaySize(currentImageDisplaySize)
        }
        scrollView.frame = bodyRect

        // Synchronize NSTextView container width explicitly so text always wraps and renders immediately.
        let textWidth = max(60, scrollView.contentSize.width)
        textView.minSize = NSSize(width: textWidth, height: bodyRect.height)
        textView.maxSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        if abs(textView.frame.width - textWidth) > 0.5 {
            textView.setFrameSize(NSSize(width: textWidth, height: max(textView.frame.height, bodyRect.height)))
        }
        if let layoutManager = textView.layoutManager, let container = textView.textContainer {
            layoutManager.ensureLayout(for: container)
        }
    }

    // MARK: - Header / footer metadata

    private func headerTitle(for item: ClipItemDTO?) -> String {
        guard let item else { return "新建文本" }
        if mode == .edit {
            return "编辑\(item.type.displayName)"
        }
        return item.type.displayName
    }

    private func headerNSColor(for item: ClipItemDTO?) -> NSColor {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let sampledHue = item?.sourceBundleID.flatMap { viewModel.media.sourceIconSlot(forBundleID: $0).sourceHue }
        let hue = item.flatMap {
            CardSourcePalette.resolvedHue(
                sourceHue: sampledHue,
                bundleID: $0.sourceBundleID,
                contentType: $0.type
            )
        } ?? sampledHue
        return activeTheme.headerNSColor(forHue: hue, increaseContrast: increaseContrast)
    }

    private func applyThemeStyling() {
        let appearance = activeAppearance
        let theme = appearance.theme
        panel?.appearance = appearance.preferredAppearance
        bubbleView?.apply(theme: theme)
        headerBar?.apply(theme: theme, accentColor: headerNSColor(for: item))
        textView?.textColor = theme.primaryTextNSColor
        textView?.insertionPointColor = theme.selectionAccentNSColor
        footerLabel?.textColor = theme.secondaryTextNSColor
        hintLabel?.textColor = theme.secondaryTextNSColor
    }

    private func updateFooter() {
        guard let footerLabel, let hintLabel else { return }
        if mode == .edit {
            footerLabel.stringValue = "\(currentText.count) 个字符"
            hintLabel.stringValue = "⌘↵ 保存 · Esc 取消"
            return
        }
        guard let item else {
            footerLabel.stringValue = "0 个字符"
            hintLabel.stringValue = "⌘↵ 保存"
            return
        }
        switch item.type {
        case .image:
            footerLabel.stringValue = imageInfoString(for: item)
            hintLabel.stringValue = "双击缩放 · 空格 关闭"
        case .color:
            let hex = loadedText.trimmingCharacters(in: .whitespacesAndNewlines)
            footerLabel.stringValue = "RGB " + (HexRGBA(hex: hex)?.rgbLabel ?? "—")
            hintLabel.stringValue = "双击或 ⌘E 编辑"
        case .fileURL:
            let count = loadedText.split(separator: "\n").count
            footerLabel.stringValue = count > 1 ? "共 \(count) 个文件" : "文件"
            hintLabel.stringValue = "↵ 粘贴 · 空格 关闭"
        default:
            footerLabel.stringValue = "\(loadedText.count) 个字符"
            hintLabel.stringValue = "双击或 ⌘E 编辑"
        }
    }

    public func textDidChange(_ notification: Notification) {
        updateFooter()
    }

    // MARK: - User actions

    private var currentText: String { textView?.string ?? "" }

    private func imageInfoString(for item: ClipItemDTO) -> String {
        let dims = item.previewText.hasPrefix("图片 ")
            ? String(item.previewText.dropFirst(3))
            : item.previewText
        if let bytes = item.payloadByteSize {
            let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return "\(dims) · \(sizeStr)"
        }
        return dims
    }

    func zoomImage(by factor: CGFloat) {
        imageView?.zoom(by: factor)
    }

    func resetImageZoom() {
        imageView?.resetZoom(animated: true)
    }

    @objc private func copyCurrent() {
        if viewModel.copySelected(plainText: false) {
            viewModel.clearTransientNotice()
            close(restorePanelFocus: false, commitIfEditing: false)
            panelController?.hide()
        }
    }

    @objc private func switchToEdit() {
        enterEditMode()
    }

    @objc private func cancelTapped() {
        close(restorePanelFocus: true, commitIfEditing: false)
    }

    @objc private func revealFiles() {
        guard let item else { return }
        viewModel.revealInFinder(item)
    }

    @objc private func openCurrentLink() {
        guard let item else { return }
        viewModel.openLink(item)
    }

    @objc private func pasteCurrent() {
        guard let item else { return }
        let target = viewModel.environment.targetApp
        close(restorePanelFocus: false, commitIfEditing: false)
        viewModel.environment.pasteService.paste(item, into: target) { [weak self] in
            self?.panelController?.hide()
        }
    }

    @objc private func saveOnly() {
        guard commit() else { return }
        viewModel.setStatus(.success, "已保存修改")
        close(restorePanelFocus: true, commitIfEditing: false)
    }

    @objc private func saveAndPaste() {
        guard commit() else { return }
        let target = viewModel.environment.targetApp
        let savedItem = item
        let fallbackText = currentText
        close(restorePanelFocus: false, commitIfEditing: false)
        if let savedItem {
            viewModel.environment.pasteService.paste(savedItem, into: target) { [weak self] in
                self?.panelController?.hide()
            }
        } else {
            viewModel.environment.pasteService.pasteRawText(fallbackText, into: target) { [weak self] in
                self?.panelController?.hide()
            }
        }
    }

    /// Persists edits; returns false when trimmed text is empty.
    @discardableResult
    private func commit() -> Bool {
        let text = currentText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            NSSound.beep()
            return false
        }
        if let item {
            guard let saved = viewModel.updateText(id: item.id, text: text) else { return false }
            self.item = saved
        } else {
            guard let created = viewModel.createTextItem(text: text) else { return false }
            self.item = created
            viewModel.selectedID = created.id
        }
        loadedText = text
        return true
    }

    // MARK: - Panel construction

    private func ensurePanelBuilt() {
        guard panel == nil else { return }

        let p = AnchoredPopoverPanel(
            contentRect: NSRect(x: 0, y: 0, width: 248, height: 261),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bubble = PopoverBubbleView(cornerRadius: Self.cornerRadius, arrowHeight: Self.arrowHeight)
        p.contentView = bubble

        let header = PopoverHeaderView()
        let leading = PopoverHeaderView.makePillButton(title: "取消", target: self, action: #selector(cancelTapped))
        let middle = PopoverHeaderView.makePillButton(title: "编辑", target: self, action: #selector(switchToEdit))
        let primary = PopoverHeaderView.makePillButton(title: "粘贴", target: self, action: #selector(pasteCurrent), prominent: true)
        header.setControls([leading, middle, primary])
        bubble.containerView.addSubview(header)

        let swatch = SwatchPreviewView()
        swatch.isHidden = true
        bubble.containerView.addSubview(swatch)

        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let editor = EditorTextView(frame: NSRect(x: 0, y: 0, width: 236, height: 180))
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainerInset = NSSize(width: 6, height: 6)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 4
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.delegate = self
        editor.onCancel = { [weak self] in self?.close(restorePanelFocus: true) }
        editor.onSave = { [weak self] in self?.saveOnly() }
        editor.onSaveAndPaste = { [weak self] in self?.saveAndPaste() }
        scroll.documentView = editor
        bubble.containerView.addSubview(scroll)

        let image = ZoomableImageView()
        image.isHidden = true
        bubble.containerView.addSubview(image)

        let footer = NSTextField(labelWithString: "")
        footer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingTail
        bubble.containerView.addSubview(footer)

        let hint = NSTextField(labelWithString: "")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .right
        hint.lineBreakMode = .byTruncatingTail
        bubble.containerView.addSubview(hint)

        panel = p
        bubbleView = bubble
        headerBar = header
        swatchView = swatch
        scrollView = scroll
        textView = editor
        imageView = image
        footerLabel = footer
        hintLabel = hint
        actionLeadingButton = leading
        actionMiddleButton = middle
        actionPrimaryButton = primary
    }
}

// MARK: - Supporting AppKit Views

private final class AnchoredPopoverPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Custom `NSTextView` supporting menu-less `LSUIElement` editing commands (`⌘A/C/V/X/Z`),
/// `⌘↵` save, `⌥⌘↵` save-and-paste, `Esc` dismiss, click-to-edit from preview,
/// and Space key-repeat suppression right after focus.
private final class EditorTextView: NSTextView {
    var onCancel: (() -> Void)?
    var onSave: (() -> Void)?
    var onSaveAndPaste: (() -> Void)?
    var onClickInPreview: (() -> Void)?
    private var focusedTimestamp: CFTimeInterval = 0

    func markFocusedNow() {
        focusedTimestamp = CACurrentMediaTime()
    }

    override func mouseDown(with event: NSEvent) {
        // Double-clicking enters edit mode while single-click drag preserves substring selection.
        if !isEditable, event.clickCount >= 2, let onClickInPreview {
            onClickInPreview()
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Drop held-Space repeat events that spill over right as the editor opens.
        if event.isARepeat, event.keyCode == UInt16(kVK_Space),
           CACurrentMediaTime() - focusedTimestamp < 0.45 {
            return
        }
        if event.keyCode == UInt16(kVK_Escape), !hasMarkedText() {
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        guard !hasMarkedText() else { return }
        onCancel?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])

        // ⌘↵ saves; ⌥⌘↵ or ⇧⌘↵ saves and pastes immediately.
        if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            if flags == .command {
                onSave?()
                return true
            }
            if flags == [.command, .option] || flags == [.command, .shift] {
                onSaveAndPaste?()
                return true
            }
        }

        // Accessory apps without an Edit menu in `NSApp.mainMenu` need explicit responder routing.
        if flags == .command {
            switch Int(event.keyCode) {
            case kVK_ANSI_A: selectAll(nil); return true
            case kVK_ANSI_C: copy(nil); return true
            case kVK_ANSI_V where isEditable: pasteAsPlainText(nil); return true
            case kVK_ANSI_X where isEditable: cut(nil); return true
            case kVK_ANSI_Z where isEditable: undoManager?.undo(); return true
            default: break
            }
        } else if flags == [.command, .shift], Int(event.keyCode) == kVK_ANSI_Z, isEditable {
            undoManager?.redo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Colored header bar matching `ItemCardView`'s active theme header, holding compact action pills.
private final class PopoverHeaderView: NSView {
    let titleLabel: NSTextField
    private var controls: [PillButton] = []
    private let topStripe = CALayer()
    private let bottomDivider = CALayer()
    private var currentTheme: PanelThemeStyle = .paste
    private var currentAccentColor: NSColor = .controlAccentColor

    override init(frame frameRect: NSRect) {
        titleLabel = NSTextField(labelWithString: "")
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(topStripe)
        layer?.addSublayer(bottomDivider)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(theme: PanelThemeStyle, accentColor: NSColor) {
        currentTheme = theme
        currentAccentColor = accentColor
        refreshHeaderAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshHeaderAppearance()
    }

    private func refreshHeaderAppearance() {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            switch currentTheme.headerStyle {
            case .pasteFloating, .editorialBand, .midnightGradient:
                let ink = PanelThemeStyle.headerInk(on: currentAccentColor)
                layer?.backgroundColor = currentAccentColor.cgColor
                topStripe.isHidden = true
                bottomDivider.isHidden = false
                bottomDivider.backgroundColor = currentTheme == .midnight
                    ? currentAccentColor.lightened(by: 0.34).withAlphaComponent(0.70).cgColor
                    : NSColor.black.withAlphaComponent(0.10).cgColor
                titleLabel.textColor = ink.primary
                let pillStyle: PillButton.Tone = ink.isDarkInk ? .onLightHeader : .onDarkHeader
                controls.forEach { $0.tone = pillStyle }
            case .frostedTint:
                layer?.backgroundColor = currentAccentColor.withAlphaComponent(dark ? (increaseContrast ? 0.34 : 0.24) : (increaseContrast ? 0.22 : 0.13)).cgColor
                topStripe.isHidden = true
                bottomDivider.isHidden = false
                bottomDivider.backgroundColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.10).cgColor
                titleLabel.textColor = currentTheme.primaryTextNSColor
                let pillStyle: PillButton.Tone = dark ? .onDarkHeader : .onLightSurface
                controls.forEach { $0.tone = pillStyle }
            case .minimalAccentBar:
                layer?.backgroundColor = NSColor.clear.cgColor
                topStripe.isHidden = false
                topStripe.backgroundColor = currentAccentColor.cgColor
                bottomDivider.isHidden = false
                bottomDivider.backgroundColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.09).cgColor
                titleLabel.textColor = currentTheme.primaryTextNSColor
                let pillStyle: PillButton.Tone = dark ? .onDarkHeader : .onLightSurface
                controls.forEach { $0.tone = pillStyle }
            }
        }
        CATransaction.commit()
    }

    func setControls(_ views: [NSButton]) {
        controls.forEach { $0.removeFromSuperview() }
        controls = views.compactMap { $0 as? PillButton }
        views.forEach(addSubview)
    }

    func layoutControls() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topStripe.frame = CGRect(x: 0, y: bounds.height - 3.0, width: bounds.width, height: 3.0)
        bottomDivider.frame = CGRect(x: 0, y: 0, width: bounds.width, height: currentTheme == .midnight ? 1.0 : 0.5)
        CATransaction.commit()

        var rightX = bounds.width - 8
        let height: CGFloat = 24
        for control in controls.reversed() where !control.isHidden {
            let width: CGFloat
            if control.image != nil {
                width = height
            } else {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: control.font ?? NSFont.systemFont(ofSize: 11.5, weight: .medium),
                ]
                let textWidth = (control.title as NSString).size(withAttributes: attrs).width.rounded(.up)
                width = max(38, textWidth + 16)
            }
            rightX -= width
            control.frame = NSRect(x: rightX, y: (bounds.height - height) / 2, width: width, height: height)
            rightX -= 6
        }
        let titleWidth = max(40, rightX - 10)
        titleLabel.frame = NSRect(x: 10, y: (bounds.height - 17) / 2, width: titleWidth, height: 17)
    }

    static func makePillButton(title: String, target: AnyObject, action: Selector, prominent: Bool = false) -> NSButton {
        let button = PillButton(title: title, target: target, action: action)
        button.isProminent = prominent
        button.setAccessibilityLabel(title)
        return button
    }
}

/// High-contrast capsule button for the themed popover header.
private final class PillButton: NSButton {
    enum Tone {
        case onDarkHeader
        case onLightHeader
        case onLightSurface
    }

    var isProminent = false { didSet { needsDisplay = true } }
    var tone: Tone = .onDarkHeader { didSet { if oldValue != tone { needsDisplay = true } } }
    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = true
        font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        contentTintColor = .white
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)

        let foreground: NSColor
        switch (isProminent, tone) {
        case (true, .onDarkHeader):
            let alpha: CGFloat = isHighlighted ? 0.84 : (isHovered ? 0.94 : 1.0)
            NSColor.white.withAlphaComponent(alpha).setFill()
            path.fill()
            foreground = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
        case (true, .onLightHeader), (true, .onLightSurface):
            let alpha: CGFloat = isHighlighted ? 0.78 : (isHovered ? 0.88 : 0.95)
            NSColor(srgbRed: 0.11, green: 0.10, blue: 0.08, alpha: alpha).setFill()
            path.fill()
            foreground = .white
        case (false, .onDarkHeader):
            let alpha: CGFloat = isHighlighted ? 0.36 : (isHovered ? 0.28 : 0.20)
            NSColor.black.withAlphaComponent(alpha).setFill()
            path.fill()
            if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                NSColor.white.withAlphaComponent(0.35).setStroke()
                path.lineWidth = 0.75
                path.stroke()
            }
            foreground = .white
        case (false, .onLightHeader):
            let alpha: CGFloat = isHighlighted ? 0.24 : (isHovered ? 0.17 : 0.11)
            NSColor.black.withAlphaComponent(alpha).setFill()
            path.fill()
            foreground = NSColor(srgbRed: 0.11, green: 0.09, blue: 0.03, alpha: 0.94)
        case (false, .onLightSurface):
            let alpha: CGFloat = isHighlighted ? 0.16 : (isHovered ? 0.11 : 0.07)
            NSColor.black.withAlphaComponent(alpha).setFill()
            path.fill()
            foreground = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.92)
        }

        if let image {
            let side: CGFloat = 11.5
            let rect = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            var config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            config = config.applying(.init(hierarchicalColor: foreground))
            image.withSymbolConfiguration(config)?.draw(in: rect)
            return
        }

        let weight: NSFont.Weight = isProminent ? .semibold : .medium
        let labelFont = NSFont.systemFont(ofSize: 11.5, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: foreground,
        ]
        let size = (title as NSString).size(withAttributes: attrs)
        let point = NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2 - 0.5)
        (title as NSString).draw(at: point, withAttributes: attrs)
    }
}

/// Color swatch with a checkerboard backing so semi-transparent RGBA colors stay clearly visible.
private final class SwatchPreviewView: NSView {
    var swatchColor: NSColor = .clear { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        if swatchColor.alphaComponent < 0.999 {
            let tile: CGFloat = 6
            let light = NSColor.labelColor.withAlphaComponent(0.04)
            let dark = NSColor.labelColor.withAlphaComponent(0.12)
            let cols = Int(ceil(bounds.width / tile))
            let rows = Int(ceil(bounds.height / tile))
            for r in 0..<rows {
                for c in 0..<cols {
                    ((r + c).isMultiple(of: 2) ? dark : light).setFill()
                    NSRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile).fill()
                }
            }
        }
        swatchColor.setFill()
        bounds.fill()

        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let border = NSColor.labelColor.withAlphaComponent(increaseContrast ? 0.32 : 0.14)
        border.setStroke()
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        outline.lineWidth = increaseContrast ? 1.0 : 0.5
        outline.stroke()
    }
}

/// Draws the continuous-corner card surface + downward popover arrow pointing at the selected card,
/// keeping outer border curvature 100% identical to the inner clipped `.continuous` container.
private final class PopoverBubbleView: NSView {
    let containerView = NSView()
    private let arrowBridge = ArrowBridgeView()
    var cornerRadius: CGFloat
    let arrowHeight: CGFloat
    private var theme: PanelThemeStyle = .paste
    var arrowX: CGFloat = 124 {
        didSet {
            layoutBridge()
            needsDisplay = true
        }
    }

    init(cornerRadius: CGFloat, arrowHeight: CGFloat) {
        self.cornerRadius = cornerRadius
        self.arrowHeight = arrowHeight
        super.init(frame: .zero)
        wantsLayer = true
        containerView.wantsLayer = true
        containerView.layer?.cornerRadius = cornerRadius
        containerView.layer?.cornerCurve = .continuous
        containerView.layer?.masksToBounds = true
        addSubview(containerView)
        addSubview(arrowBridge)
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { false }

    func apply(theme: PanelThemeStyle) {
        self.theme = theme
        cornerRadius = theme.cardCornerRadius
        containerView.layer?.cornerRadius = cornerRadius
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        layoutBridge()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func layoutBridge() {
        let halfArrow: CGFloat = 8.5
        let cx = min(max(arrowX, cornerRadius + halfArrow + 2), bounds.width - cornerRadius - halfArrow - 2)
        arrowBridge.frame = NSRect(x: cx - halfArrow + 0.75, y: arrowHeight - 0.5, width: (halfArrow - 0.75) * 2, height: 2.0)
    }

    func refreshAppearance() {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let fill = surfaceFill(dark: dark, reduceTransparency: reduceTransparency)
            let stroke = surfaceStroke(dark: dark, increaseContrast: increaseContrast)
            containerView.layer?.backgroundColor = fill.cgColor
            containerView.layer?.borderWidth = increaseContrast ? 1.0 : 0.75
            containerView.layer?.borderColor = stroke.cgColor
            arrowBridge.layer?.backgroundColor = fill.cgColor
        }
        CATransaction.commit()
        layoutBridge()
        needsDisplay = true
    }

    private final class ArrowBridgeView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private func surfaceFill(dark: Bool, reduceTransparency: Bool) -> NSColor {
        let base = theme.cardFillNSColor(dark: dark, reduceTransparency: true)
        return base.withAlphaComponent(reduceTransparency ? 1.0 : 0.98)
    }

    private func surfaceStroke(dark: Bool, increaseContrast: Bool) -> NSColor {
        var resolved = NSColor.white.withAlphaComponent(0.18)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = theme.cardBorderNSColor(increaseContrast: increaseContrast)
        }
        return resolved
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let fill = surfaceFill(dark: dark, reduceTransparency: reduceTransparency)
        let stroke = surfaceStroke(dark: dark, increaseContrast: increaseContrast)

        // Draw the downward arrow seamlessly meeting the continuous-corner container's bottom edge.
        let halfArrow: CGFloat = 8.5
        let cx = min(max(arrowX, cornerRadius + halfArrow + 2), bounds.width - cornerRadius - halfArrow - 2)
        let baseY = arrowHeight + 1.0
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: cx - halfArrow, y: baseY))
        arrow.line(to: NSPoint(x: cx, y: 0.5))
        arrow.line(to: NSPoint(x: cx + halfArrow, y: baseY))
        arrow.close()
        fill.setFill()
        arrow.fill()

        let edges = NSBezierPath()
        edges.move(to: NSPoint(x: cx - halfArrow, y: arrowHeight))
        edges.line(to: NSPoint(x: cx, y: 0.5))
        edges.line(to: NSPoint(x: cx + halfArrow, y: arrowHeight))
        stroke.setStroke()
        edges.lineWidth = increaseContrast ? 1.0 : 0.75
        edges.stroke()
    }
}
