import AppKit
import AppStorage
import ApplicationServices
import CoreGraphics
import Foundation

/// Writes items back to the pasteboard and injects ⌘V into the previously
/// frontmost application. Falls back to copy-only when Accessibility
/// permission is missing.
@MainActor
public final class PasteService {
    private let store: ClipStore
    private let monitor: ClipboardMonitor

    public init(store: ClipStore, monitor: ClipboardMonitor) {
        self.store = store
        self.monitor = monitor
    }

    public var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    public func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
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
        target.activate(options: [.activateAllWindows])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard target.isActive, pasteboard.changeCount == version,
                  Self.injectCommandV() else { return }
            onInjected(version)
        }
    }

    /// A delayed preload must never overwrite a newer copy or a changed queue.
    public func advance(_ stack: StackEngine, pasted ids: Set<UUID>, version: Int, target: NSRunningApplication?) {
        guard stack.items.contains(where: { ids.contains($0.id) }) else { return }
        stack.remove(ids: ids)
        guard let next = stack.next else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, stack.next == next, target?.isActive == true,
                  self.monitor.pasteboard.changeCount == version else { return }
            self.writeToPasteboard(next)
        }
    }

    private static func injectCommandV() -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(9) // kVK_ANSI_V
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return false }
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
