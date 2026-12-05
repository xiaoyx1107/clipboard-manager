import AppKit
import Carbon
import Foundation

/// Minimal Carbon global-hotkey wrapper, avoiding external dependencies.
public final class HotkeyManager: @unchecked Sendable {
    public struct Hotkey: Equatable, Sendable {
        public let keyCode: UInt32
        public let modifiers: UInt32

        public init(keyCode: UInt32, modifiers: UInt32) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }

        /// ⌘⇧V
        public static let `default` = Hotkey(
            keyCode: UInt32(kVK_ANSI_V),
            modifiers: UInt32(cmdKey | shiftKey)
        )

        /// A usable global hotkey needs ⌘ or ⌃ so it does not swallow ordinary typing.
        public var isValid: Bool {
            modifiers & UInt32(cmdKey | controlKey) != 0
        }

        public var label: String { HotkeyLabel.string(keyCode: keyCode, modifiers: modifiers) }

        // MARK: Persistence

        public static func load() -> Hotkey {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: "hotkeyCode") != nil else { return .default }
            let key = UInt32(truncatingIfNeeded: defaults.integer(forKey: "hotkeyCode"))
            let mods = UInt32(truncatingIfNeeded: defaults.integer(forKey: "hotkeyModifiers"))
            return Hotkey(keyCode: key, modifiers: mods)
        }

        public func save() {
            UserDefaults.standard.set(Int(keyCode), forKey: "hotkeyCode")
            UserDefaults.standard.set(Int(modifiers), forKey: "hotkeyModifiers")
        }

        public static func resetToDefault() {
            UserDefaults.standard.removeObject(forKey: "hotkeyCode")
            UserDefaults.standard.removeObject(forKey: "hotkeyModifiers")
        }
    }

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var handler: (() -> Void)?

    public init() {}

    public func register(hotkey: Hotkey = Hotkey.load(), action: @escaping () -> Void) {
        unregister()
        handler = action

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let userInfo = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userInfo -> OSStatus in
            guard let userInfo else { return noErr }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
            DispatchQueue.main.async { manager.handler?() }
            return noErr
        }, 1, &eventType, userInfo, &eventHandler)

        let hotKeyID = EventHotKeyID(signature: 0x436C7044 /* 'ClpD' */, id: 1)
        RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, hotKeyID,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    public func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        handler = nil
    }

    deinit { unregister() }
}

/// Human-readable hotkey labels.
public enum HotkeyLabel {
    private static let keyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 10: "B",
        11: "Q", 12: "W", 13: "E", 14: "R", 15: "Y", 16: "T", 17: "1", 18: "2", 19: "3", 20: "4",
        21: "6", 22: "5", 23: "9", 24: "7", 25: "-", 26: "8", 27: "=", 28: "]", 29: "O", 30: "U",
        31: "[", 32: "I", 33: "P", 36: "Return", 48: "Tab", 49: "Space", 51: "Delete",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 109: "F10", 103: "F11",
        111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19",
    ]

    public static func string(keyCode: UInt32, modifiers: UInt32) -> String {
        var result = ""
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        if keyCode == kVK_Space {
            result += "Space"
        } else {
            result += keyNames[keyCode] ?? "Key(\(keyCode))"
        }
        return result
    }

    /// Converts AppKit modifier flags into Carbon modifier bits.
    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        return mods
    }
}
