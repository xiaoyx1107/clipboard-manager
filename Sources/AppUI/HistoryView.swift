import AppCore
import AppStorage
import SwiftUI

/// Panel content: a centred toolbar over a horizontal strip of square cards. Sizes follow
/// the reference design: 232 pt cards 24 pt apart, a 59 pt toolbar zone above.
/// UI state lives in HistoryViewModel; this view avoids macro-based property
/// wrappers so it builds with Command Line Tools.
public struct HistoryView: View {
    @ObservedObject var viewModel: HistoryViewModel
    @ObservedObject private var stack: StackEngine
    @ObservedObject private var recording: RecordingState
    @ObservedObject private var preferences: PanelPreferences
    let panelController: PanelController

    /// Distance from the panel edge to the first card.
    public static let inset: CGFloat = 24
    public static let spacing: CGFloat = 24
    public static let cardSide: CGFloat = 232
    /// Toolbar zone: search, tabs and the "more" menu, measured from the panel top.
    public static let toolbarHeight: CGFloat = 59

    public init(viewModel: HistoryViewModel, panelController: PanelController) {
        self.viewModel = viewModel
        self.stack = viewModel.environment.stack
        self.recording = viewModel.environment.recording
        self.preferences = viewModel.environment.preferences
        self.panelController = panelController
    }

    /// Cards stay 232 pt unless the strip is too short, then they shrink.
    public static func side(forStripHeight height: CGFloat) -> CGFloat {
        min(cardSide, max(120, height - 20))
    }

    /// Number of times `body` ran; read by the navigation benchmark.
    @MainActor public static var renderCount = 0

    public var body: some View {
        counted {
            VStack(spacing: 0) {
                toolbar.frame(height: Self.toolbarHeight)
                if !stack.isEmpty { stackBar }
                cardStrip
            }
        }
    }

    /// Wraps the content so `body` runs count itself.
    private func counted<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Self.renderCount += 1
        return content()
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        // Controls centred; status on the left, the "more" menu on the right.
        ZStack {
            HStack(spacing: 12) {
                searchControl
                tabs
                // Only the paused state is worth showing; recording is the norm.
                if recording.isPaused {
                    Button { viewModel.toggleRecording() } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Color.orange).frame(width: 8, height: 8)
                            Text("已暂停")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("点击恢复记录 (⌘M)")
                }

                Button { viewModel.promptNewCollection() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("新建收藏夹")
            }

            HStack {
                if let message = viewModel.statusMessage {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("共 \(viewModel.items.count) 项")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                moreMenu
            }
        }
        .padding(.horizontal, 20)
        .onChange(of: viewModel.typeFilter) { _, _ in viewModel.refresh() }
        .onChange(of: viewModel.sourceFilter) { _, _ in viewModel.refresh() }
        .onChange(of: viewModel.sort) { _, _ in viewModel.refresh() }
    }

    /// A bare magnifier until used, then a search field in its place. The field
    /// stays in the hierarchy either way so it can take focus first.
    private var searchControl: some View {
        ZStack {
            SearchField(
                text: viewModel.query,
                onCreate: { panelController.searchField = $0 }
            ) { value in
                viewModel.query = value
                viewModel.queryChanged()
            }
            .frame(width: viewModel.searchExpanded ? 220 : 0, height: 30)
            .opacity(viewModel.searchExpanded ? 1 : 0)

            if !viewModel.searchExpanded {
                Button { panelController.focusSearchField() } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("搜索 (⌘F)")
            }
        }
    }

    /// "剪贴板" plus one pill per collection; scrolls only once there are too
    /// many to fit.
    private var tabs: some View {
        Group {
            if viewModel.collections.count > 6 {
                ScrollView(.horizontal, showsIndicators: false) { tabRow }
                    .frame(height: 32)
                    .frame(maxWidth: 420)
            } else {
                tabRow
            }
        }
    }

