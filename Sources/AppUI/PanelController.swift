import AppCore
import AppKit
import Carbon
import Combine
import SwiftUI

/// A window spanning the full screen width and flush with the bottom edge of
/// the screen (above the Dock). Inside it, the visible panel is a rounded,
/// blurred surface inset a few points from the left, right and top edges.
/// Captures the frontmost app on show so PasteService knows where to inject ⌘V.
@MainActor
public final class PanelController: NSObject, NSWindowDelegate {
    let layout = PanelLayout()
    private let panel: NSPanel
    private let viewModel: HistoryViewModel
    public weak var itemPopover: ItemEditorController?
    private var targetPanelFrame: NSRect?
    private nonisolated(unsafe) var eventMonitor: Any?
    private nonisolated(unsafe) var outsideClickMonitor: Any?
    private nonisolated(unsafe) var appSwitchObserver: NSObjectProtocol?
    private var appearanceSubscription: AnyCancellable?
    private var accessibilitySubscription: AnyCancellable?
    private var isPresentingModal = false

    weak var searchField: NSSearchField?
    private var searchEditing: Bool { searchField?.currentEditor() != nil }

    /// Inset of the rounded surface from the window's left, right and top edges.
    public static let margin: CGFloat = 8
    public static let cornerRadius: CGFloat = 20

    /// Bumped on every animated show/hide so a stale completion cannot hide
    /// a panel that was re-opened in the meantime.
    private var animationToken = 0

