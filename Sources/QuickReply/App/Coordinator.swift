import AppKit
import Combine
import KeyboardShortcuts
import QuickReplyCore
import SwiftUI

@MainActor
final class Coordinator: NSObject {
    let store: PhraseStore
    let settings: SettingsStore
    let history: ClipboardHistory

    let statusBar = StatusBarController()
    private let presentation: WindowPresentation
    private var urlCommands = URLCommandQueue()
    private var pendingReopen = false
    private let paste: PasteService
    private var latestFillID = UUID()
    private var isReplyingToScreenshot = false
    private let screenshot: ScreenshotCoordinator
    let peekVM: PeekViewModel
    let managerVM: ManagerViewModel
    let panel: PanelController
    let doubleTapMonitor = DoubleTapModifierMonitor()
    private var updater: AppUpdater?
    private var cancellables = Set<AnyCancellable>()
    private var isFinishingWrites = false
    private(set) var managerWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var registeredPhraseShortcuts = Set<UUID>()
    private static let onboardingKey = "didCompleteOnboarding"

    /// UI tests get a per-run defaults suite so settings left behind by one run
    /// never leak into the next.
    nonisolated static var defaults: UserDefaults {
        UITestMode.defaultsSuite().flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    /// Test seams: replace the modal variable prompt and time source so flows
    /// can run deterministically. Production keeps the defaults.
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var bundleIDForPID: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
    var targetAccess: (String?) -> TargetAccess = { _ in .unknown }
    var screenAccess: () -> Bool = { false }
    var variablePrompt: (([String]) -> [String: String]?)?
    var formPrompt: ((TemplateFormViewModel) -> Bool)?
    var screenshotReplyPrompt: ((ScreenshotReplyModel) -> ScreenshotReplyModel.Action)?
    var templateDate: () -> Date = { Date() }
    var scheduler: AppScheduler = .main
    /// Test seam; production checks the real screenshot coordinator.
    var captureUIActive: (() -> Bool)?
    /// Test seam; production asks for accessibility authoritatively because
    /// preflight can lag behind a fresh grant.
    var ensureDoubleTapAccess: () -> Bool = {
        AccessibilityPermission.ensure(
            hasAccess: { AccessibilityPermission.hasAccess() },
            requestAccess: { AccessibilityPermission.requestIfNeeded() })
    }
    var isShortcutEnabled: (KeyboardShortcuts.Name) -> Bool = { _ in false }
    /// Deleting a phrase disables its shortcut name in KeyboardShortcuts, so
    /// re-registering one (undo) must enable it again.
    var enablePhraseShortcut: (KeyboardShortcuts.Name) -> Void = { _ in }
    var registerShortcut: (KeyboardShortcuts.Name, @escaping () -> Void) -> Void = { _, _ in }
    var removeShortcut: (KeyboardShortcuts.Name) -> Void = { _ in }
    /// Saves also happen outside the manager page; surface failures instead of
    /// letting the user believe the change reached disk.
    var showSaveError: (String) -> Void = Coordinator.presentSaveErrorAlert
    /// The manager page shows a banner, but the user may never open it; tell
    /// them once at startup that the library was rebuilt from a corrupt file.
    var showRecoveryNotice: (String) -> Void = Coordinator.presentRecoveryNoticeAlert

    init(
        store: PhraseStore = PhraseStore(),
        settings: SettingsStore = SettingsStore(defaults: Coordinator.defaults),
        history: ClipboardHistory = ClipboardHistory(),
        paste: PasteService = PasteService(),
        presentation: WindowPresentation
    ) {
        self.presentation = presentation
        self.store = store
        self.settings = settings
        self.history = history
        self.paste = paste
        screenshot = ScreenshotCoordinator(settings: settings)
        let peekViewModel = PeekViewModel(store: store, history: history, settings: settings)
        peekVM = peekViewModel
        managerVM = ManagerViewModel(store: store, settings: settings)
        panel = PanelController(
            contentSize: PeekView.panelSize,
            rootView: PeekView(viewModel: peekViewModel), presentation: presentation
        )
        super.init()
        peekViewModel.isPresented = { [weak panel] in panel?.isVisible == true }
        store.$saveError
            .removeDuplicates()
            .compactMap { $0 }
            .sink { [weak self] message in
                guard let self, !self.isFinishingWrites else { return }
                self.showSaveError(message)
            }
            .store(in: &cancellables)
        store.$recoveryNotice
            .removeDuplicates()
            .compactMap { $0 }
            .sink { [weak self] message in self?.showRecoveryNotice(message) }
            .store(in: &cancellables)
    }

    func start() {
        // Only the application lifecycle may register system-wide shortcuts.
        isShortcutEnabled = { KeyboardShortcuts.isEnabled(for: $0) }
        enablePhraseShortcut = { KeyboardShortcuts.enable($0) }
        registerShortcut = { name, action in KeyboardShortcuts.onKeyUp(for: name, action: action) }
        removeShortcut = { name in
            KeyboardShortcuts.removeHandler(for: name)
            KeyboardShortcuts.disable(name)
        }
        updater = AppUpdater()
        MainMenu.install(
            target: self,
            openManager: #selector(openManagerFromMenu),
            openSettings: #selector(openSettingsFromMenu),
            showAbout: #selector(showAboutFromMenu),
            checkForUpdates: updater == nil ? nil : #selector(checkForUpdatesFromMenu),
            captureArea: #selector(captureAreaFromMenu),
            captureScrolling: #selector(captureScrollingFromMenu)
        )
        if !store.isReadOnly {
            HotKeys.prepareForLaunch(
                defaults: Self.defaults, phraseIDs: store.phrases.map(\.id),
                storedNames: KeyboardShortcuts.storedNames,
                get: managerVM.getShortcut, set: managerVM.setShortcut)
        }
        screenshot.onPermissionDenied = { [weak self] in self?.showScreenRecordingGuide() }
        settings.$appTheme
            .removeDuplicates()
            .sink { theme in NSApp.appearance = theme.appearance }
            .store(in: &cancellables)

        doubleTapMonitor.onDoubleTap = { [weak self] modifier in
            guard let self, self.settings.doubleTapModifier == modifier else { return }
            self.togglePeek()
        }
        // Register the combo first: the sink below fires immediately and must
        // be able to unregister it when double-tap mode is active.
        wireShortcutHandlers { [weak self] in self?.captureAreaFromMenu() }
        settings.$hotKeyTrigger
            .removeDuplicates()
            .sink { [weak self] trigger in
                self?.applyHotKeyTrigger(trigger)
            }
            .store(in: &cancellables)
        #if QUICKREPLY_UI_TEST
            if UITestMode.isActive(), ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_INACTIVE_SHORTCUTS"] == "1"
            {
                KeyboardShortcuts.disable(.togglePeek, .screenshot)
            }
        #endif
        // Granting accessibility happens in System Settings; retry when the
        // user comes back instead of requiring another trigger toggle.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.resumeDoubleTapMonitorIfNeeded() }
            .store(in: &cancellables)

        history.start()
        wireFlows(installSystemIntegrations: true)
        showOnboardingIfNeeded()
        #if QUICKREPLY_UI_TEST
            if UITestMode.isActive(),
                ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_UPDATE_PROMPT"] == "1"
            {
                Task { @MainActor in
                    _ = UpdateInstallPrompt.present(version: "1.0.3")
                }
            }
        #endif
    }

    // Saved combinations can outlive a failed or disabled registration.
    private func enabledHint(_ name: KeyboardShortcuts.Name) -> String? {
        guard isShortcutEnabled(name) else { return nil }
        return managerVM.getShortcut(name)?.description
    }

    func wireShortcutHandlers(onScreenshot: @escaping () -> Void) {
        registerShortcut(.screenshot, onScreenshot)
        registerShortcut(.togglePeek) { [weak self] in
            guard let self, self.settings.hotKeyTrigger == .shortcut else { return }
            self.togglePeek()
        }
    }

    /// Debounced phrase-list changes for shortcut and quick-menu reconciliation.
    func phraseChangePublisher() -> AnyPublisher<[Phrase], Never> {
        store.$phrases
            .debounce(for: .milliseconds(250), scheduler: scheduler)
            .eraseToAnyPublisher()
    }

    /// Groups for the status bar's direct-fill menu: same groups and manual
    /// order as the manager sidebar, so no group is missing or phantom there.
    static func quickGroups(for phrases: [Phrase]) -> [QuickPhraseGroup] {
        func entry(_ phrase: Phrase) -> QuickPhraseGroup.Entry {
            (phrase.displayTitle, phrase.id, phrase.isFavorite)
        }
        let sorted = PhraseStore.manualOrdered(phrases)
        // Group after sorting to preserve manual order without rescanning the library for each submenu.
        var buckets = Dictionary(grouping: sorted) { PhraseStore.normalizedGroup($0.group) ?? "" }
        let ungrouped = buckets.removeValue(forKey: "") ?? []
        let names = buckets.keys.sorted()
        var groups = names.map { name in
            QuickPhraseGroup(
                title: PhraseStore.groupTitle(name, among: names),
                phrases: (buckets[name] ?? []).map(entry))
        }
        if !ungrouped.isEmpty {
            groups.append(QuickPhraseGroup(title: "未分组", phrases: ungrouped.map(entry)))
        }
        return groups
    }

    private func updateQuickGroups(_ phrases: [Phrase]) {
        // Use the emitted snapshot, not `store.phrases`: @Published fires in
        // willSet, before `store` reflects the change.
        statusBar.quickGroups = Self.quickGroups(for: phrases)
    }

    /// Callback wiring only; kept out of `start()` so tests can exercise the
    /// flows without registering global hotkeys, menus or the status item.
    func wireFlows(installSystemIntegrations: Bool = false) {
        #if QUICKREPLY_UI_TEST
            if installSystemIntegrations, UITestMode.isActive() {
                screenAccess = { UITestMode.screenRecordingAccessOverride() ?? false }
                if ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_RECEIVER"] == "1" {
                    paste.describeTarget = { _ in
                        FillReport.Target(name: "测试输入框", bundleID: Bundle.main.bundleIdentifier)
                    }
                    targetAccess = { _ in
                        switch ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_TARGET_ACCESS"] {
                        case "granted": return .granted
                        case "denied": return .notGranted
                        default: return .unknown
                        }
                    }
                }
            }
        #endif
        if installSystemIntegrations, !UITestMode.isActive() {
            screenAccess = ScreenshotService.hasScreenRecordingPermission
            targetAccess = TargetAccess.current(for:)
            paste.describeTarget = { pid in
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                    let name = app.localizedName ?? app.bundleIdentifier
                else { return nil }
                return FillReport.Target(name: name, bundleID: app.bundleIdentifier)
            }
            history.frontmostBundleID = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
                .sink { [weak settings] _ in settings?.refreshClipboardDeadline() }
                .store(in: &cancellables)
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
                .sink { [weak history] notification in
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    history?.applicationActivated(app?.bundleIdentifier)
                }
                .store(in: &cancellables)
        }
        settings.$applicationRules
            .map { Set($0.compactMap { $0.value.excludeFromHistory ? $0.key : nil }) }
            .removeDuplicates()
            .sink { [weak history] in history?.excludedBundleIDs = $0 }
            .store(in: &cancellables)
        settings.$clipboardHistoryPaused
            .removeDuplicates()
            .sink { [weak history] paused in history?.isPaused = paused }
            .store(in: &cancellables)
        settings.$clipboardPlainTextOnly
            .removeDuplicates()
            .sink { [weak history] in history?.plainTextOnly = $0 }
            .store(in: &cancellables)
        settings.$skipSensitiveCopies
            .removeDuplicates()
            .sink { [weak history] in history?.skipSensitive = $0 }
            .store(in: &cancellables)
        settings.$ignoreNextCopy
            .removeDuplicates()
            .sink { [weak history] in history?.ignoreNext = $0 }
            .store(in: &cancellables)
        history.onIgnoredCopy = { [weak settings] in settings?.ignoreNextCopy = false }
        statusBar.clipboardSettings = settings
        statusBar.onClipboardRules = { [weak self] in
            self?.panel.hide()
            self?.openSettings()
        }
        peekVM.onClipboardRules = statusBar.onClipboardRules
        statusBar.onToggle = { [weak self] in self?.togglePeek() }
        statusBar.onCaptureArea = { [weak self] in self?.captureAreaFromMenu() }
        statusBar.onCaptureScrolling = { [weak self] in self?.captureScrollingFromMenu() }
        statusBar.onManage = { [weak self] in self?.openManager() }
        statusBar.onSettings = { [weak self] in self?.openSettings() }
        statusBar.onOpenDataFolder = { [weak self] in self?.openDataFolder() }
        statusBar.onAbout = { [weak self] in self?.showAbout() }
        if updater != nil {
            statusBar.onCheckForUpdates = { [weak self] in self?.updater?.checkForUpdates() }
        }
        statusBar.onQuickFill = { [weak self] id in
            guard let self, let phrase = self.store.phrase(id: id) else { return }
            self.fillPhrase(phrase, pressEnterOverride: nil)
        }
        statusBar.shortcutHints = { [weak self] in
            guard let self else { return (nil, nil) }
            return (
                HotKeys.triggerHint(settings: settings, shortcut: enabledHint(.togglePeek)),
                enabledHint(.screenshot)
            )
        }

