import AppKit
import Combine
import CombineSchedulers
import KeyboardShortcuts
import QuickReplyCore
import SwiftUI

final class Coordinator: NSObject {
    let store: PhraseStore
    let settings: SettingsStore
    let history: ClipboardHistory

    private let statusBar = StatusBarController()
    private let paste: PasteService
    let peekVM: PeekViewModel
    let managerVM: ManagerViewModel
    let panel: PanelController
    private let doubleTapMonitor = DoubleTapModifierMonitor()
    private var cancellables = Set<AnyCancellable>()
    private var managerWindow: NSWindow?
    private var settingsWindow: NSWindow?

    /// Test seams: replace the modal variable prompt and time source so flows
    /// can run deterministically. Production keeps the defaults.
    var variablePrompt: (([String]) -> [String: String]?)?
    var scheduler: AnySchedulerOf<DispatchQueue> = .main

    init(
        store: PhraseStore = PhraseStore(),
        settings: SettingsStore = SettingsStore(),
        history: ClipboardHistory = ClipboardHistory(),
        paste: PasteService = PasteService()
    ) {
        self.store = store
        self.settings = settings
        self.history = history
        self.paste = paste
        let peekViewModel = PeekViewModel(store: store, history: history)
        peekVM = peekViewModel
        managerVM = ManagerViewModel(store: store, settings: settings)
        panel = PanelController(
            contentSize: NSSize(width: 400, height: 440),
            rootView: PeekView(viewModel: peekViewModel)
        )
        super.init()
    }

    func start() {
        MainMenu.install(
            target: self,
            openManager: #selector(openManagerFromMenu),
            openSettings: #selector(openSettingsFromMenu),
            showAbout: #selector(showAboutFromMenu)
        )
        statusBar.onToggle = { [weak self] in self?.togglePeek() }
        statusBar.onManage = { [weak self] in self?.openManager() }
        statusBar.onSettings = { [weak self] in self?.openSettings() }
        statusBar.onOpenDataFolder = { [weak self] in self?.openDataFolder() }
        statusBar.onAbout = { [weak self] in self?.showAbout() }
        statusBar.triggerDescription = { [weak self] in
            guard let self else { return "搜索浮层" }
            return HotKeys.triggerDescription(settings: settings)
        }

        HotKeys.installDefaultIfNeeded()
        doubleTapMonitor.onDoubleTap = { [weak self] modifier in
            guard let self, self.settings.doubleTapModifier == modifier else { return }
            self.togglePeek()
        }
        // Register the combo first: the sink below fires immediately and must
        // be able to unregister it when double-tap mode is active.
        KeyboardShortcuts.onKeyUp(for: .togglePeek) { [weak self] in
            guard let self, self.settings.hotKeyTrigger == .shortcut else { return }
            self.togglePeek()
        }
        settings.$hotKeyTrigger
            .removeDuplicates()
            .sink { [weak self] trigger in
                self?.applyHotKeyTrigger(trigger)
            }
            .store(in: &cancellables)

        history.start()
        wireFlows()
    }

    /// Callback wiring only; kept out of `start()` so tests can exercise the
    /// flows without registering global hotkeys, menus or the status item.
    func wireFlows() {
        peekVM.onFill = { [weak self] entry, pressEnterOverride in
            self?.fill(entry, pressEnterOverride: pressEnterOverride)
        }
        peekVM.onOpenManager = { [weak self] in
            self?.panel.hide()
            self?.openManager()
        }
        peekVM.onEditPhrase = { [weak self] id in
            self?.panel.hide()
            self?.openManager(selecting: id)
        }

        panel.onUp = { [weak self] in self?.peekVM.moveSelection(-1) }
        panel.onDown = { [weak self] in self?.peekVM.moveSelection(1) }
        panel.onEnter = { [weak self] in self?.peekVM.confirmSelection() }
        panel.onCommandEnter = { [weak self] in self?.peekVM.confirmSelection(pressEnterOverride: false) }
        panel.onQuickFill = { [weak self] index in self?.peekVM.activate(index) }
        panel.onEscape = { [weak self] in self?.dismissPeek() }

        paste.onPasteBlocked = { [weak self] in self?.showPermissionGuide() }
        paste.onWillWritePasteboard = { [weak self] in self?.history.suppress(for: 1.5) }
    }

