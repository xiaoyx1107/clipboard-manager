import AppCore
import AppKit
import AppStorage
import Combine
import Foundation
import ImageIO

/// View model behind the history panel. Owns the storage/core services and
/// exposes every keyboard-driven action in one place.
@MainActor
public final class HistoryViewModel: ObservableObject {
    @Published public var items: [ClipItemDTO] = []
    @Published public var query: String = ""
    /// Which card is selected, and which are picked for a batch. Kept apart from
    /// the other state so moving the selection redraws only the selection rings,
    /// not the whole panel (see HistoryView).
    public let selection = SelectionModel()
    public var selectedID: UUID? {
        get { selection.selectedID }
        set { selection.selectedID = newValue }
    }
    public var multiSelection: Set<UUID> {
        get { selection.multiSelection }
        set { selection.multiSelection = newValue }
    }
    @Published public var collections: [CollectionDTO] = []
    @Published public var sourceApps: [SourceAppDTO] = []
    @Published public var activeCollectionID: UUID? // nil = whole history
    @Published public var pinnedIDs: Set<UUID> = []
    @Published public var typeFilter: ClipContentType?
    @Published public var sourceFilter: String?
    @Published public var sort: ClipSort = .recentlyUsed
    @Published public var statusMessage: String?

    // Thumbnails and icons live in per-card slots: loading one card's image
    // re-renders that card only, never the whole strip.
    private var thumbnailSlots: [UUID: MediaSlot] = [:]
    private var fileIconSlots: [UUID: MediaSlot] = [:]
    private var sourceIconSlots: [String: MediaSlot] = [:]
    private let emptySlot = MediaSlot()
    private typealias ThumbnailRequest = (id: UUID, path: String)
    private var pendingThumbnails: [UUID: String] = [:]
    private var preferredThumbnails: [ThumbnailRequest] = []
    private var activeThumbnails = 0

    /// Full cards that fit in the strip; Page Up/Down move this many cards.
    var visibleCards = 1
    let scrollMetrics = ScrollMetrics()
    @Published public var recordingPaused: Bool
    /// The search box is a bare icon until used; true shows the field.
    @Published public var searchExpanded = false
    static let cardPreviewFontSizes = 11...18
    private static let cardPreviewFontSizeKey = "cardPreviewFontSize"
    @Published var cardPreviewFontSize: Int {
        didSet { UserDefaults.standard.set(cardPreviewFontSize, forKey: Self.cardPreviewFontSizeKey) }
    }
    @Published var panelAppearance = PanelAppearance() {
        didSet { panelAppearance.save() }
    }

    /// Notified when pause state changes (menu item keeps in sync).
    public var onRecordingChange: ((Bool) -> Void)?
    /// Opens the editor for an item (nil = new text item); wired by the app delegate.
    public var editHandler: ((ClipItemDTO?) -> Void)?
    /// Opens the settings window; wired by the app delegate.
    public var openSettingsHandler: (() -> Void)?

    public let store: ClipStore
    public let monitor: ClipboardMonitor
    public let pasteService: PasteService
    public let stack: StackEngine

    private var searchTask: Task<Void, Never>?
    private var retentionTask: Task<Void, Never>?
    /// Frontmost app captured when the panel opens; paste target.
    public var targetApp: NSRunningApplication?

    public init(store: ClipStore) {
        self.store = store
        monitor = ClipboardMonitor(store: store)
        pasteService = PasteService(store: store, monitor: monitor)
        stack = StackEngine(persistURL: store.stack.payloads.directory.deletingLastPathComponent().appendingPathComponent("stack.json"))
        let defaults = UserDefaults.standard
        recordingPaused = defaults.bool(forKey: "recordingPaused")
        let fontSize = defaults.integer(forKey: Self.cardPreviewFontSizeKey)
        cardPreviewFontSize = Self.cardPreviewFontSizes.contains(fontSize) ? fontSize : 13
        monitor.isPaused = recordingPaused
        stack.restore { store.item(id: $0) }
        monitor.onRecord = { [weak self] in self?.scheduleRetention() }
        refresh()
    }

    // MARK: - Loading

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

    /// Drops slots for items no longer listed, so their images are freed.
    private func pruneSlots() {
        let ids = Set(items.map(\.id))
        thumbnailSlots = thumbnailSlots.filter { ids.contains($0.key) }
        pendingThumbnails = pendingThumbnails.filter { ids.contains($0.key) }
        preferredThumbnails.removeAll { !ids.contains($0.id) }
        fileIconSlots = fileIconSlots.filter { ids.contains($0.key) }
    }

