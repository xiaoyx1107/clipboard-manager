import AppCore
import AppKit
import AppStorage
import Combine
import Foundation

/// View model behind the history panel. Exposes list state and
/// keyboard-driven actions while delegating services to `AppEnvironment`.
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

    public let media = MediaLoader()

    /// Full cards that fit in the strip; Page Up/Down move this many cards.
    var visibleCards = 1
    let scrollMetrics = ScrollMetrics()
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

    /// Opens the editor for an item (nil = new text item); wired by the app delegate.
    public var editHandler: ((ClipItemDTO?) -> Void)?
    /// Opens the settings window; wired by the app delegate.
    public var openSettingsHandler: (() -> Void)?

    public let environment: AppEnvironment
    private var store: ClipStore { environment.store }
    private var pasteService: PasteService { environment.pasteService }
    private var stack: StackEngine { environment.stack }

    private var searchTask: Task<Void, Never>?

    public init(environment: AppEnvironment) {
        self.environment = environment
        let defaults = UserDefaults.standard
        let fontSize = defaults.integer(forKey: Self.cardPreviewFontSizeKey)
        cardPreviewFontSize = Self.cardPreviewFontSizes.contains(fontSize) ? fontSize : 13
        environment.retention.onItemsRemoved = { [weak self] _ in self?.refresh() }
        refresh()
    }

    // MARK: - Loading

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
        media.prune(keeping: Set(items.map(\.id)))
        media.loadSourceIcons(for: sourceApps.map(\.bundleID))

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
        let target = environment.targetApp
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
        environment.retention.scheduleSoon()
        refresh()
        return item
    }

    // MARK: - Recording

    public func toggleRecording() {
        environment.recording.toggle()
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
        Task {
            await environment.retention.clearAll()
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
