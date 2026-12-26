import AppCore
import AppKit
import AppStorage
import Carbon
import Combine
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

/// Panes in the macOS preference toolbar window.
public enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case appearance
    case privacy
    case collections
    case permissions
    case updates

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "通用"
        case .appearance: return "外观"
        case .privacy: return "历史与隐私"
        case .collections: return "收藏夹"
        case .permissions: return "权限"
        case .updates: return "更新"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .privacy: return "hand.raised"
        case .collections: return "pin"
        case .permissions: return "lock.shield"
        case .updates: return "arrow.down.circle"
        }
    }

    public var preferredHeight: CGFloat {
        switch self {
        case .general: return 270
        case .appearance: return 620
        case .privacy: return 540
        case .collections: return 360
        case .permissions: return 230
        case .updates: return 430
        }
    }
}

/// Human-friendly row for an excluded application (icon + localized display name, never raw bundle IDs).
public struct ExcludedAppRow: Identifiable, Equatable {
    public let bundleID: String
    public let displayName: String
    public let icon: NSImage?
    public var id: String { bundleID }
}

/// Settings state without macro-based wrappers (@AppStorage/@State need the
/// SwiftUIMacros plugin, which is absent from Command Line Tools).
@MainActor
public final class SettingsViewModel: ObservableObject {
    public let environment: AppEnvironment

    @Published public var selectedTab: SettingsTab {
        didSet {
            environment.preferences.selectedSettingsTab = selectedTab.rawValue
            if oldValue != selectedTab {
                stopInlineHotkeyRecording()
                commitAllPendingRenames()
                if selectedTab != .permissions {
                    setAccessibilityFloating(false)
                }
                onSelectedTabChanged?(selectedTab)
            }
        }
    }

