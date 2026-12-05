import AppCore
import AppKit
import Carbon

/// Small window that captures the next key combination as the global hotkey.
/// Esc cancels; the combination must include ⌘ or ⌃.
@MainActor
public final class HotkeyRecorderController: NSObject, NSWindowDelegate {
    private let onRecorded: (HotkeyManager.Hotkey) -> Void
    private var window: NSWindow?
    private var hint: NSTextField?
    private var monitor: Any?

    public init(onRecorded: @escaping (HotkeyManager.Hotkey) -> Void) {
        self.onRecorded = onRecorded
    }

    public func show() {
        if window == nil { window = buildWindow() }
        guard let window else { return }
        hint?.stringValue = "请按下新的快捷键…（Esc 取消）"
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
        installMonitor()
    }

    private func close() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        window?.orderOut(nil)
    }

    private func installMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true else { return event }
            return MainActor.assumeIsolated { self.handle(event) ? nil : event }
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let carbonMods = HotkeyLabel.carbonModifiers(from: flags)
        let keyCode = UInt32(event.keyCode)
        if keyCode == kVK_Escape { close(); return true }
        // Bare modifiers or invalid combinations: wait for a real key.
        guard !HotkeyRecorderController.isModifierKey(keyCode) else { return true }
        let hotkey = HotkeyManager.Hotkey(keyCode: keyCode, modifiers: carbonMods)
        guard hotkey.isValid else {
            hint?.stringValue = "快捷键需要包含 ⌘ 或 ⌃，请重新按下…"
            return true
        }
        let label = hotkey.label
        hotkey.save()
        close()
        onRecorded(hotkey)
        hint?.stringValue = "已设置为 \(label)"
        return true
    }

    private static func isModifierKey(_ keyCode: UInt32) -> Bool {
        [54, 55, 56, 57, 58, 59, 60, 61, 62].contains(keyCode)
    }

    private func buildWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 110),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        window.title = "ClipDeck · 录制快捷键"
        window.isReleasedWhenClosed = false

        let title = NSTextField(labelWithString: "全局唤起快捷键")
        title.font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .large), weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: "请按下新的快捷键…（Esc 取消）")
        hint.textColor = .secondaryLabelColor
        self.hint = hint

        let stack = NSStackView(views: [title, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 16),
        ])
        window.delegate = self
        return window
    }

    public func windowWillClose(_ notification: Notification) {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
