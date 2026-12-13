import AppCore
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
    public var collections: [CollectionDTO] { environment.collections.collections }
    @Published public var sourceApps: [SourceAppDTO] = []
    @Published public var activeCollectionID: UUID? // nil = whole history
    @Published public var pinnedIDs: Set<UUID> = []
    @Published public var typeFilter: ClipContentType?
    @Published public var sourceFilter: String?
    @Published public var sort: ClipSort = .recentlyUsed
    @Published public var statusMessage: String?

    public let media = MediaLoader()

    /// The search box is a bare icon until used; true shows the field.
    @Published public var searchExpanded = false

    /// Opens the editor for an item (nil = new text item); wired by the app delegate.
    public var editHandler: ((ClipItemDTO?) -> Void)?
    /// Opens the settings window; wired by the app delegate.
    public var openSettingsHandler: (() -> Void)?

    public let environment: AppEnvironment
    private var store: ClipStore { environment.store }
    private var pasteService: PasteService { environment.pasteService }
    private var stack: StackEngine { environment.stack }

    private var collectionSubscription: AnyCancellable?
    private var searchTask: Task<Void, Never>?

    public init(environment: AppEnvironment) {
        self.environment = environment
        environment.retention.onItemsRemoved = { [weak self] _ in self?.refresh() }
        collectionSubscription = environment.collections.didChange.sink { [weak self] selectedID in
            guard let self else { return }
            if let selectedID { self.activeCollectionID = selectedID }
            self.reloadItems()
        }
        reloadItems()
    }

    // MARK: - Loading

    public func refresh() {
        environment.collections.reload()
        reloadItems()
    }

    private func reloadItems() {
        searchTask?.cancel()
        if let id = activeCollectionID, !collections.contains(where: { $0.id == id }) {
            activeCollectionID = nil
        }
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
    public func moveSelection(byPage direction: Int, pageSize: Int) {
        moveSelection(by: pageSize * (direction < 0 ? -1 : 1))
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
        let collection = collections.first { $0.id == activeCollectionID } ?? collections.first
        if let collection, pinnedIDs.contains(item.id) {
            environment.collections.unpin(itemID: item.id, from: collection.id)
            statusMessage = "已取消收藏"
        } else {
            let target = environment.collections.pin(itemID: item.id, to: collection)
            statusMessage = "已收藏到「\(target.name)」"
        }
    }

    public func deleteActiveCollection() {
        guard let id = activeCollectionID else { return }
        environment.collections.delete(id: id)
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
        Task { await environment.retention.clearAll() }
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
