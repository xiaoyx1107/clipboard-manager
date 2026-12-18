import AppKit
import AppStorage
import Foundation
import ImageIO

/// Polls NSPasteboard.changeCount (macOS has no change-notification API),
/// classifies content, applies exclusion rules and records into ClipStore.
@MainActor
public final class ClipboardMonitor {
    public enum CaptureError: Error { case nothingUsable }

    private let store: ClipStore
    let pasteboard: NSPasteboard
    private var timer: Timer?
    private var lastChangeCount: Int
    private var exclusionRules: ExclusionRules

    private var captureTask: Task<Void, Never>?
    private nonisolated(unsafe) var defaultsObserver: NSObjectProtocol?
    public var onRecord: (() -> Void)?
    /// Secondary observer for UI layers so `RetentionScheduler` and `HistoryViewModel` do not overwrite each other.
    public var onDidCapture: (() -> Void)?

    /// When paused, pasteboard changes are consumed but not recorded.
    public var isPaused = UserDefaults.standard.bool(forKey: "recordingPaused")

    public var interval: TimeInterval = 0.3 {
        didSet { if timer != nil { stop(); start() } }
    }

    public init(store: ClipStore, pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        self.store = store
        lastChangeCount = pasteboard.changeCount
        exclusionRules = ExclusionRules.loadFromDefaults()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.exclusionRules = ExclusionRules.loadFromDefaults()
            }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    public func start() {
        exclusionRules = ExclusionRules.loadFromDefaults()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = min(0.08, interval * 0.25)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Marks the current pasteboard state as self-produced so the next tick skips it.
    public func suppressCurrentPasteboardState() {
        lastChangeCount = pasteboard.changeCount
    }

    public func tick() {
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        guard !isPaused else { return }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let bundleID = frontmost?.bundleIdentifier
        guard exclusionRules.shouldRecord(pasteboard: pasteboard, sourceBundleID: bundleID) else { return }

        guard let snapshot = try? Self.snapshot(from: pasteboard, sourceBundleID: bundleID,
                                                sourceAppName: frontmost?.localizedName),
              pasteboard.changeCount == count else { return }
        enqueueCapture(snapshot)
    }

    /// Process snapshots in arrival order.
    package func enqueueCapture(_ snapshot: ClipStore.NewItem) {
        let previous = captureTask
        captureTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                let item = try await Task.detached { try Self.normalize(snapshot) }.value
                try await self.store.recordCapture(item)
                self.onRecord?()
                self.onDidCapture?()
            } catch {
                NSLog("ClipDeck could not save clipboard item: %@", error.localizedDescription)
            }
        }
    }

    /// Wait for the copies already observed before an explicit clear.
    public func finishPendingCaptures() async {
        await captureTask?.value
    }

    // MARK: - Capture & classification

    public static func capture(from pasteboard: NSPasteboard,
                               sourceBundleID: String?,
                               sourceAppName: String?) throws -> ClipStore.NewItem {
        try normalize(snapshot(from: pasteboard, sourceBundleID: sourceBundleID, sourceAppName: sourceAppName))
    }

    private static func snapshot(from pasteboard: NSPasteboard, sourceBundleID: String?,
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
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type) {
                return ClipStore.NewItem(type: .image, plainText: nil, previewText: "图片",
                                         payload: data, uti: type.rawValue,
                                         sourceBundleID: sourceBundleID, sourceAppName: sourceAppName)
            }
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

    private nonisolated static func normalize(_ item: ClipStore.NewItem) throws -> ClipStore.NewItem {
        guard item.type == .image, var data = item.payload else { return item }
        if item.uti == "public.tiff" {
            guard let bitmap = NSBitmapImageRep(data: data),
                  let png = bitmap.representation(using: .png, properties: [:]) else { throw CaptureError.nothingUsable }
            data = png
        }
        var preview = "图片"
        if let (width, height) = pixelDimensions(of: data) {
            preview = "图片 \(width) × \(height)"
        } else if let image = NSImage(data: data) {
            preview = String(format: "图片 %.0f × %.0f", image.size.width, image.size.height)
        }
        return ClipStore.NewItem(
            type: .image,
            plainText: nil,
            previewText: preview,
            payload: data, payloadExtension: "png", uti: "public.png",
            sourceBundleID: item.sourceBundleID, sourceAppName: item.sourceAppName
        )
    }

    private nonisolated static func pixelDimensions(of data: Data) -> (Int, Int)? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0 {
            return (width, height)
        }
        if let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return (rep.pixelsWide, rep.pixelsHigh)
        }
        return nil
    }
}
