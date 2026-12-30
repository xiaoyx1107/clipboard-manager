import AppCore
import AppStorage
import SwiftUI

/// Panel content: a centred toolbar over a horizontally scrolling grid of cards.
/// UI state lives in HistoryViewModel; this view avoids macro-based property
/// wrappers so it builds with Command Line Tools.
public struct HistoryView: View {
    @ObservedObject var viewModel: HistoryViewModel
    @ObservedObject private var stack: StackEngine
    @ObservedObject private var recording: RecordingState
    @ObservedObject private var preferences: PanelPreferences
    @ObservedObject private var collectionsController: CollectionsController
    @ObservedObject private var tabReorder: CollectionReorderState
    @ObservedObject private var updater: UpdateService
    @ObservedObject private var accessibility = DisplayAccessibilityState.shared
    let panelController: PanelController

    /// Distance from the panel edge to the first card.
    public static let inset: CGFloat = 24
    public static let spacing: CGFloat = 22
    /// Reference size where square cards start growing taller than they are wide.
    public static let cardSide: CGFloat = 232
    /// Toolbar zone: search, tabs and the "more" menu, measured from the panel top.
    public static let toolbarHeight: CGFloat = 56

    private var theme: PanelThemeStyle { preferences.panelAppearance.theme }

    public init(viewModel: HistoryViewModel, panelController: PanelController) {
        self.viewModel = viewModel
        self.stack = viewModel.environment.stack
        self.recording = viewModel.environment.recording
        self.preferences = viewModel.environment.preferences
        self.collectionsController = viewModel.environment.collections
        self.tabReorder = viewModel.tabReorder
        self.updater = viewModel.environment.updater
        self.panelController = panelController
    }

    /// Number of times `body` ran; read by the navigation benchmark.
    @MainActor public static var renderCount = 0