    func requestThumbnail(for item: ClipItemDTO) {
        guard item.type == .image, let path = item.payloadPath else { return }
        pendingThumbnails[item.id] = path
        startThumbnails()
    }

    func cancelThumbnailRequest(for id: UUID) {
        pendingThumbnails.removeValue(forKey: id)
    }

    /// Replace the previous lookahead so a jump or direction change gets priority.
    func prefetchThumbnails(near index: Int, direction: Int) {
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
            guard slot.image == nil, !slot.isLoading, !slot.failed else { continue }
            slot.isLoading = true
            activeThumbnails += 1
            Task { [weak self] in
                let image = await Task.detached(priority: .userInitiated) {
                    ThumbnailDecoder.thumbnail(atPath: request.path)
                }.value
                guard let self else { return }
                self.activeThumbnails -= 1
                if self.thumbnailSlots[request.id] === slot {
                    if let image {
                        let size = NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
                        slot.image = NSImage(cgImage: image, size: size)
                    } else {
                        slot.failed = true
                    }
                    slot.isLoading = false
                }
                self.startThumbnails()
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
    private func loadSourceIcons() {
        let missing = sourceApps.map(\.bundleID).filter {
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

    public func refresh() {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let collectionID = activeCollectionID {
            items = store.items(in: collectionID)
                .filter { typeFilter == nil || $0.type == typeFilter }
                .filter { trimmed.isEmpty || $0.previewText.localizedCaseInsensitiveContains(trimmed) }
        } else if trimmed.isEmpty {
            items = store.recent(limit: 500, type: typeFilter, sourceBundleID: sourceFilter, sort: sort)
        } else {
            searchTask = Task { [weak self] in
                guard let self else { return }
                let results = await self.store.searchHistory(trimmed, type: self.typeFilter,
                                                             sourceBundleID: self.sourceFilter, sort: self.sort)
                guard !Task.isCancelled, self.query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
                self.items = results
                self.updateSelection()
            }
            return
        }
        updateSelection()
    }

    private func updateSelection() {
        collections = store.collections()
        pinnedIDs = store.pinnedItemIDs()
        sourceApps = store.sourceApps()
        pruneSlots()
        loadSourceIcons()

        selection.multiSelection = selection.multiSelection.filter { id in items.contains { $0.id == id } }
        if let selectedID, !items.contains(where: { $0.id == selectedID }) {
            self.selectedID = items.first?.id
        } else if selectedID == nil {
            selectedID = items.first?.id
        }
    }

    public func queryChanged() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            self?.searchTask = nil
            self?.refresh()
        }
    }

    // MARK: - Selection

    public func moveSelection(by distance: Int) {
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(index + distance, 0), items.count - 1)
        selectedID = items[next].id
    }

    /// Page Up/Down: one screen of cards at a time.
    public func moveSelection(byPage direction: Int) {
        moveSelection(by: visibleCards * (direction < 0 ? -1 : 1))
    }

    public func selectFirst() {
        selectedID = items.first?.id
    }

    public func selectLast() {
        selectedID = items.last?.id
    }

    public var selectedItem: ClipItemDTO? {
        items.first { $0.id == selectedID }
    }

    /// Items the next paste/copy acts on: multi-selection if any, else the single selection.
    public var targets: [ClipItemDTO] {
        if multiSelection.isEmpty { return selectedItem.map { [$0] } ?? [] }
        return items.filter { multiSelection.contains($0.id) }
    }

    public func toggleMultiSelect() {
        guard let id = selectedID else { return }
        if multiSelection.contains(id) { multiSelection.remove(id) } else { multiSelection.insert(id) }
        statusMessage = multiSelection.isEmpty ? nil : "已选 \(multiSelection.count) 项"
    }

    public func selectAllOrNone() {
        multiSelection = multiSelection.count == items.count ? [] : Set(items.map(\.id))
        statusMessage = multiSelection.isEmpty ? nil : "已选 \(multiSelection.count) 项"
    }

    // MARK: - Paste / copy

    /// - Parameter hidePanel: called before injection so the panel never swallows ⌘V.
    public func pasteSelected(plainText: Bool, hidePanel: @escaping () -> Void) {
        let targets = targets
        guard !targets.isEmpty else { return }
        statusMessage = nil

        let ids = Set(targets.map(\.id))
        let target = targetApp
        let injected: (Int) -> Void = { [weak self] version in
            guard let self else { return }
            self.pasteService.advance(self.stack, pasted: ids, version: version, target: target)
        }
        let copied: Bool
        if targets.count == 1 {
            copied = pasteService.paste(targets[0], plainText: plainText, into: target,
                                        prepareForInjection: hidePanel, onInjected: injected)
        } else {
            guard let text = mergedText(targets) else { return }
            copied = pasteService.pasteRawText(text, into: target, prepareForInjection: hidePanel, onInjected: injected)
            if copied { for item in targets { store.touch(id: item.id) } }
        }
        guard copied else { statusMessage = "无法读取或复制内容"; return }
        multiSelection = []
        refresh()
    }

    private func mergedText(_ items: [ClipItemDTO]) -> String? {
        let texts = items.compactMap { store.fullText(for: $0) }
        guard texts.count == items.count else {
            statusMessage = "所选项目中有无法合并为文本的内容"
            return nil
        }
        return texts.joined(separator: "\n\n")
    }

    public func copySelected(plainText: Bool) {
        let targets = targets
        guard !targets.isEmpty else { return }
        let copied: Bool
        if targets.count == 1 {
            copied = pasteService.copy(targets[0], plainText: plainText)
        } else {
            guard let text = mergedText(targets) else { return }
            copied = pasteService.copyRawText(text)
        }
        statusMessage = copied ? "已复制到剪贴板" : "无法读取或复制内容"
        if copied { multiSelection = [] }
    }

    // MARK: - Edit / create

    public func editSelected() {
        guard let item = selectedItem, item.type != .image, item.type != .fileURL else { return }
        editHandler?(item)
    }

    public func requestNewTextItem() {
        editHandler?(nil)
    }

    @discardableResult
    public func updateText(id: UUID, text: String) -> ClipItemDTO? {
        guard let item = store.updateText(id: id, text: text) else { return nil }
        stack.replace(id: id, with: item)
        if selectedID == id { selectedID = item.id }
        refresh()
        return item
    }

    @discardableResult
    public func createTextItem(text: String) -> ClipItemDTO? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let item = try? store.recordItem(ClipStore.NewItem(
            type: ClipStore.classify(text: text),
            plainText: text,
            previewText: String(text.prefix(500)),
            sourceBundleID: "com.clipdeck.app",
            sourceAppName: "ClipDeck"
        ))
        scheduleRetention()
        refresh()
        return item
    }

