import AppCore
import AppKit
import AppStorage
import SwiftUI

/// Small window to view/edit an item's text before copying or pasting.
/// `item == nil` creates a new text item.
@MainActor
public final class ItemEditorController: NSObject {
    private let viewModel: HistoryViewModel
    private var window: NSWindow?
    private var textView: NSTextView?
    private var imageView: NSImageView?
    private var titleLabel: NSTextField?
    private var editBox: NSBox?
    private var item: ClipItemDTO?

    public init(viewModel: HistoryViewModel) {
        self.viewModel = viewModel
    }

    public func show(item: ClipItemDTO?) {
        self.item = item
        if window == nil { window = buildWindow() }
        guard let window, let textView, let imageView, let titleLabel, let editBox else { return }

        let text = item.flatMap { viewModel.environment.store.fullText(for: $0) } ?? ""
        textView.string = text
        imageView.image = nil

        if let item, item.type == .image, let data = viewModel.environment.store.payloadData(for: item) {
            imageView.image = NSImage(data: data)
            imageView.isHidden = false
            editBox.isHidden = true
            titleLabel.stringValue = "图片预览"
        } else {
            imageView.isHidden = true
            editBox.isHidden = false
            titleLabel.stringValue = item == nil ? "新建文本项" : "编辑内容"
        }
        window.title = item == nil ? "ClipDeck · 新建文本项" : "ClipDeck · 编辑项目"
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if editBox.isHidden == false { window.makeFirstResponder(textView) }
    }

    private func close() {
        window?.orderOut(nil)
    }

    // MARK: - Actions

    @objc private func cancel() { close() }

    @objc private func saveAndCopy() {
        guard commit() else { return }
        if let item = item {
            viewModel.environment.pasteService.copy(item)
        } else {
            viewModel.environment.pasteService.copyRawText(currentText)
        }
        close()
    }

    @objc private func saveAndPaste() {
        guard commit() else { return }
        let target = viewModel.environment.targetApp
        close()
        if let item = item {
            viewModel.environment.pasteService.paste(item, into: target, prepareForInjection: {})
        } else {
            viewModel.environment.pasteService.pasteRawText(currentText, into: target, prepareForInjection: {})
        }
    }

    private var currentText: String { textView?.string ?? "" }

    /// Persists edits; returns false (and keeps the window) when the text is empty.
    private func commit() -> Bool {
        let text = currentText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if let item {
            guard let saved = viewModel.updateText(id: item.id, text: text) else { return false }
            self.item = saved
        } else {
            self.item = viewModel.createTextItem(text: text)
        }
        return item != nil
    }

    // MARK: - Window construction

    private func buildWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false

        let title = NSTextField(labelWithString: "编辑内容")
        title.font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .large), weight: .semibold)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        let text = NSTextView()
        text.isRichText = false
        text.allowsUndo = true
        text.font = NSFont.systemFont(ofSize: 14)
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.textContainerInset = NSSize(width: 8, height: 8)
        scroll.documentView = text
        let editBox = NSBox()
        editBox.boxType = .custom
        editBox.borderWidth = 0
        editBox.contentView = scroll
        editBox.contentViewMargins = .zero

        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.isHidden = true

        let buttons = NSStackView(views: [
            button("取消", action: #selector(cancel), key: ""),
            button("保存并复制", action: #selector(saveAndCopy), key: "\r"),
            button("保存并粘贴", action: #selector(saveAndPaste), key: "p"),
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.alignment = .right
        buttons.distribution = .fillEqually

        let stack = NSStackView(views: [title, editBox, image, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setCustomSpacing(0, after: editBox)
        window.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -16),
            editBox.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        titleLabel = title
        textView = text
        imageView = image
        self.editBox = editBox
        return window
    }

    private func button(_ title: String, action: Selector, key: String) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.keyEquivalent = key
        return button
    }
}
