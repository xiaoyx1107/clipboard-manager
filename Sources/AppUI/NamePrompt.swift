import AppKit
import AppStorage

/// Modal text-input prompt (NSAlert + text field), used for naming collections.
@MainActor
enum NamePrompt {
    /// Returns the trimmed text, or nil when cancelled or left empty.
    static func ask(title: String, prompt: String, defaultText: String = "") -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "确定")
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
    static func confirm(title: String, message: String, action: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "取消")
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
            guard let name = NamePrompt.ask(title: "新建收藏夹", prompt: "输入名称") else { return }
            environment.collections.create(name: name, select: true)
        }
    }

    public func promptNewCollectionAndPin(_ item: ClipItemDTO) {
        runModalPrompt {
            guard let name = NamePrompt.ask(title: "新建收藏夹并收藏", prompt: "输入名称") else { return }
            let created = environment.collections.create(name: name, select: false)
            _ = environment.collections.pin(itemID: item.id, to: created)
            statusMessage = "已收藏到「\(created.name)」"
        }
    }

    public func promptRename(collection: CollectionDTO) {
        runModalPrompt {
            guard let name = NamePrompt.ask(title: "重命名收藏夹", prompt: "输入名称",
                                            defaultText: collection.name) else { return }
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
                action: "清空"
            ) else { return }
            clearHistory()
        }
    }
}
