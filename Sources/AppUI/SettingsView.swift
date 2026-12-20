import AppCore
import AppKit
import AppStorage
import SwiftUI

/// Native macOS preference window with a non-customizable toolbar, dimmed minimize/zoom
/// controls, dynamic pane title, and persisted active tab (`settings.md › Desktop (macOS)`).
@MainActor
public final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    private static let paneWidth: CGFloat = 520
    private let settings: SettingsViewModel
    private let toolbar = NSToolbar(identifier: "ClipDeckSettingsToolbar")

    public init(settings: SettingsViewModel) {
        self.settings = settings
        let initialTab = settings.selectedTab
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.paneWidth, height: initialTab.preferredHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = initialTab.title
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        window.contentViewController = NSHostingController(rootView: SettingsView(settings: settings))
        super.init(window: window)

        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconAndLabel
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(initialTab.rawValue)
        window.toolbar = toolbar
        window.delegate = self
        window.center()

        settings.onSelectedTabChanged = { [weak self] tab in
            self?.syncWindow(to: tab, animated: true)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public func present() {
        settings.refreshAccessibilityStatus()
        settings.refreshPinboards()
        syncWindow(to: settings.selectedTab, animated: false)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func syncWindow(to tab: SettingsTab, animated: Bool) {
        guard let window else { return }
        window.title = tab.title
        let targetID = NSToolbarItem.Identifier(tab.rawValue)
        if toolbar.selectedItemIdentifier != targetID {
            toolbar.selectedItemIdentifier = targetID
        }
        let contentSize = NSSize(width: Self.paneWidth, height: tab.preferredHeight)
        var targetFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        targetFrame.origin.x = window.frame.origin.x
        targetFrame.origin.y = window.frame.maxY - targetFrame.height
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(targetFrame, display: true, animate: shouldAnimate)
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
        settings.commitAllPendingRenames()
    }
}

/// Tabbed macOS settings content matching the active preference toolbar pane.
public struct SettingsView: View {
    @ObservedObject var settings: SettingsViewModel
    @ObservedObject private var preferences: PanelPreferences
    @ObservedObject private var recording: RecordingState

    public init(settings: SettingsViewModel) {
        self.settings = settings
        preferences = settings.environment.preferences
        recording = settings.environment.recording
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
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: settings.selectedTab.preferredHeight)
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
            Section {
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

                LabeledContent("面板高度") {
                    HStack(spacing: 10) {
                        Slider(value: $settings.panelHeightPercent, in: 25...100, step: 5)
                            .accessibilityLabel("面板高度")
                            .frame(width: 190)
                        Text(Int(settings.panelHeightPercent) == 100 ? "全屏" : "\(Int(settings.panelHeightPercent))% 屏幕高度")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 100, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var appearancePane: some View {
        Form {
            Section {
                Stepper(
                    value: $preferences.cardPreviewFontSize,
                    in: PanelPreferences.cardPreviewFontSizes
                ) {
                    Text("卡片正文字号 \(preferences.cardPreviewFontSize) pt")
                        .monospacedDigit()
                }

                LabeledContent("背景底色") {
                    HStack(spacing: 8) {
                        ColorPicker("背景底色", selection: Binding(
                            get: { Color(nsColor: preferences.panelAppearance.color ?? PanelAppearance.systemTint) },
                            set: { preferences.panelAppearance.color = NSColor($0) }
                        ), supportsOpacity: false)
                        .labelsHidden()
                        Button("跟随系统") { preferences.panelAppearance.color = nil }
                            .disabled(preferences.panelAppearance.color == nil)
                        Button("恢复默认") { preferences.panelAppearance.reset() }
                            .help("恢复系统底色和默认透明度")
                    }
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

                Text("当系统开启「降低透明度」或「增强对比度」时，面板会自动切换为高对比不透明表面。")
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
        Form {
            Section {
                if settings.pinboards.isEmpty {
                    Text("还没有收藏夹。在下方输入名称创建，或在面板中右键卡片收藏。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(settings.pinboards) { board in
                        HStack(spacing: 8) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("名称", text: Binding(
                                get: { settings.pinboardDrafts[board.id] ?? board.name },
                                set: { settings.pinboardDrafts[board.id] = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { settings.commitRename(id: board.id) }
                            Text("\(board.itemCount) 项")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 48, alignment: .trailing)
                            Button(role: .destructive) {
                                settings.pendingDeletePinboard = board
                            } label: {
                                Image(systemName: "trash")
                            }
                            .help("删除收藏夹（历史项保留）")
                            .accessibilityLabel("删除收藏夹 \(board.name)")
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("新建收藏夹名称", text: $settings.newPinboardName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { settings.createPinboard() }
                    Button("新建") { settings.createPinboard() }
                        .disabled(settings.newPinboardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Text("按回车或关闭设置窗口时自动保存重命名。删除收藏夹不会删除其中的剪贴板历史。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var permissionsPane: some View {
        Form {
            Section {
                LabeledContent("辅助功能（模拟粘贴）") {
                    if settings.isAccessibilityGranted {
                        Label("已授权", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Button("去授权") { settings.requestAccessibilityPermission() }
                    }
                }
                Text("授权后，选择卡片可自动向目标应用注入 ⌘V，并在使用粘贴队列时自动推进下一项。未授权时自动降级为「仅复制」，可手动 ⌘V 粘贴。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !settings.isAccessibilityGranted {
                    Text("如果系统设置里 ClipDeck 已经是打开状态却仍显示未授权，说明那条记录属于旧版本（更新或重新安装后会失效）：请在列表中选中 ClipDeck，点「−」删除，再点「+」重新添加 /Applications/ClipDeck.app 并打开开关。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}