    public init(viewModel: HistoryViewModel) {
        self.viewModel = viewModel
        panel = HistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 600),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered, defer: false
        )
        super.init()
        panel.isFloatingPanel = true
        // Above the Dock, so the strip really reaches the bottom edge of the
        // screen instead of stopping above the Dock.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        // Transparent window: the rounded surface inside provides the shape,
        // so the window shadow follows it.
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let root = PanelRootView()
        root.setHost(NSHostingView(rootView: HistoryView(viewModel: viewModel, panelController: self)))
        panel.contentView = root
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        appearanceSubscription = viewModel.environment.preferences.$panelAppearance.sink { [weak self, weak root] appearance in
            self?.panel.appearance = appearance.preferredAppearance
            root?.setBackground(appearance)
        }
        accessibilitySubscription = DisplayAccessibilityState.shared.objectWillChange.sink { [weak self, weak root] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let appearance = self.viewModel.environment.preferences.panelAppearance
                self.panel.appearance = appearance.preferredAppearance
                root?.setBackground(appearance)
            }
        }
        viewModel.modalPresentationHandler = { [weak self] work in
            guard let self else { work(); return }
            let wasVisible = self.panel.isVisible
            self.isPresentingModal = true
            defer {
                self.isPresentingModal = false
                if wasVisible {
                    self.panel.makeKeyAndOrderFront(nil)
                }
            }
            work()
        }
    }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver)
        }
    }

    /// Development aid (benchmark, previews): the never-shown panel carries its
    /// own copy of the content, which would otherwise report its geometry to the
    /// same layout. Leaves the panel without content; never for normal runs.
    func detachContent() {
        panel.contentView = nil
    }

    var window: NSPanel { panel }

    var restingPanelFrame: NSRect { targetPanelFrame ?? panel.frame }

    var currentScreenVisibleFrame: NSRect? {
        let frame = restingPanelFrame
        return NSScreen.screens.first { $0.frame.intersects(frame) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame
    }

    func cardScreenRect(at index: Int) -> NSRect? {
        guard var rect = layout.scrollMetrics.cardScreenRect(at: index, grid: layout.grid) else {
            return nil
        }
        // Compensate if queried while the panel is still sliding into its resting frame.
        if let resting = targetPanelFrame {
            rect.origin.y += (resting.minY - panel.frame.minY)
        }
        return rect
    }

    func restoreKeyFocus() {
        guard panel.isVisible else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    public func toggle() {
        if panel.isVisible && viewModel.isPanelVisible { hide() } else { show() }
    }

    public func repositionIfVisible() {
        guard panel.isVisible else { return }
        positionPanel()
        itemPopover?.positionPopover(animated: false)
    }

    public func show() {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            viewModel.environment.targetApp = frontmost
        }
        viewModel.isPanelVisible = true
        viewModel.clearTransientNotice()
        positionPanel()
        viewModel.refresh(selectFirst: true)
        layout.scrollMetrics.scrollToStart()
        animationToken += 1
        let token = animationToken
        let frame = panel.frame

        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            panel.alphaValue = 0
            panel.setFrame(frame.offsetBy(dx: 0, dy: -min(frame.height, 96)), display: false)
        } else {
            panel.alphaValue = 1
        }
        // Keep the panel truly non-activating so the frontmost app retains active state
        // and its multi-window Z-order stays untouched.
        panel.makeKeyAndOrderFront(nil)
        installEventMonitorIfNeeded()
        // The first arrow press should move the selection, not the search caret.
        leaveSearch()
        guard animate else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            // Only pin the exact frame if nothing newer started.
            MainActor.assumeIsolated {
                guard let self, self.animationToken == token else { return }
                self.panel.setFrame(frame, display: false)
                self.panel.alphaValue = 1
            }
        })
    }

    public func hide() {
        guard panel.isVisible else { return }
        // Nonmodal popover saves any unsaved work on automatic dismissal (`popovers.md`).
        itemPopover?.close(restorePanelFocus: false, commitIfEditing: true)
        viewModel.tabReorder.cancelDrag()
        viewModel.showShortcutsPopover = false
        viewModel.isPanelVisible = false
        animationToken += 1
        let token = animationToken
        removeEventMonitors()

        // Restore focus only if a modal dialog temporarily activated ClipDeck itself
        // and no other ClipDeck window (Editor / Settings) is currently open.
        let hasOtherVisibleWindows = NSApp.windows.contains { $0 !== panel && $0.isVisible }
        if NSApp.isActive, !hasOtherVisibleWindows,
           let target = viewModel.environment.targetApp,
           !target.isTerminated, !target.isActive {
            target.activate()
        }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            panel.alphaValue = 1
            return
        }
        let frame = panel.frame
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(
                NSRect(x: frame.minX, y: frame.minY - min(frame.height, 84), width: frame.width, height: frame.height),
                display: true
            )
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationToken == token else { return }
                self.panel.orderOut(nil)
                self.panel.setFrame(frame, display: false)
                self.panel.alphaValue = 1
            }
        })
    }

    /// Focuses the search box; returns false when it cannot be found or the
    /// panel is not key.
    @discardableResult
    func focusSearchField() -> Bool {
        guard let searchField, panel.isKeyWindow else { return false }
        viewModel.searchExpanded = true
        panel.makeFirstResponder(searchField)
        // Place the caret at the end so typing continues an existing query.
        if let editor = searchField.currentEditor() {
            editor.moveToEndOfLine(nil)
        }
        return true
    }

    private func leaveSearch() {
        panel.makeFirstResponder(nil)
        if viewModel.searchExpanded && viewModel.query.isEmpty {
            viewModel.searchExpanded = false
        }
    }

    func selectCard(_ id: UUID) {
        if searchEditing { leaveSearch() }
        viewModel.selectedID = id
    }

    private func moveCard(column: Int = 0, row: Int = 0) {
        let items = viewModel.items
        guard let index = items.firstIndex(where: { $0.id == viewModel.selectedID }) else { return }
        let next = layout.grid.neighbor(of: index, column: column, row: row, count: items.count)
        if next != index { viewModel.selectedID = items[next].id }
    }

    private func positionPanel() {
        // Open on whichever display currently holds the pointer, falling back to main.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        // The whole screen, not `visibleFrame`: the visible frame stops above the
        // Dock, which left a strip of Dock showing under the panel.
        guard let full = screen?.frame else { return }
        // Full screen width, configured height, flush with the bottom of the screen.
        let percent = viewModel.environment.preferences.panelHeightPercent
        let height = full.height * percent / 100
        let target = NSRect(x: full.minX, y: full.minY, width: full.width, height: height)
        targetPanelFrame = target
        panel.setFrame(target, display: true)
    }

    // MARK: - Panel input

    private func installEventMonitorIfNeeded() {
        if eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                // Local monitors are always delivered on the main thread.
                let consumed = MainActor.assumeIsolated {
                    guard self.panel.isKeyWindow else { return false }
                    if event.type == .scrollWheel {
                        // Let scroll / ⌘-scroll over floating preview popovers reach their own scroll views.
                        guard event.window === self.panel else { return false }
                        return self.layout.scrollMetrics.scrollWithGesture(event)
                    }
                    return self.handleKey(event)
                }
                return consumed ? nil : event
            }
        }
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.panel.isVisible, !self.isPresentingModal else { return }
                    let mouse = NSEvent.mouseLocation
                    if !NSMouseInRect(mouse, self.panel.frame, false),
                       !(self.itemPopover?.containsScreenPoint(mouse) ?? false) {
                        self.hide()
                    }
                }
            }
        }
        if appSwitchObserver == nil {
            appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, self.panel.isVisible, !self.isPresentingModal else { return }
                    if activated?.bundleIdentifier != Bundle.main.bundleIdentifier {
                        self.hide()
                    }
                }
            }
        }
    }

    private func removeEventMonitors() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        if let appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver)
            self.appSwitchObserver = nil
        }
    }

    /// Returns true when the event was consumed.
    private func handleKey(_ event: NSEvent) -> Bool {
        let vm = viewModel
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasOption = flags.contains(.option)
        let hasShift = flags.contains(.shift)
        let plainModifiers = flags.subtracting([.shift, .capsLock])

        switch event.keyCode {
        case 53: // Esc closes shortcuts/preview first, then clears search, then hides the panel.
            if (searchField?.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
            if vm.showShortcutsPopover {
                vm.showShortcutsPopover = false
                return true
            }
            if itemPopover?.isVisible == true {
                itemPopover?.close(restorePanelFocus: true, commitIfEditing: false)
                return true
            }
            if !vm.query.isEmpty {
                vm.query = ""
                // The field is being edited, so SwiftUI will not push the empty
                // string into it; clear the editor directly.
                if let editor = searchField?.currentEditor() {
                    editor.string = ""
                } else {
                    searchField?.stringValue = ""
                }
                leaveSearch()
                vm.refresh()
            } else if vm.searchExpanded {
                leaveSearch()
            } else {
                hide()
            }
            return true
        case 36, 76: // return / keypad enter
            if hasShift {
                vm.addSelectedToStack()
            } else {
                itemPopover?.close(restorePanelFocus: false)
                vm.pasteSelected(plainText: hasOption) { [weak self] in self?.hide() }
            }
            return true
        case 126 where plainModifiers == .command: vm.selectFirst(); return true
        case 125 where plainModifiers == .command: vm.selectLast(); return true
        case 125 where searchEditing: leaveSearch(); return true
        case 125: moveCard(row: 1); return true
        case 126 where searchEditing: return true
        case 126: moveCard(row: -1); return true
        case 115: vm.selectFirst(); return true                         // Home, fn+←
        case 119: vm.selectLast(); return true                          // End, fn+→
        case 116: vm.moveSelection(byPage: -1, pageSize: layout.visibleCards); return true             // Page Up, fn+↑
        case 121: vm.moveSelection(byPage: 1, pageSize: layout.visibleCards); return true              // Page Down, fn+↓
        default:
            break
        }

        // ⌘1…⌘9 (and ⌥⌘1…⌥⌘9 for plain text) paste the Nth visible card directly,
        // even while typing in the search field.
        if !hasShift,
           plainModifiers == .command || plainModifiers == [.command, .option],
           let quickIndex = Self.quickSelectIndex(for: event.keyCode) {
            vm.pasteAtIndex(quickIndex, plainText: hasOption) { [weak self] in self?.hide() }
            return true
        }

        // While typing a query, text editing keys (← →, ⌘A, ⌘C/V/X/Z, space, delete)
        // belong to the search field; only Tab and non-editing panel commands run here.
        if searchEditing {
            switch (event.keyCode, plainModifiers) {
            case (48, _): // Tab: leave the search field
                leaveSearch()
                return true
            case (0, .command), (6, .command), (6, [.command, .shift]), (7, .command), (8, .command), (9, .command):
                // Respect standard text-field shortcuts: ⌘A, ⌘Z, ⇧⌘Z, ⌘X, ⌘C, ⌘V.
                return false
            default:
                guard plainModifiers == .command || plainModifiers == [.command, .shift] else { return false }
                return handleCommandKey(keyCode: event.keyCode, shift: hasShift, inSearch: true)
            }
        }

        switch event.keyCode {
        case 123: moveCard(column: -1); return true // ←
        case 124: moveCard(column: 1); return true  // →
        case 49 where plainModifiers.isEmpty:
            if event.isARepeat { return true }
            if hasShift { vm.toggleMultiSelect() } else { vm.togglePreviewSelected() }
            return true
        case 48: focusSearchField(); return true // Tab: back to search
        default:
            // Typing a plain character outside the search box jumps into it,
            // then the event is delivered to the field normally. Covers IME
            // composition too, where `characters` is empty. Function keys are
            // left alone: they are not text.
            if plainModifiers.isEmpty, !Self.nonTextKeyCodes.contains(event.keyCode),
               focusSearchField() {
                return false
            }
            guard plainModifiers == .command || plainModifiers == [.command, .shift]
                    || event.keyCode == 51 || event.keyCode == 117 else { return false }
            return handleCommandKey(keyCode: event.keyCode, shift: hasShift, inSearch: false)
        }
    }

    /// Keys that must never start a search: arrows, Home/End/Page Up/Page Down,
    /// forward delete, help, fn and F1–F15.
    private static let nonTextKeyCodes: Set<UInt16> = [
        114, 115, 116, 117, 119, 121, 123, 124, 125, 126, 127,
        63, 96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113, 118, 120, 122,
    ]

    private static func quickSelectIndex(for keyCode: UInt16) -> Int? {
        switch Int(keyCode) {
        case kVK_ANSI_1: return 0
        case kVK_ANSI_2: return 1
        case kVK_ANSI_3: return 2
        case kVK_ANSI_4: return 3
        case kVK_ANSI_5: return 4
        case kVK_ANSI_6: return 5
        case kVK_ANSI_7: return 6
        case kVK_ANSI_8: return 7
        case kVK_ANSI_9: return 8
        default: return nil
        }
    }

    private func handleCommandKey(keyCode: UInt16, shift: Bool, inSearch: Bool) -> Bool {
        let vm = viewModel
        switch keyCode {
        case 0 where !inSearch:                                    // ⌘A / ⇧⌘A
            if shift { vm.clearMultiSelection() } else { vm.selectAllOrNone() }
            return true
        case 6 where !inSearch && !shift:                          // ⌘Z undo last delete
            return vm.undoLastDelete()
        case 11, 2: vm.togglePinSelected(); return true            // ⌘B / ⌘D
        case 13 where !shift: hide(); return true                  // ⌘W close panel
        case 14: vm.editSelected(); return true                    // ⌘E
        case 43 where !shift: vm.openSettingsHandler?(); return true // ⌘, open Settings
        case 44 where !shift: vm.showShortcutsPopover.toggle(); return true // ⌘/ shortcuts help
        case 45: vm.requestNewTextItem(); return true              // ⌘N
        case 8:                                                    // ⌘C / ⇧⌘C copy, then close panel
            if vm.copySelected(plainText: shift) {
                vm.clearTransientNotice()
                hide()
            }
            return true
        case 24 where itemPopover?.isShowingImagePreview == true: // ⌘= zoom image preview in
            itemPopover?.zoomImage(by: 1.5); return true
        case 27 where itemPopover?.isShowingImagePreview == true: // ⌘- zoom image preview out
            itemPopover?.zoomImage(by: 1 / 1.5); return true
        case 29 where itemPopover?.isShowingImagePreview == true: // ⌘0 reset image preview zoom
            itemPopover?.resetImageZoom(); return true
        case 32: vm.clearStack(); return true                      // ⌘U
        case 3: focusSearchField(); return true                    // ⌘F
        case 46 where shift: vm.toggleRecording(); return true     // ⇧⌘M (respects standard ⌘M Minimize)
        case 51, 117: vm.deleteSelected(); return true             // ⌫ / ⌦
        default: return false
        }
    }

    private var canDismissOnResignKey: Bool {
        viewModel.isPanelVisible && !isPresentingModal && NSApp.modalWindow == nil
            && itemPopover?.isKeyOrActivating != true
    }

    public func windowDidResignKey(_ notification: Notification) {
        guard canDismissOnResignKey else { return }
        guard itemPopover?.isVisible == true else {
            hide()
            return
        }

        // On mouse down AppKit resigns the host before the preview becomes key
        // and before its Edit button can run. Check the destination after the transfer.
        let token = animationToken
        DispatchQueue.main.async { [weak self] in
            guard let self, self.animationToken == token, !self.panel.isKeyWindow,
                  self.canDismissOnResignKey else { return }
            self.hide()
        }
    }
}

