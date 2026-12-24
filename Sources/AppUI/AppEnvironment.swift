import AppCore
import AppKit
import AppStorage
import Foundation

/// Composition root owning shared storage and core services for the UI layer.
@MainActor
public final class AppEnvironment {
    public let store: ClipStore
    public let monitor: ClipboardMonitor
    public let pasteService: PasteService
    public let stack: StackEngine
    public let recording: RecordingState
    public let retention: RetentionScheduler
    public let preferences: PanelPreferences
    public let collections: CollectionsController
    public let updater: UpdateService
    public let favicons: FaviconService

    /// Frontmost app captured when the panel opens or a text item is created; paste target.
    public var targetApp: NSRunningApplication?

    public init(store: ClipStore, updater: UpdateService? = nil, defaults: UserDefaults = .standard) {
        self.store = store
        monitor = ClipboardMonitor(store: store)
        pasteService = PasteService(store: store, monitor: monitor)
        let baseDir = store.stack.payloads.directory.deletingLastPathComponent()
        stack = StackEngine(persistURL: baseDir.appendingPathComponent("stack.json"))
        stack.restore { store.item(id: $0) }
        pasteService.observeStack(stack)
        recording = RecordingState(monitor: monitor)
        retention = RetentionScheduler(store: store, monitor: monitor, stack: stack)
        preferences = PanelPreferences(defaults: defaults)
        collections = CollectionsController(store: store)
        self.updater = updater ?? UpdateService()
        favicons = FaviconService(cacheDirectory: baseDir.appendingPathComponent("favicons-v2", isDirectory: true))
    }
}
