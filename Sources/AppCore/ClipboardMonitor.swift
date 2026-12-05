import AppKit
import AppStorage
import Foundation

/// Polls NSPasteboard.changeCount (macOS has no change-notification API),
/// classifies content, applies exclusion rules and records into ClipStore.
@MainActor
public final class ClipboardMonitor {
    public enum CaptureError: Error { case nothingUsable }

    private let store: ClipStore
    private var timer: Timer?
    private var lastChangeCount: Int
    private var exclusionRules: ExclusionRules

    /// changeCount values produced by our own writes; skipped on next tick.
    private var suppressedChangeCounts: Set<Int> = []

    /// When paused, pasteboard changes are consumed but not recorded.
    public var isPaused = UserDefaults.standard.bool(forKey: "recordingPaused")

    public var interval: TimeInterval = 0.3 {
        didSet { if timer != nil { stop(); start() } }
    }

    public init(store: ClipStore) {
        self.store = store
        lastChangeCount = NSPasteboard.general.changeCount
        exclusionRules = ExclusionRules.loadFromDefaults()
    }

    public func start() {
        exclusionRules = ExclusionRules.loadFromDefaults()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Marks the current pasteboard state as self-produced so the next tick skips it.
    public func suppressCurrentPasteboardState() {
        suppressedChangeCounts.insert(NSPasteboard.general.changeCount)
    }

    public func tick() {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        if suppressedChangeCounts.remove(count) != nil { return }
        guard !isPaused else { return }

        exclusionRules = ExclusionRules.loadFromDefaults()
        let frontmost = NSWorkspace.shared.frontmostApplication
        let bundleID = frontmost?.bundleIdentifier
        guard exclusionRules.shouldRecord(pasteboard: pasteboard, sourceBundleID: bundleID) else { return }

        do {
            let newItem = try ClipboardMonitor.capture(from: pasteboard,
                                                       sourceBundleID: bundleID,
                                                       sourceAppName: frontmost?.localizedName)
            try store.recordItem(newItem)
        } catch {
            // Unreadable or empty flavours are ignored by design.
        }
    }

    // MARK: - Capture & classification

    public static func capture(from pasteboard: NSPasteboard,
                               sourceBundleID: String?,
                               sourceAppName: String?) throws -> ClipStore.NewItem {
        // 1. File URLs take precedence (Finder copies carry both file URLs and text).
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            let paths = urls.map(\.path)
            let preview = paths.count == 1 ? urls[0].lastPathComponent : "\(paths.count) 个文件"
            return ClipStore.NewItem(
                type: .fileURL,
                plainText: paths.joined(separator: "\n"),
                previewText: preview,
                uti: "public.file-url",
                sourceBundleID: sourceBundleID, sourceAppName: sourceAppName
            )
        }

        // 2. Images: prefer PNG, otherwise convert TIFF.
        if let png = pasteboard.data(forType: .png) {
            return imageItem(data: png, ext: "png", sourceBundleID: sourceBundleID, sourceAppName: sourceAppName)
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            return imageItem(data: png, ext: "png", sourceBundleID: sourceBundleID, sourceAppName: sourceAppName)
        }

        // 3. Rich text (kept as external payload so pasting preserves formatting).
        if let rtf = pasteboard.data(forType: .rtf) {
            let plain = pasteboard.string(forType: .string) ?? ""
            return ClipStore.NewItem(
                type: .richText,
                plainText: plain,
                previewText: String(plain.prefix(500)),
                payload: rtf, payloadExtension: "rtf", uti: "public.rtf",
                sourceBundleID: sourceBundleID, sourceAppName: sourceAppName
            )
        }

        // 4. Plain text, refined into link / colour when it matches.
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return ClipStore.NewItem(
                type: ClipStore.classify(text: text),
                plainText: text,
                previewText: String(text.prefix(500)),
                sourceBundleID: sourceBundleID, sourceAppName: sourceAppName
            )
        }

        throw CaptureError.nothingUsable
    }

    private static func imageItem(data: Data, ext: String,
                                  sourceBundleID: String?, sourceAppName: String?) -> ClipStore.NewItem {
        var preview = "图片"
        if let image = NSImage(data: data) {
            preview = String(format: "图片 %.0f × %.0f", image.size.width, image.size.height)
        }
        return ClipStore.NewItem(
            type: .image,
            plainText: nil,
            previewText: preview,
            payload: data, payloadExtension: ext, uti: "public.png",
            sourceBundleID: sourceBundleID, sourceAppName: sourceAppName
        )
    }
}