        peekVM.onOpenManager = { [weak self] in
            self?.panel.hide()
            self?.openManager()
        }
        peekVM.onEditPhrase = { [weak self] id in
            self?.panel.hide()
            self?.openManager(selecting: id)
        }
        peekVM.onCreatePhrase = { [weak self] text in
            guard let self else { return }
            self.panel.hide()
            self.saveServiceText(text)
        }

        panel.onUp = { [weak self] in self?.peekVM.moveSelection(-1) }
        panel.onDown = { [weak self] in self?.peekVM.moveSelection(1) }
        panel.onEnter = { [weak self] in self?.peekVM.confirmSelection() }
        panel.onCommandEnter = { [weak self] in self?.peekVM.confirmSelection(pressEnterOverride: false) }
        panel.onQuickFill = { [weak self] index in self?.peekVM.activate(index) }
        panel.onActions = { [weak self] in self?.peekVM.toggleActions() }
        panel.onHide = { [weak self] in self?.peekVM.closeActions() }
        peekVM.previewPlacement = { [weak panel] in panel?.previewPlacement() ?? .inline }
        panel.onEscape = { [weak self] in self?.dismissPeek() }

        paste.onPasteBlocked = { [weak self] in self?.showPermissionGuide() }
        paste.onPasteFailed = { [weak self] failure in self?.showPasteFailureGuide(failure) }
        paste.onPasteboardWrite = { [weak self] changeCount in
            self?.history.ignore(changeCount: changeCount)
        }
        screenshot.onTextCopied = paste.onPasteboardWrite
        // Flows are connected, so commands that arrived during a cold launch
        // can run now instead of being dropped.
        if installSystemIntegrations { statusBar.install() }
        let commands = urlCommands.markReady()
        // An explicit search or fill must not be replaced by an empty panel.
        if pendingReopen && commands.isEmpty { handleReopen() }
        pendingReopen = false
        for command in commands {
            perform(command)
        }
        // A text edit republishes the whole list on every keystroke; coalesce
        // the shortcut/menu work so it runs once the draft settles.
        phraseChangePublisher()
            .sink { [weak self] phrases in
                // Use the emitted value: @Published fires in willSet, before
                // `store.phrases` reflects the change.
                if installSystemIntegrations { self?.reconcilePhraseShortcuts(phrases) }
                self?.updateQuickGroups(phrases)
            }
            .store(in: &cancellables)
    }

    /// Deleted phrases must release both their handler and their system hotkey;
    /// the stored shortcut itself stays so undo can re-register it.
    func reconcilePhraseShortcuts(_ phrases: [Phrase]) {
        for id in Self.removedShortcutIDs(
            registered: registeredPhraseShortcuts, phrases: phrases)
        {
            removeShortcut(.phrase(id))
            registeredPhraseShortcuts.remove(id)
        }
        registerPhraseShortcuts(phrases)
    }

    nonisolated static func removedShortcutIDs(
        registered: Set<UUID>,
        phrases: [Phrase]
    ) -> Set<UUID> {
        registered.subtracting(phrases.map(\.id))
    }

    /// Registers one handler per phrase; the list sink reconciles removals.
    private func registerPhraseShortcuts(_ phrases: [Phrase]) {
        for phrase in phrases where registeredPhraseShortcuts.insert(phrase.id).inserted {
            let id = phrase.id
            // A name disabled by an earlier delete stays disabled in memory,
            // which would leave the undone phrase's shortcut dead until relaunch.
            enablePhraseShortcut(.phrase(id))
            registerShortcut(.phrase(id)) { [weak self] in
                guard let self, let phrase = self.store.phrase(id: id) else { return }
                guard let target = self.frontmostPID(), !self.rule(for: target).blockShortcuts else { return }
                self.fillPhrase(phrase, pressEnterOverride: nil, expectedTarget: target)
            }
        }
    }

    /// Unregisters the combo while modifier taps are active so the stored
    /// shortcut neither fires nor blocks its keys.
    private func applyHotKeyTrigger(_ trigger: HotKeyTrigger) {
        if trigger == .doubleTapModifier {
            KeyboardShortcuts.disable(.togglePeek)
            guard !UITestMode.isActive() else { return }
            if Self.shouldStartDoubleTap() {
                doubleTapMonitor.start()
            } else {
                showPermissionGuide(doubleTap: true)
            }
        } else {
            doubleTapMonitor.stop()
            KeyboardShortcuts.enable(.togglePeek)
        }
    }

    /// Global modifier monitoring needs accessibility; UI tests must not touch TCC.
    static func shouldStartDoubleTap(
        uiTestMode: Bool = UITestMode.isActive(),
        hasAccess: () -> Bool = { AccessibilityPermission.hasAccess() },
        requestAccess: () -> Bool = { AccessibilityPermission.requestIfNeeded() }
    ) -> Bool {
        !uiTestMode && AccessibilityPermission.ensure(hasAccess: hasAccess, requestAccess: requestAccess)
    }

    /// Retrying is only useful in double-tap mode while the monitor is stopped;
    /// the access check stays authoritative even though preflight can lag.
    static func shouldResumeDoubleTap(
        trigger: HotKeyTrigger,
        isRunning: Bool,
        uiTestMode: Bool = UITestMode.isActive(),
        ensureAccess: () -> Bool
    ) -> Bool {
        guard trigger == .doubleTapModifier, !isRunning else { return false }
        return !uiTestMode && ensureAccess()
    }

    func resumeDoubleTapMonitorIfNeeded() {
        guard
            Self.shouldResumeDoubleTap(
                trigger: settings.hotKeyTrigger,
                isRunning: doubleTapMonitor.isRunning,
                ensureAccess: ensureDoubleTapAccess
            )
        else { return }
        doubleTapMonitor.start()
    }

    // MARK: - Peek panel

    private func togglePeek() {
        if panel.isVisible {
            panel.hide()
        } else if panel.canReopenNow {
            showPeek()
        }
    }

    /// Opening the already-running app again should surface the search panel
    /// instead of silently doing nothing.
    func handleReopen() {
        guard urlCommands.isReady else {
            pendingReopen = true
            return
        }
        guard !panel.isVisible else { return }
        showPeek()
    }

    private var isCaptureUIActive: Bool {
        isReplyingToScreenshot || (captureUIActive?() ?? screenshot.isCaptureUIActive)
    }

    private func rule(for target: pid_t) -> ApplicationRule {
        guard !settings.applicationRules.isEmpty, let bundleID = bundleIDForPID(target) else {
            return ApplicationRule()
        }
        return settings.applicationRules[bundleID] ?? ApplicationRule()
    }

    private func showPeek(searchText: String? = nil) {
        // The screenshot overlay is a higher-level window; making Peek key
        // would leave its local key monitor consuming Esc/Return unseen.
        guard !isCaptureUIActive else { return }
        // A row click can arrive before the panel receives its resign-key notification.
        let target = frontmostPID()
        let submit: (PeekEntry, Bool?, Bool) -> Void = { [weak self] entry, pressEnterOverride, plain in
            guard let self, self.panel.isVisible, !self.isCaptureUIActive else { return }
            guard let target, self.frontmostPID() == target else {
                self.panel.hide()
                self.paste.record(target == nil ? .cancelled : .targetChanged, target: target)
                return
            }
            self.fill(entry, target: target, pressEnterOverride: pressEnterOverride, plainTextOnly: plain)
        }
        peekVM.onFill = { submit($0, $1, false) }
        peekVM.onPlainFill = { submit(.phrase($0), false, true) }
        peekVM.onCopy = { [weak self] entry in
            // Copy has no destination app and never posts events, even when no editor has focus.
            guard let self, self.panel.isVisible, !self.isCaptureUIActive else { return false }
            let phrase = entry.phraseValue
            guard self.paste.copy(entry.originalText, rtfData: phrase?.rtfData, imageData: phrase?.imageData)
            else { return false }
            self.latestFillID = UUID()
            self.panel.hide()
            return true
        }
        peekVM.reset(rule: target.map { rule(for: $0) } ?? ApplicationRule())
        if let searchText { peekVM.searchText = searchText }
        let pointer = settings.panelPosition == .mouse ? NSEvent.mouseLocation : nil
        panel.show(relativeTo: statusBar.button, at: pointer)
    }

    private func dismissPeek() {
        switch peekVM.escapeAction {
        case .back: peekVM.goBack()
        case .clearSearch: peekVM.searchText = ""
        case .clearFilter: peekVM.filter = .all
        case .close: panel.hide()
        }
    }

    private func fill(_ entry: PeekEntry, target: pid_t, pressEnterOverride: Bool?, plainTextOnly: Bool) {
        switch entry {
        case .phrase(let phrase):
            fillPhrase(
                phrase, pressEnterOverride: pressEnterOverride, expectedTarget: target, plainTextOnly: plainTextOnly)
        case .clipboard(let text):
            latestFillID = UUID()
            performPaste(
                text: text, target: target, pressEnter: false, expectedFocus: focusBeforePaste(in: target), touchId: nil
            )
        }
    }

    // The same app can change fields during a variable dialog or the delayed paste.
    private func focusBeforePaste(in target: pid_t) -> CFTypeRef? {
        paste.hasPostEventAccess ? paste.focusedElement(target) : nil
    }

    private func fillPhrase(
        _ phrase: Phrase, pressEnterOverride: Bool?, expectedTarget: pid_t? = nil, plainTextOnly: Bool = false
    ) {
        guard !isCaptureUIActive else { return }
        let requestID = UUID()
        latestFillID = requestID
        guard let target = frontmostPID(), expectedTarget == nil || expectedTarget == target else { return }
        let expectedFocus = focusBeforePaste(in: target)
        let pressEnter = rule(for: target).allowsReturn(
            requested: phrase.pressEnterAfter && pressEnterOverride != false, hasFocus: expectedFocus != nil)
        // Formatted/image phrases paste their stored payload as-is; templates
        // only apply to plain text.
        if phrase.hasAttachments {
            performPaste(
                text: phrase.content,
                target: target,
                rtfData: plainTextOnly ? nil : phrase.rtfData,
                imageData: plainTextOnly ? nil : phrase.imageData,
                pressEnter: pressEnter,
                expectedFocus: expectedFocus, touchId: phrase.id
            )
            return
        }
        let date = templateDate()
        if phrase.content.hasPrefix(TemplateEngine.Form.prefix) {
            fillForm(
                phrase, date: date, target: target, pressEnter: pressEnter, expectedFocus: expectedFocus,
                requestID: requestID)
            return
        }
        let usesClipboard = TemplateEngine.usesClipboard(phrase.content)
        let input = usesClipboard ? paste.clipboardTemplate : nil
        guard !usesClipboard || input != nil else {
            paste.onPasteFailed?(.clipboard)
            return
        }
        let clipboardText = input?.text
        let markers = input?.markers ?? []
        guard let result = TemplateEngine.expandForFill(phrase.content, clipboard: clipboardText, date: date) else {
            paste.onPasteFailed?(.templateTooLarge)
            return
        }

        guard !result.customVariables.isEmpty else {
            performPaste(
                text: result.text, target: target, markers: markers, pressEnter: pressEnter,
                expectedFocus: expectedFocus, touchId: phrase.id)
            return
        }

        // A custom-variable form needs a real focused dialog, which activates
        // the app; remember the target app so we can hand focus back before pasting.
        let submission: VariableSubmission?
        if let variablePrompt {
            submission = variablePrompt(result.customVariables).map {
                VariableSubmission(values: $0, remember: true, excluded: Set(phrase.neverRememberVariables ?? []))
            }
        } else {
            submission = withVariableFocus(target: target) {
                promptForVariables(
                    result.customVariables,
                    defaults: result.defaults,
                    previous: phrase.lastVariables ?? [:],
                    excluded: Set(phrase.neverRememberVariables ?? []))
            }
        }
        guard let submission, latestFillID == requestID, !isCaptureUIActive else { return }
        guard
            let finalText = TemplateEngine.expandForFill(
                phrase.content, clipboard: clipboardText, values: submission.values, date: date)?.text
        else {
            paste.onPasteFailed?(.templateTooLarge)
            return
        }
        completeVariables(
            submission, text: finalText, defaults: result.defaults, phrase: phrase, markers: markers, target: target,
            pressEnter: pressEnter, expectedFocus: expectedFocus, requestID: requestID)
    }

    private func withVariableFocus<T>(target: pid_t, prompt: () -> T?) -> T? {
        guard let previousApp = NSWorkspace.shared.frontmostApplication, previousApp.processIdentifier == target else {
            return nil
        }
        activateApp()
        let result = prompt()
        // Don't take focus back from an app the user switched to during the dialog.
        guard !previousApp.isTerminated else { return nil }
        if frontmostPID() != target {
            guard frontmostPID() == NSRunningApplication.current.processIdentifier, previousApp.activate()
            else { return nil }
        }
        return result
    }

    private func fillForm(
        _ phrase: Phrase, date: Date, target: pid_t, pressEnter: Bool, expectedFocus: CFTypeRef?, requestID: UUID
    ) {
        guard let form = try? TemplateEngine.Form(phrase.content, date: date) else {
            paste.onPasteFailed?(.invalidForm)
            return
        }
        let model = TemplateFormViewModel(
            form: form, previous: phrase.lastVariables ?? [:], excluded: Set(phrase.neverRememberVariables ?? []),
            readClipboard: { [weak paste] in paste?.clipboardTemplate })
        let accepted: Bool
        if let formPrompt {
            accepted = formPrompt(model)
        } else {
            accepted = withVariableFocus(target: target) { presentForm(model) } == true
        }
        guard accepted, latestFillID == requestID, !isCaptureUIActive else { return }
        guard TemplateFormViewModel.feedback(model.state) == nil else { return }
        let input = model.activeInput
        if let input, !paste.templateIsCurrent(input.version) {
            paste.onPasteFailed?(.changedTemplateInput)
            return
        }
        let submission = VariableSubmission(
            values: model.state.values, remember: model.remember, excluded: model.submittedExclusions)
        let defaults = Dictionary(uniqueKeysWithValues: model.state.fields.map { ($0.name, $0.initial) })
        completeVariables(
            submission, text: model.state.text, defaults: defaults, phrase: phrase,
            markers: input?.markers ?? [], target: target,
            pressEnter: pressEnter, expectedFocus: expectedFocus, requestID: requestID, templateVersion: input?.version)
    }

    private func presentForm(_ model: TemplateFormViewModel) -> Bool {
        let alert = AppAlert.make(
            message: "填写回复表单", informative: "确认预览后填入原输入框。隐藏的字段不会写入回复。",
            buttons: ["填入", "取消"])
        let height = min(400, (NSScreen.main?.visibleFrame.height ?? 780) * 0.52)
        let host = NSHostingView(rootView: TemplateFormView(model: model).frame(width: 440, height: height))
        host.frame.size = NSSize(width: 440, height: height)
        alert.accessoryView = host
        let subscription = model.$state.sink { [weak button = alert.buttons.first] state in
            button?.isEnabled = TemplateFormViewModel.feedback(state) == nil
        }
        defer { subscription.cancel() }
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func completeVariables(
        _ submission: VariableSubmission, text finalText: String, defaults: [String: String], phrase: Phrase,
        markers: Set<NSPasteboard.PasteboardType>,
        target: pid_t, pressEnter: Bool, expectedFocus: CFTypeRef?, requestID: UUID, templateVersion: Int? = nil
    ) {
        store.setLastVariables(
            id: phrase.id, values: submission.values, defaults: defaults,
            remember: submission.remember, excluding: submission.excluded)
        pasteAfterPrompt(
            finalText, target: target, markers: markers, pressEnter: pressEnter, expectedFocus: expectedFocus,
            touchId: phrase.id, requestID: requestID, templateVersion: templateVersion)
    }

    private func pasteAfterPrompt(
        _ finalText: String, target: pid_t, markers: Set<NSPasteboard.PasteboardType>, pressEnter: Bool,
        expectedFocus: CFTypeRef?, touchId: UUID?, requestID: UUID, templateVersion: Int?
    ) {
        scheduler.schedule(after: scheduler.now.advanced(by: .seconds(0.25))) { [weak self] in
            guard let self, self.latestFillID == requestID else { return }
            self.performPaste(
                text: finalText, target: target, markers: markers, pressEnter: pressEnter, expectedFocus: expectedFocus,
                touchId: touchId, variableRequest: requestID, templateVersion: templateVersion)
        }
    }

    /// Check the editor last so a failed phrase save leaves the drawing untouched.
    func prepareForTermination() async -> Bool {
        guard !isFinishingWrites else { return false }
        isFinishingWrites = true
        defer { isFinishingWrites = false }
        let saved = await store.saveBeforeTermination()
        if !saved, let message = store.saveError { showSaveError(message) }
        guard saved else { return false }
        return await screenshot.allowsTermination()
    }

    // A nonactivating screenshot overlay can own keyboard input without changing the frontmost PID.
    private func canPaste(to target: pid_t, variableRequest: UUID?, reportSwitch: Bool = false) -> Bool {
        // Only a variable dialog defers a result that a newer fill can supersede.
        guard !isCaptureUIActive, variableRequest == nil || variableRequest == latestFillID else { return false }
        guard frontmostPID() == target else {
            if reportSwitch { paste.record(.targetChanged, target: target) }
            return false
        }
        return true
    }

    private func performPaste(
        text: String,
        target: pid_t,
        rtfData: Data? = nil,
        imageData: Data? = nil,
        markers: Set<NSPasteboard.PasteboardType> = [],
        pressEnter: Bool,
        expectedFocus: CFTypeRef?,
        touchId: UUID?,
        variableRequest: UUID? = nil,
        templateVersion: Int? = nil
    ) {
        guard !isCaptureUIActive else { return }
        panel.hide()
        let requestID = variableRequest ?? latestFillID
        // Give focus a moment to return to the previous app before ⌘V.
        scheduler.schedule(after: scheduler.now.advanced(by: .seconds(0.12))) { [weak self] in
            guard let self, self.canPaste(to: target, variableRequest: variableRequest, reportSwitch: true) else {
                return
            }
            let rule = self.rule(for: target)
            let didPaste = self.paste.fill(
                text,
                rtfData: rtfData,
                imageData: imageData,
                markers: markers,
                pressEnter: pressEnter && requestID == self.latestFillID && rule.returnPolicy != .never,
                requireVerifiedFocus: rule.returnPolicy == .verifiedFocus,
                targetPID: target,
                expectedFocus: expectedFocus,
                templateVersion: templateVersion,
                targetIsCurrent: { [weak self] in
                    self?.canPaste(to: target, variableRequest: variableRequest) == true
                },
                returnIsCurrent: { [weak self] in
                    guard let self, self.latestFillID == requestID else { return false }
                    let current = self.rule(for: target).returnPolicy
                    return current == .inherit || (current == .verifiedFocus && rule.returnPolicy == .verifiedFocus)
                }
            )
            if didPaste, let touchId {
                self.store.touch(id: touchId)
            }
        }
    }

    static func variableAccessory(
        _ names: [String], defaults: [String: String], previous: [String: String], maxHeight: CGFloat,
        excluded: Set<String> = []
    ) -> (view: NSView, fields: [(String, NSTextField)], exclusions: [String: NSButton]) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 5, bottom: 5, right: 5)

        var fields: [(String, NSTextField)] = []
        var exclusions: [String: NSButton] = [:]
        for name in names {
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = name
            let never = FormFieldButton.exclusion(for: name, excluded: excluded)
            exclusions[name] = never
            label.widthAnchor.constraint(equalToConstant: 155).isActive = true
            let heading = NSStackView(views: [label, never])
            heading.orientation = .horizontal
            heading.alignment = .centerY
            heading.widthAnchor.constraint(equalToConstant: 240).isActive = true
            let field = NSTextField()
            field.setAccessibilityLabel(name)
            field.placeholderString = defaults[name] ?? "输入\(name)"
            field.stringValue = (excluded.contains(name) ? nil : previous[name]) ?? defaults[name] ?? ""
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 240).isActive = true
            stack.addArrangedSubview(heading)
            stack.addArrangedSubview(field)
            stack.setCustomSpacing(10, after: field)
            fields.append((name, field))
        }
        let height = max(ceil(stack.fittingSize.height), CGFloat(names.count) * 52)
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: height)
        guard height > maxHeight else { return (stack, fields, exclusions) }

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: maxHeight))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = stack
        stack.layoutSubtreeIfNeeded()
        // NSStackView may have its origin at the bottom of the document.
        if let first = stack.arrangedSubviews.first { first.scrollToVisible(first.bounds) }
        return (scroll, fields, exclusions)
    }

    private struct VariableSubmission {
        let values: [String: String]
        let remember: Bool
        let excluded: Set<String>
    }

    private func promptForVariables(
        _ names: [String],
        defaults: [String: String] = [:],
        previous: [String: String] = [:],
        excluded: Set<String>
    ) -> VariableSubmission? {
        let alert = AppAlert.make(
            message: "填写短语变量",
            informative: "短语将填入原输入框。勾选“不记忆”可清除该项旧值并停止记忆。",
            buttons: ["填入", "取消"])

        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "记住此次填写"
        alert.suppressionButton?.state = .on
        alert.suppressionButton?.toolTip = "关闭后不更新上次填写的值。"
        let (accessory, fields, exclusions) = Self.variableAccessory(
            names, defaults: defaults, previous: previous,
            maxHeight: min(312, (NSScreen.main?.visibleFrame.height ?? 780) * 0.4), excluded: excluded
        )
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = fields.first?.1

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        var values: [String: String] = [:]
        for (name, field) in fields {
            values[name] = field.stringValue
        }
        let hidden = Set(exclusions.compactMap { $0.value.state == .on ? $0.key : nil })
        return VariableSubmission(
            values: values, remember: alert.suppressionButton?.state == .on,
            excluded: excluded.subtracting(names).union(hidden))
    }

    // MARK: - Windows

    /// `NSApp.activate()` no longer activates a background accessory app on
    /// macOS 14+, so the window opens behind the current app and ignores the
    /// first click; activating the running application raises it reliably.
    private func activateApp() {
        NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    @objc private func openManagerFromMenu() { openManager() }
    @objc private func openSettingsFromMenu() { openSettings() }
    @objc private func showAboutFromMenu() { showAbout() }
    @objc private func checkForUpdatesFromMenu() { updater?.checkForUpdates() }
    @objc private func captureAreaFromMenu() {
        guard !isCaptureUIActive else { return }
        screenshot.captureArea(onReply: prepareScreenshotReply())
    }

    @objc private func captureScrollingFromMenu() {
        guard !isCaptureUIActive else { return }
        screenshot.captureScrolling()
    }

    func prepareScreenshotReply() -> (String, Int) -> Void {
        let target = frontmostPID()
        let focus = target.flatMap { focusBeforePaste(in: $0) }
        let previousRequest = latestFillID
        var delivered = false
        return { [weak self] text, version in
            guard !delivered else { return }
            delivered = true
            guard let self, let target, self.frontmostPID() == target,
                self.latestFillID == previousRequest, !self.isCaptureUIActive,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return }
            let model = ScreenshotReplyModel(
                text: text, phrases: self.peekVM.replyCandidates(rule: self.rule(for: target)),
                date: self.templateDate())
            self.isReplyingToScreenshot = true
            let action =
                self.screenshotReplyPrompt?(model)
                ?? self.withVariableFocus(target: target) { ScreenshotReplyPrompt.present(model) } ?? .cancel
            self.isReplyingToScreenshot = false
            guard self.latestFillID == previousRequest, !self.isCaptureUIActive else { return }
            switch action {
            case .cancel:
                return
            case .create:
                guard !model.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                self.saveServiceText(model.excerpt)
            case .copy:
                self.paste.copyRecognizedText(model.excerpt, expectedVersion: version)
            case .fill:
                guard let reply = model.reply else { return }
                let request = UUID()
                self.latestFillID = request
                self.pasteAfterPrompt(
                    reply, target: target, markers: [], pressEnter: false, expectedFocus: focus,
                    touchId: model.phraseID, requestID: request, templateVersion: version)
            }
        }
    }

    private func makeWindow<Content: View>(
        title: String, size: NSSize, additionalStyle: NSWindow.StyleMask = [], content: Content
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: NSWindow.StyleMask([.titled, .closable]).union(additionalStyle),
            backing: .buffered, defer: false)
        window.title = title
        window.contentView = NSHostingView(rootView: content)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    private func openManager(selecting id: UUID? = nil) {
        if let id { managerVM.select(id: id) }
        if managerWindow == nil {
            let window = makeWindow(
                title: "\(AppInfo.displayName) · 短语管理", size: NSSize(width: 920, height: 600),
                additionalStyle: [.miniaturizable, .resizable], content: ManagerView(viewModel: managerVM))
            if let name = presentation.managerAutosaveName { window.setFrameAutosaveName(name) }
            window.contentMinSize = ManagerView.minimumContentSize
            managerWindow = window
        }
        if let managerWindow { presentation.show(managerWindow) }
    }

    func permissionDetails() -> PermissionDiagnostics {
        let report = paste.lastAttempt
        return PermissionDiagnostics(
            report: report,
            access: report?.target.map { targetAccess($0.bundleID) } ?? .unknown,
            screenRecording: screenAccess(),
            doubleTapEnabled: settings.hotKeyTrigger == .doubleTapModifier,
            monitorRunning: doubleTapMonitor.isRunning)
    }

    private func openSettings() {
        if settingsWindow == nil {
            let view = SettingsView(
                settings: settings,
                rulePhrases: { [weak store] in store?.phrases ?? [] },
                permissionDetails: { [weak self] in self?.permissionDetails() ?? PermissionDiagnostics() },
                onOpenDataFolder: { [weak self] in self?.openDataFolder() },
                onClearClipboardHistory: { [weak self] in self?.history.clear() },
                onAccessibilityGranted: { [weak self] in
                    guard let self else { return }
                    self.applyHotKeyTrigger(self.settings.hotKeyTrigger)
                },
                shortcutConflict: { [weak self] shortcut, name in
                    guard let self else { return nil }
                    return self.managerVM.shortcutConflict(for: shortcut, excluding: name)
                }
            )
            let window = makeWindow(
                title: "\(AppInfo.displayName) 设置", size: NSSize(width: 480, height: 620), content: view)
            window.isRestorable = false
            settingsWindow = window
        }
        if let settingsWindow { presentation.show(settingsWindow) }
    }

    private func openDataFolder() {
        NSWorkspace.shared.open(store.fileURL.deletingLastPathComponent())
    }

    // MARK: - System integration

    /// Services menu entry: selected text becomes a new phrase.
    @objc func saveToQuickReply(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let text = pboard.string(forType: .string),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            error.pointee = "没有可保存的文本" as NSString
            return
        }
        if Thread.isMainThread {
            guard !store.isReadOnly else {
                error.pointee = PhraseStore.readOnlyMessage as NSString
                return
            }
            saveServiceText(text)
        } else {
            DispatchQueue.main.async { [weak self] in self?.saveServiceText(text) }
        }
    }

    private func saveServiceText(_ text: String) {
        guard managerVM.createPhrase(content: text) != nil else {
            showSaveError(managerVM.statusMessage)
            return
        }
        openManager()
    }

    /// `quickreply://fill?id=<uuid>` and `quickreply://search?q=...`
    func handle(urls: [URL]) {
        let target = frontmostPID()
        for url in urls { handle(url: url, target: target) }
    }

    func handle(url: URL) {
        handle(url: url, target: frontmostPID())
    }

    func handle(url: URL, target: pid_t?) {
        guard let command = QuickReplyURL.parse(url) else { return }
        // A URL can launch the app cold; the store snapshot and the status bar
        // wiring land later, so hold the command instead of dropping it.
        if let ready = urlCommands.receive(.init(command: command, target: target)) {
            perform(ready)
        }
    }

    private func perform(_ entry: URLCommandQueue.Entry) {
        switch entry.command {
        case .fill(let id):
            // The URL scheme is reachable from any app or web page; only fill
            // when the user explicitly opted into URL automation.
            guard settings.allowURLFill, let target = entry.target, let phrase = store.phrase(id: id) else { return }
            fillPhrase(phrase, pressEnterOverride: nil, expectedTarget: target)
        case .search(let query):
            if panel.isVisible { panel.hide() }
            showPeek(searchText: query)
        }
    }

    // MARK: - Onboarding

    /// UI tests use a support-directory override; never cover their window with onboarding.
    private func showOnboardingIfNeeded() {
        guard !UITestMode.isActive() else { return }
        guard !Self.defaults.bool(forKey: Self.onboardingKey) else { return }

        let view = OnboardingView(
            hotKeyDescription: HotKeys.triggerDescription(settings: settings),
            onFinish: { [weak self] in self?.finishOnboarding() }
        )
        let window = makeWindow(
            title: "欢迎使用 \(AppInfo.displayName)", size: NSSize(width: 520, height: 440), content: view)
        window.isRestorable = false
        onboardingWindow = window
        presentation.show(window)
    }

    private func finishOnboarding() {
        Self.defaults.set(true, forKey: Self.onboardingKey)
        onboardingWindow?.close()
    }

    private func showAbout() {
        activateApp()
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: AppInfo.displayName,
            .applicationVersion: AppInfo.version,
            .credits: NSAttributedString(
                string: "快捷短语，一点即填\nhttps://github.com/cacr92/CaCrQuickReply",
                attributes: [.font: NSFont.systemFont(ofSize: 11)]
            ),
        ])
    }

    // MARK: - Save failures

    /// Covers both a rebuilt corrupt file and a read failure that stopped
    /// writes, so the title must not claim a successful recovery.
    static let recoveryNoticeTitle = "数据文件异常"

    private static func presentRecoveryNoticeAlert(_ message: String) {
        ModalAlertPresenter.present(
            AppAlert.make(message: recoveryNoticeTitle, informative: message, buttons: ["好"]))
    }

    private static func presentSaveErrorAlert(_ message: String) {
        ModalAlertPresenter.present(
            AppAlert.make(
                message: "短语保存失败",
                informative:
                    "\(message)\n\n请检查磁盘空间与数据文件的读写权限；本次改动可能尚未写入磁盘。",
                buttons: ["好"]))
    }

    // MARK: - Permissions

    /// Both permission guides share the same flow: present the alert, restore
    /// focus before the user answers, then open the matching settings pane.
    private func presentPermissionGuide(
        title: String, informative: String, settingsURL: URL?
    ) {
        let alert = AppAlert.make(
            message: title,
            informative: informative,
            buttons: ["打开系统设置", "稍后"])
        var response: NSApplication.ModalResponse = .abort
        ModalAlertPresenter.present(
            alert,
            run: { alert in
                activateApp()
                response = alert.runModal()
                return response
            })
        if !UITestMode.isActive(), response == .alertFirstButtonReturn, let settingsURL {
            NSWorkspace.shared.open(settingsURL)
        }
    }

    private func showPermissionGuide(doubleTap: Bool = false) {
        let destination = paste.lastAttempt?.target.map { "“\($0.name)”" } ?? "目标应用"
        let reason =
            doubleTap
            ? "双击修饰键需要全局按键监听，当前未启动。"
            : "未获按键投递权限，未向\(destination)发送粘贴指令。剪贴板内容未被替换。"
        presentPermissionGuide(
            title: "需要“辅助功能”权限",
            informative:
                "\(reason)\n\n请在“系统设置 → 隐私与安全性”中检查“\(AppInfo.displayName)”的辅助功能权限。允许后重试，无需重启应用。",
            settingsURL: AccessibilityPermission.settingsURL)
    }

    private func showPasteFailureGuide(_ failure: PasteService.Failure) {
        ModalAlertPresenter.present(
            AppAlert.make(
                message: failure.title,
                informative: failure.rawValue,
                buttons: ["好"]))
    }

    private func showScreenRecordingGuide() {
        presentPermissionGuide(
            title: "需要“屏幕录制”权限",
            informative:
                "截取屏幕内容需要此权限。\n\n在“系统设置 → 隐私与安全性 → 屏幕录制”中允许“\(AppInfo.displayName)”，然后重新启动应用。",
            settingsURL: ScreenshotPermission.settingsURL)
    }
}

