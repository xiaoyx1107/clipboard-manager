import AppCore
import AppKit
import SwiftUI

/// Settings: general, history/privacy, pinboards, permissions.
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
        Form {
            Section("通用") {
                Toggle("登录时启动", isOn: $settings.launchAtLogin)
                LabeledContent("唤起快捷键") {
                    HStack {
                        Text(settings.hotkeyLabel)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                            .font(.system(.body, design: .monospaced))
                        Button("录制…") { settings.recordHotkey() }
                        Button("恢复默认") { settings.resetHotkey() }
                    }
                }
                LabeledContent("面板高度") {
                    HStack {
                        Slider(value: $settings.panelHeightPercent, in: 25...100, step: 5)
                            .frame(width: 200)
                        Text(Int(settings.panelHeightPercent) == 100 ? "全屏" : "\(Int(settings.panelHeightPercent))% 屏幕高度")
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                    }
                }
                Stepper("卡片正文字号 \(preferences.cardPreviewFontSize) pt",
                        value: $preferences.cardPreviewFontSize, in: PanelPreferences.cardPreviewFontSizes)
                LabeledContent("背景底色") {
                    HStack {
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
                    HStack {
                        Slider(value: $preferences.panelAppearance.transparency,
                               in: PanelAppearance.transparencyRange, step: 0.05)
                            .accessibilityLabel("背景透明度")
                            .frame(width: 200)
                        Text(preferences.panelAppearance.transparency.formatted(.percent))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }

            Section("历史") {
                Stepper(value: $settings.maxHistoryItems, in: 1_000...200_000, step: 1_000) {
                    Text("历史上限：\(settings.maxHistoryItems) 条")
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

            Section("隐私") {
                Toggle("忽略机密内容（密码管理器、标记为机密的数据）", isOn: $settings.ignoreConfidential)
                Toggle("忽略临时内容（其他应用自动生成的数据）", isOn: $settings.ignoreTransient)
                LabeledContent("忽略的应用") {
                    HStack {
                        TextField("bundle id，逗号分隔", text: $settings.excludedBundleIDs)
                            .frame(width: 200)
                        Button("选择应用…") { settings.pickExcludedApps() }
                    }
                }
                Text("改动忽略列表后立即生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("清空全部历史…", role: .destructive) { settings.showClearConfirmation = true }
            }

            Section("收藏夹") {
                ForEach(settings.pinboards) { board in
                    HStack {
                        Image(systemName: "pin.square")
                            .foregroundStyle(.secondary)
                        TextField("名称", text: Binding(
                            get: { settings.pinboardDrafts[board.id] ?? board.name },
                            set: { settings.pinboardDrafts[board.id] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { settings.commitRename(id: board.id) }
                        if settings.hasPendingRename(for: board) {
                            Button("保存") { settings.commitRename(id: board.id) }
                        }
                        Text("\(board.itemCount) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 50, alignment: .trailing)
                        Button(role: .destructive) {
                            settings.deletePinboard(id: board.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .help("删除收藏夹（历史项保留）")
                    }
                }
                HStack {
                    TextField("新建收藏夹名称", text: $settings.newPinboardName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { settings.createPinboard() }
                    Button("新建") { settings.createPinboard() }
                    Button("刷新") { settings.refreshPinboards() }
                }
            }

            Section("权限") {
                LabeledContent("辅助功能（模拟粘贴）") {
                    if settings.isAccessibilityGranted {
                        Label("已授权", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("去授权") { settings.requestAccessibilityPermission() }
                    }
                }
                Text("未授权时自动降级为「仅复制」，可手动 ⌘V 粘贴。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 620)
        .confirmationDialog("确定清空全部剪贴板历史？此操作不可撤销。",
                            isPresented: $settings.showClearConfirmation, titleVisibility: .visible) {
            Button("清空历史", role: .destructive) {
                Task { await settings.environment.retention.clearAll() }
            }
            Button("取消", role: .cancel) {}
        }
    }
}
