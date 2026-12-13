import Combine
import Foundation

/// Owns the persistent clipboard-recording pause state and keeps `ClipboardMonitor` in sync.
@MainActor
public final class RecordingState: ObservableObject {
    @Published public private(set) var isPaused: Bool
    private let monitor: ClipboardMonitor

    public init(monitor: ClipboardMonitor) {
        let paused = UserDefaults.standard.bool(forKey: "recordingPaused")
        self.monitor = monitor
        self.isPaused = paused
        monitor.isPaused = paused
    }

    public func setPaused(_ paused: Bool) {
        isPaused = paused
        monitor.isPaused = paused
        UserDefaults.standard.set(paused, forKey: "recordingPaused")
    }

    public func toggle() {
        setPaused(!isPaused)
    }
}