    @Published public var launchAtLogin: Bool {
        didSet {
            do {
                if launchAtLogin { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    @Published public var showClearConfirmation = false
    @Published public var pendingDeletePinboard: CollectionDTO?
    @Published public var newPinboardName = ""
    @Published public private(set) var pinboards: [CollectionDTO] = []
    @Published public var pinboardDrafts: [UUID: String] = [:]
    public let pinboardReorder = CollectionReorderState(spacing: 0, fallbackSize: 38)
    @Published public private(set) var isAccessibilityGranted: Bool
    @Published public private(set) var excludedApps: [ExcludedAppRow] = []

    @Published public var maxHistoryItems: Int {
        didSet {
            UserDefaults.standard.set(maxHistoryItems, forKey: "maxHistoryItems")
            environment.retention.applyNow()
        }
    }

    /// 0 = keep forever; otherwise the number of days an unused item survives.
    @Published public var retentionDays: Int {
        didSet {
            UserDefaults.standard.set(retentionDays, forKey: "retentionDays")
            environment.retention.applyNow()
        }
    }

    @Published public var excludedBundleIDs: String {
        didSet {
            UserDefaults.standard.set(excludedBundleIDs, forKey: "excludedBundleIDs")
            rebuildExcludedApps()
        }
    }

    @Published public var ignoreConfidential: Bool {
        didSet { UserDefaults.standard.set(ignoreConfidential, forKey: "ignoreConfidential") }
    }

    @Published public var ignoreTransient: Bool {
        didSet { UserDefaults.standard.set(ignoreTransient, forKey: "ignoreTransient") }
    }

    /// Panel height as a percentage of the screen (25–100).
    @Published public var panelHeightPercent: Double {
        didSet {
            UserDefaults.standard.set(panelHeightPercent, forKey: "panelHeightPercent")
            onPanelHeightChanged?()
        }
    }

    @Published public var hotkeyLabel: String
    @Published public private(set) var isRecordingHotkey = false
    @Published public private(set) var hotkeyErrorMessage: String?

    /// Re-registers the global hotkey; wired by the app delegate.
    public var onHotkeyChanged: ((HotkeyManager.Hotkey) -> Void)?
    /// Live-repositions the main panel if open when height changes.
    public var onPanelHeightChanged: (() -> Void)?
    /// Keeps the native preference toolbar window title and height synced with the active tab.
    public var onSelectedTabChanged: ((SettingsTab) -> Void)?
    /// Clears in-memory favicon slots when the user clears the favicon disk cache.
    public var onFaviconCacheCleared: (() -> Void)?
    /// Temporarily keeps the Settings window floating above System Settings while
    /// the user drags ClipDeck.app into the Accessibility / Device Control list.
    public var onAccessibilityFloatChanged: ((Bool) -> Void)?

    private nonisolated(unsafe) var inlineHotkeyMonitor: Any?
    private var pinboardsSubscription: AnyCancellable?
    private nonisolated(unsafe) var activeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var accessibilityPollTimer: Timer?
    private var isFloatingForAccessibilityGrant = false
    private var didResetStaleAccessibility = false
    private var accessibilityResetTask: Task<Void, Never>?

    public init(environment: AppEnvironment) {
        self.environment = environment
        selectedTab = SettingsTab(rawValue: environment.preferences.selectedSettingsTab) ?? .general
        isAccessibilityGranted = environment.pasteService.isAccessibilityGranted
        launchAtLogin = SMAppService.mainApp.status == .enabled
        let defaults = UserDefaults.standard
        let storedCap = defaults.integer(forKey: "maxHistoryItems")
        maxHistoryItems = storedCap > 0 ? storedCap : 100_000
        retentionDays = defaults.integer(forKey: "retentionDays")
        excludedBundleIDs = defaults.string(forKey: "excludedBundleIDs") ?? ""
        ignoreConfidential = defaults.object(forKey: "ignoreConfidential") as? Bool ?? true
        ignoreTransient = defaults.object(forKey: "ignoreTransient") as? Bool ?? true
        let storedHeight = defaults.double(forKey: "panelHeightPercent")
        panelHeightPercent = (25...100).contains(storedHeight) ? storedHeight : 30
        hotkeyLabel = HotkeyManager.Hotkey.load().label
        rebuildExcludedApps()

        pinboardsSubscription = environment.collections.$collections.sink { [weak self] updated in
            guard let self else { return }
            let previousByID = Dictionary(uniqueKeysWithValues: self.pinboards.map { ($0.id, $0.name) })
            var nextDrafts: [UUID: String] = [:]
            for board in updated {
                if let draft = self.pinboardDrafts[board.id],
                   previousByID[board.id] == board.name {
                    nextDrafts[board.id] = draft
                } else {
                    nextDrafts[board.id] = board.name
                }
            }
            self.pinboards = updated
            self.pinboardDrafts = nextDrafts
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAccessibilityStatus()
            }
        }
    }

    deinit {
        if let inlineHotkeyMonitor { NSEvent.removeMonitor(inlineHotkeyMonitor) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        accessibilityPollTimer?.invalidate()
    }

    public func clearFaviconCache() {
        environment.favicons.clearCache()
        onFaviconCacheCleared?()
    }

    /// Resolves the running `.app` bundle (or `/Applications/ClipDeck.app` for dev binaries)
    /// so the user can drag it directly into System Settings' Accessibility list.
    public var draggableAppBundleURL: URL? {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension.lowercased() == "app" {
            return bundleURL
        }
        let installed = URL(fileURLWithPath: "/Applications/ClipDeck.app")
        return FileManager.default.fileExists(atPath: installed.path) ? installed : nil
    }

    private func setAccessibilityFloating(_ floating: Bool) {
        guard isFloatingForAccessibilityGrant != floating else { return }
        isFloatingForAccessibilityGrant = floating
        onAccessibilityFloatChanged?(floating)
    }

    public func refreshAccessibilityStatus() {
        let granted = environment.pasteService.isAccessibilityGranted
        if granted != isAccessibilityGranted {
            isAccessibilityGranted = granted
        }
        if granted {
            accessibilityPollTimer?.invalidate()
            accessibilityPollTimer = nil
            didResetStaleAccessibility = false
            accessibilityResetTask?.cancel()
            accessibilityResetTask = nil
            setAccessibilityFloating(false)
        }
    }

    public func requestAccessibilityPermission() {
        refreshAccessibilityStatus()
        guard !isAccessibilityGranted else { return }
        setAccessibilityFloating(true)
        startAccessibilityPolling()
        accessibilityResetTask?.cancel()
        accessibilityResetTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.accessibilityResetTask = nil }
            await self.environment.pasteService.resetStaleAccessibilityEntryIfNeeded()
            self.didResetStaleAccessibility = true
            guard !Task.isCancelled, !self.isAccessibilityGranted else { return }
            self.environment.pasteService.requestAccessibilityPermission()
            self.environment.pasteService.openAccessibilitySettings()
            self.refreshAccessibilityStatus()
        }
    }

    /// Prepares TCC when the user starts dragging the app chip directly without
    /// clicking "去授权" first, wiping any stale entry once before they drop.
    public func prepareAccessibilityDrag() {
        refreshAccessibilityStatus()
        guard !isAccessibilityGranted else { return }
        startAccessibilityPolling()
        guard !didResetStaleAccessibility, accessibilityResetTask == nil else { return }
        didResetStaleAccessibility = true
        accessibilityResetTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.accessibilityResetTask = nil }
            await self.environment.pasteService.resetStaleAccessibilityEntryIfNeeded()
        }
    }

    /// Starts watching for grant completion after dragging the app chip.
    public func beginAccessibilityGrantWatch() {
        refreshAccessibilityStatus()
        startAccessibilityPolling()
    }

    public func endAccessibilityGrantSession() {
        didResetStaleAccessibility = false
        accessibilityResetTask?.cancel()
        accessibilityResetTask = nil
        setAccessibilityFloating(false)
    }

