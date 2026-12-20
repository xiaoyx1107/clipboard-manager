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

        // 7. Anchored card popover: large image stays compact and never breaks subsequent text prefill.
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
        popover.togglePreview(item: hugeImg)
        let imgSize = popover.currentPanelSize ?? .zero
        check(popover.isVisible && popover.mode == .preview && imgSize.width <= 320 && imgSize.height <= 290,
              "huge 2560x1440 image stays within compact card-sized popover (\(imgSize))")

        // Switch immediately from huge image to text preview, then enter in-place edit mode.
        popover.togglePreview(item: textItem)
        let textSize = popover.currentPanelSize ?? .zero
        check(popover.mode == .preview && popover.displayedText == multiLineText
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
        let reopenEnv = AppEnvironment(store: reopenStore)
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