extension Coordinator: NSWindowDelegate {
    /// Windows are rebuilt on demand; dropping the hosting view on close
    /// returns SwiftUI's memory while the app keeps sitting in the menu bar.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === managerWindow {
            managerVM.commitDraft()
            // Closing can afford the wait; the interactive commit above cannot.
            store.flushPendingSave()
            window.contentView = nil
            managerWindow = nil
        } else if window === settingsWindow {
            window.contentView = nil
            settingsWindow = nil
        } else if window === onboardingWindow {
            Self.defaults.set(true, forKey: Self.onboardingKey)
            window.contentView = nil
            onboardingWindow = nil
        }
    }
}

/// Parsed automation URLs. Kept pure so the routing rules are unit-testable.
enum QuickReplyURL: Equatable {
    case fill(UUID)
    case search(String)

    static func parse(_ url: URL) -> QuickReplyURL? {
        guard url.scheme?.lowercased() == "quickreply" else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = (components?.host ?? "").lowercased()
        let action =
            host.isEmpty
            ? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            : host
        let items = components?.queryItems ?? []
        switch action {
        case "fill":
            guard let raw = items.first(where: { $0.name == "id" })?.value,
                let id = UUID(uuidString: raw)
            else { return nil }
            return .fill(id)
        case "search":
            return .search(items.first(where: { $0.name == "q" })?.value ?? "")
        default:
            return nil
        }
    }
}

/// Holds URL commands until the launch wiring is ready; a command received
/// cold must not be dropped while the store loads and the status bar installs.
struct URLCommandQueue {
    struct Entry: Equatable {
        let command: QuickReplyURL
        let target: pid_t?
    }

    private var pending: [Entry] = []
    private(set) var isReady = false

    /// Returns the command when startup already finished, otherwise queues it.
    mutating func receive(_ command: Entry) -> Entry? {
        guard isReady else {
            pending.append(command)
            return nil
        }
        return command
    }

    /// Marks startup complete and returns everything queued, in arrival order.
    mutating func markReady() -> [Entry] {
        isReady = true
        defer { pending.removeAll() }
        return pending
    }
}
