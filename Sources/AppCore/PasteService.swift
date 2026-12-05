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

    /// Loads the item onto the system pasteboard without pasting.
    /// `plainText` strips formatting (rich text becomes plain text).
    public func copy(_ item: ClipItemDTO, plainText: Bool = false) {
        if plainText, let text = store.fullText(for: item) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } else {
            writeToPasteboard(item)
        }
        monitor.suppressCurrentPasteboardState()
        store.touch(id: item.id)
    }

    /// Puts arbitrary text on the pasteboard as self-produced content.
    public func copyRawText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        monitor.suppressCurrentPasteboardState()
    }

    /// Copy + synthesised ⌘V. `prepareForInjection` should hide the panel and
    /// reactivate the target app; injection happens shortly afterwards.
    public func paste(_ item: ClipItemDTO, plainText: Bool = false,
                      into target: NSRunningApplication?,
                      prepareForInjection: @escaping () -> Void) {
        copy(item, plainText: plainText)
        inject(into: target, prepareForInjection: prepareForInjection)
    }

    /// Pastes raw text (merged multi-selection, edited text, new text items).
    public func pasteRawText(_ text: String,
                             into target: NSRunningApplication?,
                             prepareForInjection: @escaping () -> Void) {
        copyRawText(text)
        inject(into: target, prepareForInjection: prepareForInjection)
    }

    private func inject(into target: NSRunningApplication?, prepareForInjection: @escaping () -> Void) {
        prepareForInjection()

        guard isAccessibilityGranted else {
            requestAccessibilityPermission()
            return // content is already on the pasteboard (copy-only fallback)
        }

        target?.activate(options: [.activateAllWindows])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            PasteService.injectCommandV()
        }
    }

    public static func injectCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(9) // kVK_ANSI_V
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    // MARK: - Pasteboard serialisation

    public func writeToPasteboard(_ item: ClipItemDTO) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        switch item.type {
        case .image:
            if let data = store.payloadData(for: item) {
                pasteboard.setData(data, forType: .png)
            }
        case .richText:
            if let data = store.payloadData(for: item) {
                pasteboard.setData(data, forType: .rtf)
            }
            if let text = store.fullText(for: item) {
                pasteboard.setString(text, forType: .string)
            }
        case .fileURL:
            let paths = (store.fullText(for: item) ?? item.previewText)
                .components(separatedBy: .newlines).filter { !$0.isEmpty }
            let urls = paths.map { URL(fileURLWithPath: $0) } as [NSURL]
            if !urls.isEmpty {
                pasteboard.writeObjects(urls)
            }
        case .text, .link, .color:
            if let text = store.fullText(for: item) {
                pasteboard.setString(text, forType: .string)
            }
        }
    }
}
