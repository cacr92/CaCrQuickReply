import AppKit
import QuickReplyCore
import SwiftUI

@MainActor
final class TemplateFormViewModel: ObservableObject {
    typealias Form = TemplateEngine.Form

    let form: Form
    private var draft: [String: String]
    private let readClipboard: () -> PasteService.TemplateInput?
    private var input: PasteService.TemplateInput?
    private var suppliedText: String?
    private let initiallyExcluded: Set<String>
    @Published private(set) var state: Form.State
    @Published var excluded: Set<String>
    @Published var remember = true

    init(
        form: Form, previous: [String: String], excluded: Set<String>,
        suppliedText: String? = nil,
        readClipboard: @escaping () -> PasteService.TemplateInput?
    ) {
        self.form = form
        self.readClipboard = readClipboard
        self.suppliedText = suppliedText
        self.initiallyExcluded = excluded
        self.excluded = excluded
        draft = form.restoredValues(previous.filter { !excluded.contains($0.key) })
        var snapshot: PasteService.TemplateInput?
        state = form.evaluate(draft) {
            if let suppliedText { return suppliedText }
            snapshot = readClipboard()
            return snapshot.map { $0.text ?? "" }
        }
        input = snapshot
    }

    var activeInput: PasteService.TemplateInput? { state.usesClipboard ? input : nil }

    var submittedExclusions: Set<String> {
        let visible = Set(state.values.keys)
        return initiallyExcluded.subtracting(visible).union(excluded.intersection(visible))
    }

    func update(_ value: String, for name: String) {
        guard let old = state.values[name], old != value else { return }
        draft[name] = value
        state = form.evaluate(draft) {
            if let suppliedText { return suppliedText }
            if input == nil { input = readClipboard() }
            return input.map { $0.text ?? "" }
        }
    }

    func updateSuppliedText(_ text: String) {
        guard suppliedText != nil else { return }
        suppliedText = text
        if state.usesClipboard { state = form.evaluate(draft) { text } }
    }

    static func feedback(_ state: Form.State) -> String? {
        switch state.problem {
        case .invalidValue(let name): return "请检查“\(name)”的格式。"
        case .tooLarge: return "回复超过 1 MiB，请缩短内容。"
        case .unavailableClipboard: return "读取时剪贴板已变化，请取消后重新填写。"
        case .invalidSyntax: return "请检查表单语法。"
        case nil: return state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "回复内容为空。" : nil
        }
    }
}

/// Keep menu tracking inside AppKit. A SwiftUI menu in the modal alert consumed the next field click.
struct FormFieldButton: NSViewRepresentable {
    let name: String
    @ObservedObject var model: TemplateFormViewModel
    var choices: [String]?

    static func exclusion(for name: String, excluded: Set<String>) -> NSButton {
        let button = NSButton(checkboxWithTitle: "不记忆", target: nil, action: nil)
        button.controlSize = .small
        button.state = excluded.contains(name) ? .on : .off
        button.setAccessibilityLabel("\(name) 不记忆")
        button.toolTip = "确认填入后清除这个变量的旧值，以后也不再记住。"
        return button
    }

    @MainActor final class FieldAction: NSObject {
        weak var model: TemplateFormViewModel?
        var name = ""

        @objc func changed(_ button: NSButton) {
            guard let model, model.state.values[name] != nil else { return }
            if let picker = button as? NSPopUpButton {
                guard let value = picker.selectedItem?.representedObject as? String else { return }
                model.update(value, for: name)
            } else if button.state == .on {
                model.excluded.insert(name)
            } else {
                model.excluded.remove(name)
            }
        }
    }

    func makeCoordinator() -> FieldAction { FieldAction() }

    func makeNSView(context: Context) -> NSButton {
        let control: NSButton
        if let choices {
            let picker = NSPopUpButton()
            picker.setAccessibilityIdentifier("formField_\(name)")
            picker.setAccessibilityLabel(name)
            picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            for choice in choices {
                let item = NSMenuItem(title: TextPreview.layoutLabel(choice), action: nil, keyEquivalent: "")
                item.representedObject = choice
                picker.menu?.addItem(item)
            }
            control = picker
        } else {
            control = Self.exclusion(for: name, excluded: model.excluded)
        }
        control.target = context.coordinator
        control.action = #selector(FieldAction.changed(_:))
        return control
    }

    func updateNSView(_ control: NSButton, context: Context) {
        context.coordinator.model = model
        context.coordinator.name = name
        if let picker = control as? NSPopUpButton {
            if let selection = model.state.values[name], let index = choices?.firstIndex(of: selection),
                picker.indexOfSelectedItem != index
            {
                picker.selectItem(at: index)
            }
        } else {
            control.state = model.excluded.contains(name) ? .on : .off
        }
    }
}

struct TemplateFormView: View {
    @ObservedObject var model: TemplateFormViewModel
    var source: String?
    var hasSelection = false

    var body: some View {
        let multiLine = source?.contains(where: \.isNewline) == true
        VStack(alignment: .leading, spacing: 10) {
            if source == nil || !model.state.fields.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.state.fields) { field in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(TextPreview.singleLine(field.name, limit: 45))
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                        .help(field.name)
                                    Spacer()
                                    if let source {
                                        if field.kind == .text || field.kind == .multiline || field.kind == .number {
                                            Button(hasSelection ? "填入所选" : "填入全文") {
                                                model.update(source, for: field.name)
                                            }
                                            .controlSize(.small)
                                            .disabled(source.isEmpty || (field.kind != .multiline && multiLine))
                                            .accessibilityIdentifier("assign_\(field.name)")
                                        }
                                    } else {
                                        FormFieldButton(name: field.name, model: model)
                                            .fixedSize()
                                    }
                                }
                                input(field)
                                    .accessibilityLabel(field.name)
                                    .accessibilityIdentifier("formField_\(field.name)")
                            }
                        }
                    }
                    .padding(5)
                }
            }
            Divider()
            HStack {
                Text("回复预览").font(.headline)
                Spacer()
                if source == nil {
                    Toggle("记住此次填写", isOn: $model.remember)
                        .toggleStyle(.checkbox)
                } else {
                    Text("不记忆变量 · 不自动回车").font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                if let problem = TemplateFormViewModel.feedback(model.state) {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(verbatim: TextPreview.layoutLabel(model.state.text))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("formPreview")
                }
            }
            .padding(10)
            .frame(height: 86)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
        }
    }

    @ViewBuilder private func input(_ field: TemplateEngine.Form.Field) -> some View {
        let binding = Binding(
            get: { model.state.values[field.name] ?? field.initial },
            set: { model.update($0, for: field.name) })
        switch field.kind {
        case .choice(let choices):
            FormFieldButton(name: field.name, model: model, choices: choices)
        case .toggle:
            Toggle(
                "启用",
                isOn: Binding(
                    get: { binding.wrappedValue == "是" },
                    set: { binding.wrappedValue = $0 ? "是" : "否" })
            )
            .toggleStyle(.checkbox)
        case .multiline:
            TextEditor(text: binding)
                .font(.body)
                .frame(height: 64)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
        case .date, .time:
            DatePicker(
                field.name,
                selection: Binding(
                    get: { field.date(from: binding.wrappedValue) ?? .distantPast },
                    set: { binding.wrappedValue = field.value(for: $0) }),
                displayedComponents: field.kind == .date ? .date : .hourAndMinute
            )
            .labelsHidden()
            .datePickerStyle(.field)
        case .text, .number:
            TextField(field.kind == .number ? "请输入数字" : "请输入内容", text: binding)
                .textFieldStyle(.roundedBorder)
        }
    }
}
