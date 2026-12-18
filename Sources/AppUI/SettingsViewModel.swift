import AppCore
import AppKit
import AppStorage
import Combine
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

/// Settings state without macro-based wrappers (@AppStorage/@State need the
/// SwiftUIMacros plugin, which is absent from Command Line Tools).
@MainActor
public final class SettingsViewModel: ObservableObject {
    public let environment: AppEnvironment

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
    @Published public var newPinboardName = ""
    @Published public private(set) var pinboards: [CollectionDTO] = []
    @Published public var pinboardDrafts: [UUID: String] = [:]
    @Published public private(set) var isAccessibilityGranted: Bool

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
        didSet { UserDefaults.standard.set(excludedBundleIDs, forKey: "excludedBundleIDs") }
    }

    @Published public var ignoreConfidential: Bool {
        didSet { UserDefaults.standard.set(ignoreConfidential, forKey: "ignoreConfidential") }
    }

    @Published public var ignoreTransient: Bool {
        didSet { UserDefaults.standard.set(ignoreTransient, forKey: "ignoreTransient") }
    }

    /// Panel height as a percentage of the screen (25–100).
    @Published public var panelHeightPercent: Double {
        didSet { UserDefaults.standard.set(panelHeightPercent, forKey: "panelHeightPercent") }
    }

    @Published public var hotkeyLabel: String

    /// Re-registers the global hotkey; wired by the app delegate.
    public var onHotkeyChanged: ((HotkeyManager.Hotkey) -> Void)?
    private var recorder: HotkeyRecorderController?
    private var pinboardsSubscription: AnyCancellable?
    private nonisolated(unsafe) var activeObserver: NSObjectProtocol?

    public init(environment: AppEnvironment) {
        self.environment = environment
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
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    public func refreshAccessibilityStatus() {
        let granted = environment.pasteService.isAccessibilityGranted
        if granted != isAccessibilityGranted {
            isAccessibilityGranted = granted
        }
    }

    public func requestAccessibilityPermission() {
        environment.pasteService.requestAccessibilityPermission()
        refreshAccessibilityStatus()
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

        var existing = excludedBundleIDs
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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

    // MARK: - Hotkey

    public func recordHotkey() {
        if recorder == nil {
            recorder = HotkeyRecorderController { [weak self] hotkey in
                self?.hotkeyLabel = hotkey.label
                self?.onHotkeyChanged?(hotkey)
            }
        }
        recorder?.show()
    }

    public func resetHotkey() {
        HotkeyManager.Hotkey.resetToDefault()
        let hotkey = HotkeyManager.Hotkey.default
        hotkeyLabel = hotkey.label
        onHotkeyChanged?(hotkey)
    }
}