    private var tabRow: some View {
        HStack(spacing: 6) {
            tab(title: "剪贴板", systemImage: "clock.arrow.circlepath", tint: nil, id: nil)
            ForEach(Array(viewModel.collections.enumerated()), id: \.element.id) { index, collection in
                tab(title: collection.name, systemImage: nil, tint: Self.tints[index % Self.tints.count], id: collection.id)
                    .contextMenu {
                        Button("重命名…") { viewModel.promptRename(collection: collection) }
                        Button("删除收藏夹…", role: .destructive) {
                            viewModel.confirmDelete(collection: collection)
                        }
                    }
            }
        }
    }

    /// Accent colours for the dot in front of each collection tab.
    private static let tints: [Color] = [.red, .orange, .green, .blue, .purple, .pink]

    private func tab(title: String, systemImage: String?, tint: Color?, id: UUID?) -> some View {
        let active = viewModel.activeCollectionID == id
        return Button {
            viewModel.activeCollectionID = id
            viewModel.refresh()
        } label: {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .medium))
                }
                if let tint {
                    Circle().fill(tint).frame(width: 10, height: 10)
                }
                Text(title)
                    .font(.system(size: 14, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                Capsule().fill(active ? Color.primary.opacity(0.12) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private var moreMenu: some View {
        Menu {
            Button("新建文本项…") { viewModel.requestNewTextItem() }
            Button("粘贴队列全部清空") { viewModel.clearStack() }
            Divider()
            Picker("类型", selection: $viewModel.typeFilter) {
                Text("全部").tag(ClipContentType?.none)
                ForEach(ClipContentType.allCases, id: \.self) { type in
                    Text(type.displayName).tag(ClipContentType?.some(type))
                }
            }
            Picker("来源", selection: $viewModel.sourceFilter) {
                Text("全部").tag(String?.none)
                ForEach(viewModel.sourceApps) { app in
                    Text(app.displayName).tag(String?.some(app.bundleID))
                }
            }
            Picker("排序", selection: $viewModel.sort) {
                ForEach(ClipSort.allCases) { sort in Text(sort.displayName).tag(sort) }
            }
            if viewModel.hasActiveFilters {
                Button("清除筛选") { viewModel.clearFilters() }
            }
            Divider()
            Button(recording.isPaused ? "恢复记录" : "暂停记录") { viewModel.toggleRecording() }
            Button("清空全部历史…", role: .destructive) { viewModel.confirmClearHistory() }
            Button("设置…") { viewModel.openSettingsHandler?() }
            Divider()
            // Reference only.
            Text("↵ 粘贴    ⌥↵ 纯文本    ⇧↵ 加入队列    ⌘1–9 直选")
            Text("空格 预览    ⌘E 编辑    ⇧空格 多选    ⌘B 收藏    ⌫ 删除")
            Text("←→ 选择    Home/End 首尾    Fn+↑↓ 翻页    ⌘F 搜索    esc 关闭")
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多")
    }

    // MARK: - Stack bar

    private var stackBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill")
                .foregroundStyle(.orange)
            Text("粘贴队列 · \(stack.items.count) 项")
                .font(.system(size: 13, weight: .medium))
            if let next = stack.next {
                Text("下一项（⌘V）：\(next.previewText)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 420, alignment: .leading)
            }
            Spacer()
            Button("粘贴下一项 (⌃⇧V)") {
                viewModel.pasteNextInStack { panelController.hide() }
            }
            Button("反序") { viewModel.reverseStack() }
            Button("清空 (⌘U)") { viewModel.clearStack() }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.10))
    }

    // MARK: - Card strip

    /// Scrolls requested, kept for the navigation benchmark.
    @MainActor static var scrollCount = 0
    // Reserve room inside the scroll view for the focus ring at both ends.
    static let ringInset: CGFloat = 6

    private var cardStrip: some View {
        GeometryReader { geometry in
            let side = Self.side(forStripHeight: geometry.size.height)
            let visibleCards = max(1, Int((geometry.size.width + Self.spacing) / (side + Self.spacing)))
            let metrics = panelController.layout.scrollMetrics
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: Self.spacing) {
                    ForEach(viewModel.items) { item in
                        card(item, side: side)
                    }
                }
                .overlay(alignment: .leading) {
                    SelectionRings(selection: viewModel.selection, items: viewModel.items, side: side)
                        .allowsHitTesting(false)
                }
                .padding(Self.ringInset)
                .frame(maxHeight: .infinity, alignment: .top)
                .background {
                    ScrollLocator(metrics: metrics)
                }
            }
            .background(ScrollFollower(
                selection: viewModel.selection, media: viewModel.media, metrics: metrics,
                items: viewModel.items, side: side
            ))
            .onChange(of: visibleCards, initial: true) { _, count in
                panelController.layout.visibleCards = count
            }
            .onChange(of: side, initial: true) { _, newSide in
                panelController.layout.cardSide = newSide
            }
            .overlay {
                if viewModel.items.isEmpty {
                    ContentUnavailableView(
                        emptyTitle,
                        systemImage: "clipboard",
                        description: Text(emptyDescription)
                    )
                }
            }
            .padding([.horizontal, .top], -Self.ringInset)
        }
        .padding(.horizontal, Self.inset)
    }

    private var emptyTitle: String {
        if recording.isPaused { return "记录已暂停" }
        return viewModel.query.isEmpty ? "暂无剪贴板历史" : "没有匹配结果"
    }

    private var emptyDescription: String {
        if recording.isPaused { return "点击「已暂停」恢复记录后，新复制的内容会出现在这里。" }
        return viewModel.query.isEmpty ? "复制任意内容后，它会出现在这里。" : "换个关键词或筛选条件试试。"
    }

    private func card(_ item: ClipItemDTO, side: CGFloat) -> some View {
        let shortcut = viewModel.items.prefix(9).firstIndex(where: { $0.id == item.id }).map { $0 + 1 }
        return ItemCardView(
            item: item,
            selection: viewModel.selection,
            isPinned: viewModel.pinnedIDs.contains(item.id),
            thumbnail: viewModel.media.thumbnailSlot(for: item.id),
            fileIcon: viewModel.media.fileIconSlot(for: item.id),
            sourceIcon: viewModel.media.sourceIconSlot(forBundleID: item.sourceBundleID),
            side: side,
            previewFontSize: CGFloat(preferences.cardPreviewFontSize),
            shortcutIndex: shortcut
        )
        .onTapGesture(count: 2) {
            panelController.selectCard(item.id)
            viewModel.multiSelection = []
            viewModel.pasteSelected(plainText: false) { panelController.hide() }
        }
        .simultaneousGesture(TapGesture().onEnded { panelController.selectCard(item.id) })
        .contextMenu { cardContextMenu(for: item) }
        .task(id: item.id) {
            viewModel.media.requestThumbnail(for: item)
            await viewModel.media.loadFileIcon(for: item)
        }
        .onDisappear { viewModel.media.cancelThumbnailRequest(for: item.id) }
    }

    @ViewBuilder
    private func cardContextMenu(for item: ClipItemDTO) -> some View {
        Button("粘贴") {
            panelController.selectCard(item.id)
            viewModel.multiSelection = []
            viewModel.pasteSelected(plainText: false) { panelController.hide() }
        }
        if item.type != .image {
            Button("纯文本粘贴") {
                panelController.selectCard(item.id)
                viewModel.multiSelection = []
                viewModel.pasteSelected(plainText: true) { panelController.hide() }
            }
        }
        Button("复制到剪贴板") {
            panelController.selectCard(item.id)
            viewModel.multiSelection = []
            viewModel.copySelected(plainText: false)
        }
        Button("加入粘贴队列") {
            panelController.selectCard(item.id)
            viewModel.multiSelection = []
            viewModel.addSelectedToStack()
        }
        Divider()
        Button("快速预览 (空格)") {
            panelController.selectCard(item.id)
            viewModel.togglePreviewSelected()
        }
        if item.type != .image && item.type != .fileURL {
            Button("编辑… (⌘E)") {
                panelController.selectCard(item.id)
                viewModel.editSelected()
            }
        }
        if item.type == .link {
            Button("在浏览器中打开") { viewModel.openLink(item) }
        }
        if item.type == .fileURL {
            Button("在访达中显示") { viewModel.revealInFinder(item) }
        }
        Divider()
        if viewModel.collections.isEmpty {
            Button("收藏") {
                panelController.selectCard(item.id)
                viewModel.multiSelection = []
                viewModel.togglePinSelected()
            }
            Button("新建收藏夹并收藏…") {
                viewModel.promptNewCollectionAndPin(item)
            }
        } else {
            Menu("收藏到") {
                ForEach(viewModel.collections) { collection in
                    Button {
                        viewModel.togglePin(item, in: collection)
                    } label: {
                        if viewModel.isPinned(item, in: collection) {
                            Label(collection.name, systemImage: "checkmark")
                        } else {
                            Text(collection.name)
                        }
                    }
                }
                Divider()
                Button("新建收藏夹并收藏…") {
                    viewModel.promptNewCollectionAndPin(item)
                }
            }
            if viewModel.pinnedIDs.contains(item.id) {
                Button("取消收藏") {
                    panelController.selectCard(item.id)
                    viewModel.multiSelection = []
                    viewModel.togglePinSelected()
                }
            }
        }
        Divider()
        Button("删除", role: .destructive) {
            panelController.selectCard(item.id)
            viewModel.multiSelection = []
            viewModel.deleteSelected()
        }
    }
}

