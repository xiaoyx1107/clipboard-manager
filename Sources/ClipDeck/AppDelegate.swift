import AppCore
import AppKit
import AppStorage
import AppUI
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var viewModel: HistoryViewModel?
    private var settingsViewModel: SettingsViewModel?
    private var panelController: PanelController?
    private var editor: ItemEditorController?
    private let hotkeyManager = HotkeyManager()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var pauseMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let store = try ClipStore()
            let viewModel = HistoryViewModel(store: store)
            self.viewModel = viewModel
            settingsViewModel = SettingsViewModel(history: viewModel)
            panelController = PanelController(viewModel: viewModel)
            editor = ItemEditorController(viewModel: viewModel)
            viewModel.monitor.start()
            viewModel.applyHistoryCap()

            // Repair the FTS index shortly after launch if it drifted from CoreData.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                viewModel.store.rebuildSearchIndex()
            }

            viewModel.editHandler = { [weak self] item in self?.editor?.show(item: item) }
            viewModel.openSettingsHandler = { [weak self] in self?.openSettings() }
            viewModel.onRecordingChange = { [weak self] paused in self?.updatePauseMenu(paused) }
            settingsViewModel?.onHotkeyChanged = { [weak self] hotkey in
                self?.registerHotkey(hotkey)
                self?.updateStatusMenu()
            }

            registerHotkey(HotkeyManager.Hotkey.load())
            setupStatusItem()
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
        item.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle.angled",
                                     accessibilityDescription: "ClipDeck")
        item.button?.toolTip = "ClipDeck"
        item.menu = makeMenu()
        statusItem = item
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let show = NSMenuItem(title: "显示剪贴板面板", action: #selector(togglePanel), keyEquivalent: "")
        let pause = NSMenuItem(title: "暂停记录", action: #selector(toggleRecording), keyEquivalent: "")
        pauseMenuItem = pause
        menu.items = [
            show,
            NSMenuItem(title: "新建文本项…", action: #selector(newTextItem), keyEquivalent: ""),
            NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ","),
            .separator(),
            pause,
            .separator(),
            NSMenuItem(title: "退出 ClipDeck", action: #selector(quit), keyEquivalent: "q"),
        ]
        for menuItem in menu.items { menuItem.target = self }
        updatePauseMenu(viewModel?.recordingPaused ?? false)
        return menu
    }

    private func updateStatusMenu() {
        let hotkey = HotkeyManager.Hotkey.load()
        statusItem?.menu?.items.first?.title = "显示剪贴板面板 (\(hotkey.label))"
    }

    private func updatePauseMenu(_ paused: Bool) {
        pauseMenuItem?.title = paused ? "恢复记录" : "暂停记录"
        pauseMenuItem?.state = paused ? .on : .off
        statusItem?.button?.image = NSImage(
            systemSymbolName: paused ? "pause.circle" : "rectangle.on.rectangle.angled",
            accessibilityDescription: "ClipDeck"
        )
    }

    // MARK: - Actions

    @objc func togglePanel() {
        panelController?.toggle()
    }

    @objc func newTextItem() {
        viewModel?.targetApp = NSWorkspace.shared.frontmostApplication
        viewModel?.requestNewTextItem()
    }

    @objc func toggleRecording() {
        viewModel?.toggleRecording()
        settingsViewModel?.recordingPaused = viewModel?.recordingPaused ?? false
    }

    @objc func openSettings() {
        guard let settingsViewModel else { return }
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered, defer: false
            )
            window.title = "ClipDeck 设置"
            window.contentViewController = NSHostingController(rootView: SettingsView(settings: settingsViewModel))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsViewModel.refreshPinboards()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { panelController?.show() }
        return true
    }
}
