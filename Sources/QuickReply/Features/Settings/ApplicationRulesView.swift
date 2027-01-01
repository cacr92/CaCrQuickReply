import AppKit
import QuickReplyCore
import SwiftUI

struct ApplicationRulesView: View {
    @ObservedObject var settings: SettingsStore
    let phrases: [Phrase]
    let applications: [String: String]
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID = "com.apple.Terminal"
    @State private var search = ""

    static func applications(for settings: SettingsStore, includeRunning: Bool) -> [String: String] {
        var names = [
            "com.apple.Terminal": "终端", "com.apple.mail": "邮件", "com.apple.Safari": "Safari",
            "com.apple.MobileSMS": "信息", "com.apple.TextEdit": "文本编辑", "com.apple.Notes": "备忘录",
        ]
        if includeRunning {
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                guard let id = app.bundleIdentifier, names[id] == nil else { continue }
                names[id] = app.localizedName ?? id
            }
        }
        for id in settings.applicationRules.keys where names[id] == nil {
            names[id] = id
        }
        return names
    }

    private var rule: ApplicationRule { settings.applicationRules[selectedID] ?? ApplicationRule() }

    private func binding<Value>(_ field: WritableKeyPath<ApplicationRule, Value>) -> Binding<Value> {
        let id = selectedID
        return Binding {
            (settings.applicationRules[id] ?? ApplicationRule())[keyPath: field]
        } set: { value in
            var updated = settings.applicationRules[id] ?? ApplicationRule()
            updated[keyPath: field] = value
            settings.setRule(updated, for: id)
        }
    }

    private var phraseOptions: [Phrase] {
        let query = FuzzySearch.prepare(search)
        var options = Array(
            phrases.lazy.filter { phrase in
                query.map { FuzzySearch.score($0, phrase: phrase) != nil } ?? true
            }.prefix(40))
        if let preferred = rule.preferredPhraseID, !options.contains(where: { $0.id == preferred }),
            let item = phrases.first(where: { $0.id == preferred })
        {
            options.append(item)
        }
        return options
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("应用与填入规则", systemImage: "app.badge")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("ruleDone")
            }
            .padding(18)
            Divider()
            Form {
                Section {
                    Picker("目标应用", selection: $selectedID) {
                        ForEach(applications.keys.sorted(), id: \.self) { id in
                            Text(applications[id] ?? id).tag(id)
                        }
                    }
                    .accessibilityIdentifier("ruleApplication")
                    .onChange(of: selectedID) { _, _ in search = "" }
                } footer: {
                    Text("规则自动保存。找不到应用时，请启动该应用后重新打开此页。")
                }

                Section("优先显示") {
                    let groups = PhraseGroupSnapshot(phrases: phrases).groups
                    Picker("分组", selection: binding(\.preferredGroup)) {
                        Text("无偏好").tag(nil as String?)
                        ForEach(groups, id: \.self) { group in
                            Text(PhraseStore.groupTitle(group, among: groups)).tag(Optional(group))
                        }
                        if let missing = rule.preferredGroup, !groups.contains(missing) {
                            Text("分组已移除").tag(Optional(missing))
                        }
                    }
                    .accessibilityIdentifier("ruleGroup")
                    if phrases.count > 40 {
                        TextField("查找优先短语", text: $search, prompt: Text("输入关键词，最多显示 40 条匹配"))
                    }
                    let options = phraseOptions
                    Picker("短语", selection: binding(\.preferredPhraseID)) {
                        Text("无偏好").tag(nil as UUID?)
                        ForEach(options) { phrase in
                            Text(TextPreview.singleLine(phrase.displayTitle, limit: 32)).tag(Optional(phrase.id))
                        }
                        if let missing = rule.preferredPhraseID, !options.contains(where: { $0.id == missing }) {
                            Text("短语已移除").tag(Optional(missing))
                        }
                    }
                    .accessibilityIdentifier("rulePhrase")
                }

                Section {
                    Picker("自动回车", selection: binding(\.returnPolicy)) {
                        Text("跟随短语").tag(ApplicationRule.ReturnPolicy.inherit)
                        Text("仅填入").tag(ApplicationRule.ReturnPolicy.never)
                        Text("确认焦点后回车").tag(ApplicationRule.ReturnPolicy.verifiedFocus)
                    }
                    .accessibilityIdentifier("ruleReturn")
                    Toggle("禁用单条短语快捷键", isOn: binding(\.blockShortcuts))
                        .accessibilityIdentifier("ruleShortcuts")
                    Toggle("此应用在前台时不记录剪贴板", isOn: binding(\.excludeFromHistory))
                        .accessibilityIdentifier("ruleHistory")
                } header: {
                    Text("填入与隐私")
                } footer: {
                    Text("仅对已开启自动回车的短语生效。选择确认焦点后，无法核对输入框时只填入文字。")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(selectedID).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button("恢复此应用的默认值") { settings.setRule(ApplicationRule(), for: selectedID) }
                    .disabled(settings.applicationRules[selectedID] == nil)
                    .accessibilityIdentifier("ruleReset")
            }
            .padding(16)
        }
        .frame(width: 470, height: 564)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