    /// Unregisters the combo while modifier taps are active so the stored
    /// shortcut neither fires nor blocks its keys.
    private func applyHotKeyTrigger(_ trigger: HotKeyTrigger) {
        if trigger == .doubleTapModifier {
            KeyboardShortcuts.disable(.togglePeek)
            doubleTapMonitor.start()
        } else {
            doubleTapMonitor.stop()
            KeyboardShortcuts.enable(.togglePeek)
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

    /// Esc clears the search first, then the filter, and only then closes.
    private func dismissPeek() {
        if !peekVM.searchText.isEmpty {
            peekVM.searchText = ""
        } else if peekVM.filter != .all {
            peekVM.filter = .all
        } else {
            panel.hide()
        }
    }

    private func fill(_ entry: PeekEntry, pressEnterOverride: Bool?) {
        switch entry {
        case .phrase(let phrase):
            fillPhrase(phrase, pressEnterOverride: pressEnterOverride)
        case .clipboard(let text):
            performPaste(text: text, pressEnter: false, touchId: nil)
        }
    }

    private func fillPhrase(_ phrase: Phrase, pressEnterOverride: Bool?) {
        let pressEnter = pressEnterOverride ?? phrase.pressEnterAfter
        let clipboardText = paste.pasteboardString
        let result = TemplateEngine.expand(phrase.content, clipboard: clipboardText)

        guard !result.customVariables.isEmpty else {
            performPaste(text: result.text, pressEnter: pressEnter, touchId: phrase.id)
            return
        }

        // A custom-variable form needs a real focused dialog, which activates
        // the app; remember the target app so we can hand focus back before pasting.
        let previousApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        let values: [String: String]?
        if let variablePrompt {
            values = variablePrompt(result.customVariables)
        } else {
            values = promptForVariables(result.customVariables)
        }
        guard let values else {
            previousApp?.activate()
            return
        }
        let finalText = TemplateEngine.expand(phrase.content, clipboard: clipboardText, values: values).text
        previousApp?.activate()
        scheduler.schedule(after: scheduler.now.advanced(by: .seconds(0.25))) { [weak self] in
            self?.performPaste(text: finalText, pressEnter: pressEnter, touchId: phrase.id)
        }
    }

    private func performPaste(text: String, pressEnter: Bool, touchId: UUID?) {
        panel.hide()
        // Give focus a moment to return to the previous app before ⌘V.
        scheduler.schedule(after: scheduler.now.advanced(by: .seconds(0.12))) { [weak self] in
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

    @objc private func openManagerFromMenu() { openManager() }
    @objc private func openSettingsFromMenu() { openSettings() }
    @objc private func showAboutFromMenu() { showAbout() }

    private func openManager(selecting id: UUID? = nil) {
        if let id { managerVM.select(id: id) }
        if managerWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "QuickReply · 短语管理"
            window.contentView = NSHostingView(rootView: ManagerView(viewModel: managerVM))
            window.center()
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("ManagerWindow")
            window.minSize = NSSize(width: 900, height: 580)
            window.delegate = self
            managerWindow = window
        }
        NSApp.activate()
        managerWindow?.makeKeyAndOrderFront(nil)
    }

    private func openSettings() {
        if settingsWindow == nil {
            let view = SettingsView(
                settings: settings,
                onOpenDataFolder: { [weak self] in self?.openDataFolder() },
                onClearClipboardHistory: { [weak self] in self?.history.clear() }
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 620),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "QuickReply 设置"
            window.contentView = NSHostingView(rootView: view)
            window.center()
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.delegate = self
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func openDataFolder() {
        NSWorkspace.shared.open(store.fileURL.deletingLastPathComponent())
    }

    private func showAbout() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "QuickReply",
            .applicationVersion: version,
            .credits: NSAttributedString(
                string: "快捷短语，一点即填\nhttps://github.com/cacr92/QuickReply",
                attributes: [.font: NSFont.systemFont(ofSize: 11)]
            ),
        ])
    }

    // MARK: - Permissions

    private func showPermissionGuide() {
        let previousApp = NSWorkspace.shared.frontmostApplication
        let alert = NSAlert()
        alert.messageText = "需要“辅助功能”权限"
        alert.informativeText =
            "QuickReply 需要辅助功能权限，才能把短语粘贴到其他应用的输入框。\n\n请在“系统设置 → 隐私与安全性 → 辅助功能”中勾选“QuickReply”，然后重试（无需重启应用）。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        NSApp.activate()
        let response = alert.runModal()
        if response == .alertFirstButtonReturn,
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        {
            NSWorkspace.shared.open(url)
        }
        previousApp?.activate()
    }
}

extension Coordinator: NSWindowDelegate {
    /// Windows are rebuilt on demand; dropping the hosting view on close
    /// returns SwiftUI's memory while the app keeps sitting in the menu bar.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === managerWindow {
            managerVM.commitDraft()
            window.contentView = nil
            managerWindow = nil
        } else if window === settingsWindow {
            window.contentView = nil
            settingsWindow = nil
        }
    }
}