    /// As an LSUIElement app we may not receive didBecomeActive after the user
    /// toggles the switch in System Settings, so poll briefly until granted.
    private func startAccessibilityPolling() {
        guard !isAccessibilityGranted, accessibilityPollTimer == nil else { return }
        var remaining = 120
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                remaining -= 1
                guard let self, remaining > 0 else {
                    timer.invalidate()
                    self?.accessibilityPollTimer = nil
                    self?.setAccessibilityFloating(false)
                    return
                }
                self.refreshAccessibilityStatus()
            }
        }
    }

    // MARK: - Excluded Apps

    private func parsedExcludedBundleIDs() -> [String] {
        excludedBundleIDs
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func rebuildExcludedApps() {
        let ids = parsedExcludedBundleIDs()
        excludedApps = ids.map { bundleID in
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let name = FileManager.default.displayName(atPath: url.path)
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                return ExcludedAppRow(bundleID: bundleID, displayName: name, icon: icon)
            }
            let fallbackName = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
            return ExcludedAppRow(bundleID: bundleID, displayName: fallbackName, icon: nil)
        }
    }

    public func removeExcludedApp(bundleID: String) {
        let remaining = parsedExcludedBundleIDs().filter { $0 != bundleID }
        excludedBundleIDs = remaining.joined(separator: ", ")
    }

    public func pickExcludedApps() {
        let panel = NSOpenPanel()
        panel.title = "选择要忽略的应用"
        panel.prompt = "添加"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK else { return }

        var existing = parsedExcludedBundleIDs()
        for url in panel.urls {
            if let bundleID = Bundle(url: url)?.bundleIdentifier, !existing.contains(bundleID) {
                existing.append(bundleID)
            }
        }
        excludedBundleIDs = existing.joined(separator: ", ")
    }

    public func refreshPinboards() {
        commitAllPendingRenames()
        environment.collections.reload()
    }

    // MARK: - Pinboards

    public func createPinboard() {
        let name = newPinboardName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        environment.collections.create(name: name)
        newPinboardName = ""
    }

    public func rename(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if let original = pinboards.first(where: { $0.id == id })?.name {
                pinboardDrafts[id] = original
            }
            return
        }
        pinboardDrafts[id] = trimmed
        if pinboards.first(where: { $0.id == id })?.name != trimmed {
            environment.collections.rename(id: id, name: trimmed)
        }
    }

    public func hasPendingRename(for board: CollectionDTO) -> Bool {
        guard let draft = pinboardDrafts[board.id]?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !draft.isEmpty && draft != board.name
    }

    public func commitRename(id: UUID) {
        guard let draft = pinboardDrafts[id] else { return }
        rename(id: id, name: draft)
    }

    public func commitAllPendingRenames() {
        for board in pinboards where hasPendingRename(for: board) {
            commitRename(id: board.id)
        }
    }

    /// History items are kept; only the board and its pins are removed.
    public func deletePinboard(id: UUID) {
        environment.collections.delete(id: id)
    }

    public func reorderPinboards(orderedIDs: [UUID]) {
        environment.collections.reorder(orderedIDs: orderedIDs)
    }

    public func movePinboard(id: UUID, by delta: Int) {
        environment.collections.move(id: id, by: delta)
    }

    // MARK: - Inline Hotkey Recording

    public func recordHotkey() {
        if isRecordingHotkey {
            stopInlineHotkeyRecording()
        } else {
            startInlineHotkeyRecording()
        }
    }

    public func startInlineHotkeyRecording() {
        stopInlineHotkeyRecording()
        hotkeyErrorMessage = nil
        isRecordingHotkey = true
        inlineHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let consumed = MainActor.assumeIsolated {
                self.handleInlineHotkeyEvent(event)
            }
            return consumed ? nil : event
        }
    }

    public func stopInlineHotkeyRecording() {
        if let inlineHotkeyMonitor {
            NSEvent.removeMonitor(inlineHotkeyMonitor)
            self.inlineHotkeyMonitor = nil
        }
        isRecordingHotkey = false
        hotkeyErrorMessage = nil
    }

    private func handleInlineHotkeyEvent(_ event: NSEvent) -> Bool {
        guard isRecordingHotkey else { return false }
        let keyCode = UInt32(event.keyCode)
        if keyCode == UInt32(kVK_Escape) {
            stopInlineHotkeyRecording()
            return true
        }
        // Ignore bare modifier keys while the user holds ⌘ / ⇧ / ⌃ / ⌥.
        let modifierKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62]
        guard !modifierKeyCodes.contains(keyCode) else { return true }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let carbonMods = HotkeyLabel.carbonModifiers(from: flags)
        let hotkey = HotkeyManager.Hotkey(keyCode: keyCode, modifiers: carbonMods)
        guard hotkey.isValid else {
            hotkeyErrorMessage = "快捷键需包含 ⌘ 或 ⌃，请重新按下（Esc 取消）"
            NSSound.beep()
            return true
        }
        hotkey.save()
        hotkeyLabel = hotkey.label
        stopInlineHotkeyRecording()
        onHotkeyChanged?(hotkey)
        return true
    }

    public func resetHotkey() {
        stopInlineHotkeyRecording()
        HotkeyManager.Hotkey.resetToDefault()
        let hotkey = HotkeyManager.Hotkey.default
        hotkeyLabel = hotkey.label
        onHotkeyChanged?(hotkey)
    }
}