    // MARK: - Recording

    public func setRecordingPaused(_ paused: Bool) {
        recordingPaused = paused
        monitor.isPaused = paused
        UserDefaults.standard.set(paused, forKey: "recordingPaused")
        onRecordingChange?(paused)
    }

    public func toggleRecording() {
        setRecordingPaused(!recordingPaused)
    }

    // MARK: - Collections

    public func togglePinSelected() {
        guard let item = selectedItem else { return }
        let collection = activeCollectionID.flatMap { id in collections.first { $0.id == id } }
            ?? defaultCollection()
        if pinnedIDs.contains(item.id), collections.contains(where: { $0.id == collection.id }) {
            store.unpin(itemID: item.id, from: collection.id)
            statusMessage = "已取消收藏"
        } else {
            store.pin(itemID: item.id, to: collection.id)
            statusMessage = "已收藏到「\(collection.name)」"
        }
        refresh()
    }

    private func defaultCollection() -> CollectionDTO {
        if let existing = collections.first { return existing }
        return store.createCollection(name: "收藏")
    }

    public func deleteActiveCollection() {
        guard let id = activeCollectionID else { return }
        store.deleteCollection(id: id) // history items are preserved
        activeCollectionID = nil
        refresh()
    }

    /// Creates a collection from a prompt and switches to its tab.
    public func promptNewCollection() {
        guard let name = NamePrompt.ask(title: "新建收藏夹", prompt: "输入名称") else { return }
        let collection = store.createCollection(name: name)
        activeCollectionID = collection.id
        refresh()
    }

    public func promptRename(collection: CollectionDTO) {
        guard let name = NamePrompt.ask(title: "重命名收藏夹", prompt: "输入名称",
                                        defaultText: collection.name) else { return }
        store.renameCollection(id: collection.id, name: name)
        refresh()
    }

    public func confirmDelete(collection: CollectionDTO) {
        guard NamePrompt.confirm(
            title: "删除收藏夹「\(collection.name)」？",
            message: "里面的剪贴板记录不会被删除，仍保留在全部历史中。",
            action: "删除"
        ) else { return }
        store.deleteCollection(id: collection.id)
        if activeCollectionID == collection.id { activeCollectionID = nil }
        refresh()
    }

    /// True when any filter deviates from the default.
    public var hasActiveFilters: Bool {
        typeFilter != nil || sourceFilter != nil || sort != .recentlyUsed
    }

    public func clearFilters() {
        typeFilter = nil
        sourceFilter = nil
        sort = .recentlyUsed
        refresh()
    }

    // MARK: - Stack