private final class HistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Transparent root view: lays out the rounded surface and the SwiftUI content
/// inset from the left, right and top, flush with the bottom edge.
private final class PanelRootView: NSView {
    private let surface = PanelSurfaceView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(surface)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isOpaque: Bool { false }

    func setBackground(_ appearance: PanelAppearance) {
        surface.setBackground(appearance)
    }

    func setHost(_ host: NSView) {
        addSubview(host)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // Consistent floating margin on all four edges so continuous rounded corners
        // never clip awkwardly against the bottom edge of the screen.
        let frame = NSRect(
            x: PanelController.margin,
            y: PanelController.margin,
            width: bounds.width - PanelController.margin * 2,
            height: bounds.height - PanelController.margin * 2
        )
        subviews.forEach { $0.frame = frame }
    }
}

/// The visible panel: Liquid Glass on macOS 26+ (or behind-window blur on macOS 14–15)
/// plus a theme tint, clipped to a continuous rounded rectangle. Automatically adapts to
/// Reduce Transparency, Increase Contrast, and Light/Dark appearances.
private final class PanelSurfaceView: NSView {
    private let materialContainer = NSView()
    private let fallbackEffect = NSVisualEffectView()
    private var glassView: NSView?
    private let tint = NSView()
    private var appearanceConfig = PanelAppearance()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = PanelController.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        addSubview(materialContainer)

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = PanelController.cornerRadius
            materialContainer.addSubview(glass)
            glassView = glass
        } else {
            setupVisualEffect()
        }
        #else
        setupVisualEffect()
        #endif

        tint.wantsLayer = true
        tint.layer?.cornerRadius = PanelController.cornerRadius
        tint.layer?.cornerCurve = .continuous
        addSubview(tint)
        updateSurface()
    }

    private func setupVisualEffect() {
        fallbackEffect.material = .menu
        fallbackEffect.blendingMode = .behindWindow
        // Non-activating panels may not count as "active"; keep the strong look.
        fallbackEffect.state = .active
        materialContainer.addSubview(fallbackEffect)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setBackground(_ appearance: PanelAppearance) {
        appearanceConfig = appearance
        updateSurface()
    }

    override func layout() {
        super.layout()
        materialContainer.frame = bounds
        if let glassView {
            glassView.frame = materialContainer.bounds
        } else {
            fallbackEffect.frame = materialContainer.bounds
        }
        tint.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
    }

    private func updateSurface() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let theme = appearanceConfig.theme
        let radius = theme.panelCornerRadius

        materialContainer.isHidden = reduceTransparency
        fallbackEffect.material = theme.visualEffectMaterial
        let resolvedTint = appearanceConfig.effectiveTint(
            reduceTransparency: reduceTransparency,
            increaseContrast: increaseContrast
        )

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), let glass = glassView as? NSGlassEffectView {
            glass.cornerRadius = radius
            glass.tintColor = appearanceConfig.color?.withAlphaComponent(0.18)
        }
        #endif

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = radius
        tint.layer?.cornerRadius = radius
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            tint.layer?.backgroundColor = resolvedTint.cgColor
            tint.layer?.borderWidth = increaseContrast ? 1.0 : 0.75
            let borderColor = theme.panelBorderColor(dark: dark, increaseContrast: increaseContrast)
            tint.layer?.borderColor = borderColor.cgColor
        }
        CATransaction.commit()
    }
}
