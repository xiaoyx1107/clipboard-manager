import AppCore
import AppKit
import AppStorage
import Combine
import Foundation
import ServiceManagement

/// Settings state without macro-based wrappers (@AppStorage/@State need the
/// SwiftUIMacros plugin, which is absent from Command Line Tools).
@MainActor
public final class SettingsViewModel: ObservableObject {
    public let history: HistoryViewModel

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
    @Published public var pinboards: [CollectionDTO] = []

    @Published public var maxHistoryItems: Int {
        didSet {
            UserDefaults.standard.set(maxHistoryItems, forKey: "maxHistoryItems")
            history.applyHistoryCap()
        }
    }

    /// 0 = keep forever; otherwise the number of days an unused item survives.
    @Published public var retentionDays: Int {
        didSet {
            UserDefaults.standard.set(retentionDays, forKey: "retentionDays")
            history.applyHistoryCap()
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

    /// Pause is owned by HistoryViewModel so the menu item stays in sync.
    @Published public var recordingPaused: Bool {
        didSet { if history.recordingPaused != recordingPaused { history.setRecordingPaused(recordingPaused) } }
    }

    /// Panel height as a percentage of the screen (50–100).
    @Published public var panelHeightPercent: Double {
        didSet { UserDefaults.standard.set(panelHeightPercent, forKey: "panelHeightPercent") }
    }

    @Published public var hotkeyLabel: String

    /// Re-registers the global hotkey; wired by the app delegate.
    public var onHotkeyChanged: ((HotkeyManager.Hotkey) -> Void)?
    private var recorder: HotkeyRecorderController?

    public init(history: HistoryViewModel) {
        self.history = history
        launchAtLogin = SMAppService.mainApp.status == .enabled
        let defaults = UserDefaults.standard
        let storedCap = defaults.integer(forKey: "maxHistoryItems")
        maxHistoryItems = storedCap > 0 ? storedCap : 100_000
        retentionDays = defaults.integer(forKey: "retentionDays")
        excludedBundleIDs = defaults.string(forKey: "excludedBundleIDs") ?? ""
        ignoreConfidential = defaults.object(forKey: "ignoreConfidential") as? Bool ?? true
        ignoreTransient = defaults.object(forKey: "ignoreTransient") as? Bool ?? true
        recordingPaused = history.recordingPaused
        let storedHeight = defaults.double(forKey: "panelHeightPercent")
        panelHeightPercent = (25...100).contains(storedHeight) ? storedHeight : 30
        hotkeyLabel = HotkeyManager.Hotkey.load().label
        refreshPinboards()
    }

    public func refreshPinboards() {
        pinboards = history.collections
    }

    // MARK: - Pinboards

    public func createPinboard() {
        let name = newPinboardName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        history.environment.store.createCollection(name: name)
        newPinboardName = ""
        history.refresh()
        refreshPinboards()
    }

    public func rename(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history.environment.store.renameCollection(id: id, name: trimmed)
        history.refresh()
        refreshPinboards()
    }

    /// History items are kept; only the board and its pins are removed.
    public func deletePinboard(id: UUID) {
        history.environment.store.deleteCollection(id: id)
        if history.activeCollectionID == id { history.activeCollectionID = nil }
        history.refresh()
        refreshPinboards()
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
