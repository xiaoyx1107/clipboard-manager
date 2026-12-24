import AppCore
import AppKit
import AppStorage
import AppUI
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var environment: AppEnvironment?
    private(set) var viewModel: HistoryViewModel?
    private var settingsViewModel: SettingsViewModel?
    private var panelController: PanelController?
    private var editor: ItemEditorController?
    private let hotkeyManager = HotkeyManager()
    private var statusItem: NSStatusItem?
    private var settingsWindowController: SettingsWindowController?
    private var showPanelMenuItem: NSMenuItem?
    private var pauseMenuItem: NSMenuItem?
    private var pasteStackMenuItem: NSMenuItem?
    private var updateMenuItem: NSMenuItem?
    private var recordingSubscription: AnyCancellable?
    private var stackSubscription: AnyCancellable?
    private var updateSubscription: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let store = try ClipStore()
            let env = AppEnvironment(store: store)
            self.environment = env
            let viewModel = HistoryViewModel(environment: env)
            self.viewModel = viewModel
            settingsViewModel = SettingsViewModel(environment: env)
            let panel = PanelController(viewModel: viewModel)
            panelController = panel
            let itemEditor = ItemEditorController(viewModel: viewModel, panelController: panel)
            panel.itemPopover = itemEditor
            editor = itemEditor
            env.monitor.start()
            env.retention.applyNow()
            env.retention.startPeriodic()
            env.updater.startPeriodicChecks()

            Task {
                if await store.repairSearchIndex(), !viewModel.query.isEmpty {
                    viewModel.refresh()
                }
            }

            viewModel.previewHandler = { [weak self] item in self?.editor?.togglePreview(item: item) }
            viewModel.editHandler = { [weak self] item in self?.openEditor(for: item) }
            viewModel.openSettingsHandler = { [weak self] in self?.openSettings() }
            viewModel.openUpdatesHandler = { [weak self] in self?.openUpdates() }
            recordingSubscription = env.recording.$isPaused.sink { [weak self] paused in
                self?.updatePauseMenu(paused)
            }
            stackSubscription = env.stack.$items.sink { [weak self] items in
                self?.updateStackIntegration(count: items.count)
            }
            updateSubscription = env.updater.$state.sink { [weak self] _ in
                self?.refreshUpdateMenu()
            }
            settingsViewModel?.onHotkeyChanged = { [weak self] hotkey in
                self?.registerHotkey(hotkey)
                self?.updateStatusMenu()
                self?.updateStackIntegration(count: env.stack.items.count)
            }
            settingsViewModel?.onPanelHeightChanged = { [weak self] in
                self?.panelController?.repositionIfVisible()
            }
            settingsViewModel?.onFaviconCacheCleared = { [weak self] in
                self?.viewModel?.media.clearFavicons()
            }

            registerHotkey(HotkeyManager.Hotkey.load())
            setupStatusItem()
            updateStatusMenu()
            updateStackIntegration(count: env.stack.items.count)
            refreshUpdateMenu()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "ClipDeck 无法初始化存储"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private func registerHotkey(_ hotkey: HotkeyManager.Hotkey) {
        hotkeyManager.register(hotkey: hotkey) { [weak self] in self?.togglePanel() }
    }

    // MARK: - Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.toolTip = "ClipDeck"
        statusItem = item
        item.menu = makeMenu()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let show = NSMenuItem(title: "显示剪贴板面板", action: #selector(togglePanel), keyEquivalent: "")
        showPanelMenuItem = show

        let pasteNext = NSMenuItem(title: "粘贴队列下一项", action: #selector(pasteNextFromStack), keyEquivalent: "v")
        pasteNext.keyEquivalentModifierMask = [.control, .shift]
        pasteNext.isHidden = true
        pasteStackMenuItem = pasteNext

        let newItem = NSMenuItem(title: "新建文本项…", action: #selector(newTextItem), keyEquivalent: "n")
        newItem.keyEquivalentModifierMask = [.command]

        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.keyEquivalentModifierMask = [.command]

        let checkUpdates = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
        updateMenuItem = checkUpdates

        let pause = NSMenuItem(title: "暂停记录", action: #selector(toggleRecording), keyEquivalent: "m")
        pause.keyEquivalentModifierMask = [.shift, .command]
        pauseMenuItem = pause

        let quit = NSMenuItem(title: "退出 ClipDeck", action: #selector(quit), keyEquivalent: "q")
        quit.keyEquivalentModifierMask = [.command]

        menu.items = [
            show,
            pasteNext,
            newItem,
            settings,
            checkUpdates,
            .separator(),
            pause,
            .separator(),
            quit,
        ]
        for menuItem in menu.items { menuItem.target = self }
        updatePauseMenu(environment?.recording.isPaused ?? false)
        return menu
    }

    private func updateStackIntegration(count: Int) {
        if count > 0 {
            pasteStackMenuItem?.title = "粘贴队列下一项（剩余 \(count) 项）"
            pasteStackMenuItem?.isHidden = false
            hotkeyManager.setStackAction { [weak self] in self?.pasteNextFromStack() }
        } else {
            pasteStackMenuItem?.isHidden = true
            hotkeyManager.setStackAction(nil)
        }
    }

    private func updateStatusMenu() {
        let hotkey = HotkeyManager.Hotkey.load()
        if let equiv = hotkey.menuKeyEquivalent {
            showPanelMenuItem?.title = "显示剪贴板面板"
            showPanelMenuItem?.keyEquivalent = equiv.key
            showPanelMenuItem?.keyEquivalentModifierMask = equiv.modifiers
        } else {
            showPanelMenuItem?.title = "显示剪贴板面板 (\(hotkey.label))"
            showPanelMenuItem?.keyEquivalent = ""
            showPanelMenuItem?.keyEquivalentModifierMask = []
        }
    }

    private func updatePauseMenu(_ paused: Bool) {
        // Use a toggled verb label without combining it with a checkmark (`menus.md › Toggled items`).
        pauseMenuItem?.title = paused ? "恢复记录" : "暂停记录"
        pauseMenuItem?.state = .off
        statusItem?.button?.image = paused ? MenuBarIcon.paused : MenuBarIcon.recording
    }

    private func refreshUpdateMenu() {
        if let update = environment?.updater.availableUpdate {
            updateMenuItem?.title = "有可用更新 (\(update.tagName))…"
        } else {
            updateMenuItem?.title = "检查更新…"
        }
    }

    // MARK: - Actions

    @objc func togglePanel() {
        panelController?.toggle()
    }

    @objc func pasteNextFromStack() {
        guard let env = environment else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let target = (frontmost?.bundleIdentifier != Bundle.main.bundleIdentifier ? frontmost : nil) ?? env.targetApp
        if panelController != nil {
            _ = env.pasteService.pasteNextFromStack(env.stack, into: target) { [weak self] in
                self?.panelController?.hide()
            }
        } else {
            _ = env.pasteService.pasteNextFromStack(env.stack, into: target)
        }
        viewModel?.refresh()
    }

    @objc func newTextItem() {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            environment?.targetApp = frontmost
        }
        viewModel?.requestNewTextItem()
    }

    private func openEditor(for item: ClipItemDTO?) {
        if viewModel?.isPanelVisible != true {
            panelController?.show()
        }
        editor?.show(item: item)
    }

    @objc func toggleRecording() {
        environment?.recording.toggle()
    }

    @objc func openSettings() {
        presentSettings(tab: nil)
    }

    private func openUpdates() {
        presentSettings(tab: .updates)
    }

    @objc func checkForUpdates() {
        presentSettings(tab: .updates)
        guard let updater = environment?.updater else { return }
        switch updater.state {
        case .idle, .upToDate, .failed:
            updater.checkForUpdates(userInitiated: true)
        default:
            break
        }
    }

    private func presentSettings(tab: SettingsTab?) {
        guard let settingsViewModel else { return }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settingsViewModel)
        }
        settingsWindowController?.present(tab: tab)
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        environment?.updater.cleanupOnTerminate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { panelController?.show() }
        return true
    }
}