    public var body: some View {
        counted {
            VStack(spacing: 0) {
                toolbar.frame(height: Self.toolbarHeight)
                if !stack.isEmpty { stackBar.padding(.bottom, Self.ringInset) }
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
        HStack(spacing: 12) {
            leadingStatus
                .frame(minWidth: 72, alignment: .leading)

            Spacer(minLength: 4)

            HStack(spacing: 8) {
                searchControl
                tabs
                // Only the paused state is worth showing; recording is the norm.
                if recording.isPaused {
                    Button { viewModel.toggleRecording() } label: {
                        HStack(spacing: 6) {
                            Circle().fill(Color.orange).frame(width: 8, height: 8)
                            Text("已暂停")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(theme.primaryTextColor)
                                .fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(HoverCapsuleBackdrop(isActive: true, activeTint: .systemOrange, theme: theme))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("点击恢复记录 (⇧⌘M)")
                    .accessibilityLabel("剪贴板记录已暂停，点击恢复")
                }

                Button { viewModel.promptNewCollection() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(theme.primaryTextColor)
                        .frame(width: 30, height: 30)
                        .background(HoverCapsuleBackdrop(isCircle: true, theme: theme))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("新建收藏夹")
                .accessibilityLabel("新建收藏夹")
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                activeFilterChips
                moreMenu
            }
            .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .animation(accessibility.reduceMotion ? nil : .snappy(duration: 0.22), value: viewModel.searchExpanded)
        .onChange(of: viewModel.typeFilter) { _, _ in viewModel.refresh() }
        .onChange(of: viewModel.sourceFilter) { _, _ in viewModel.refresh() }
        .onChange(of: viewModel.sort) { _, _ in viewModel.refresh() }
    }

    private var leadingStatus: some View {
        HStack(spacing: 8) {
            Text("\(viewModel.items.count) 项")
                .font(.system(size: 12, weight: .medium, design: theme == .midnight ? .monospaced : .default))
                .foregroundStyle(theme.secondaryTextColor)
                .monospacedDigit()
                .fixedSize()

            if let notice = viewModel.statusNotice {
                statusNoticePill(notice)
            }
        }
    }

    private func statusNoticePill(_ notice: StatusNotice) -> some View {
        let icon: String
        let iconColor: Color
        switch notice.kind {
        case .success:
            icon = "checkmark.circle.fill"
            iconColor = .green
        case .error:
            icon = "exclamationmark.triangle.fill"
            iconColor = .orange
        case .info:
            icon = "info.circle.fill"
            iconColor = theme.selectionAccentColor
        }
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(iconColor)
            Text(notice.message)
                .font(.system(size: 12))
                .foregroundStyle(theme.primaryTextColor)
                .lineLimit(1)
            if notice.canUndoDelete {
                Button("撤销") { _ = viewModel.undoLastDelete() }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(theme.selectionAccentColor)
                    .buttonStyle(.plain)
                    .help("撤销删除 (⌘Z)")
            }
            Button { viewModel.dismissStatusNotice() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.secondaryTextColor)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(
            theme.shortcutBadgeFill(increaseContrast: accessibility.increaseContrast),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                theme.cardBorderColor(increaseContrast: accessibility.increaseContrast),
                lineWidth: 0.5
            )
        )
    }

    @ViewBuilder
    private var activeFilterChips: some View {
        if let type = viewModel.typeFilter {
            filterChip(label: type.displayName) { viewModel.typeFilter = nil }
        }
        if let appName = viewModel.activeSourceFilterName {
            filterChip(label: appName) { viewModel.sourceFilter = nil }
        }
        if viewModel.sort != .recentlyUsed {
            filterChip(label: viewModel.sort.displayName) { viewModel.sort = .recentlyUsed }
        }
    }

    private func filterChip(label: String, onClear: @escaping () -> Void) -> some View {
        Button(action: onClear) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(theme.secondaryTextColor)
            }
            .foregroundStyle(theme.primaryTextColor)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                theme.selectionAccentColor.opacity(accessibility.increaseContrast ? 0.24 : 0.16),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    theme.selectionAccentColor.opacity(accessibility.increaseContrast ? 0.60 : 0.35),
                    lineWidth: 0.5
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("清除「\(label)」筛选")
        .accessibilityLabel("清除筛选 \(label)")
    }

    /// A bare magnifier until used, then a capsule search field in its place.
    /// The NSSearchField stays in the hierarchy either way so it can take focus first.
    private var searchControl: some View {
        ZStack {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                SearchField(
                    text: viewModel.query,
                    onCreate: { panelController.searchField = $0 }
                ) { value in
                    viewModel.query = value
                    viewModel.queryChanged()
                }
                if !viewModel.query.isEmpty {
                    Button {
                        viewModel.query = ""
                        panelController.searchField?.stringValue = ""
                        if let editor = panelController.searchField?.currentEditor() {
                            editor.string = ""
                        }
                        viewModel.refresh()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索词")
                }
            }
            .padding(.horizontal, 10)
            .frame(width: viewModel.searchExpanded ? 216 : 0, height: 30)
            .background(
                Capsule().fill(theme.shortcutBadgeFill(increaseContrast: accessibility.increaseContrast))
            )
            .overlay(
                Capsule().strokeBorder(
                    theme.cardBorderColor(increaseContrast: accessibility.increaseContrast),
                    lineWidth: accessibility.increaseContrast ? 1.0 : 0.5
                )
            )
            .opacity(viewModel.searchExpanded ? 1 : 0)
            .allowsHitTesting(viewModel.searchExpanded)

            if !viewModel.searchExpanded {
                Button { panelController.focusSearchField() } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(theme.primaryTextColor)
                        .frame(width: 30, height: 30)
                        .background(HoverCapsuleBackdrop(isCircle: true, theme: theme))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("搜索 (⌘F)")
                .accessibilityLabel("搜索剪贴板")
            }
        }
    }

    /// "剪贴板" plus one pill per collection; switches seamlessly to horizontal scrolling
    /// as soon as labels exceed available width (never overflowing adjacent controls).
    private var tabs: some View {
        ViewThatFits(in: .horizontal) {
            tabRow
            ScrollView(.horizontal, showsIndicators: false) {
                tabRow
            }
            .frame(height: 30)
        }
    }

    private var tabRow: some View {
        let allCollections = collectionsController.collections
        let orderedCollections = tabReorder.orderedCollections(from: allCollections)
        return HStack(spacing: 4) {
            tab(title: "剪贴板", systemImage: "clock.arrow.circlepath", id: nil)
            if !orderedCollections.isEmpty {
                HStack(spacing: 4) {
                    ForEach(orderedCollections) { collection in
                        let isDragging = tabReorder.draggingID == collection.id
                        let tint = CollectionsController.dotColor(for: collection, in: allCollections)
                        let persistedIndex = allCollections.firstIndex(where: { $0.id == collection.id }) ?? 0
                        collectionTabPill(
                            collection,
                            tint: tint,
                            active: viewModel.activeCollectionID == collection.id,
                            canReorder: allCollections.count > 1
                        )
                        .background(
                            AxisSizeReporter(axis: .horizontal) { width in
                                tabReorder.updateSize(width, for: collection.id)
                            }
                        )
                        .scaleEffect(isDragging && !accessibility.reduceMotion ? 1.04 : 1.0)
                        .shadow(
                            color: Color.black.opacity(isDragging ? 0.22 : 0),
                            radius: isDragging ? 6 : 0,
                            y: isDragging ? 2 : 0
                        )
                        .offset(x: isDragging ? tabReorder.dragOffset : 0)
                        .transaction { transaction in
                            if isDragging { transaction.animation = nil }
                        }
                        .zIndex(isDragging ? 10 : 0)
                        .contextMenu {
                            Button("重命名…") { viewModel.promptRename(collection: collection) }
                            if allCollections.count > 1 {
                                Divider()
                                Button("左移") { viewModel.moveCollection(id: collection.id, by: -1) }
                                    .disabled(persistedIndex == 0)
                                Button("右移") { viewModel.moveCollection(id: collection.id, by: 1) }
                                    .disabled(persistedIndex == allCollections.count - 1)
                            }
                            Divider()
                            Button("删除收藏夹…", role: .destructive) {
                                viewModel.confirmDelete(collection: collection)
                            }
                        }
                        .accessibilityAction(named: "左移") {
                            viewModel.moveCollection(id: collection.id, by: -1)
                        }
                        .accessibilityAction(named: "右移") {
                            viewModel.moveCollection(id: collection.id, by: 1)
                        }
                    }
                }
                .animation(accessibility.reduceMotion ? nil : .snappy(duration: 0.2), value: tabReorder.displayOrder)
                .animation(accessibility.reduceMotion ? nil : .snappy(duration: 0.16), value: tabReorder.draggingID)
            }
        }
    }

    private func collectionTabPill(_ collection: CollectionDTO, tint: Color, active: Bool, canReorder: Bool) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 8.5, height: 8.5)
            Text(collection.name)
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(active ? theme.primaryTextColor : theme.primaryTextColor.opacity(0.84))
        .padding(.horizontal, 13)
        .frame(height: 30)
        .background(HoverCapsuleBackdrop(isActive: active, theme: theme))
        .contentShape(Capsule())
        .overlay {
            ReorderDragOverlay(
                axis: .horizontal,
                isReorderEnabled: canReorder,
                hoverCursor: nil,
                toolTip: canReorder ? "\(collection.name)（左右拖动可调整顺序）" : collection.name,
                onTap: {
                    viewModel.activeCollectionID = collection.id
                    viewModel.refresh()
                },
                onDragChanged: { delta in
                    tabReorder.updateDrag(
                        id: collection.id,
                        translation: delta,
                        currentIDs: collectionsController.collections.map(\.id)
                    )
                },
                onDragEnded: {
                    tabReorder.endDrag { orderedIDs in
                        viewModel.reorderCollections(orderedIDs: orderedIDs)
                    }
                },
                onDragCancelled: {
                    tabReorder.cancelDrag()
                }
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(collection.name)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            viewModel.activeCollectionID = collection.id
            viewModel.refresh()
        }
    }

    private func tab(title: String, systemImage: String?, id: UUID?) -> some View {
        let active = viewModel.activeCollectionID == id
        return Button {
            viewModel.activeCollectionID = id
            viewModel.refresh()
        } label: {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(active ? theme.selectionAccentColor : theme.secondaryTextColor)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(active ? theme.primaryTextColor : theme.primaryTextColor.opacity(0.84))
            .padding(.horizontal, 13)
            .frame(height: 30)
            .background(HoverCapsuleBackdrop(isActive: active, theme: theme))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
    }

    private var moreMenu: some View {
        Menu {
            Button("新建文本项…") { viewModel.requestNewTextItem() }
                .keyboardShortcut("n", modifiers: .command)
            Button("粘贴队列全部清空") { viewModel.clearStack() }
                .disabled(stack.isEmpty)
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
            Menu("主题风格") {
                ForEach(PanelThemeStyle.allCases) { style in
                    Button {
                        preferences.panelAppearance.selectTheme(style)
                    } label: {
                        if preferences.panelAppearance.theme == style {
                            Label(style.displayName, systemImage: "checkmark")
                        } else {
                            Text(style.displayName)
                        }
                    }
                }
                Divider()
                ForEach(ThemeAppearanceMode.allCases) { mode in
                    Button {
                        preferences.panelAppearance.appearanceMode = mode
                    } label: {
                        if preferences.panelAppearance.appearanceMode == mode {
                            Label(mode.displayName, systemImage: "checkmark")
                        } else {
                            Text(mode.displayName)
                        }
                    }
                }
            }
            Divider()
            Button(recording.isPaused ? "恢复记录" : "暂停记录") { viewModel.toggleRecording() }
                .keyboardShortcut("m", modifiers: [.shift, .command])
            Button("清空全部历史…", role: .destructive) { viewModel.confirmClearHistory() }
            Button("设置…") { viewModel.openSettingsHandler?() }
                .keyboardShortcut(",", modifiers: .command)
            if let update = updater.availableUpdate {
                Button("有可用更新 (\(update.tagName))…") { viewModel.openUpdatesHandler?() }
            }
            Divider()
            Button("快捷键一览…") { viewModel.showShortcutsPopover = true }
                .keyboardShortcut("/", modifiers: .command)
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.primaryTextColor)
                    .frame(width: 30, height: 30)
                    .background(HoverCapsuleBackdrop(isCircle: true, theme: theme))
                    .contentShape(Circle())
                if viewModel.hasActiveFilters {
                    Circle()
                        .fill(theme.selectionAccentColor)
                        .frame(width: 7, height: 7)
                        .offset(x: -3, y: 3)
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多选项")
        .accessibilityLabel("更多选项")
        .popover(isPresented: $viewModel.showShortcutsPopover, arrowEdge: .top) {
            KeyboardShortcutsSheet()
        }
    }

    // MARK: - Stack bar

    private static let stackBarHeight: CGFloat = 32

    private var stackBar: some View {
        let nextShortcut = viewModel.environment.pasteService.isAccessibilityGranted ? "⌘V" : "⌃⇧V"
        return HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill")
                .foregroundStyle(.orange)
            Text("粘贴队列 · \(stack.items.count) 项")
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
            if let next = stack.next {
                Text("下一项（\(nextShortcut)）：\(next.previewText)")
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
        .frame(height: Self.stackBarHeight)
        .background(Color.orange.opacity(accessibility.increaseContrast ? 0.18 : 0.10))
    }

    // MARK: - Card strip

    /// Scrolls requested, kept for the navigation benchmark.
    @MainActor static var scrollCount = 0
    // Reserve room inside the scroll view for the concentric focus ring & glow at top/bottom.
    static let ringInset: CGFloat = 8

    private var cardStrip: some View {
        GeometryReader { geometry in
            let grid = CardGridLayout(stripSize: geometry.size,
                                      queueHeight: stack.isEmpty ? 0 : Self.stackBarHeight + Self.ringInset)
            let row = GridItem(.fixed(grid.cardSize.height), spacing: CardGridLayout.rowSpacing)
            let metrics = panelController.layout.scrollMetrics
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: Array(repeating: row, count: grid.rows), alignment: .top, spacing: Self.spacing) {
                    ForEach(viewModel.items) { item in
                        card(item, size: grid.cardSize)
                    }
                }
                .overlay(alignment: .topLeading) {
                    SelectionRings(selection: viewModel.selection, items: viewModel.items, grid: grid, theme: theme)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, Self.inset)
                .padding(.vertical, Self.ringInset)
                .frame(maxHeight: .infinity, alignment: .top)
                .background {
                    ScrollLocator(metrics: metrics)
                }
            }
            .background(ScrollFollower(
                selection: viewModel.selection, media: viewModel.media, metrics: metrics,
                items: viewModel.items, grid: grid
            ))
            .onChange(of: grid, initial: true) { _, newGrid in
                panelController.layout.grid = newGrid
                // Wait for the scroll document to acquire the new column widths.
                DispatchQueue.main.async {
                    guard panelController.layout.grid == newGrid else { return }
                    if let index = viewModel.items.firstIndex(where: { $0.id == viewModel.selectedID }) {
                        metrics.reveal(index: index, grid: newGrid)
                    }
                    panelController.itemPopover?.positionPopover(animated: false)
                }
            }
            .overlay {
                if viewModel.items.isEmpty {
                    ContentUnavailableView {
                        Label(emptyTitle, systemImage: emptySymbol)
                    } description: {
                        Text(emptyDescription)
                    } actions: {
                        if recording.isPaused && viewModel.query.isEmpty && !viewModel.hasActiveFilters {
                            Button("恢复记录") { viewModel.toggleRecording() }
                                .buttonStyle(.borderedProminent)
                        } else if !viewModel.query.isEmpty || viewModel.hasActiveFilters {
                            Button("清除筛选") {
                                panelController.searchField?.stringValue = ""
                                if let editor = panelController.searchField?.currentEditor() {
                                    editor.string = ""
                                }
                                viewModel.clearSearchAndFilters()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .padding(.top, -Self.ringInset)
        }
    }

    private var emptySymbol: String {
        if !viewModel.query.isEmpty || viewModel.hasActiveFilters { return "magnifyingglass" }
        if recording.isPaused { return "pause.circle" }
        return "clipboard"
    }

    private var emptyTitle: String {
        if !viewModel.query.isEmpty || viewModel.hasActiveFilters { return "没有匹配结果" }
        if recording.isPaused { return "记录已暂停" }
        return "暂无剪贴板历史"
    }

    private var emptyDescription: String {
        if !viewModel.query.isEmpty || viewModel.hasActiveFilters { return "调整搜索词或清除当前筛选条件后再试。" }
        if recording.isPaused { return "恢复记录后，新复制的内容会自动出现在这里。" }
        return "复制任意文本、链接、图片或文件后，它会出现在这里。"
    }

    private func card(_ item: ClipItemDTO, size: CGSize) -> some View {
        let shortcut = viewModel.items.prefix(9).firstIndex(where: { $0.id == item.id }).map { $0 + 1 }
        let linkURL = item.type == .link ? (item.plainText ?? item.previewText) : nil
        let pixels = item.type == .image ? ItemCardView.thumbnailPixels(for: size) : 0
        return ItemCardView(
            item: item,
            selection: viewModel.selection,
            isPinned: viewModel.pinnedIDs.contains(item.id),
            thumbnail: viewModel.media.thumbnailSlot(for: item.id),
            fileIcon: viewModel.media.fileIconSlot(for: item.id),
            sourceIcon: viewModel.media.sourceIconSlot(forBundleID: item.sourceBundleID),
            favicon: viewModel.media.faviconSlot(forURL: linkURL),
            size: size,
            previewFontSize: CGFloat(preferences.cardPreviewFontSize),
            shortcutIndex: shortcut,
            theme: theme,
            showFavicon: preferences.fetchLinkFavicons,
            increaseContrast: accessibility.increaseContrast,
            reduceTransparency: accessibility.reduceTransparency
        )
        .draggable(draggableValue(for: item))
        .onTapGesture(count: 2) {
            panelController.selectCard(item.id)
            viewModel.multiSelection = []
            viewModel.pasteSelected(plainText: false) { panelController.hide() }
        }
        .simultaneousGesture(TapGesture().onEnded { panelController.selectCard(item.id) })
        .contextMenu { cardContextMenu(for: item) }
        .task(id: "\(item.id.uuidString)-\(preferences.fetchLinkFavicons)-\(pixels)") {
            if pixels > 0 { viewModel.media.requestThumbnail(for: item, pixelLimit: pixels) }
            viewModel.media.requestFavicon(for: item, enabled: preferences.fetchLinkFavicons)
            await viewModel.media.loadFileIcon(for: item)
        }
        .onDisappear { viewModel.media.cancelThumbnailRequest(for: item.id) }
    }

    private func draggableValue(for item: ClipItemDTO) -> String {
        viewModel.environment.store.fullText(for: item) ?? item.plainText ?? item.previewText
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
        Button("快速预览") {
            panelController.selectCard(item.id)
            viewModel.togglePreviewSelected()
        }
        if item.type != .image && item.type != .fileURL {
            Button("编辑…") {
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
    let grid: CardGridLayout

    var body: some View {
        Color.clear
            .onChange(of: selection.selectedID, initial: true) { previous, id in
                guard let id, let index = items.firstIndex(where: { $0.id == id }) else { return }
                let priorIndex = items.firstIndex { $0.id == previous } ?? index
                media.prefetchThumbnails(in: items, near: index, direction: index < priorIndex ? -1 : 1)
                if previous != id {
                    metrics.reveal(index: index, grid: grid)
                    if NSWorkspace.shared.isVoiceOverEnabled {
                        let item = items[index]
                        let summary = String(item.previewText.replacingOccurrences(of: "\n", with: " ").prefix(60))
                        let announcement = "第 \(index + 1) 项，\(item.type.displayName)，\(summary)"
                        NSAccessibility.post(
                            element: NSApp as Any,
                            notification: .announcementRequested,
                            userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
                        )
                    }
                }
            }
    }
}

/// Concentric accent rings on the selected card, and on every card of a multi-selection.
/// Drawn in the strip's coordinates so the rings scroll with their cards.
private struct SelectionRings: View {
    @ObservedObject var selection: SelectionModel
    let items: [ClipItemDTO]
    let grid: CardGridLayout
    let theme: PanelThemeStyle

    private static let ringGap: CGFloat = 3.5

    var body: some View {
        let ids = selection.multiSelection.union([selection.selectedID].compactMap { $0 })
        let concentricRadius = theme.cardCornerRadius + Self.ringGap
        ZStack(alignment: .topLeading) {
            ForEach(Array(ids), id: \.self) { id in
                if let index = items.firstIndex(where: { $0.id == id }) {
                    let ring = grid.frame(at: index).insetBy(dx: -Self.ringGap, dy: -Self.ringGap)
                    let isPrimary = selection.isSingle(id)
                    let shape = RoundedRectangle(cornerRadius: concentricRadius, style: .continuous)
                    Group {
                        if theme == .midnight {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [theme.selectionAccentColor, theme.selectionSecondaryAccentColor],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: isPrimary ? theme.selectionStrokeWidth : 1.5
                            )
                        } else {
                            shape.strokeBorder(
                                theme.selectionAccentColor,
                                lineWidth: isPrimary ? theme.selectionStrokeWidth : 1.5
                            )
                        }
                    }
                    .shadow(
                        color: isPrimary && theme.selectionGlowRadius > 0
                            ? theme.selectionAccentColor.opacity(theme.selectionGlowOpacity)
                            : .clear,
                        radius: isPrimary ? theme.selectionGlowRadius : 0
                    )
                    .frame(width: ring.width, height: ring.height)
                    .offset(x: ring.minX, y: ring.minY)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Borderless NSSearchField hosted inside a capsule pill whose focus is managed by the panel.
struct SearchField: NSViewRepresentable {
    var text: String
    var onCreate: (NSSearchField) -> Void
    var onChange: (String) -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "搜索"
        field.font = NSFont.systemFont(ofSize: 13)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        if let cell = field.cell as? NSSearchFieldCell {
            cell.searchButtonCell = nil
            cell.cancelButtonCell = nil
            cell.usesSingleLineMode = true
            cell.isScrollable = true
        }
        field.delegate = context.coordinator
        field.stringValue = text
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

/// Dedicated macOS keyboard shortcuts sheet opened via `⌘/` or the More menu.
private struct KeyboardShortcutsSheet: View {
    private let rows: [(String, String)] = [
        ("↵ / ⌥↵", "粘贴选中项 / 纯文本粘贴"),
        ("⌘1 – ⌘9", "直接粘贴前 9 项（加 ⌥ 纯文本）"),
        ("⇧↵ / ⌘U", "加入粘贴队列 / 清空队列"),
        ("空格 / ⌘E", "快速预览 / 原地编辑"),
        ("⌘N / ⌘B", "新建文本项 / 收藏或取消"),
        ("⌘C / ⇧⌘C", "仅复制 / 仅复制纯文本"),
        ("⇧空格 / ⌘A", "多选或取消 / 全选（⇧⌘A 取消全选）"),
        ("⌫ / ⌘Z", "删除选中项 / 撤销上次删除"),
        ("方向键 / Fn+↑↓", "切换卡片 / 按屏翻页"),
        ("⌘F / Tab", "聚焦搜索 / 在搜索与卡片间切换"),
        ("⇧⌘M / ⌘,", "暂停或恢复记录 / 打开设置"),
        ("Esc / ⌘W", "关闭浮窗或面板"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("快捷键一览")
                .font(.headline)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                ForEach(rows, id: \.0) { shortcut, description in
                    HStack(spacing: 12) {
                        Text(shortcut)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .frame(width: 108, alignment: .leading)
                        Text(description)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 370)
    }
}
