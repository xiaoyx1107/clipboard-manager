import AppKit
import AppUI

// Plain AppKit shell: SwiftUI scenes (@main App, MenuBarExtra, @NSApplicationDelegateAdaptor)
// depend on SDK macros unavailable in Command Line Tools, so the app lifecycle
// is driven manually. SwiftUI is still used for all content views.
let application = NSApplication.shared

// Development aid: render the panel to PNG files and exit (never in normal runs).
if let previewDirectory = ProcessInfo.processInfo.environment["CLIPDECK_PREVIEW_DIR"] {
    MainActor.assumeIsolated {
        PanelPreviewRenderer.renderAll(to: URL(fileURLWithPath: previewDirectory))
    }
    exit(0)
}

// Development aid: time selection changes against sample data, then exit.
if ProcessInfo.processInfo.environment["CLIPDECK_BENCHMARK"] != nil {
    MainActor.assumeIsolated {
        PanelPreviewRenderer.benchmark()
    }
    // The benchmark exits by itself once its timing run has finished.
}

// Program entry runs on the main thread; satisfy the delegate's MainActor isolation.
let delegate = MainActor.assumeIsolated { AppDelegate() }

MainActor.assumeIsolated {
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
