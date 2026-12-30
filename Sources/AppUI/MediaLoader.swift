import AppKit
import AppStorage
import Combine
import Foundation
import ImageIO

@MainActor
public final class MediaLoader {
    // Thumbnails and icons live in per-card slots: loading one card's image
    // re-renders that card only, never the whole strip.
    private var thumbnailSlots: [UUID: MediaSlot] = [:]
    private var fileIconSlots: [UUID: MediaSlot] = [:]
    private var sourceIconSlots: [String: MediaSlot] = [:]
    private var faviconSlots: [String: MediaSlot] = [:]
    private let emptySlot = MediaSlot()
    private let favicons: FaviconService
    private typealias ThumbnailRequest = (id: UUID, path: String)
    private var pendingThumbnails: [UUID: String] = [:]
    private var preferredThumbnails: [ThumbnailRequest] = []
    private var activeThumbnails = 0
    private var pendingFaviconHosts: [String] = []
    private var activeFavicons = 0

    public init(favicons: FaviconService = FaviconService()) {
        self.favicons = favicons
    }

    public func thumbnailSlot(for id: UUID) -> MediaSlot {
        if let slot = thumbnailSlots[id] { return slot }
        let slot = MediaSlot()
        thumbnailSlots[id] = slot
        return slot
    }

    public func fileIconSlot(for id: UUID) -> MediaSlot {
        if let slot = fileIconSlots[id] { return slot }
        let slot = MediaSlot()
        fileIconSlots[id] = slot
        return slot
    }

    public func sourceIconSlot(forBundleID bundleID: String?) -> MediaSlot {
        guard let bundleID else { return emptySlot }
        if let slot = sourceIconSlots[bundleID] { return slot }
        let slot = MediaSlot()
        sourceIconSlots[bundleID] = slot
        return slot
    }

    /// Returns a per-host favicon slot, pre-populating synchronously from disk cache when available
    /// so previously seen website icons render immediately on the first frame.
    public func faviconSlot(forURL rawURL: String?) -> MediaSlot {
        guard let rawURL, let host = FaviconService.publicHost(from: rawURL) else { return emptySlot }
        if let slot = faviconSlots[host] { return slot }
        let slot = MediaSlot()
        if let cached = favicons.cachedImage(forHost: host) {
            slot.faviconStyle = FaviconService.analyzeVisualStyle(of: cached)
            slot.image = cached
        }
        faviconSlots[host] = slot
        return slot
    }

    public func faviconSlot(forHost host: String) -> MediaSlot {
        if let slot = faviconSlots[host] { return slot }
        let slot = MediaSlot()
        faviconSlots[host] = slot
        return slot
    }

    func requestFavicon(for item: ClipItemDTO, enabled: Bool) {
        guard enabled, item.type == .link else { return }
        let raw = item.plainText ?? item.previewText
        guard let host = FaviconService.publicHost(from: raw) else { return }
        let slot = faviconSlot(forURL: raw)
        guard slot.image == nil, !slot.isLoading, !slot.failed else { return }
        if !pendingFaviconHosts.contains(host) {
            pendingFaviconHosts.append(host)
        }
        startFavicons()
    }

    public func clearFavicons() {
        favicons.clearCache()
        pendingFaviconHosts.removeAll()
        for slot in faviconSlots.values {
            slot.image = nil
            slot.isLoading = false
            slot.failed = false
        }
        faviconSlots.removeAll()
    }

    private func startFavicons() {
        while activeFavicons < 4, !pendingFaviconHosts.isEmpty {
            let host = pendingFaviconHosts.removeFirst()
            let slot = faviconSlot(forHost: host)
            guard slot.image == nil, !slot.isLoading, !slot.failed else { continue }
            slot.isLoading = true
            activeFavicons += 1
            let service = favicons
            Task { [weak self] in
                let result: (NSImage, FaviconVisualStyle)? = await {
                    guard let icon = await service.fetchFavicon(forHost: host) else { return nil }
                    let style = FaviconService.analyzeVisualStyle(of: icon)
                    return (icon, style)
                }()
                guard let self else { return }
                self.activeFavicons -= 1
                if self.faviconSlots[host] === slot {
                    if let (icon, style) = result {
                        slot.faviconStyle = style
                        slot.image = icon
                    } else {
                        slot.failed = true
                    }
                    slot.isLoading = false
                }
                self.startFavicons()
            }
        }
    }

    /// Drops slots for items no longer listed, so their images are freed.
    func prune(keeping ids: Set<UUID>) {
        thumbnailSlots = thumbnailSlots.filter { ids.contains($0.key) }
        pendingThumbnails = pendingThumbnails.filter { ids.contains($0.key) }
        preferredThumbnails.removeAll { !ids.contains($0.id) }
        fileIconSlots = fileIconSlots.filter { ids.contains($0.key) }
    }

    func requestThumbnail(for item: ClipItemDTO, pixelLimit: Int) {
        guard item.type == .image, let path = item.payloadPath else { return }
        thumbnailSlot(for: item.id).requestedPixels = pixelLimit
        pendingThumbnails[item.id] = path
        startThumbnails()
    }

