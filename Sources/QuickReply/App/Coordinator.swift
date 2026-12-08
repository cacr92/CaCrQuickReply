import AppKit
import SwiftUI
import QuickReplyCore

final class Coordinator {
    let store = PhraseStore()
    let settings = SettingsStore()
    let history = ClipboardHistory()

    private let statusBar = StatusBarController()
    private let paste = PasteService()
    private let hotKeys = HotKeyManager()
    private let peekVM: PeekViewModel
    private let panel: PanelController
    private var managerWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var isRevertingHotKey = false

    init() {
        let peekViewModel = PeekViewModel(store: store, history: history)
        peekVM = peekViewModel
        panel = PanelController(
            contentSize: NSSize(width: 400, height: 440),
            rootView: PeekView(viewModel: peekViewModel)
        )
    }

    func start() {
        statusBar.onToggle = { [weak self] in self?.togglePeek() }
        statusBar.onManage = { [weak self] in self?.openManager() }
        statusBar.onSettings = { [weak self] in self?.openSettings() }

        peekVM.onFill = { [weak self] entry in self?.fill(entry) }

        panel.onUp = { [weak self] in self?.peekVM.moveSelection(-1) }
        panel.onDown = { [weak self] in self?.peekVM.moveSelection(1) }
        panel.onEnter = { [weak self] in self?.peekVM.confirmSelection() }
        panel.onEscape = { [weak self] in self?.panel.hide() }

        paste.onPasteBlocked = { [weak self] in self?.showPermissionGuide() }
        paste.onWillWritePasteboard = { [weak self] in self?.history.suppress(for: 1.5) }

        settings.onHotKeyChanged = { [weak self] code, modifiers, _ in
            self?.applyHotKey(code: code, modifiers: modifiers)
        }

        history.start()
        _ = hotKeys.register(keyCode: settings.hotKeyCode, modifiers: settings.hotKeyModifiers) { [weak self] in
            self?.togglePeek()
        }
    }

    // MARK: - Peek panel

    private func togglePeek() {
        if panel.isVisible {
            panel.hide()
        } else if panel.canReopenNow {
            peekVM.reset()
            panel.show(relativeTo: statusBar.button)
        }
    }

    private func fill(_ entry: PeekEntry) {
        switch entry {
        case .phrase(let phrase):
            fillPhrase(phrase)
        case .clipboard(let text):
            performPaste(text: text, pressEnter: false, touchId: nil)
        }
    }

    private func fillPhrase(_ phrase: Phrase) {
        let clipboardText = NSPasteboard.general.string(forType: .string)
        let result = TemplateEngine.expand(phrase.content, clipboard: clipboardText)

        guard !result.customVariables.isEmpty else {
            performPaste(text: result.text, pressEnter: phrase.pressEnterAfter, touchId: phrase.id)
            return
        }

        // A custom-variable form needs a real focused dialog, which activates
        // the app; remember the target app so we can hand focus back before pasting.
        let previousApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        guard let values = promptForVariables(result.customVariables) else { return }
        let finalText = TemplateEngine.expand(phrase.content, clipboard: clipboardText, values: values).text
        previousApp?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.performPaste(text: finalText, pressEnter: phrase.pressEnterAfter, touchId: phrase.id)
        }
    }

    private func performPaste(text: String, pressEnter: Bool, touchId: UUID?) {
        panel.hide()
        // Give focus a moment to return to the previous app before ⌘V.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.paste.fill(
                text,
                pressEnter: pressEnter,
                restoreClipboard: self.settings.restoreClipboard,
                restoreDelay: self.settings.restoreDelay
            )
            if let touchId {
                self.store.touch(id: touchId)
            }
        }
    }

    private func promptForVariables(_ names: [String]) -> [String: String]? {
        let alert = NSAlert()
        alert.messageText = "填写短语变量"
        alert.informativeText = "这条短语包含自定义变量，填写后将填入当前输入框。"
        alert.addButton(withTitle: "填入")
        alert.addButton(withTitle: "取消")

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6

        var fields: [(String, NSTextField)] = []
        for name in names {
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            let field = NSTextField()
            field.placeholderString = name
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 240).isActive = true
            stack.addArrangedSubview(label)
            stack.addArrangedSubview(field)
            fields.append((name, field))
        }
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: CGFloat(names.count) * 52)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = fields.first?.1

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        var values: [String: String] = [:]
        for (name, field) in fields {
            values[name] = field.stringValue
        }
        return values
    }

    // MARK: - Windows

    private func openManager() {
        if managerWindow == nil {
            let viewModel = ManagerViewModel(store: store, settings: settings)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "QuickReply · 短语管理"
            window.contentView = NSHostingView(rootView: ManagerView(viewModel: viewModel))
            window.center()
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("ManagerWindow")
            managerWindow = window
        }
        NSApp.activate()
        managerWindow?.makeKeyAndOrderFront(nil)
    }

    private func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "QuickReply · 设置"
            window.contentView = NSHostingView(rootView: SettingsView(settings: settings))
            window.center()
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Hot key

    private func applyHotKey(code: UInt32, modifiers: UInt32) {
        guard !isRevertingHotKey else { return }
        let succeeded = hotKeys.register(keyCode: code, modifiers: modifiers) { [weak self] in
            self?.togglePeek()
        }
        if succeeded {
            settings.markHotKeyValid()
        } else {
            isRevertingHotKey = true
            settings.revertHotKey()
            isRevertingHotKey = false
            let alert = NSAlert()
            alert.messageText = "快捷键不可用"
            alert.informativeText = "这个组合可能已被其他应用占用，请换一个。"
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    // MARK: - Permissions

    private func showPermissionGuide() {
        let previousApp = NSWorkspace.shared.frontmostApplication
        let alert = NSAlert()
        alert.messageText = "需要“辅助功能”权限"
        alert.informativeText = "QuickReply需要辅助功能权限，才能把短语粘贴到其他应用的输入框。\n\n请在“系统设置 → 隐私与安全性 → 辅助功能”中勾选“QuickReply”，然后重试（无需重启应用）。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        NSApp.activate()
        let response = alert.runModal()
        if response == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        previousApp?.activate()
    }
}
