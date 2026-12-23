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
    public let preferences = PanelPreferences()
    public let collections: CollectionsController
    public let updater: UpdateService

    /// Frontmost app captured when the panel opens or a text item is created; paste target.
    public var targetApp: NSRunningApplication?

    public init(store: ClipStore, updater: UpdateService? = nil) {
        self.store = store
        monitor = ClipboardMonitor(store: store)
        pasteService = PasteService(store: store, monitor: monitor)
        stack = StackEngine(persistURL: store.stack.payloads.directory.deletingLastPathComponent().appendingPathComponent("stack.json"))
        stack.restore { store.item(id: $0) }
        pasteService.observeStack(stack)
        recording = RecordingState(monitor: monitor)
        retention = RetentionScheduler(store: store, monitor: monitor, stack: stack)
        collections = CollectionsController(store: store)
        self.updater = updater ?? UpdateService()
    }
}
