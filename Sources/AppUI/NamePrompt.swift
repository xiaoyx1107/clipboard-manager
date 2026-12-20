import AppKit
import AppStorage

/// Modal text-input prompt (NSAlert + text field), used for naming collections.
@MainActor
enum NamePrompt {
    /// Returns the trimmed text, or nil when cancelled or left empty.
    static func ask(title: String, prompt: String, defaultText: String = "", confirmTitle: String = "创建") -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = prompt
        field.stringValue = defaultText
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Confirmation dialog; true when the user chose the destructive action.
    static func confirm(
        title: String,
        message: String,
        action: String,
        requireExplicitConfirm: Bool = false
    ) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        let destructive = alert.addButton(withTitle: action)
        destructive.hasDestructiveAction = true
        if requireExplicitConfirm {
            // Prevent accidental Return-key confirmation on irreversible bulk wipes (`alerts.md`).
            destructive.keyEquivalent = ""
        }
        let cancel = alert.addButton(withTitle: "取消")
        cancel.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Keep the panel’s modal prompts together, separate from history queries and actions.
extension HistoryViewModel {
    private func runModalPrompt(_ body: () -> Void) {
        if let modalPresentationHandler {
            modalPresentationHandler(body)
        } else {
            body()
        }
    }

    /// Creates a collection from a prompt and switches to its tab.
    public func promptNewCollection() {
        runModalPrompt {
            guard let name = NamePrompt.ask(title: "新建收藏夹", prompt: "输入名称", confirmTitle: "创建") else { return }
            environment.collections.create(name: name, select: true)
        }
    }

    public func promptNewCollectionAndPin(_ item: ClipItemDTO) {
        runModalPrompt {
            guard let name = NamePrompt.ask(title: "新建收藏夹并收藏", prompt: "输入名称", confirmTitle: "创建并收藏") else { return }
            let created = environment.collections.create(name: name, select: false)
            _ = environment.collections.pin(itemID: item.id, to: created)
            setStatus(.success, "已收藏到「\(created.name)」")
        }
    }

    public func promptRename(collection: CollectionDTO) {
        runModalPrompt {
            guard let name = NamePrompt.ask(
                title: "重命名收藏夹",
                prompt: "输入名称",
                defaultText: collection.name,
                confirmTitle: "重命名"
            ) else { return }
            environment.collections.rename(id: collection.id, name: name)
        }
    }

    public func confirmDelete(collection: CollectionDTO) {
        runModalPrompt {
            guard NamePrompt.confirm(
                title: "删除收藏夹「\(collection.name)」？",
                message: "里面的剪贴板记录不会被删除，仍保留在全部历史中。",
                action: "删除"
            ) else { return }
            environment.collections.delete(id: collection.id)
        }
    }

    public func confirmClearHistory() {
        runModalPrompt {
            guard NamePrompt.confirm(
                title: "清空全部历史？",
                message: "所有剪贴板记录都会被删除，收藏夹里的内容也会一并移除。此操作无法撤销。",
                action: "清空历史",
                requireExplicitConfirm: true
            ) else { return }
            clearHistory()
        }
    }
}
