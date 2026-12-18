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
    public var collections: [CollectionDTO] { environment.collections.collections }
    @Published public var sourceApps: [SourceAppDTO] = []
    @Published public var activeCollectionID: UUID? // nil = whole history
    @Published public var pinnedIDs: Set<UUID> = []
    @Published public var pinnedByItem: [UUID: Set<UUID>] = [:]
    @Published public var typeFilter: ClipContentType?
    @Published public var sourceFilter: String?
    @Published public var sort: ClipSort = .recentlyUsed
    @Published public var statusMessage: String?

    public let media = MediaLoader()

    /// The search box is a bare icon until used; true shows the field.
    @Published public var searchExpanded = false

    /// Toggles the anchored quick-preview popover above the selected card (`Space`).
    public var previewHandler: ((ClipItemDTO) -> Void)?
    /// Opens the anchored inline editor for an item (`nil` = new text item, `⌘E` / `⌘N`).
    public var editHandler: ((ClipItemDTO?) -> Void)?
    /// Opens the settings window; wired by the app delegate.
    public var openSettingsHandler: (() -> Void)?
    /// Wraps modal alerts so the non-activating panel does not auto-hide while an alert is open.
    var modalPresentationHandler: (((() -> Void)) -> Void)?
    /// True while the history panel is visible on screen.
    public var isPanelVisible = false

    public let environment: AppEnvironment
    private var store: ClipStore { environment.store }
    private var pasteService: PasteService { environment.pasteService }
    private var stack: StackEngine { environment.stack }

    private var collectionSubscription: AnyCancellable?
    private var searchTask: Task<Void, Never>?

    public init(environment: AppEnvironment) {
        self.environment = environment
        environment.retention.onItemsRemoved = { [weak self] _ in self?.refresh() }
        environment.monitor.onDidCapture = { [weak self] in
            guard let self, self.isPanelVisible else { return }
            self.refresh()
        }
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
            items = store.queryCollection(collectionID, query: trimmed, type: typeFilter,
                                          sourceBundleID: sourceFilter, sort: sort)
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
        let membership = store.collectionMembership()
        pinnedByItem = membership
        pinnedIDs = Set(membership.keys)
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

    /// Pastes a card by its 0-based visible index (used by ⌘1…⌘9).
    public func pasteAtIndex(_ index: Int, plainText: Bool = false, hidePanel: @escaping () -> Void) {
        guard items.indices.contains(index) else { return }
        selectedID = items[index].id
        multiSelection = []
        pasteSelected(plainText: plainText, hidePanel: hidePanel)
    }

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

    // MARK: - Preview / edit / create / quick actions

    public func togglePreviewSelected() {
        guard let item = selectedItem else { return }
        if let previewHandler {
            previewHandler(item)
        } else {
            editHandler?(item)
        }
    }

    public func editSelected() {
        guard let item = selectedItem else { return }
        editHandler?(item)
    }

    public func openLink(_ item: ClipItemDTO) {
        let raw = (item.plainText ?? item.previewText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw) else { return }
        NSWorkspace.shared.open(url)
    }

    public func revealInFinder(_ item: ClipItemDTO) {
        let text = store.fullText(for: item) ?? item.plainText ?? ""
        let urls = text.split(separator: "\n")
            .map { URL(fileURLWithPath: String($0)) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            statusMessage = "原文件已不存在"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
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

    public func isPinned(_ item: ClipItemDTO, in collection: CollectionDTO) -> Bool {
        pinnedByItem[item.id]?.contains(collection.id) == true
    }

    public func togglePin(_ item: ClipItemDTO, in collection: CollectionDTO) {
        if isPinned(item, in: collection) {
            environment.collections.unpin(itemID: item.id, from: collection.id)
            statusMessage = "已从「\(collection.name)」移除"
        } else {
            _ = environment.collections.pin(itemID: item.id, to: collection)
            statusMessage = "已收藏到「\(collection.name)」"
        }
    }

    public func togglePinSelected() {
        let targets = targets
        guard !targets.isEmpty else { return }
        if let activeID = activeCollectionID,
           let active = collections.first(where: { $0.id == activeID }) {
            for item in targets {
                environment.collections.unpin(itemID: item.id, from: active.id)
            }
            statusMessage = "已从「\(active.name)」移除"
            return
        }

        let allPinned = targets.allSatisfy { !(pinnedByItem[$0.id] ?? []).isEmpty }
        if allPinned {
            for item in targets {
                for collectionID in pinnedByItem[item.id] ?? [] {
                    environment.collections.unpin(itemID: item.id, from: collectionID)
                }
            }
            statusMessage = "已取消收藏"
        } else {
            var destination = collections.first
            for item in targets {
                destination = environment.collections.pin(itemID: item.id, to: destination)
            }
            if let destination {
                statusMessage = "已收藏到「\(destination.name)」"
            }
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
        let previousHead = stack.next?.id
        stack.add(additions)
        if stack.next?.id != previousHead {
            pasteService.syncStackHead(stack)
        }
        statusMessage = additions.count == 1
            ? "已加入粘贴队列（共 \(stack.items.count) 项，可直接 ⌘V 粘贴）"
            : "已加入 \(additions.count) 项到粘贴队列（共 \(stack.items.count) 项，可直接 ⌘V 粘贴）"
        multiSelection = []
    }

    public func clearStack() { stack.clear() }

    public func reverseStack() {
        stack.reverse()
        pasteService.syncStackHead(stack)
    }

    public func pasteNextInStack(hidePanel: @escaping () -> Void) {
        guard pasteService.pasteNextFromStack(stack, into: environment.targetApp,
                                              prepareForInjection: hidePanel) else { return }
        refresh()
    }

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
