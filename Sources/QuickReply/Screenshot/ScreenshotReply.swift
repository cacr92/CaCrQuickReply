import AppKit
import Combine
import QuickReplyCore
import SwiftUI

@MainActor
final class ScreenshotReplyModel: NSObject, ObservableObject {
    enum Action { case cancel, fill, copy, create }

    let phrases: [Phrase]
    private let date: Date
    private(set) var phraseID: UUID?
    @Published private(set) var editor: TemplateFormViewModel?
    @Published var selection: TextSelection?
    @Published var source: String {
        didSet {
            guard source != oldValue else { return }
            selection = nil
            editor?.updateSuppliedText(source)
        }
    }

    init(text: String, phrases: [Phrase], date: Date) {
        source = text
        self.phrases = phrases
        self.date = date
        super.init()
        choose(nil)
    }

    var selectedText: String? {
        guard let selection, !selection.isInsertion else { return nil }
        let ranges: [Range<String.Index>]
        switch selection.indices {
        case .selection(let range): ranges = [range]
        case .multiSelection(let set): ranges = Array(set.ranges)
        @unknown default: return nil
        }
        var parts: [String] = []
        for range in ranges {
            guard range.lowerBound >= source.startIndex, range.upperBound <= source.endIndex,
                let start = range.lowerBound.samePosition(in: source),
                let end = range.upperBound.samePosition(in: source)
            else { return nil }
            if start < end { parts.append(String(source[start..<end])) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    var excerpt: String { selectedText ?? source }

    var reply: String? {
        guard let state = editor?.state, TemplateFormViewModel.feedback(state) == nil else { return nil }
        return state.text
    }

    func choose(_ id: UUID?) {
        let template: String
        if let id {
            guard let phrase = phrases.first(where: { $0.id == id }), !phrase.hasAttachments else { return }
            template = phrase.content
        } else {
            template = TemplateEngine.Form.prefix + "{clipboard}"
        }
        phraseID = id
        // OCR text stays literal, including braces. Never read the pasteboard or saved answers into this draft.
        editor = (try? TemplateEngine.Form(template, date: date, allowPlainTemplate: true)).map { form in
            TemplateFormViewModel(form: form, previous: [:], excluded: [], suppliedText: source, readClipboard: { nil })
        }
    }

    @objc func phraseChanged(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard index >= 0 && index <= phrases.count else { return }
        choose(index == 0 ? nil : phrases[index - 1].id)
    }
}

private struct ReplyPhrasePicker: NSViewRepresentable {
    let model: ScreenshotReplyModel

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton()
        button.setAccessibilityIdentifier("replyPhrase")
        button.setAccessibilityLabel("回复短语")
        button.addItem(withTitle: "直接使用识别文字")
        for phrase in model.phrases {
            let name = TextPreview.singleLine(phrase.displayTitle, limit: 56)
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.toolTip = TextPreview.singleLine(phrase.content)
            button.menu?.addItem(item)
        }
        button.target = model
        button.action = #selector(ScreenshotReplyModel.phraseChanged(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let index = model.phrases.firstIndex { $0.id == model.phraseID }.map { $0 + 1 } ?? 0
        if button.indexOfSelectedItem != index { button.selectItem(at: index) }
    }
}

struct ScreenshotReplyView: View {
    @ObservedObject var model: ScreenshotReplyModel
    let finish: (ScreenshotReplyModel.Action) -> Void

    var body: some View {
        let selection = model.selectedText
        let excerpt = selection ?? model.source
        let empty = excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("识别文字").font(.headline)
                Spacer()
                Button(selection == nil ? "复制全文" : "复制所选") { finish(.copy) }
                    .disabled(empty)
                    .accessibilityIdentifier("replyCopy")
                Button("新建短语") { finish(.create) }
                    .disabled(empty)
                    .help("将选中的文字保存为新短语。没有选择时使用全文。")
                    .accessibilityIdentifier("replyCreate")
            }
            TextEditor(text: $model.source, selection: $model.selection)
                .font(.system(size: 14, design: .monospaced))
                .frame(
                    minHeight: 64, idealHeight: 88,
                    maxHeight: model.editor?.state.fields.isEmpty == false ? 88 : .infinity
                )
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                .accessibilityLabel("校对识别文字")
                .accessibilityIdentifier("replySource")
            HStack {
                Text("回复短语").font(.headline)
                ReplyPhrasePicker(model: model)
                    .frame(maxWidth: .infinity)
            }
            if let editor = model.editor {
                if model.phraseID != nil && editor.state.usesClipboard {
                    Text("本次 {clipboard} 使用上方校对后的全文。").font(.caption).foregroundStyle(.secondary)
                }
                TemplateFormView(model: editor, source: excerpt, hasSelection: selection != nil)
                    .id(model.phraseID)
            } else {
                Label("表单语法有误，请更换短语或直接使用识别文字。", systemImage: "exclamationmark.triangle")
                Spacer()
            }
        }
    }
}

@MainActor
enum ScreenshotReplyPrompt {
    static func present(_ model: ScreenshotReplyModel) -> ScreenshotReplyModel.Action {
        let alert = AppAlert.make(
            message: "取字并回复", informative: "请校对文字。选择短语后，可选中文字填入对应字段。",
            buttons: ["填入", "取消"])
        let height = min(510, (NSScreen.main?.visibleFrame.height ?? 780) * 0.60)
        var extra: ScreenshotReplyModel.Action?
        let content = ScreenshotReplyView(model: model) { action in
            extra = action
            NSApp.stopModal(withCode: .alertThirdButtonReturn)
        }
        let host = NSHostingView(rootView: content.frame(width: 490, height: height))
        host.frame.size = NSSize(width: 490, height: height)
        alert.accessoryView = host
        let subscription = model.$editor.map { editor -> AnyPublisher<Bool, Never> in
            guard let editor else { return Just(false).eraseToAnyPublisher() }
            return editor.$state.map { TemplateFormViewModel.feedback($0) == nil }.eraseToAnyPublisher()
        }.switchToLatest().sink { [weak button = alert.buttons.first] enabled in
            button?.isEnabled = enabled
        }
        defer { subscription.cancel() }
        let response = alert.runModal()
        if let extra { return extra }
        return response == .alertFirstButtonReturn ? .fill : .cancel
    }
}