/// Hands the card strip's scroll view to the metrics object.
private struct ScrollLocator: NSViewRepresentable {
    let metrics: ScrollMetrics

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.metrics = metrics
    }

    final class AnchorView: NSView {
        var metrics: ScrollMetrics? {
            didSet { attach() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func attach() {
            guard let enclosingScrollView else { return }
            metrics?.attach(enclosingScrollView)
        }
    }
}

/// Keeps the selected card in view without updating the whole panel.
private struct ScrollFollower: View {
    @ObservedObject var selection: SelectionModel
    let media: MediaLoader
    let metrics: ScrollMetrics
    let items: [ClipItemDTO]
    let side: CGFloat

    var body: some View {
        Color.clear
            .onChange(of: selection.selectedID, initial: true) { previous, id in
                guard let id, let index = items.firstIndex(where: { $0.id == id }) else { return }
                let priorIndex = items.firstIndex { $0.id == previous } ?? index
                media.prefetchThumbnails(in: items, near: index, direction: index < priorIndex ? -1 : 1)
                if previous != id {
                    metrics.reveal(leading: CGFloat(index) * (side + HistoryView.spacing),
                                   width: side + 2 * HistoryView.ringInset)
                }
            }
    }
}

/// Accent rings on the selected card, and on every card of a multi-selection.
/// Drawn in the strip's coordinates so the rings scroll with their cards.
private struct SelectionRings: View {
    @ObservedObject var selection: SelectionModel
    let items: [ClipItemDTO]
    let side: CGFloat

    var body: some View {
        let ids = selection.multiSelection.union([selection.selectedID].compactMap { $0 })
        let stride = side + HistoryView.spacing
        ZStack(alignment: .leading) {
            ForEach(Array(ids), id: \.self) { id in
                if let index = items.firstIndex(where: { $0.id == id }) {
                    RoundedRectangle(cornerRadius: ItemCardView.cornerRadius, style: .continuous)
                        .inset(by: -4)
                        .stroke(Color.accentColor, lineWidth: selection.isSingle(id) ? 3 : 1.5)
                        .frame(width: side, height: side)
                        .offset(x: CGFloat(index) * stride)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// NSSearchField-backed search box whose focus is managed by the panel.
struct SearchField: NSViewRepresentable {
    var text: String
    var onCreate: (NSSearchField) -> Void
    var onChange: (String) -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "搜索"
        field.font = NSFont.systemFont(ofSize: 13)
        field.delegate = context.coordinator
        field.stringValue = text
        field.cell?.usesSingleLineMode = true
        onCreate(field)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != text, field.currentEditor() == nil {
            field.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let onChange: (String) -> Void

        init(onChange: @escaping (String) -> Void) {
            self.onChange = onChange
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            onChange(field.stringValue)
        }
    }
}