    public func addSelectedToStack() {
        let additions = targets
        guard !additions.isEmpty else { return }
        stack.add(additions)
        statusMessage = additions.count == 1
            ? "已加入粘贴队列（共 \(stack.items.count) 项）"
            : "已加入 \(additions.count) 项到粘贴队列（共 \(stack.items.count) 项）"
        multiSelection = []
    }

    public func clearStack() { stack.clear() }
    public func reverseStack() { stack.reverse() }

    // MARK: - Deletion / maintenance

    public func deleteSelected() {
        let doomed = targets
        guard !doomed.isEmpty else { return }
        stack.remove(ids: store.delete(ids: doomed.map(\.id)))
        multiSelection = []
        refresh()
    }

    public func clearHistory() {
        retentionTask?.cancel()
        retentionTask = nil
        Task {
            await monitor.finishPendingCaptures()
            let removed = await store.pruneHistory(maxItems: nil)
            stack.remove(ids: removed)
            refresh()
        }
    }

    public func confirmClearHistory() {
        guard NamePrompt.confirm(
            title: "清空全部历史？",
            message: "所有剪贴板记录都会被删除，收藏夹里的内容也会一并移除。此操作无法撤销。",
            action: "清空"
        ) else { return }
        clearHistory()
    }

    private func scheduleRetention() {
        guard retentionTask == nil else { return }
        retentionTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.retentionTask = nil
            self?.applyHistoryCap()
        }
    }

    public func applyHistoryCap() {
        retentionTask?.cancel()
        let defaults = UserDefaults.standard
        let storedCap = defaults.integer(forKey: "maxHistoryItems")
        let cap = storedCap > 0 ? storedCap : 100_000
        let days = defaults.integer(forKey: "retentionDays")
        let olderThan = days > 0 ? Calendar.current.date(byAdding: .day, value: -days, to: Date()) : nil
        retentionTask = Task {
            let removed = await store.pruneHistory(maxItems: cap, olderThan: olderThan)
            if !Task.isCancelled { retentionTask = nil }
            guard !removed.isEmpty else { return }
            stack.remove(ids: removed)
            refresh()
        }
    }
}

/// The selection rings observe this directly, keeping the toolbar and card layout independent.
@MainActor
public final class SelectionModel: ObservableObject {
    @Published public var selectedID: UUID?
    /// Extra items picked with Space for batch paste/copy; empty = single selection.
    @Published public var multiSelection: Set<UUID> = []

    func isSingle(_ id: UUID) -> Bool { selectedID == id }
    func isMulti(_ id: UUID) -> Bool { multiSelection.contains(id) }
}

/// One card's lazily loaded image. A plain object the card observes, so when
/// the image arrives only that card redraws.
@MainActor
public final class MediaSlot: ObservableObject {
    @Published public var image: NSImage?
    var sourceHue: CGFloat?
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

/// Scrolls by the known offset of each card.
final class ScrollMetrics {
    private weak var scrollView: NSScrollView?

    func attach(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
    }

    /// Scrolls only if the selected card extends beyond the viewport.
    @MainActor
    func reveal(leading: CGFloat, width: CGFloat) {
        guard let scrollView else { return }
        let viewport = scrollView.contentView.bounds
        let trailing = leading + width
        let target: CGFloat
        if leading < viewport.minX - 1.5 {
            target = leading - HistoryView.spacing
        } else if trailing > viewport.maxX + 1.5 {
            target = trailing - viewport.width + HistoryView.spacing
        } else {
            return
        }

        HistoryView.scrollCount += 1
        scroll(to: target, in: scrollView)
    }

    /// A vertical mouse wheel browses the same strip as a horizontal trackpad gesture.
    @MainActor
    func scrollWithGesture(_ event: NSEvent) -> Bool {
        let delta = event.scrollingDeltaX == 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard let scrollView, event.window === scrollView.window,
              delta != 0,
              scrollView.bounds.contains(scrollView.convert(event.locationInWindow, from: nil)) else {
            return false
        }

        let unit = event.hasPreciseScrollingDeltas ? 1 : scrollView.horizontalLineScroll
        scroll(to: scrollView.contentView.bounds.minX - delta * unit,
               in: scrollView)
        return true
    }

    @MainActor
    private func scroll(to offset: CGFloat, in scrollView: NSScrollView) {
        let clip = scrollView.contentView
        let contentWidth = scrollView.documentView?.frame.width ?? 0
        let x = min(max(0, offset), max(0, contentWidth - clip.bounds.width))
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }
}

private enum ThumbnailDecoder {
    static func thumbnail(atPath path: String) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, sourceOptions) else { return nil }
        // The largest preview is 186 pt wide; 384 pixels covers Retina.
        let options: CFDictionary = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 384,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}
