import AppCore
import AppKit
import AppStorage
import Foundation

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
    }
}
