import AppCore
import AppKit
import AppStorage
import AppUI
import Carbon
import Foundation
import SQLite3

/// Runs with Command Line Tools, without an installed Xcode or access to the user's clipboard.
@main
@MainActor
struct HistoryChecks {
    static var failures = 0

    static func check(_ condition: Bool, _ label: String) {
        if !condition { failures += 1 }
        print(condition ? "PASS" : "FAIL", label)
    }

    static func main() async throws {
        try await runChecks()
        if failures > 0 { exit(1) }
    }

    static func runChecks() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ClipStore(directory: dir)
        func record(_ text: String, type: ClipContentType = .text) throws -> ClipItemDTO {
            try store.recordItem(.init(type: type, plainText: text, previewText: String(text.prefix(500))))
        }

        let a = try record("alpha")
        let b = try record("beta")
        let board = store.createCollection(name: "test")
        store.pin(itemID: a.id, to: board.id)
        let stack = StackEngine()
        stack.add([a, b])
        if let saved = store.updateText(id: a.id, text: "beta") {
            stack.replace(id: a.id, with: saved)
        }
        check(store.items(in: board.id).map(\.id) == [b.id] && stack.items.map(\.id) == [b.id],
              "merge preserves pins and queue order")
        check(try record("alpha").plainText == "alpha", "edit collision releases original hash")
        let path = "/tmp/clipdeck-test.txt"
        _ = try record(path)
        check(try record(path, type: .fileURL).type == .fileURL, "file and path text are distinct")

        let large = String(repeating: "hello ", count: 12_000) + "tailneedle"
        let old = try record(large)
        store.updateText(id: old.id, text: "short")
        let current = try record(large)
        store.delete(id: old.id)
        check(store.fullText(for: current) == large, "deleting edited item preserves large copy")
        check(store.search("tailneedle").first?.id == current.id, "index includes external text")

        let paths = (0..<1600).map { "/tmp/clipboard-manager/sample-file-list-\($0).jpg" }.joined(separator: "\n")
        let files = try store.recordItem(.init(type: .fileURL, plainText: paths, previewText: "1600 个文件"))
        check(store.fullText(for: files) == paths, "external file list round trip")

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = ClipboardMonitor(store: store, pasteboard: pasteboard)
        let paste = PasteService(store: store, monitor: monitor)
        let copied = paste.copy(files)
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        check(copied && urls?.map(\.path).joined(separator: "\n") == paths, "all file URLs reach the pasteboard in order")
        let missing = try record(large + " missing")
        if let path = missing.payloadPath { try FileManager.default.removeItem(atPath: path) }
        let version = pasteboard.changeCount
        check(!paste.copy(missing) && pasteboard.changeCount == version, "missing payload preserves clipboard")
        let edited = store.updateText(id: current.id, text: large + " changed")
        check(edited?.plainText == nil && store.fullText(for: current) == large + " changed",
              "editing uses the same external storage threshold")
        store.searchIndex.delete(itemID: current.id)
        _ = await store.repairSearchIndex()
        check(store.search("changed").first?.id == current.id, "repair also indexes full external text")

        let removed = await store.pruneHistory(maxItems: 1)
        check(!removed.isEmpty && store.item(id: b.id) != nil && store.recent().count == 2, "cap preserves pins")
        _ = await store.pruneHistory(maxItems: 100, olderThan: Date().addingTimeInterval(1))
        check(store.recent().map(\.id) == [b.id], "age limit preserves pins")
        _ = await store.pruneHistory(maxItems: nil)
        check(store.recent().isEmpty && store.pinnedItemIDs().isEmpty && store.searchIndex.search("beta").isEmpty,
              "clear removes records, pins and search entries")

        let scheduler = RetentionScheduler(store: store, monitor: monitor, stack: stack)
        let pinned = try record("pinned")
        let expired = try record("expired")
        let latest = try record("latest")
        store.pin(itemID: pinned.id, to: board.id)
        stack.clear()
        stack.add([pinned, expired, latest])
        var removedIDs: Set<UUID> = []
        scheduler.onItemsRemoved = { removedIDs = $0 }
        await scheduler.applyNow(cap: 1, retentionDays: 0).value
        check(removedIDs == [expired.id] && store.recent().map(\.id) == [latest.id, pinned.id],
              "scheduler cap preserves pinned items")
        check(stack.items.map(\.id) == [pinned.id, latest.id], "scheduler removes deleted items from stack")

        monitor.enqueueCapture(.init(type: .text, plainText: "pending", previewText: "pending"))
        await scheduler.clearAll()
        check(removedIDs.count == 3 && store.recent().isEmpty && stack.isEmpty,
              "clear waits for pending captures and clears history and stack")

        for index in 0..<1250 {
            let marker = index <= 500 ? "oldgroup" : "other"
            _ = try record("shared \(marker) item\(index)")
        }
        let first = store.search("item0")[0]
        store.touch(id: first.id)
        for sort in ClipSort.allCases {
            let expected = store.recent(limit: 1250, sort: sort)
            let matches = await store.searchHistory("oldgroup", sort: sort)
            check(matches.map(\.id) == expected.filter { $0.previewText.contains("oldgroup") }.prefix(500).map(\.id),
                  "501 matches in \(sort) order")
            let broad = await store.searchHistory("shared", sort: sort)
            check(broad.map(\.id) == expected.prefix(500).map(\.id), "broad query in \(sort) order")
        }

        stack.clear()
        stack.add([first])
        let copyOnly = paste.paste(first, into: nil, prepareForInjection: {}, onInjected: { _ in stack.clear() })
        check(copyOnly && stack.next?.id == first.id && pasteboard.string(forType: .string) == first.plainText,
              "copy-only fallback retains queued item")

