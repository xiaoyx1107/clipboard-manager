import AppCore
import AppKit
import AppStorage
import SwiftUI

/// Native macOS preference window with a non-customizable toolbar, dimmed minimize/zoom
/// controls, dynamic pane title, and persisted active tab (`settings.md › Desktop (macOS)`).
@MainActor
public final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    private let settings: SettingsViewModel
    private let toolbar = NSToolbar(identifier: "ClipDeckSettingsToolbar")

    public init(settings: SettingsViewModel) {
        self.settings = settings
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsView.paneSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.toolbarStyle = .preference
        window.contentViewController = NSHostingController(rootView: SettingsView(settings: settings))
        super.init(window: window)

        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconAndLabel
        window.toolbar = toolbar
        window.delegate = self
        syncWindow(to: settings.selectedTab)
        window.center()

        settings.onSelectedTabChanged = { [weak self] tab in
            self?.syncWindow(to: tab)
        }
        settings.onAccessibilityFloatChanged = { [weak self] shouldFloat in
            guard let window = self?.window else { return }
            window.level = shouldFloat ? .floating : .normal
            if shouldFloat {
                window.orderFrontRegardless()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present(tab: SettingsTab? = nil) {
        if let tab {
            settings.selectedTab = tab
        }
        settings.refreshAccessibilityStatus()
        settings.refreshPinboards()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func syncWindow(to tab: SettingsTab) {
        guard let window else { return }
        window.title = tab.title
        let targetID = NSToolbarItem.Identifier(tab.rawValue)
        if toolbar.selectedItemIdentifier != targetID {
            toolbar.selectedItemIdentifier = targetID
        }
    }

    @objc private func toolbarItemClicked(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab(rawValue: sender.itemIdentifier.rawValue) else { return }
        settings.selectedTab = tab
    }

    // MARK: - NSToolbarDelegate

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map { NSToolbarItem.Identifier($0.rawValue) }
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab(rawValue: itemIdentifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(toolbarItemClicked(_:))
        return item
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        settings.stopInlineHotkeyRecording()
        settings.pinboardReorder.cancelDrag()
        settings.commitAllPendingRenames()
        settings.endAccessibilityGrantSession()
    }
}

/// Tabbed macOS settings content matching the active preference toolbar pane.
public struct SettingsView: View {
    static let paneSize = CGSize(width: 520, height: 620)

    @ObservedObject var settings: SettingsViewModel
    @ObservedObject private var preferences: PanelPreferences
    @ObservedObject private var recording: RecordingState
    @ObservedObject private var pinboardReorder: CollectionReorderState
    @FocusState private var focusedBoard: UUID?
    @ObservedObject private var updater: UpdateService
    @ObservedObject private var accessibility = DisplayAccessibilityState.shared

    public init(settings: SettingsViewModel) {
        self.settings = settings
        preferences = settings.environment.preferences
        recording = settings.environment.recording
        pinboardReorder = settings.pinboardReorder
        updater = settings.environment.updater
    }

    public var body: some View {
        Group {
            switch settings.selectedTab {
            case .general:
                generalPane
            case .appearance:
                appearancePane
            case .privacy:
                privacyPane
            case .collections:
                collectionsPane
            case .permissions:
                permissionsPane
            case .updates:
                updatesPane
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.paneSize.width, height: Self.paneSize.height)
        .confirmationDialog(
            "确定清空全部剪贴板历史？",
            isPresented: $settings.showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清空历史", role: .destructive) {
                Task { await settings.environment.retention.clearAll() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有剪贴板记录都会被删除，收藏夹里的内容也会一并移除。此操作无法撤销。")
        }
        .confirmationDialog(
            "删除收藏夹「\(settings.pendingDeletePinboard?.name ?? "")」？",
            isPresented: Binding(
                get: { settings.pendingDeletePinboard != nil },
                set: { if !$0 { settings.pendingDeletePinboard = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let board = settings.pendingDeletePinboard {
                    settings.deletePinboard(id: board.id)
                }
                settings.pendingDeletePinboard = nil
            }
            Button("取消", role: .cancel) {
                settings.pendingDeletePinboard = nil
            }
        } message: {
            Text("里面的剪贴板记录不会被删除，仍保留在全部历史中。")
        }
    }

    // MARK: - Panes

    private var generalPane: some View {
        Form {
            Section("启动与唤起") {
                Toggle("登录时启动", isOn: $settings.launchAtLogin)

                LabeledContent("唤起快捷键") {
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 8) {
                            Button {
                                settings.recordHotkey()
                            } label: {
                                Text(settings.isRecordingHotkey ? "请按下快捷键…" : settings.hotkeyLabel)
                                    .font(.system(.body, design: settings.isRecordingHotkey ? .default : .monospaced))
                                    .foregroundStyle(settings.isRecordingHotkey ? Color.accentColor : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(settings.isRecordingHotkey
                                                ? Color.accentColor.opacity(0.14)
                                                : Color.primary.opacity(0.08))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                settings.isRecordingHotkey
                                                    ? Color.accentColor
                                                    : Color.primary.opacity(0.14),
                                                lineWidth: settings.isRecordingHotkey ? 1.5 : 0.5
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(settings.isRecordingHotkey ? "按 Esc 取消录制" : "点击录制新的全局快捷键")
                            .accessibilityLabel(settings.isRecordingHotkey ? "正在录制快捷键，按 Esc 取消" : "当前唤起快捷键 \(settings.hotkeyLabel)，点击修改")

                            if settings.isRecordingHotkey {
                                Button("取消") { settings.stopInlineHotkeyRecording() }
                            } else {
                                Button("恢复默认") { settings.resetHotkey() }
                            }
                        }

                        if let error = settings.hotkeyErrorMessage {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            Section("剪贴板面板") {
                VStack(spacing: 14) {
                    panelHeightPreview
                    Text("调高面板可查看更多内容，空间足够时卡片会分行显示。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)

                LabeledContent("面板高度") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.panelHeightPercent, in: PanelPreferences.heightRange, step: 5)
                            .accessibilityLabel("面板高度")
                            .accessibilityValue("\(Int(settings.panelHeightPercent))%")
                            .frame(width: 190)
                        Text(Int(settings.panelHeightPercent) == 100 ? "全屏" : "\(Int(settings.panelHeightPercent))% 屏幕高度")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 92, alignment: .trailing)
                        Button("恢复默认") { settings.resetPanelHeight() }
                            .disabled(settings.panelHeightPercent == PanelPreferences.defaultHeightPercent)
                            .accessibilityLabel("恢复默认面板高度")
                            .help("将面板高度恢复为屏幕高度的 \(Int(PanelPreferences.defaultHeightPercent))%")
                    }
                }
            }
        }
    }

    private var panelHeightPreview: some View {
        let screenHeight: CGFloat = 230
        let screen = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let display = NSScreen.main?.frame.size ?? CGSize(width: 1440, height: 900)
        let fraction = settings.panelHeightPercent / 100
        let margin = PanelController.margin
        let grid = CardGridLayout(stripSize: CGSize(
            width: display.width - 2 * margin,
            height: display.height * fraction - 2 * margin - HistoryView.toolbarHeight
        ))
        return LinearGradient(colors: [.indigo, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach([Color.red, .yellow, .green], id: \.self) { color in
                            Circle().fill(color).frame(width: 6, height: 6)
                        }
                    }
                    Divider()
                    ForEach([100, 168, 140], id: \.self) { width in
                        Capsule().fill(.quaternary).frame(width: CGFloat(width), height: 5)
                    }
                }
                .padding(14)
                .frame(width: 224)
                .background(.background, in: RoundedRectangle(cornerRadius: 7))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                .offset(y: -16)
            }
            .overlay(alignment: .bottom) {
                miniatureGrid(grid, display: display)
                    .frame(height: screenHeight * fraction)
                    .background(Color(nsColor: preferences.panelAppearance.tint))
            }
            .frame(width: 368, height: screenHeight)
            .clipShape(screen)
            .overlay(screen.strokeBorder(.black.opacity(0.8), lineWidth: 4))
            .accessibilityHidden(true)
    }

    /// Use the real grid's column offsets and row breakpoints, with sample content only.
    private func miniatureGrid(_ grid: CardGridLayout, display: CGSize) -> some View {
        let theme = preferences.panelAppearance.theme
        let colors = [2, 7, 4, 9, 1, 6].map {
            theme.headerColor(forHue: CGFloat($0) / 12, increaseContrast: accessibility.increaseContrast)
        }
        return Canvas { context, size in
            let scaleX = size.width / display.width
            let scaleY = size.height / (display.height * settings.panelHeightPercent / 100)
            let top = (PanelController.margin + HistoryView.toolbarHeight) * scaleY
            let toolbar = CGRect(x: size.width / 2 - 30, y: top / 2 - 2, width: 60, height: 4)
            context.fill(Path(roundedRect: toolbar, cornerRadius: 2), with: .color(.secondary))
            for index in 0..<(grid.pageSize + grid.rows) {
                let cell = grid.frame(at: index)
                let rect = CGRect(x: (PanelController.margin + HistoryView.inset + cell.minX) * scaleX,
                                  y: top + cell.minY * scaleY,
                                  width: cell.width * scaleX, height: cell.height * scaleY)
                let shape = Path(roundedRect: rect, cornerRadius: 4)
                var card = context
                card.clip(to: shape)
                card.fill(shape, with: .style(.background))
                let header = rect.divided(atDistance: theme.headerHeight * scaleY, from: .minYEdge).slice
                card.fill(Path(header), with: .color(colors[index % colors.count]))
                let lineCount = max(1, Int((rect.maxY - header.maxY - 5) / 6))
                for line in 0..<lineCount {
                    let width = rect.width * (line == lineCount - 1 ? 0.48 : 0.78)
                    let bar = CGRect(x: rect.minX + 4, y: header.maxY + 4 + CGFloat(line) * 6, width: width, height: 2.5)
                    card.fill(Path(roundedRect: bar, cornerRadius: 1.25), with: .style(.tertiary))
                }
            }
        }
    }

    private var miniatureCards: some View {
        let theme = preferences.panelAppearance.theme
        return HStack(spacing: 6) {
            ForEach([2, 7, 4, 9, 1, 6], id: \.self) { hue in
                VStack(alignment: .leading, spacing: 5) {
                    theme.headerColor(forHue: CGFloat(hue) / 12, increaseContrast: accessibility.increaseContrast)
                        .frame(height: 12)
                    Capsule().fill(.tertiary).frame(width: 30, height: 3).padding(.leading, 5)
                    Capsule().fill(.quaternary).frame(width: 21, height: 3).padding(.leading, 5)
                    Spacer(minLength: 0)
                }
                .background(.background)
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
        }
    }

    private var appearancePane: some View {
        let currentTheme = preferences.panelAppearance.theme
        let previewMode = preferences.panelAppearance.appearanceMode
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        return Form {
            Section("主题风格") {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(PanelThemeStyle.allCases) { style in
                        ThemeGalleryTile(
                            style: style,
                            previewMode: previewMode,
                            isSelected: currentTheme == style,
                            increaseContrast: accessibility.increaseContrast
                        ) {
                            preferences.panelAppearance.selectTheme(style)
                        }
                    }
                }
                .padding(.vertical, 4)

                Picker("外观模式", selection: $preferences.panelAppearance.appearanceMode) {
                    ForEach(ThemeAppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("细节微调") {
                Stepper(
                    value: $preferences.cardPreviewFontSize,
                    in: PanelPreferences.cardPreviewFontSizes
                ) {
                    Text("卡片正文字号 \(preferences.cardPreviewFontSize) pt")
                        .monospacedDigit()
                }

                LabeledContent("背景透明度") {
                    HStack(spacing: 10) {
                        Slider(value: $preferences.panelAppearance.transparency,
                               in: PanelAppearance.transparencyRange, step: 0.05)
                            .accessibilityLabel("背景透明度")
                            .frame(width: 190)
                        Text(preferences.panelAppearance.transparency.formatted(.percent))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                LabeledContent("自定义底色") {
                    HStack(spacing: 8) {
                        ColorPicker("背景底色", selection: Binding(
                            get: { Color(nsColor: preferences.panelAppearance.color ?? currentTheme.panelTintColor) },
                            set: { preferences.panelAppearance.color = NSColor($0) }
                        ), supportsOpacity: false)
                        .labelsHidden()
                        Button("跟随主题") { preferences.panelAppearance.color = nil }
                            .disabled(preferences.panelAppearance.color == nil)
                        Button("恢复主题默认") { preferences.panelAppearance.reset() }
                            .disabled(!preferences.panelAppearance.hasCustomOverrides)
                            .help("恢复当前主题的默认底色和透明度")
                    }
                }

                Text("当系统开启「降低透明度」或「增强对比度」时，面板会自动切换为高对比表面。也可以在面板右上角「⋯ → 主题风格」中快速切换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var privacyPane: some View {
        Form {
            Section("历史保留") {
                Stepper(value: $settings.maxHistoryItems, in: 1_000...200_000, step: 1_000) {
                    Text("历史上限：\(settings.maxHistoryItems) 条")
                        .monospacedDigit()
                }
                Picker("保留时长", selection: $settings.retentionDays) {
                    Text("永久").tag(0)
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                    Text("90 天").tag(90)
                    Text("1 年").tag(365)
                }
                Toggle("自动保存剪贴板内容", isOn: Binding(
                    get: { !recording.isPaused },
                    set: { recording.setPaused(!$0) }
                ))
            }

            Section("隐私保护") {
                Toggle("忽略机密内容（密码管理器、标记为机密的数据）", isOn: $settings.ignoreConfidential)
                Toggle("忽略临时内容（其他应用自动生成的数据）", isOn: $settings.ignoreTransient)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Toggle("自动获取链接网站图标", isOn: $preferences.fetchLinkFavicons)
                        Spacer()
                        Button("清除图标缓存") { settings.clearFaviconCache() }
                            .controlSize(.small)
                    }
                    Text("仅使用链接域名（不含路径与参数）解析网站图标并缓存到本地，自动跳过本机与内网地址。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("忽略的应用")
                        Spacer()
                        Button("添加应用…") { settings.pickExcludedApps() }
                    }

                    if settings.excludedApps.isEmpty {
                        Text("暂未添加自定义忽略应用（系统常见密码管理器已默认忽略）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(settings.excludedApps) { app in
                                HStack(spacing: 8) {
                                    if let icon = app.icon {
                                        Image(nsImage: icon)
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 18, height: 18)
                                    } else {
                                        Image(systemName: "app.dashed")
                                            .font(.system(size: 14))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 18, height: 18)
                                    }
                                    Text(app.displayName)
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        settings.removeExcludedApp(bundleID: app.bundleID)
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("从忽略列表移除「\(app.displayName)」")
                                    .accessibilityLabel("移除忽略的应用 \(app.displayName)")
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                Button("清空全部历史…", role: .destructive) { settings.showClearConfirmation = true }
            }
        }
    }

    private var collectionsPane: some View {
        let allBoards = settings.pinboards
        let orderedBoards = pinboardReorder.orderedCollections(from: allBoards)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("新建收藏夹").font(.headline)
                HStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    TextField("输入收藏夹名称", text: $settings.newPinboardName)
                        .textFieldStyle(.plain)
                        .onSubmit { settings.createPinboard() }
                    Button("新建") { settings.createPinboard() }
                        .buttonStyle(.borderedProminent)
                        .disabled(settings.newPinboardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 14)
                .frame(height: 52)
                .background(.quinary, in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(20)

            if allBoards.isEmpty {
                ContentUnavailableView(
                    "还没有收藏夹", systemImage: "folder.badge.plus",
                    description: Text("在上方输入名称，或右键点击面板中的卡片。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("我的收藏夹").font(.headline)
                        VStack(spacing: 0) {
                            ForEach(orderedBoards) { board in
                                pinboardRow(board, allBoards: allBoards, isLast: board.id == orderedBoards.last?.id)
                            }
                        }
                        .animation(accessibility.reduceMotion ? nil : .snappy(duration: 0.2), value: pinboardReorder.displayOrder)
                        .animation(accessibility.reduceMotion ? nil : .snappy(duration: 0.16), value: pinboardReorder.draggingID)
                        .background(.quinary, in: RoundedRectangle(cornerRadius: 12))
                        Text(allBoards.count > 1 ? "拖动左侧手柄调整顺序，点按名称可重命名。" : "点按名称可重命名。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 2)

                        Text("面板预览")
                            .font(.headline)
                            .padding(.top, 20)
                        collectionPreview(orderedBoards)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .onChange(of: focusedBoard) { previous, _ in
            guard let previous else { return }
            settings.commitRename(id: previous)
            if settings.editingPinboardID == previous { settings.editingPinboardID = nil }
        }
        .onDisappear { settings.editingPinboardID = nil }
    }

    private func collectionPreview(_ boards: [CollectionDTO]) -> some View {
        let tabs = HStack(spacing: 18) {
            Label("剪贴板", systemImage: "clock.arrow.circlepath")
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(.quaternary, in: Capsule())
            ForEach(boards) { board in
                HStack(spacing: 6) {
                    Circle()
                        .fill(CollectionsController.dotColor(for: board, in: settings.pinboards))
                        .frame(width: 8, height: 8)
                    Text(settings.pinboardDrafts[board.id] ?? board.name)
                        .lineLimit(1)
                        .frame(maxWidth: 126)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .font(.callout.weight(.medium))
        return VStack(spacing: 16) {
            ViewThatFits(in: .horizontal) {
                tabs.fixedSize()
                ScrollView(.horizontal) { tabs }
            }
            miniatureCards
                .frame(height: 70)
                .accessibilityHidden(true)
        }
        .padding(16)
        .background(Color(nsColor: preferences.panelAppearance.tint), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator, lineWidth: 0.5))
    }

    private func pinboardRow(_ board: CollectionDTO, allBoards: [CollectionDTO], isLast: Bool) -> some View {
        let isDragging = pinboardReorder.draggingID == board.id
        let persistedIndex = allBoards.firstIndex(where: { $0.id == board.id }) ?? 0
        let dotColor = CollectionsController.dotColor(for: board, in: allBoards)
        let canReorder = allBoards.count > 1
        let dragHandle = ReorderDragOverlay(
            axis: .vertical,
            isReorderEnabled: canReorder,
            hoverCursor: .openHand,
            toolTip: canReorder ? "上下拖动调整顺序" : board.name,
            onDragChanged: { delta in
                pinboardReorder.updateDrag(
                    id: board.id,
                    translation: delta,
                    currentIDs: settings.pinboards.map(\.id)
                )
            },
            onDragEnded: {
                pinboardReorder.endDrag { orderedIDs in
                    settings.reorderPinboards(orderedIDs: orderedIDs)
                }
            },
            onDragCancelled: {
                pinboardReorder.cancelDrag()
            }
        )
        return HStack(spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .opacity(canReorder ? 1 : 0)
                Image(systemName: "folder.fill")
                    .font(.system(size: 21))
                    .foregroundStyle(dotColor.gradient)
            }
            .frame(height: 36)
            .contentShape(Rectangle())
            .overlay(dragHandle)
            .accessibilityLabel("拖动调整「\(board.name)」顺序")

            if settings.editingPinboardID == board.id {
                TextField("名称", text: Binding(
                    get: { settings.pinboardDrafts[board.id] ?? board.name },
                    set: { settings.pinboardDrafts[board.id] = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .focused($focusedBoard, equals: board.id)
                .onAppear { focusedBoard = board.id }
                .onSubmit { focusedBoard = nil }
                .onExitCommand {
                    settings.pinboardDrafts[board.id] = board.name
                    focusedBoard = nil
                }
            } else {
                Button {
                    settings.editingPinboardID = board.id
                } label: {
                    Text(board.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("重命名「\(board.name)」")
                .accessibilityLabel("重命名「\(board.name)」")
            }

            Text("\(board.itemCount) 项")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
                .frame(minWidth: 48, minHeight: 28, alignment: .trailing)
                .contentShape(Rectangle())
                .overlay(dragHandle)

            Menu {
                pinboardActions(board, index: persistedIndex)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28, height: 28)
            .help("更多操作")
            .accessibilityLabel("「\(board.name)」的更多操作")
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(
            AxisSizeReporter(axis: .vertical) { height in
                pinboardReorder.updateSize(height, for: board.id)
            }
        )
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isDragging ? Color(nsColor: .controlBackgroundColor) : .clear)
                .shadow(color: Color.black.opacity(isDragging ? 0.16 : 0), radius: isDragging ? 6 : 0, y: isDragging ? 2 : 0)
        )
        .overlay(alignment: .bottom) {
            if !isLast && !isDragging {
                Divider().padding(.leading, 80)
            }
        }
        .offset(y: isDragging ? pinboardReorder.dragOffset : 0)
        .transaction { transaction in
            if isDragging { transaction.animation = nil }
        }
        .zIndex(isDragging ? 10 : 0)
        .contextMenu { pinboardActions(board, index: persistedIndex) }
        .accessibilityAction(named: "上移") {
            settings.movePinboard(id: board.id, by: -1)
        }
        .accessibilityAction(named: "下移") {
            settings.movePinboard(id: board.id, by: 1)
        }
    }

    @ViewBuilder
    private func pinboardActions(_ board: CollectionDTO, index: Int) -> some View {
        Button("重命名") { settings.editingPinboardID = board.id }
        if settings.pinboards.count > 1 {
            Button("上移") { settings.movePinboard(id: board.id, by: -1) }
                .disabled(index == 0)
            Button("下移") { settings.movePinboard(id: board.id, by: 1) }
                .disabled(index == settings.pinboards.count - 1)
        }
        Divider()
        Button("删除收藏夹…", role: .destructive) {
            settings.pendingDeletePinboard = board
        }
    }

    private var permissionsPane: some View {
        let granted = settings.isAccessibilityGranted
        return VStack(spacing: 24) {
            VStack(spacing: 12) {
                Image(systemName: granted ? "checkmark.shield.fill" : "lock.shield.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(granted ? Color.green : Color.accentColor)
                    .accessibilityHidden(true)
                Text(granted ? "辅助功能已授权" : "辅助功能未授权")
                    .font(.title2.bold())
                Text(granted
                    ? "在面板中按回车即可粘贴到原来的窗口。\n使用粘贴队列时，每按一次 ⌘V 就会粘贴下一项。"
                    : "授权后，ClipDeck 可以模拟 ⌘V 自动粘贴。\n未授权时仍可复制记录，再按 ⌘V 手动粘贴。")
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .foregroundStyle(.secondary)
            }
            if !granted {
                Button("去授权") { settings.requestAccessibilityPermission() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityHint("打开系统设置中的辅助功能权限列表")
                if let appURL = settings.draggableAppBundleURL {
                    Divider()
                    HStack(spacing: 14) {
                        DraggableAppBundleView(
                            appURL: appURL,
                            onDragStarted: { settings.prepareAccessibilityDrag() },
                            onDragEnded: { settings.beginAccessibilityGrantWatch() }
                        )
                        .frame(width: 176, height: 54)

                        Text("如果列表里没有 ClipDeck，请将左侧图标拖入列表并打开开关。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .frame(maxWidth: 410)
    }

    private var updatesPane: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 80, height: 80)
                        .accessibilityHidden(true)

                    VStack(spacing: 4) {
                        Text("ClipDeck")
                            .font(.title2.bold())
                        Text(currentVersionLabel)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Button("检查更新") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .disabled(updater.isBusy)
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)

                updateStatusContent
            }

            Section("更新偏好") {
                Toggle("自动检查更新", isOn: $updater.automaticallyChecksForUpdates)

                Picker("检查频率", selection: $updater.checkInterval) {
                    ForEach(UpdateCheckInterval.allCases) { interval in
                        Text(interval.displayName).tag(interval)
                    }
                }
                .disabled(!updater.automaticallyChecksForUpdates)

                Toggle("接收预发布版本（RC / Beta）", isOn: $updater.includePrereleases)

                LabeledContent("发布仓库") {
                    Button {
                        updater.openReleasePage()
                    } label: {
                        HStack(spacing: 4) {
                            Text(updater.repository)
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.link)
                    .help("在浏览器中打开 GitHub Releases 页面")
                }

                Text("版本信息与安装包均来自 GitHub Releases，自动更新前会校验 SHA-256 摘要；ClipDeck 不会上传任何剪贴板内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var currentVersionLabel: String {
        var text = "当前版本 v\(updater.currentVersion.description)"
        if let build = updater.buildNumber, build != "1" {
            text += " (\(build))"
        }
        return text
    }

    private var formattedLastChecked: String {
        guard let date = updater.lastCheckedAt else { return "尚未检查" }
        return date.formatted(.relative(presentation: .named))
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useKB]
        formatter.countStyle = .file
        return formatter
    }()

    @ViewBuilder
    private var updateStatusContent: some View {
        switch updater.state {
        case .idle:
            HStack {
                Text("上次检查：\(formattedLastChecked)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }

        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在从 GitHub 检查新版本…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .upToDate(let hasOnlyPrereleases):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("当前已是最新版本")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text("上次检查：\(formattedLastChecked)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if hasOnlyPrereleases {
                    Text("仓库目前仅有预发布版本，如需尝鲜可开启下方「接收预发布版本」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case .available(let release):
            let eligibility = updater.installEligibility
            let canInAppInstall = release.supportsInAppInstall && eligibility.allowed
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text("发现新版本 \(release.tagName)")
                        .font(.callout.weight(.semibold))
                    if release.isPrerelease {
                        Text("预发布")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    if let date = release.publishedAt {
                        Text(date.formatted(date: .abbreviated, time: .omitted))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !release.notes.isEmpty {
                    ScrollView {
                        Text(release.notes)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 96)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(accessibility.increaseContrast ? 0.08 : 0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(accessibility.increaseContrast ? 0.24 : 0.10), lineWidth: 0.5)
                    )
                }

                HStack(spacing: 8) {
                    if canInAppInstall {
                        Button("下载并更新") {
                            updater.downloadUpdate(release)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("在 GitHub 查看") {
                            updater.openReleasePage(release)
                        }
                    } else {
                        Button(release.dmgAsset != nil ? "下载 DMG 安装包" : "前往 GitHub 下载") {
                            updater.openDMGDownload(release)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("在 GitHub 查看") {
                            updater.openReleasePage(release)
                        }
                    }
                    Spacer()
                }

                if !eligibility.allowed, let reason = eligibility.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case .downloading(let release, let bytesWritten, let totalBytes):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("正在下载 \(release.tagName)…")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text(downloadProgressText(written: bytesWritten, total: totalBytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if totalBytes > 0 {
                    ProgressView(value: Double(bytesWritten), total: Double(totalBytes))
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                HStack {
                    Spacer()
                    Button("取消") {
                        updater.cancelDownload()
                    }
                }
            }

        case .verifying(let release):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在校验 \(release.tagName) 完整性（SHA-256 与签名）…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .readyToInstall(let release, _, _):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("新版本 \(release.tagName) 已校验通过并准备就绪")
                        .font(.callout.weight(.semibold))
                }
                Text("重启 ClipDeck 完成替换安装，所有剪贴板历史、收藏夹与设置都会保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("重启并安装") {
                        updater.installPreparedUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("稍后") {
                        updater.dismissPreparedUpdate()
                    }
                    Spacer()
                }
            }

        case .installing(let release):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在安装 \(release.tagName) 并重启…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .failed(let message, let release):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("重试") {
                        if let release, release.supportsInAppInstall, updater.installEligibility.allowed {
                            updater.downloadUpdate(release)
                        } else {
                            updater.checkForUpdates(userInitiated: true)
                        }
                    }
                    Button("在 GitHub 查看") {
                        updater.openReleasePage(release)
                    }
                    Spacer()
                }
            }
        }
    }

    private func downloadProgressText(written: Int64, total: Int64) -> String {
        let writtenStr = Self.byteFormatter.string(fromByteCount: written)
        guard total > 0 else { return writtenStr }
        let totalStr = Self.byteFormatter.string(fromByteCount: total)
        let percent = Int((Double(written) / Double(total) * 100).rounded())
        return "\(writtenStr) / \(totalStr) (\(min(max(percent, 0), 100))%)"
    }
}

/// Interactive miniature preview card for choosing a visual theme in Settings → 外观.
private struct ThemeGalleryTile: View {
    let style: PanelThemeStyle
    let previewMode: ThemeAppearanceMode
    let isSelected: Bool
    let increaseContrast: Bool
    let onSelect: () -> Void

    private func dynamicOrFixed(light: NSColor, dark: NSColor) -> Color {
        switch previewMode {
        case .light: return Color(nsColor: light)
        case .dark: return Color(nsColor: dark)
        case .system: return Color(nsColor: .clipDynamic(light: light, dark: dark))
        }
    }

    private func themedColor(_ color: NSColor) -> Color {
        switch previewMode {
        case .system:
            return Color(nsColor: color)
        case .light, .dark:
            var resolved = color
            let appearance = NSAppearance(named: previewMode == .dark ? .darkAqua : .aqua)
            appearance?.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB) ?? color
            }
            return Color(nsColor: resolved)
        }
    }

    var body: some View {
        let accent = themedColor(style.selectionAccentNSColor)
        return Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                miniatureShelf(accent: accent)

                HStack(spacing: 4) {
                    Text(style.displayName)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .padding(.horizontal, 2)

                Text(style.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 2)
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? Color.accentColor
                            : Color.primary.opacity(increaseContrast ? 0.28 : 0.10),
                        lineWidth: isSelected ? 2 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(style.displayName)，\(style.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func miniatureShelf(accent: Color) -> some View {
        let shelfColor = themedColor(style.panelTintColor)
        let border = dynamicOrFixed(
            light: style.panelBorderColor(dark: false, increaseContrast: increaseContrast),
            dark: style.panelBorderColor(dark: true, increaseContrast: increaseContrast)
        )
        let pillFill = dynamicOrFixed(
            light: style.activePillBackground(dark: false, increaseContrast: increaseContrast),
            dark: style.activePillBackground(dark: true, increaseContrast: increaseContrast)
        )
        let previewHues: (CGFloat, CGFloat) = {
            switch style {
            case .paste: return (2.0 / 12.0, 7.0 / 12.0)       // Sunny Gold + Paste Blue
            case .liquidGlass: return (6.0 / 12.0, 9.0 / 12.0) // Ocean Cyan + Vivid Violet
            case .minimal: return (4.0 / 12.0, 0.0 / 12.0)     // Emerald + Coral Red
            case .paper: return (2.0 / 12.0, 7.0 / 12.0)       // Warm Ochre + Denim Blue
            case .midnight: return (9.0 / 12.0, 6.0 / 12.0)    // Ultraviolet + Sky Pulse
            }
        }()
        let cardAHeader = Color(nsColor: style.headerNSColor(forHue: previewHues.0, increaseContrast: increaseContrast))
        let cardBHeader = Color(nsColor: style.headerNSColor(forHue: previewHues.1, increaseContrast: increaseContrast))
        let glassStart = dynamicOrFixed(
            light: NSColor(srgbRed: 0.80, green: 0.88, blue: 0.98, alpha: 1),
            dark: NSColor(srgbRed: 0.24, green: 0.30, blue: 0.48, alpha: 1)
        )
        let glassEnd = dynamicOrFixed(
            light: NSColor(srgbRed: 0.94, green: 0.89, blue: 0.96, alpha: 1),
            dark: NSColor(srgbRed: 0.14, green: 0.18, blue: 0.28, alpha: 1)
        )
        return ZStack {
            if style == .liquidGlass {
                LinearGradient(colors: [glassStart, glassEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            shelfColor.opacity(style == .liquidGlass ? 0.64 : 1.0)

            VStack(spacing: 6) {
                // Miniature toolbar strip
                HStack(spacing: 4) {
                    Spacer()
                    Capsule()
                        .fill(pillFill)
                        .frame(width: 24, height: 7)
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 4, height: 4)
                    Circle()
                        .fill(Color.pink)
                        .frame(width: 4, height: 4)
                    Spacer()
                }
                .padding(.top, 6)

                // Two miniature cards
                HStack(spacing: 7) {
                    miniatureCard(headerColor: cardAHeader, selected: true, accent: accent)
                    miniatureCard(headerColor: cardBHeader, selected: false, accent: accent)
                }
                .padding(.horizontal, 7)
                .padding(.bottom, 7)
            }
        }
        .frame(height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(border, lineWidth: 0.75)
        )
    }

    private func miniatureCard(headerColor: Color, selected: Bool, accent: Color) -> some View {
        let cardFill = dynamicOrFixed(
            light: style.cardFillNSColor(dark: false, reduceTransparency: style != .liquidGlass),
            dark: style.cardFillNSColor(dark: true, reduceTransparency: style != .liquidGlass)
        )
        let cardBorder = themedColor(style.cardBorderNSColor(increaseContrast: increaseContrast))
        let lineColor = themedColor(style.primaryTextNSColor)
        let corner: CGFloat = style == .liquidGlass ? 7 : (style == .minimal ? 4.5 : 5.5)

        return ZStack(alignment: .topTrailing) {
            cardFill

            VStack(alignment: .leading, spacing: 0) {
                switch style.headerStyle {
                case .pasteFloating, .editorialBand, .midnightGradient:
                    headerColor
                        .frame(height: 15)
                        .overlay(alignment: .bottom) {
                            if style == .midnight {
                                Rectangle().fill(Color.white.opacity(0.35)).frame(height: 0.75)
                            }
                        }
                case .frostedTint:
                    headerColor.opacity(0.24)
                        .frame(height: 14)
                        .overlay(alignment: .leading) {
                            Circle().fill(headerColor).frame(width: 4, height: 4).padding(.leading, 5)
                        }
                case .minimalAccentBar:
                    VStack(spacing: 0) {
                        headerColor.frame(height: 2.5)
                        HStack {
                            RoundedRectangle(cornerRadius: 1).fill(lineColor.opacity(0.65)).frame(width: 16, height: 2.5)
                            Spacer()
                            Circle().fill(headerColor.opacity(0.85)).frame(width: 6, height: 6)
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 10)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(lineColor.opacity(0.55))
                        .frame(width: 32, height: 2.5)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(lineColor.opacity(0.28))
                        .frame(width: 24, height: 2.5)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(lineColor.opacity(0.20))
                        .frame(width: 28, height: 2.5)
                }
                .padding(.horizontal, 5)
                .padding(.top, style.headerStyle == .pasteFloating ? 6 : 5)
                Spacer(minLength: 0)
            }

            if style.headerStyle == .pasteFloating || style.headerStyle == .midnightGradient {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
                    .overlay(
                        Circle().fill(headerColor).frame(width: 6, height: 6)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                    .padding(.top, 8)
                    .padding(.trailing, 3.5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
        .overlay {
            if selected {
                let ringShape = RoundedRectangle(cornerRadius: corner + 1.5, style: .continuous)
                Group {
                    if style == .midnight {
                        ringShape.strokeBorder(
                            LinearGradient(
                                colors: [accent, themedColor(NSColor(srgbRed: 0.22, green: 0.78, blue: 0.98, alpha: 1))],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                    } else {
                        ringShape.strokeBorder(accent, lineWidth: 1.5)
                    }
                }
                .padding(-2)
            }
        }
    }
}
