import AppKit
import AppStorage
import ApplicationServices
import Combine
import CoreGraphics
import Foundation

/// Writes items back to the pasteboard and injects ⌘V into the previously
/// frontmost application. Falls back to copy-only when Accessibility
/// permission is missing.
@MainActor
public final class PasteService {
    private static let injectedEventTag: Int64 = 0x436C7044 // 'ClpD'

    private let store: ClipStore
    private let monitor: ClipboardMonitor
    private var preloadedStackState: (id: UUID, changeCount: Int)?
    private var isAwaitingDelayedPreload = false
    private nonisolated(unsafe) var globalPasteMonitor: Any?
    private var stackSubscription: AnyCancellable?

    public init(store: ClipStore, monitor: ClipboardMonitor) {
        self.store = store
        self.monitor = monitor
    }

    deinit {
        if let globalPasteMonitor { NSEvent.removeMonitor(globalPasteMonitor) }
    }

    public var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    public func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Clears any stale Accessibility TCC record for this bundle ID when the running
    /// build is not currently trusted, so macOS registers the running version directly
    /// without requiring the user to manually delete the old entry with "−" first.
    public func resetStaleAccessibilityEntryIfNeeded() async {
        guard !AXIsProcessTrusted(),
              let bundleID = Bundle.main.bundleIdentifier,
              !bundleID.isEmpty else { return }
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleID]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                // Best-effort cleanup; fall back to normal System Settings flow.
            }
        }.value
    }

    /// The system prompt appears only once per app identity; opening the pane
    /// directly lets the user fix a stale (still-checked but invalid) entry.
    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    public func copy(_ item: ClipItemDTO, plainText: Bool = false) -> Bool {
        guard writeToPasteboard(item, plainText: plainText) else { return false }
        store.touch(id: item.id)
        return true
    }

    @discardableResult
    public func copyRawText(_ text: String) -> Bool {
        write([text as NSString])
    }

    /// Return whether copying succeeded. Advance a queue only after dispatching ⌘V.
    @discardableResult
    public func paste(_ item: ClipItemDTO, plainText: Bool = false, into target: NSRunningApplication?,
                      prepareForInjection: @escaping () -> Void, onInjected: @escaping (Int) -> Void = { _ in }) -> Bool {
        guard copy(item, plainText: plainText) else { return false }
        inject(into: target, prepareForInjection: prepareForInjection, onInjected: onInjected)
        return true
    }

    @discardableResult
    public func pasteRawText(_ text: String, into target: NSRunningApplication?,
                             prepareForInjection: @escaping () -> Void, onInjected: @escaping (Int) -> Void = { _ in }) -> Bool {
        guard copyRawText(text) else { return false }
        inject(into: target, prepareForInjection: prepareForInjection, onInjected: onInjected)
        return true
    }

    private func inject(into target: NSRunningApplication?, prepareForInjection: () -> Void,
                        onInjected: @escaping (Int) -> Void) {
        let pasteboard = monitor.pasteboard
        let version = pasteboard.changeCount
        prepareForInjection()
        guard let target, !target.isTerminated else { return }
        guard isAccessibilityGranted else {
            requestAccessibilityPermission()
            return
        }

        // The non-activating panel never deactivates the target app, so an active
        // target is not enough: the panel stays key during its hide animation and
        // would swallow ⌘V. Inject only once key focus has left all our windows.
        if !target.isActive {
            // Activate without `.activateAllWindows` so background windows of the
            // target app stay behind other apps.
            target.activate()
        }
        attemptInjection(into: target, pasteboard: pasteboard, version: version,
                         remainingAttempts: 30, onInjected: onInjected)
    }

    /// True while one of ClipDeck's own windows (panel, popover) still holds key focus.
    private static var ownWindowHoldsKeyFocus: Bool {
        NSApp.windows.contains { $0.isKeyWindow && $0.isVisible }
    }

    private func attemptInjection(into target: NSRunningApplication, pasteboard: NSPasteboard,
                                  version: Int, remainingAttempts: Int,
                                  onInjected: @escaping (Int) -> Void) {
        guard !target.isTerminated, pasteboard.changeCount == version else { return }
        if target.isActive, !Self.ownWindowHoldsKeyFocus {
            guard Self.injectCommandV() else { return }
            onInjected(version)
            return
        }
        guard remainingAttempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            self?.attemptInjection(into: target, pasteboard: pasteboard, version: version,
                                   remainingAttempts: remainingAttempts - 1, onInjected: onInjected)
        }
    }

    // MARK: - Ordered paste queue ("Stack") integration

    /// Watches a `StackEngine` so physical ⌘V presses in the target app advance
    /// the queue and preload the next item onto the system clipboard.
    public func observeStack(_ stack: StackEngine) {
        stackSubscription = stack.$items.sink { [weak self, weak stack] items in
            guard let self, let stack else { return }
            // Note: `@Published` fires on `willSet`, so `items` carries the incoming queue
            // while `stack.items` still holds the previous array.
            guard let head = items.first else {
                self.isAwaitingDelayedPreload = false
                self.preloadedStackState = nil
                self.removeGlobalPasteMonitor()
                return
            }
            self.installGlobalPasteMonitorIfNeeded(for: stack)
            guard !self.isAwaitingDelayedPreload else { return }
            if self.preloadedStackState == nil {
                self.syncStackItem(head)
            } else if let state = self.preloadedStackState, state.id != head.id,
                      self.monitor.pasteboard.changeCount == state.changeCount {
                self.syncStackItem(head)
            }
        }
        if let head = stack.next {
            installGlobalPasteMonitorIfNeeded(for: stack)
            syncStackItem(head)
        }
    }

    /// Loads `stack.next` onto the system clipboard so an immediate ⌘V pastes it.
    @discardableResult
    public func syncStackHead(_ stack: StackEngine) -> Bool {
        syncStackItem(stack.next)
    }

    @discardableResult
    private func syncStackItem(_ item: ClipItemDTO?) -> Bool {
        guard let item else {
            preloadedStackState = nil
            return false
        }
        guard writeToPasteboard(item) else { return false }
        preloadedStackState = (id: item.id, changeCount: monitor.pasteboard.changeCount)
        return true
    }

    /// Pastes `stack.next` into `target` and advances the queue upon injection.
    @discardableResult
    public func pasteNextFromStack(_ stack: StackEngine, into target: NSRunningApplication?,
                                   prepareForInjection: @escaping () -> Void = {}) -> Bool {
        guard let head = stack.next else { return false }
        return paste(head, into: target, prepareForInjection: prepareForInjection) { [weak self] version in
            self?.advance(stack, pasted: [head.id], version: version, target: target)
        }
    }

    private func installGlobalPasteMonitorIfNeeded(for stack: StackEngine) {
        guard globalPasteMonitor == nil else { return }
        globalPasteMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self, weak stack] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.injectedEventTag,
                  event.keyCode == 9 else { return } // kVK_ANSI_V
            let flags = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function])
            guard flags == .command else { return }
            Task { @MainActor [weak self, weak stack] in
                guard let self, let stack else { return }
                self.handleExternalCommandV(for: stack)
            }
        }
    }

    private func removeGlobalPasteMonitor() {
        if let globalPasteMonitor {
            NSEvent.removeMonitor(globalPasteMonitor)
            self.globalPasteMonitor = nil
        }
    }

    private func handleExternalCommandV(for stack: StackEngine) {
        guard let head = stack.next,
              let preloaded = preloadedStackState,
              preloaded.id == head.id,
              monitor.pasteboard.changeCount == preloaded.changeCount else { return }
        let version = preloaded.changeCount
        preloadedStackState = nil
        store.touch(id: head.id)
        isAwaitingDelayedPreload = true
        let next = stack.consume(id: head.id)
        guard let next else {
            isAwaitingDelayedPreload = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak stack] in
            guard let self else { return }
            self.isAwaitingDelayedPreload = false
            guard let stack, stack.next?.id == next.id,
                  self.monitor.pasteboard.changeCount == version else { return }
            self.syncStackHead(stack)
        }
    }

    /// A delayed preload must never overwrite a newer copy or a changed queue.
    public func advance(_ stack: StackEngine, pasted ids: Set<UUID>, version: Int, target: NSRunningApplication?) {
        if stack.items.contains(where: { ids.contains($0.id) }) {
            preloadedStackState = nil
            isAwaitingDelayedPreload = true
            stack.remove(ids: ids)
        }
        guard let next = stack.next else {
            isAwaitingDelayedPreload = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.isAwaitingDelayedPreload = false
            guard stack.next == next, target?.isActive == true,
                  self.monitor.pasteboard.changeCount == version else { return }
            self.syncStackHead(stack)
        }
    }

    private static func injectCommandV() -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(9) // kVK_ANSI_V
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return false }
        down.setIntegerValueField(.eventSourceUserData, value: injectedEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: injectedEventTag)
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Pasteboard serialisation

    private func write(_ objects: [NSPasteboardWriting]) -> Bool {
        guard !objects.isEmpty else { return false }
        let pasteboard = monitor.pasteboard
        pasteboard.clearContents()
        let success = pasteboard.writeObjects(objects)
        monitor.suppressCurrentPasteboardState()
        return success
    }

    /// Prepare the full content before clearing the user's clipboard.
    @discardableResult
    public func writeToPasteboard(_ item: ClipItemDTO, plainText: Bool = false) -> Bool {
        guard let item = store.item(id: item.id) else { return false }
        if plainText, item.type != .image {
            guard let text = store.fullText(for: item) else { return false }
            return copyRawText(text)
        }
        switch item.type {
        case .image, .richText:
            let output = NSPasteboardItem()
            guard let data = store.payloadData(for: item),
                  output.setData(data, forType: item.type == .image ? .png : .rtf) else { return false }
            if item.type == .richText, let text = store.fullText(for: item) {
                output.setString(text, forType: .string)
            }
            return write([output])
        case .fileURL:
            guard let text = store.fullText(for: item) else { return false }
            let paths = text.split(separator: "\n")
            guard paths.allSatisfy({ $0.hasPrefix("/") }) else { return false }
            return write(paths.map { URL(fileURLWithPath: String($0)) as NSURL })
        case .text, .link, .color:
            guard let text = store.fullText(for: item) else { return false }
            return copyRawText(text)
        }
    }
}