        let recovery = dir.appendingPathComponent("recovery")
        try autoreleasepool {
            let previous = try ClipStore(directory: recovery)
            try previous.recordItem(.init(type: .text, plainText: "recovered", previewText: "recovered"))
        }
        try Data("broken index".utf8).write(to: recovery.appendingPathComponent("search.sqlite"))
        do {
            let recovered = try ClipStore(directory: recovery)
            let original = recovered.recent().first
            _ = await recovered.repairSearchIndex()
            check(original != nil && recovered.search("recovered").first?.id == original?.id,
                  "corrupt index rebuilt from the original history")
        } catch {
            check(false, "index recovery: \(error)")
        }

        try await runDailyBugfixChecks()
    }

    static func runDailyBugfixChecks() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ClipStore(directory: dir)

        // 1. Chinese FTS5 substring, 2-char, mixed ASCII+CJK, and app-name search.
        let meeting = try store.recordItem(.init(
            type: .text,
            plainText: "明天上午 10 点开会，记得带上上季度的数据报告和客户名单。",
            previewText: "明天上午 10 点开会，记得带上上季度的数据报告和客户名单。",
            sourceBundleID: "com.tencent.xinWeChat",
            sourceAppName: "微信"
        ))
        let room = try store.recordItem(.init(
            type: .text,
            plainText: "会议室预订：每周三 14:00 – 15:00，A栋3楼「启明」",
            previewText: "会议室预订：每周三 14:00 – 15:00，A栋3楼「启明」",
            sourceBundleID: "com.apple.Notes",
            sourceAppName: "备忘录"
        ))
        check(store.search("数据报告").map(\.id) == [meeting.id], "CJK 4-char mid-sentence search")
        check(store.search("开会").map(\.id) == [meeting.id], "CJK 2-char word search")
        check(store.search("报告数据").isEmpty, "CJK phrase search preserves character order")
        check(store.search("微信 客户").map(\.id) == [meeting.id], "CJK app name + body AND search")
        check(store.search("A栋3楼").map(\.id) == [room.id], "mixed ASCII and CJK search")

        // Simulate upgrading an older unsegmented FTS row via repairSearchIndex().
        var rawDB: OpaquePointer?
        if sqlite3_open(dir.appendingPathComponent("search.sqlite").path, &rawDB) == SQLITE_OK {
            sqlite3_exec(rawDB, "DELETE FROM item_fts", nil, nil, nil)
            let legacySQL = """
                INSERT INTO item_fts (text, app, item_id)
                VALUES ('明天上午 10 点开会，记得带上上季度的数据报告和客户名单。', '微信', '\(meeting.id.uuidString)')
                """
            sqlite3_exec(rawDB, legacySQL, nil, nil, nil)
            sqlite3_close(rawDB)
        }
        check(store.search("数据报告").isEmpty, "legacy unsegmented row fails before repair")
        let repaired = await store.repairSearchIndex()
        check(repaired && store.search("数据报告").first?.id == meeting.id,
              "repairSearchIndex upgrades legacy CJK entries automatically")

        // 2. Large external text (>64KB) preserves exact characterCount.
        let largeCJK = String(repeating: "剪贴板历史测试内容", count: 8_000)
        let largeStored = try store.recordItem(.init(
            type: .text, plainText: largeCJK, previewText: String(largeCJK.prefix(500))
        ))
        check(largeStored.plainText == nil && largeStored.characterCount == largeCJK.count,
              "external >64KB text records exact characterCount")

        // 3. Retention cap evicts unpinned items even when multiple older pinned items exist.
        let pinBoard = store.createCollection(name: "重要")
        store.pin(itemID: meeting.id, to: pinBoard.id)
        store.pin(itemID: room.id, to: pinBoard.id)
        let unpinned1 = try store.recordItem(.init(type: .text, plainText: "u1", previewText: "u1"))
        let unpinned2 = try store.recordItem(.init(type: .text, plainText: "u2", previewText: "u2"))
        _ = await store.pruneHistory(maxItems: 1)
        check(store.item(id: meeting.id) != nil && store.item(id: room.id) != nil
              && store.item(id: largeStored.id) == nil && store.item(id: unpinned1.id) == nil
              && store.item(id: unpinned2.id) != nil,
              "multiple older pins never block maxItems eviction of unpinned history")

        // 4. Collection filtering by FTS query, source app, and sort order.
        store.pin(itemID: unpinned2.id, to: pinBoard.id)
        store.touch(id: meeting.id)
        store.touch(id: meeting.id)
        check(store.queryCollection(pinBoard.id, query: "启明").map(\.id) == [room.id],
              "collection query uses FTS for Chinese substrings")
        check(store.queryCollection(pinBoard.id, sourceBundleID: "com.tencent.xinWeChat").map(\.id) == [meeting.id],
              "collection query respects sourceBundleID filter")
        check(store.queryCollection(pinBoard.id, sort: .mostUsed).first?.id == meeting.id,
              "collection query respects sort order")

        // 5. Multi-collection ⌘B togglePinSelected & Stack preloading / reverse / persistence.
        let uiDir = dir.appendingPathComponent("ui")
        let uiStore = try ClipStore(directory: uiDir)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let env = AppEnvironment(store: uiStore)
        let vm = HistoryViewModel(environment: env)
        let board1 = uiStore.createCollection(name: "工作")
        let board2 = uiStore.createCollection(name: "个人")
        let itemX = try uiStore.recordItem(.init(type: .text, plainText: "second-board-item", previewText: "second-board-item"))
        let itemY = try uiStore.recordItem(.init(type: .text, plainText: "queue-second", previewText: "queue-second"))
        uiStore.pin(itemID: itemX.id, to: board2.id)
        vm.refresh()
        vm.selectedID = itemX.id
        check(vm.pinnedIDs.contains(itemX.id), "item pinned in second collection shows pinned state")
        vm.togglePinSelected()
        check(!vm.pinnedIDs.contains(itemX.id) && uiStore.items(in: board2.id).isEmpty && uiStore.items(in: board1.id).isEmpty,
              "togglePinSelected on main tab unpins item from second collection instead of looping")

        // Stack persistence of isReversed & isolated PasteService head preloading.
        let isolatedMonitor = ClipboardMonitor(store: uiStore, pasteboard: pasteboard)
        let isolatedPaste = PasteService(store: uiStore, monitor: isolatedMonitor)
        let stackURL = uiDir.appendingPathComponent("stack-test.json")
        let stackA = StackEngine(persistURL: stackURL)
        isolatedPaste.observeStack(stackA)
        stackA.add([itemX, itemY])
        isolatedPaste.syncStackHead(stackA)
        check(pasteboard.string(forType: .string) == "second-board-item", "adding to stack preloads head to clipboard")
        stackA.reverse()
        check(pasteboard.string(forType: .string) == "queue-second", "reversing stack updates preloaded clipboard head")
        let stackB = StackEngine(persistURL: stackURL)
        stackB.restore { uiStore.item(id: $0) }
        check(stackB.isReversed && stackB.items.map(\.id) == [itemY.id, itemX.id],
              "StackEngine persists and restores reversed state and order")

        // 6. Image preview dispatch, Retina pixel dimensions, 3/8-digit Hex RGB, and HotkeyLabel.
        let imgItem = try uiStore.recordItem(.init(type: .image, plainText: nil, previewText: "图片 200 × 100",
                                                   payload: makePixelPNG(width: 200, height: 100),
                                                   payloadExtension: "png", uti: "public.png"))
        vm.refresh()
        vm.selectedID = imgItem.id
        var openedPreviewID: UUID?
        vm.editHandler = { openedPreviewID = $0?.id }
        vm.editSelected()
        check(openedPreviewID == imgItem.id, "editSelected opens image preview instead of dropping images")

        let retinaPb = NSPasteboard.withUniqueName()
        defer { retinaPb.releaseGlobally() }
        retinaPb.clearContents()
        retinaPb.setData(makeRetinaPNG(pixelWidth: 240, pixelHeight: 120), forType: .png)
        let capturedImg = try ClipboardMonitor.capture(from: retinaPb, sourceBundleID: nil, sourceAppName: nil)
        check(capturedImg.previewText == "图片 240 × 120", "Retina PNG reports true pixel dimensions")

        check(HexRGBA(hex: "#FFF")?.rgbLabel == "255, 255, 255", "3-digit hex RGB calculation")
        check(HexRGBA(hex: "#0A84FF")?.rgbLabel == "10, 132, 255", "6-digit hex RGB calculation")
        check(HexRGBA(hex: "#FF8800CC")?.rgbLabel == "255, 136, 0 · 80%", "8-digit hex RGBA calculation")
        check(HotkeyLabel.string(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey)) == "⌘1"
              && HotkeyLabel.string(keyCode: UInt32(kVK_ANSI_0), modifiers: UInt32(cmdKey)) == "⌘0"
              && HotkeyLabel.string(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey)) == "⌘P",
              "HotkeyLabel maps ANSI digits and letters accurately")

        // 7. Paste-style anchored card popover: images open directly above the selected card at
        // native pixel size (never upscaled; scaled down only when exceeding available screen space),
        // and switching to text preview restores the compact card-sized popover with full text.
        let smallImg = try uiStore.recordItem(.init(
            type: .image, plainText: nil, previewText: "图片 200 × 100",
            payload: makePixelPNG(width: 200, height: 100),
            payloadExtension: "png", uti: "public.png"
        ))
        let hugeImg = try uiStore.recordItem(.init(
            type: .image, plainText: nil, previewText: "图片 2560 × 1440",
            payload: makePixelPNG(width: 2560, height: 1440),
            payloadExtension: "png", uti: "public.png"
        ))
        let multiLineText = "第一行：会议纪要\n第二行：确认卡片正上方编辑框尺寸与原文完整预填充\n第三行：完成粘贴队列与快捷键体验"
        let textItem = try uiStore.recordItem(.init(
            type: .text, plainText: multiLineText, previewText: multiLineText,
            sourceBundleID: "com.apple.Notes", sourceAppName: "备忘录"
        ))
        vm.refresh()
        let popover = ItemEditorController(viewModel: vm)
        popover.togglePreview(item: smallImg)
        let smallImgSize = popover.displayedImageSize ?? .zero
        check(popover.isVisible && popover.isShowingImagePreview && popover.mode == .preview
              && smallImgSize.width <= 200 && smallImgSize.height <= 100 && smallImgSize.width >= 50,
              "small 200x100 image opens in anchored popover at native size without upscaling (\(smallImgSize))")

        popover.togglePreview(item: hugeImg)
        let imgSize = popover.displayedImageSize ?? .zero
        let panelSize = popover.currentPanelSize ?? .zero
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        check(popover.isVisible && popover.isShowingImagePreview && popover.mode == .preview
              && imgSize.width > 320 && panelSize.width <= visibleFrame.width && panelSize.height <= visibleFrame.height,
              "huge 2560x1440 image opens in anchored popover scaled proportionally above card (\(imgSize), panel \(panelSize))")

        // Switch immediately from huge image to text preview, then enter in-place edit mode.
        popover.togglePreview(item: textItem)
        let textSize = popover.currentPanelSize ?? .zero
        check(popover.isVisible && !popover.isShowingImagePreview && popover.mode == .preview
              && popover.displayedText == multiLineText
              && textSize.width <= 270 && textSize.height <= 280,
              "text preview after huge image stays card-sized and prefills full original content")
        popover.enterEditMode()
        check(popover.mode == .edit && popover.displayedText == multiLineText,
              "switching preview to inline edit preserves original text")

        // Nonmodal dismissal auto-saves modified text, while explicit Cancel discards it.
        let autoSavedText = multiLineText + "\n第四行：点击外部自动保存"
        popover.setDraftTextForTesting(autoSavedText)
        popover.close(restorePanelFocus: false, commitIfEditing: true)
        check(uiStore.fullText(for: uiStore.item(id: textItem.id)!) == autoSavedText,
              "auto-closing nonmodal edit popover preserves edits")

        popover.show(item: uiStore.item(id: textItem.id))
        popover.setDraftTextForTesting("应被取消丢弃的草稿")
        popover.close(restorePanelFocus: false, commitIfEditing: false)
        check(uiStore.fullText(for: uiStore.item(id: textItem.id)!) == autoSavedText,
              "explicit cancel discards edit popover draft")

        // Delete + undo restores deleted record and its collection pin.
        let undoBoard = uiStore.createCollection(name: "撤销测试")
        uiStore.pin(itemID: textItem.id, to: undoBoard.id)
        vm.refresh()
        vm.selectedID = textItem.id
        vm.deleteSelected()
        check(uiStore.item(id: textItem.id) == nil && vm.statusNotice?.canUndoDelete == true,
              "deleting item offers undo status notice")
        let undone = vm.undoLastDelete()
        check(undone && uiStore.items(in: undoBoard.id).contains(where: { uiStore.fullText(for: $0) == autoSavedText }),
              "undoLastDelete restores deleted item and collection membership")

        // Native menu bar shortcut mapping & custom panel appearance contrast guard.
        let defaultEquiv = HotkeyManager.Hotkey.default.menuKeyEquivalent
        check(defaultEquiv?.key == "v" && defaultEquiv?.modifiers == [.shift, .command],
              "default hotkey exposes native menu keyEquivalent in Apple modifier order")

        popover.show(item: vm.selectedItem)
        if let snapDir = ProcessInfo.processInfo.environment["CLIPDECK_POPOVER_SNAP_DIR"] {
            let url = URL(fileURLWithPath: snapDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if let editPNG = popover.renderSnapshot(appearance: .darkAqua) {
                try? editPNG.write(to: url.appendingPathComponent("popover-edit-dark.png"))
            }
            if let editLightPNG = popover.renderSnapshot(appearance: .aqua) {
                try? editLightPNG.write(to: url.appendingPathComponent("popover-edit-light.png"))
            }
            popover.togglePreview(item: hugeImg)
            if let imgPNG = popover.renderSnapshot(appearance: .darkAqua) {
                try? imgPNG.write(to: url.appendingPathComponent("popover-image-dark.png"))
            }
        }
        popover.close(restorePanelFocus: false, commitIfEditing: false)

        // 8. Opening or reopening the panel always selects the first item, clears multi-selection,
        // and resets horizontal scroll position, while background refreshes preserve selection.
        let reopenDir = dir.appendingPathComponent("reopen")
        let reopenStore = try ClipStore(directory: reopenDir)
        let oldest = try reopenStore.recordItem(.init(type: .text, plainText: "reopen-match oldest", previewText: "reopen-match oldest"))
        let middle = try reopenStore.recordItem(.init(type: .text, plainText: "reopen-match middle", previewText: "reopen-match middle"))
        let newest = try reopenStore.recordItem(.init(type: .text, plainText: "reopen-match newest", previewText: "reopen-match newest"))
        let suiteName = "com.clipdeck.height-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let reopenEnv = AppEnvironment(store: reopenStore, defaults: defaults)
        let settings = SettingsViewModel(environment: reopenEnv)
        check(settings.panelHeightPercent == 30, "panel height defaults to 30 percent")
        settings.panelHeightPercent = 80
        var resizeCount = 0
        settings.onPanelHeightChanged = { resizeCount += 1 }
        settings.resetPanelHeight()
        check(settings.panelHeightPercent == 30 && defaults.double(forKey: "panelHeightPercent") == 30
              && resizeCount == 1, "resetting height persists 30 percent and resizes the panel once")
        let reopenVM = HistoryViewModel(environment: reopenEnv)
        let panelController = PanelController(viewModel: reopenVM)
        defer { panelController.hide() }

        // Background refresh while browsing preserves the user's current selection.
        reopenVM.selectedID = oldest.id
        reopenVM.refresh()
        check(reopenVM.selectedID == oldest.id, "ordinary refresh preserves current selection")

        // Opening the panel resets selection to the first (newest) item and clears multi-selection.
        reopenVM.multiSelection = [oldest.id, middle.id]
        panelController.show()
        check(reopenVM.selectedID == newest.id && reopenVM.multiSelection.isEmpty,
              "opening panel selects first item and clears multi-selection")

        await checkPreviewEditClick(controller: panelController, model: reopenVM, item: newest)

        // Reopening after moving selection and capturing a newer item selects the new first item.
        reopenVM.selectedID = middle.id
        reopenVM.multiSelection = [middle.id]
        panelController.hide()
        let brandNew = try reopenStore.recordItem(.init(type: .text, plainText: "reopen-match latest", previewText: "reopen-match latest"))
        panelController.toggle()
        check(reopenVM.isPanelVisible && reopenVM.selectedID == brandNew.id && reopenVM.multiSelection.isEmpty,
              "reopening panel via toggle selects newly captured first item")

        // Async search refresh with selectFirst: true selects the first matching search result.
        reopenVM.query = "reopen-match"
        reopenVM.selectedID = oldest.id
        reopenVM.multiSelection = [oldest.id]
        panelController.hide()
        panelController.show()
        for _ in 0..<40 {
            if reopenVM.items.first?.id == brandNew.id && reopenVM.selectedID == brandNew.id { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        check(reopenVM.items.first?.id == brandNew.id && reopenVM.selectedID == brandNew.id && reopenVM.multiSelection.isEmpty,
              "reopening panel with active search selects first matching item")
        panelController.hide()

        // ScrollMetrics.scrollToStart resets a manually scrolled strip back to x = 0.
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 260))
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 2000, height: 260))
        let scrollMetrics = ScrollMetrics()
        scrollMetrics.attach(scrollView)
        scrollView.contentView.scroll(to: NSPoint(x: 640, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        scrollMetrics.scrollToStart()
        check(scrollMetrics.currentOffset == 0, "scrollToStart resets horizontal scroll offset to leading edge")

        runCardGridChecks()
        try await runCollectionReorderAndUpdateChecks()
    }

    static func checkPreviewEditClick(controller: PanelController, model: HistoryViewModel, item: ClipItemDTO) async {
        let editor = ItemEditorController(viewModel: model, panelController: controller)
        controller.itemPopover = editor
        defer { editor.close() }
        editor.togglePreview(item: item)

        // On mouse down AppKit resigns the host before the child is key.
        // Reproduce that order without requiring a foreground app on CI.
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        editor.enterEditMode()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        check(model.isPanelVisible && editor.isVisible && editor.mode == .edit
              && editor.displayedText == item.plainText,
              "preview key transfer keeps history open and enters edit mode with the original text")
    }

    static func runCardGridChecks() {
        func layout(_ panelHeight: CGFloat, queue: CGFloat = 0) -> CardGridLayout {
            let margins = 2 * PanelController.margin
            let size = CGSize(width: 1889 - margins,
                              height: panelHeight - margins - HistoryView.toolbarHeight - queue)
            return CardGridLayout(stripSize: size, queueHeight: queue)
        }

        let compact = layout(276)
        let half = layout(461)
        let full = layout(922)
        check(compact.rows == 1 && compact.cardSize.width == compact.cardSize.height
              && compact.cardSize.height < HistoryView.cardSide,
              "compact panels keep the dense single row")
        check(half.rows == 1 && half.cardSize.height > half.cardSize.width
              && half.cardSize.width > HistoryView.cardSide && half.cardSize.height > 350,
              "a 461 pt panel gives the extra height and width to its previews")
        check(full.rows == 2 && full.pageSize == 10
              && full.frame(at: 1).minX == full.frame(at: 0).minX
              && full.frame(at: 1).minY > full.frame(at: 0).maxY
              && full.frame(at: 2).minX > full.frame(at: 0).maxX,
              "the full-height grid pages by whole columns and locates cards in both rows")
        let withQueue = layout(680, queue: 40)
        check(withQueue.rows == layout(680).rows && withQueue.cardSize.height < layout(680).cardSize.height,
              "opening the paste queue near a row breakpoint preserves column order")
        check(full.neighbor(of: 0, column: 0, row: 1, count: 5) == 1
              && full.neighbor(of: 1, column: 0, row: 1, count: 5) == 1
              && full.neighbor(of: 1, column: 1, row: 0, count: 5) == 3
              && full.neighbor(of: 3, column: 1, row: 0, count: 5) == 4
              && full.neighbor(of: 4, column: -1, row: 0, count: 5) == 2,
              "arrow navigation respects row edges and an incomplete final column")
        let fits = [720, 900, 1080, 1440, 2160].allSatisfy { height in
            stride(from: 25, through: 100, by: 5).allSatisfy { percent in
                [CGFloat(0), 40].allSatisfy { queue in
                    let panel = CGFloat(height * percent) / 100
                    let grid = layout(panel, queue: queue)
                    let content = panel - 2 * PanelController.margin - HistoryView.toolbarHeight - queue
                    let remaining = content - grid.frame(at: grid.rows - 1).maxY
                    return (8..<28).contains(remaining) && grid.cardSize.height > 0
                }
            }
        }
        check(fits, "every slider step fills the available height with space for focus rings")
    }

    static func runCollectionReorderAndUpdateChecks() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Collection reordering persistence, delete+create sortIndex integrity, and stable dot colors.
        let store = try ClipStore(directory: dir)
        let c1 = store.createCollection(name: "工作")
        let c2 = store.createCollection(name: "个人")
        let c3 = store.createCollection(name: "代码")
        let c4 = store.createCollection(name: "灵感")
        check(store.collections().map(\.id) == [c1.id, c2.id, c3.id, c4.id],
              "collections start in creation order")

        let initialColors = store.collections()
        let c3ColorBefore = CollectionsController.dotColor(for: c3, in: initialColors)

        store.reorderCollections(orderedIDs: [c3.id, c1.id, c4.id, c2.id])
        check(store.collections().map(\.id) == [c3.id, c1.id, c4.id, c2.id],
              "reorderCollections updates sortIndex immediately")

        // Verify persistence across a fresh ClipStore instance backed by the same SQLite file.
        let reloadedStore = try ClipStore(directory: dir)
        let reloaded = reloadedStore.collections()
        check(reloaded.map(\.id) == [c3.id, c1.id, c4.id, c2.id],
              "reordered collection sequence persists across store reload")
        let c3ColorAfter = CollectionsController.dotColor(for: c3, in: reloaded)
        check(c3ColorBefore == c3ColorAfter,
              "collection dot color stays stable when reordered")

        // Omitting an ID preserves omitted collections at the end instead of dropping them.
        reloadedStore.reorderCollections(orderedIDs: [c2.id, c4.id])
        check(reloadedStore.collections().map(\.id) == [c2.id, c4.id, c3.id, c1.id],
              "partial reorderCollections preserves omitted collections in relative order")

        // Deleting a middle collection and creating a new one appends cleanly without sortIndex collision.
        reloadedStore.deleteCollection(id: c4.id)
        let c5 = reloadedStore.createCollection(name: "新分组")
        check(reloadedStore.collections().map(\.id) == [c2.id, c3.id, c1.id, c5.id],
              "deleting middle collection then creating new one appends cleanly at end")

        // CollectionsController.move clamps at bounds and moves incrementally.
        let env = AppEnvironment(store: reloadedStore)
        env.collections.move(id: c5.id, by: -2)
        check(env.collections.collections.map(\.id) == [c2.id, c5.id, c3.id, c1.id],
              "CollectionsController.move shifts collection left by delta")
        env.collections.move(id: c2.id, by: -5)
        check(env.collections.collections.map(\.id) == [c2.id, c5.id, c3.id, c1.id],
              "CollectionsController.move clamps at leading boundary")

        // 2. CollectionReorderState drag layout math (variable widths, zero ping-pong, fast jumps).
        let dragState = CollectionReorderState(spacing: 4)
        let idA = UUID()
        let idB = UUID()
        let idC = UUID()
        let startIDs = [idA, idB, idC]
        // Variable widths: narrow A (50), wide B (150), medium C (70).
        dragState.updateSize(50, for: idA)
        dragState.updateSize(150, for: idB)
        dragState.updateSize(70, for: idC)

        // B spans [54, 204] -> mid = 129. Dragging A (width 50) by +82 puts A at [82, 132] (> 129 + 2).
        dragState.updateDrag(id: idA, translation: 82, currentIDs: startIDs)
        check(dragState.displayOrder == [idB, idA, idC],
              "narrow item swaps cleanly past wide neighbor midpoint")
        // Staying at translation +82 must NOT ping-pong back to [idA, idB, idC].
        dragState.updateDrag(id: idA, translation: 82, currentIDs: startIDs)
        check(dragState.displayOrder == [idB, idA, idC],
              "variable-width drag does not ping-pong after swap")
        // Visual slot continuity: B is [0, 150], A slot is [154, 204], visualMin = 82 => dragOffset = -72.
        check(abs(dragState.dragOffset - (-72)) < 0.01,
              "dragOffset preserves continuous visual position across swap")

        // Fast jump across C ([208, 278], mid 243) in one step.
        dragState.updateDrag(id: idA, translation: 200, currentIDs: startIDs)
        check(dragState.displayOrder == [idB, idC, idA],
              "fast drag crosses multiple neighbors in one update")

        var committedOrder: [UUID]?
        dragState.endDrag { committedOrder = $0 }
        check(committedOrder == [idB, idC, idA] && dragState.draggingID == nil,
              "endDrag commits final order and clears active drag state")
        check(dragState.consumeSuppressedClick() && !dragState.consumeSuppressedClick(),
              "endDrag suppresses immediate post-drag click exactly once")

        // 3. SemVer 2.0.0 AppVersion parsing & precedence.
        let versions = [
            "v0.1.0-alpha.1",
            "v0.1.0-beta.2",
            "v0.1.0-rc.2",
            "v0.1.0-rc.10",
            "0.1.0",
            "v0.1.1-rc.1",
            "v0.1.1",
            "v0.2.0",
            "v1.0.0",
        ].compactMap(AppVersion.init)
        check(versions.count == 9 && zip(versions, versions.dropFirst()).allSatisfy { $0 < $1 },
              "AppVersion SemVer precedence orders numeric prereleases and stable releases accurately")
        check(AppVersion("v0.2.0+build.42") == AppVersion("0.2.0"),
              "AppVersion ignores SemVer build metadata for equality")
        check(AppVersion("") == nil && AppVersion("invalid") == nil && AppVersion("v0.1.0-") == nil,
              "AppVersion rejects malformed version strings")

        // 4. GitHub Releases JSON parsing, release channel filtering, SHA-256 verification, and bundle checks.
        let sampleReleasesJSON = Data("""
        [
          {
            "tag_name": "v0.3.0-draft.1",
            "name": "Draft Release",
            "body": "Should be ignored",
            "draft": true,
            "prerelease": true,
            "html_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/tag/v0.3.0-draft.1",
            "published_at": "2026-12-23T12:00:00Z",
            "assets": []
          },
          {
            "tag_name": "v0.2.0-rc.1",
            "name": "ClipDeck v0.2.0-rc.1",
            "body": "Prerelease notes",
            "draft": false,
            "prerelease": true,
            "html_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/tag/v0.2.0-rc.1",
            "published_at": "2026-12-22T12:00:00Z",
            "assets": [
              {
                "name": "ClipDeck-v0.2.0-rc.1-macOS.zip",
                "browser_download_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/download/v0.2.0-rc.1/ClipDeck-v0.2.0-rc.1-macOS.zip",
                "size": 8388608
              },
              {
                "name": "ClipDeck-v0.2.0-rc.1-macOS.dmg",
                "browser_download_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/download/v0.2.0-rc.1/ClipDeck-v0.2.0-rc.1-macOS.dmg",
                "size": 9437184
              },
              {
                "name": "SHA256SUMS",
                "browser_download_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/download/v0.2.0-rc.1/SHA256SUMS",
                "size": 192
              }
            ]
          },
          {
            "tag_name": "v0.1.1",
            "name": "ClipDeck v0.1.1",
            "body": "Stable bugfix release",
            "draft": false,
            "prerelease": false,
            "html_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/tag/v0.1.1",
            "published_at": "2026-12-20T08:30:00Z",
            "assets": [
              {
                "name": "ClipDeck-v0.1.1-macOS.zip",
                "browser_download_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/download/v0.1.1/ClipDeck-v0.1.1-macOS.zip",
                "size": 8000000
              },
              {
                "name": "SHA256SUMS",
                "browser_download_url": "https://github.com/xiaoyx1107/clipboard-manager/releases/download/v0.1.1/SHA256SUMS",
                "size": 180
              }
            ]
          }
        ]
        """.utf8)

        let parsed = try UpdateService.parseGitHubReleases(data: sampleReleasesJSON)
        check(parsed.count == 2 && parsed.allSatisfy { $0.tagName != "v0.3.0-draft.1" },
              "parseGitHubReleases skips drafts and decodes valid releases")
        check(parsed.first?.supportsInAppInstall == true && parsed.first?.dmgAsset != nil,
              "parseGitHubReleases extracts zip, dmg, and SHA256SUMS assets")

        let stableSelection = UpdateService.selectLatestRelease(
            from: parsed,
            currentVersion: AppVersion("0.1.0")!,
            includePrereleases: false
        )
        if case .updateAvailable(let chosen) = stableSelection {
            check(chosen.tagName == "v0.1.1", "stable channel selects newest stable release over newer prerelease")
        } else {
            check(false, "stable channel expected updateAvailable v0.1.1")
        }

        let prereleaseSelection = UpdateService.selectLatestRelease(
            from: parsed,
            currentVersion: AppVersion("0.1.1")!,
            includePrereleases: true
        )
        if case .updateAvailable(let chosen) = prereleaseSelection {
            check(chosen.tagName == "v0.2.0-rc.1", "prerelease channel offers newer RC release")
        } else {
            check(false, "prerelease channel expected updateAvailable v0.2.0-rc.1")
        }

        let onlyPrereleases = parsed.filter(\.isPrerelease)
        let stableOnlyPre = UpdateService.selectLatestRelease(
            from: onlyPrereleases,
            currentVersion: AppVersion("0.1.0")!,
            includePrereleases: false
        )
        check(stableOnlyPre == .upToDate(hasOnlyPrereleases: true),
              "stable channel reports hasOnlyPrereleases when repo only has prereleases")

        let sampleFile = dir.appendingPathComponent("sample-archive.zip")
        try Data("clipdeck-release-payload".utf8).write(to: sampleFile)
        // SHA-256 of "clipdeck-release-payload"
        let checksumManifest = """
        # comment line
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  ClipDeck-v0.1.1-macOS.dmg
        not-a-hash  broken.zip
        \(PayloadStore.sha256Hex(of: Data("clipdeck-release-payload".utf8))) *./sample-archive.zip
        """
        let sums = UpdateService.parseSHA256Sums(checksumManifest)
        check(sums.count == 2 && sums["sample-archive.zip"] != nil,
              "parseSHA256Sums parses standard and binary-mode checksum lines")
        check(try UpdateService.verifySHA256(of: sampleFile, expectedHex: sums["sample-archive.zip"]!),
              "verifySHA256 succeeds on matching file")
        check(try !UpdateService.verifySHA256(of: sampleFile, expectedHex: String(repeating: "0", count: 64)),
              "verifySHA256 rejects mismatched digest")

        // Bundle replaceability checks.
        let fakeApp = dir.appendingPathComponent("ClipDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        check(UpdateService.canReplaceRunningBundle(at: fakeApp).allowed,
              "writable .app bundle is eligible for in-app replacement")
        check(!UpdateService.canReplaceRunningBundle(at: dir.appendingPathComponent("ClipDeck")).allowed,
              "non-.app dev binary is ineligible for in-app replacement")
        check(!UpdateService.canReplaceRunningBundle(at: URL(fileURLWithPath: "/Volumes/ClipDeck/ClipDeck.app")).allowed,
              "mounted DMG app is ineligible for in-app replacement")
        check(!UpdateService.canReplaceRunningBundle(at: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/123/d/ClipDeck.app")).allowed,
              "AppTranslocation path is ineligible for in-app replacement")

        // Isolated defaults check: prerelease builds default to includePrereleases = true, stable to false.
        let preSuiteName = "com.clipdeck.tests.\(UUID().uuidString)"
        let stableSuiteName = "com.clipdeck.tests.\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removePersistentDomain(forName: preSuiteName)
            UserDefaults.standard.removePersistentDomain(forName: stableSuiteName)
        }
        let preUpdater = UpdateService(
            currentVersion: AppVersion("0.1.0-rc.12"),
            defaults: UserDefaults(suiteName: preSuiteName)!
        )
        let stableUpdater = UpdateService(
            currentVersion: AppVersion("0.1.0"),
            defaults: UserDefaults(suiteName: stableSuiteName)!
        )
        check(preUpdater.includePrereleases && !stableUpdater.includePrereleases,
              "UpdateService defaults prerelease channel based on current build channel")

        // 5. Multi-theme persistence, appearance modes, override reset, and WCAG header contrast.
        let themeSuiteName = "com.clipdeck.theme-tests.\(UUID().uuidString)"
        let themeDefaults = UserDefaults(suiteName: themeSuiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: themeSuiteName) }

        var appearance = PanelAppearance(defaults: themeDefaults)
        check(appearance.theme == .paste && appearance.appearanceMode == .system && !appearance.hasCustomOverrides,
              "PanelAppearance defaults to Paste Classic following system appearance")

        appearance.selectTheme(.midnight)
        appearance.appearanceMode = .dark
        appearance.transparency = 0.5
        appearance.color = NSColor(srgbRed: 0.1, green: 0.12, blue: 0.2, alpha: 1)
        appearance.save(to: themeDefaults)

        let reloadedAppearance = PanelAppearance(defaults: themeDefaults)
        check(reloadedAppearance.theme == .midnight
              && reloadedAppearance.appearanceMode == .dark
              && reloadedAppearance.hasCustomOverrides
              && abs(reloadedAppearance.transparency - 0.5) < 0.001
              && reloadedAppearance.preferredAppearance?.name == .darkAqua,
              "PanelAppearance persists selected theme, appearance mode, and custom overrides")

        var switched = reloadedAppearance
        switched.selectTheme(.paper)
        check(switched.theme == .paper && !switched.hasCustomOverrides && switched.color == nil,
              "selecting a new theme clears custom tint/transparency overrides")

        switched.appearanceMode = .light
        check(switched.preferredAppearance?.name == .aqua, "light appearance mode resolves to Aqua")
        switched.appearanceMode = .system
        check(switched.preferredAppearance == nil, "system appearance mode without custom tint follows macOS")

        // Verify Paste Gold chooses dark ink while Paste Blue chooses white ink (zero muddy olive-brown).
        let goldHeader = PanelThemeStyle.paste.headerNSColor(forHue: 2.0 / 12.0, increaseContrast: false)
        let blueHeader = PanelThemeStyle.paste.headerNSColor(forHue: 7.0 / 12.0, increaseContrast: false)
        check(PanelThemeStyle.headerInk(on: goldHeader).isDarkInk
              && !PanelThemeStyle.headerInk(on: blueHeader).isDarkInk,
              "adaptive header ink uses dark text on sunny Paste Gold and white text on Paste Blue")

        // 6. Link favicon privacy guard, HTML icon parser, normalization, and disk cache.
        check(FaviconService.publicHost(from: "https://colab.research.google.com/drive/secret123?authuser=3") == "colab.research.google.com",
              "publicHost strips paths, queries, and tokens leaving only host")
        check(FaviconService.publicHost(from: "https://DASH.Cloudflare.com./abc") == "dash.cloudflare.com",
              "publicHost lowercases and trims trailing dots")
        check(FaviconService.publicHost(from: "http://localhost:3000/api") == nil
              && FaviconService.publicHost(from: "http://127.0.0.1:8080") == nil
              && FaviconService.publicHost(from: "http://192.168.1.10/admin") == nil
              && FaviconService.publicHost(from: "https://my-mac.local/test") == nil
              && FaviconService.publicHost(from: "file:///etc/hosts") == nil,
              "publicHost blocks localhost, private/raw IPs, .local, and non-HTTP schemes")

        check(FaviconService.isIsolatedSubdomain("thanks-settle-featured-doing.trycloudflare.com")
              && !FaviconService.isIsolatedSubdomain("dash.cloudflare.com"),
              "isIsolatedSubdomain isolates ephemeral tunnels while allowing regular subdomains")
        check(FaviconService.parentDomain(of: "dash.cloudflare.com") == "cloudflare.com"
              && FaviconService.parentDomain(of: "docs.example.co.uk") == "example.co.uk"
              && FaviconService.parentDomain(of: "github.com") == nil
              && FaviconService.parentDomain(of: "foo.trycloudflare.com") == nil,
              "parentDomain resolves registrable parent domains safely")
        check(!FaviconService.isSameSiteDestination(
                requestedHost: "colab.research.google.com",
                finalURL: URL(string: "https://accounts.google.com/ServiceLogin")
              ) && FaviconService.isSameSiteDestination(
                requestedHost: "cloudflare.com",
                finalURL: URL(string: "https://www.cloudflare.com/")
              ),
              "isSameSiteDestination rejects unrelated auth/login redirects")

        let sampleHTML = """
        <html><head>
          <link rel="icon" type="image/svg+xml" href="/logo.svg">
          <link rel="shortcut icon" href="/favicon.ico">
          <link rel="icon" type="image/png" sizes="32x32" href="/assets/icon-32.png">
          <link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png">
        </head><body></body></html>
        """
        let extracted = FaviconService.extractIconURLs(
            fromHTML: sampleHTML,
            baseURL: URL(string: "https://example.com/page")!
        )
        check(extracted.map(\.path) == ["/apple-touch-icon.png", "/assets/icon-32.png", "/favicon.ico"],
              "extractIconURLs skips SVG and ranks high-res touch/PNG icons above ICO")

        let tinyPNG = makePixelPNG(width: 16, height: 16)
        let crispPNG = makePixelPNG(width: 64, height: 64)
        check(FaviconService.normalizeIconPNG(from: tinyPNG, minPixelSize: 24) == nil
              && FaviconService.normalizeIconPNG(from: crispPNG, minPixelSize: 24) != nil,
              "normalizeIconPNG rejects 16px fallback placeholders when minPixelSize is 24")

        // Verify disk cache persistence & clearing in an isolated directory.
        let favDir = dir.appendingPathComponent("favicons-test", isDirectory: true)
        try FileManager.default.createDirectory(at: favDir, withIntermediateDirectories: true)
        let favService = FaviconService(cacheDirectory: favDir)
        let digest = PayloadStore.sha256Hex(of: Data("github.com".utf8))
        let normalized = FaviconService.normalizeIconPNG(from: crispPNG, minPixelSize: 16)!
        try normalized.write(to: favDir.appendingPathComponent("\(digest).png"))
        check(favService.cachedImage(forHost: "github.com") != nil,
              "FaviconService reads cached PNG from disk by hashed host")
        favService.clearCache()
        check(favService.cachedImage(forHost: "github.com") == nil,
              "FaviconService.clearCache removes cached icons")

        check(FaviconService.displayTitle(for: "https://colab.research.google.com/drive/abc") == "Google Colab"
              && FaviconService.displayTitle(for: "https://dash.cloudflare.com/123/workers") == "Cloudflare"
              && FaviconService.displayHost(for: "https://www.github.com/a/b") == "github.com"
              && FaviconService.displayPath(for: "https://github.com/a/b?x=1#top") == "a/b?x=1#top"
              && FaviconService.displayPath(for: "https://github.com/") == nil,
              "FaviconService produces clean site titles, bare hosts, and readable paths")

        let opaqueImg = NSImage(data: crispPNG)!
        let opaqueStyle = FaviconService.analyzeVisualStyle(of: opaqueImg)
        check(opaqueStyle.isFullBleedOpaque && !opaqueStyle.needsLightBacking,
              "analyzeVisualStyle classifies full-bleed opaque icons properly")

        let darkLogo = NSImage(size: NSSize(width: 64, height: 64))
        darkLogo.lockFocus()
        // GitHub-like dark slate (#24292F) has non-trivial HSB saturation yet low luminance.
        NSColor(srgbRed: 0.14, green: 0.16, blue: 0.185, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
        darkLogo.unlockFocus()
        let darkStyle = FaviconService.analyzeVisualStyle(of: darkLogo)
        check(!darkStyle.isFullBleedOpaque && darkStyle.needsLightBacking,
              "analyzeVisualStyle detects dark slate transparent logos needing light backing")

        let orangeLogo = NSImage(size: NSSize(width: 64, height: 64))
        orangeLogo.lockFocus()
        NSColor(srgbRed: 0.96, green: 0.56, blue: 0.10, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 16, y: 16, width: 32, height: 32)).fill()
        orangeLogo.unlockFocus()
        let orangeStyle = FaviconService.analyzeVisualStyle(of: orangeLogo)
        check(!orangeStyle.isFullBleedOpaque && !orangeStyle.needsLightBacking,
              "analyzeVisualStyle keeps colorful transparent logos on frosted tiles without harsh white backing")
    }

    private static func makePixelPNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            NSGradient(colors: [
                NSColor(srgbRed: 0.18, green: 0.48, blue: 0.92, alpha: 1),
                NSColor(srgbRed: 0.92, green: 0.42, blue: 0.58, alpha: 1),
            ])?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -30)
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep.representation(using: .png, properties: [:])!
    }

    private static func makeRetinaPNG(pixelWidth: Int, pixelHeight: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        // 2x Retina DPI: point size is half the pixel dimensions.
        rep.size = NSSize(width: CGFloat(pixelWidth) / 2, height: CGFloat(pixelHeight) / 2)
        return rep.representation(using: .png, properties: [:])!
    }
}