    func cancelThumbnailRequest(for id: UUID) {
        pendingThumbnails.removeValue(forKey: id)
        guard let slot = thumbnailSlots[id] else { return }
        slot.requestedPixels = nil
        // Keep small thumbnails warm without retaining full-size previews of
        // every screenshot the user has scrolled past.
        if slot.decodedPixels > MediaSlot.prefetchPixels { slot.image = nil }
    }

    /// Replace the previous lookahead so a jump or direction change gets priority.
    func prefetchThumbnails(in items: [ClipItemDTO], near index: Int, direction: Int) {
        preferredThumbnails = [0, 1, 2, 3, 4, 5, 6, -1, -2, -3].compactMap { offset in
            let neighbor = index + offset * direction
            guard items.indices.contains(neighbor) else { return nil }
            let item = items[neighbor]
            guard item.type == .image, let path = item.payloadPath else { return nil }
            return (item.id, path)
        }
        startThumbnails()
    }

    private func startThumbnails() {
        while activeThumbnails < 2 {
            let request: ThumbnailRequest
            if !preferredThumbnails.isEmpty {
                request = preferredThumbnails.removeFirst()
            } else if let pending = pendingThumbnails.first {
                request = (pending.key, pending.value)
            } else {
                return
            }
            pendingThumbnails.removeValue(forKey: request.id)
            let slot = thumbnailSlot(for: request.id)
            let limit = slot.requestedPixels ?? MediaSlot.prefetchPixels
            guard !slot.isLoading, !slot.failed, slot.image == nil || slot.decodedPixels < limit else { continue }
            slot.isLoading = true
            activeThumbnails += 1
            Task { [weak self] in
                let image = await Task.detached(priority: .userInitiated) {
                    ThumbnailDecoder.thumbnail(atPath: request.path, pixelLimit: limit)
                }.value
                guard let self else { return }
                self.activeThumbnails -= 1
                defer { self.startThumbnails() }
                guard self.thumbnailSlots[request.id] === slot else { return }
                slot.isLoading = false
                guard let image else {
                    slot.failed = true
                    return
                }
                guard slot.requestedPixels != nil || limit == MediaSlot.prefetchPixels else { return }
                let size = NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
                slot.decodedPixels = limit
                slot.image = NSImage(cgImage: image, size: size)
                if let requested = slot.requestedPixels, requested > limit {
                    // A prefetch may have started just before the card appeared.
                    self.pendingThumbnails[request.id] = request.path
                }
            }
        }
    }

    /// Loads the Finder icon for a file item off the main thread.
    public func loadFileIcon(for item: ClipItemDTO) async {
        guard item.type == .fileURL, let path = item.plainText?.split(separator: "\n").first.map(String.init) else { return }
        let slot = fileIconSlot(for: item.id)
        guard slot.image == nil, !slot.isLoading else { return }
        slot.isLoading = true
        let icon = await Task.detached { NSWorkspace.shared.icon(forFile: path) }.value
        slot.image = icon
    }

    /// Fills in missing source-app icons (bundle id → app icon), one slot each.
    func loadSourceIcons(for bundleIDs: [String]) {
        let missing = bundleIDs.filter {
            let slot = sourceIconSlots[$0]
            return slot == nil || (slot?.image == nil && slot?.isLoading == false && slot?.failed == false)
        }
        guard !missing.isEmpty else { return }
        for bundleID in missing {
            let slot = sourceIconSlot(forBundleID: bundleID)
            slot.isLoading = true
            Task { [weak self] in
                let source = await Task.detached { () -> (NSImage, CGFloat?)? in
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
                    let icon = NSWorkspace.shared.icon(forFile: url.path)
                    return (icon, icon.dominantHue)
                }.value
                guard let self else { return }
                let slot = self.sourceIconSlot(forBundleID: bundleID)
                if let (icon, hue) = source {
                    slot.sourceHue = hue
                    slot.image = icon
                } else {
                    slot.failed = true
                }
            }
        }
    }
}

/// One card's lazily loaded image. A plain object the card observes, so when
/// the image arrives only that card redraws.
@MainActor
public final class MediaSlot: ObservableObject {
    @Published public var image: NSImage?
    static let prefetchPixels = 384
    fileprivate var requestedPixels: Int?
    fileprivate var decodedPixels = 0
    var sourceHue: CGFloat?
    var faviconStyle: FaviconVisualStyle = .standard
    var isLoading = false
    var failed = false
}

private extension NSImage {
    /// Sample once per source app, skipping transparent edges and neutral pixels.
    var dominantHue: CGFloat? {
        let side = 12
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let image = cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let sample = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: sample) else { return nil }
        context.cgContext.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var weights = [CGFloat](repeating: 0, count: 24)
        for y in 0..<side {
            for x in 0..<side {
                guard let color = sample.colorAt(x: x, y: y), color.alphaComponent > 0.7,
                      color.saturationComponent > 0.25 else { continue }
                let index = Int((color.hueComponent * 24).rounded()) % 24
                weights[index] += color.saturationComponent * color.brightnessComponent
            }
        }
        guard let peak = weights.indices.max(by: { weights[$0] < weights[$1] }),
              weights[peak] > 2 else { return nil }
        return CGFloat(peak) / 24
    }
}

private enum ThumbnailDecoder {
    static func thumbnail(atPath path: String, pixelLimit: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, sourceOptions) else { return nil }
        let options: CFDictionary = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelLimit,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}
