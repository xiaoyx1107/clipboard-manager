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

        /// ⌃⇧V (active only while the paste queue is non-empty)
        public static let stackDefault = Hotkey(
            keyCode: UInt32(kVK_ANSI_V),
            modifiers: UInt32(controlKey | shiftKey)
        )

        /// A usable global hotkey needs ⌘ or ⌃ so it does not swallow ordinary typing.
        public var isValid: Bool {
            modifiers & UInt32(cmdKey | controlKey) != 0
        }

        public var label: String { HotkeyLabel.string(keyCode: keyCode, modifiers: modifiers) }

        /// Native key equivalent and modifier mask for `NSMenuItem` rendering.
        public var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
            guard let key = HotkeyLabel.menuKeyEquivalent(for: keyCode) else { return nil }
            var flags: NSEvent.ModifierFlags = []
            if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
            if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
            if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
            if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
            return (key, flags)
        }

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
    private var stackHotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var handler: (() -> Void)?
    private var stackHandler: (() -> Void)?
    private var mainHotkey: Hotkey?

    public init() {}

    public func register(hotkey: Hotkey = Hotkey.load(), action: @escaping () -> Void) {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        mainHotkey = hotkey
        handler = action
        installHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(signature: 0x436C7044 /* 'ClpD' */, id: 1)
        RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, hotKeyID,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        // Avoid colliding if the user bound the main panel shortcut to ⌃⇧V.
        if hotkey == .stackDefault, let stackHotKeyRef {
            UnregisterEventHotKey(stackHotKeyRef)
            self.stackHotKeyRef = nil
        }
    }

    /// Dynamically enables or disables the paste-queue shortcut so ⌃⇧V is never
    /// intercepted when the queue is empty.
    public func setStackAction(_ action: (() -> Void)?, hotkey: Hotkey = .stackDefault) {
        if let stackHotKeyRef { UnregisterEventHotKey(stackHotKeyRef) }
        stackHotKeyRef = nil
        stackHandler = action
        guard action != nil, hotkey != mainHotkey else { return }
        installHandlerIfNeeded()
        let hotKeyID = EventHotKeyID(signature: 0x436C7044 /* 'ClpD' */, id: 2)
        RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, hotKeyID,
                            GetApplicationEventTarget(), 0, &stackHotKeyRef)
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let userInfo = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userInfo -> OSStatus in
            guard let event, let userInfo else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return noErr }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
            let id = hotKeyID.id
            DispatchQueue.main.async {
                if id == 2 { manager.stackHandler?() } else { manager.handler?() }
            }
            return noErr
        }, 1, &eventType, userInfo, &eventHandler)
    }

    public func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        if let stackHotKeyRef { UnregisterEventHotKey(stackHotKeyRef) }
        stackHotKeyRef = nil
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        handler = nil
        stackHandler = nil
    }

    deinit { unregister() }
}

/// Human-readable hotkey labels.
public enum HotkeyLabel {
    private static let keyNames: [UInt32: String] = [
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_F): "F",
        UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_Z): "Z", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_Q): "Q",
        UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_Y): "Y",
        UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
        UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_Equal): "=",
        UInt32(kVK_ANSI_9): "9", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_8): "8",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_RightBracket): "]", UInt32(kVK_ANSI_O): "O", UInt32(kVK_ANSI_U): "U",
        UInt32(kVK_ANSI_LeftBracket): "[", UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_Semicolon): ";",
        UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Slash): "/",
        UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_Period): ".", UInt32(kVK_ANSI_Grave): "`",
        UInt32(kVK_Return): "Return", UInt32(kVK_Tab): "Tab", UInt32(kVK_Space): "Space", UInt32(kVK_Delete): "Delete",
        UInt32(kVK_ForwardDelete): "ForwardDelete",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
        UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20",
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

    public static func menuKeyEquivalent(for keyCode: UInt32) -> String? {
        if keyCode == kVK_Space { return " " }
        guard let name = keyNames[keyCode], name.count == 1 else { return nil }
        return name.lowercased()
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
