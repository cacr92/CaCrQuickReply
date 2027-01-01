import AppKit
import Carbon.HIToolbox
import QuickReplyCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: Coordinator?
    private var pendingReopen = false
    private var instanceLock: SingleInstanceLock?
    /// URLs delivered before the coordinator exists (cold launch via scheme).
    private var pendingURLs: [(url: URL, target: pid_t?)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy with the same bundle id would overwrite this one's
        // whole-file phrase saves; the kernel lock picks one winner even when
        // both copies launch at the same moment.
        guard acquireInstanceLock() else { return }
        #if !QUICKREPLY_DISTRIBUTION
            // The sandboxed runner cannot delete the previous run's temp data.
            UITestMode.cleanUpPreviousRuns()
        #endif
        // Large libraries (image/RTF attachments) decode at launch and encode
        // on save; neither should block the main thread.
        let store = PhraseStore(loadsAsynchronously: true)
        let coordinator = Coordinator(store: store, paste: makePasteService(), presentation: .system)
        if !UITestMode.isActive() {
            // HIToolbox's process-wide secure input query is not thread-safe.
            coordinator.history.isSecureInputEnabled = { !Thread.isMainThread || IsSecureEventInputEnabled() }
        }
        // Most UI tests inspect the file immediately after a click.
        store.savesInBackground = !UITestMode.isActive()
        #if QUICKREPLY_UI_TEST
            configureTerminationSaveTest(store)
            if UITestMode.isActive(), Bundle.main.bundleIdentifier == "com.cacr92.quickreply.uitest",
                ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_RECEIVER"] == "1"
            {
                // XCTest activates the app during clicks. The isolated receiver always lives in this process.
                let receiver = ProcessInfo.processInfo.processIdentifier
                var pendingSwitch = ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_PEEK_TARGET_CHANGE"] == "1"
                coordinator.frontmostPID = { [weak panel = coordinator.panel] in
                    if panel?.isVisible == true { pendingSwitch = false }
                    return pendingSwitch ? receiver + 1 : receiver
                }
            }
        #endif
        self.coordinator = coordinator
        if pendingReopen {
            pendingReopen = false
            coordinator.handleReopen()
        }
        if !pendingURLs.isEmpty {
            for entry in pendingURLs { coordinator.handle(url: entry.url, target: entry.target) }
            pendingURLs.removeAll()
        }
        // No writable UI may exist before the snapshot lands, or an edit made
        // during decoding would be overwritten when the load completes.
        Task { @MainActor in
            await AppLaunch.start(store: store) {
                // Only the isolated UI-test app may supply imported group names as launch fixtures.
                if UITestMode.isActive(), Bundle.main.bundleIdentifier == "com.cacr92.quickreply.uitest",
                    let data = ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_GROUPS"]?.data(using: .utf8),
                    let groups = try? JSONDecoder().decode([String].self, from: data)
                {
                    store.importUnique(
                        groups.enumerated().map { index, name in
                            Phrase(title: "导入样例\(index)", content: "内容\(index)", group: name)
                        })
                }
                if UITestMode.isActive(), Bundle.main.bundleIdentifier == "com.cacr92.quickreply.uitest",
                    let template = ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_TEMPLATE"]
                {
                    store.addNew(title: "多变量模板", content: template, group: "模板验证")
                }
                #if QUICKREPLY_UI_TEST
                    // Seed a real URL search without asking the system input method to accept synthetic typing.
                    if UITestMode.isActive(), Bundle.main.bundleIdentifier == "com.cacr92.quickreply.uitest",
                        ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_SEARCH_CONTEXT"] == "1",
                        let url = URL(string: "quickreply://search?q=tk%20%E4%B8%89%E5%A4%A9")
                    {
                        store.add(
                            Phrase(
                                title: "售后进度", searchAliases: "/tk，退款查询",
                                content: String(repeating: "请核对订单信息。", count: 34) + "退款预计三天内到账，请留意通知。"))
                        coordinator.handle(url: url)
                    }
                #endif
                coordinator.start()
                NSApp.servicesProvider = coordinator
                NSUpdateDynamicServices()
            }
        }
    }

    @MainActor
    private func makePasteService() -> PasteService {
        #if !QUICKREPLY_DISTRIBUTION
            if UITestMode.isActive(), Bundle.main.bundleIdentifier == "com.cacr92.quickreply.uitest",
                ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_RECEIVER"] == "1"
            {
                // The service owns the receiver for this launch. It never targets another app.
                let target = UITestPasteTarget(board: UITestMode.pasteboard)
                target.orderFrontRegardless()
                return PasteService(postKey: { key, flags in target.receive(key, flags: flags) })
            }
        #endif
        let paste = PasteService()
        if !UITestMode.isActive() { paste.focusedElement = PasteService.currentFocus(in:) }
        return paste
    }

    private func acquireInstanceLock() -> Bool {
        let lockURL =
            PhraseStore.defaultFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent(".instance.lock")
        return acquireInstanceLock(at: lockURL) { code in
            DispatchQueue.main.async {
                NSApp.activate()
                AppAlert.run(
                    message: "无法锁定短语库",
                    informative: "为避免其他实例覆盖数据，\(AppInfo.displayName) 将退出。请检查数据目录权限后重试（错误代码 \(code)）。",
                    buttons: ["退出"])
                NSApp.terminate(nil)
            }
        }
    }

    func acquireInstanceLock(at lockURL: URL, onUnavailable: (Int32) -> Void) -> Bool {
        switch SingleInstanceLock.acquire(at: lockURL) {
        case .acquired(let lock):
            instanceLock = lock
            return true
        case .alreadyRunning:
            let identifier = Bundle.main.bundleIdentifier
            let existing = SingleInstanceGuard.otherInstance(
                bundleIdentifier: identifier,
                currentPID: ProcessInfo.processInfo.processIdentifier,
                running: SingleInstanceGuard.runningInstances(bundleIdentifier: identifier)
            )
            existing?.application?.activate()
            NSApp.terminate(nil)
            return false
        case .unavailable(let code):
            // The lock file can be inaccessible even when phrases.json is writable.
            onUnavailable(code)
            return false
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication, hasVisibleWindows flag: Bool
    ) -> Bool {
        if let coordinator { coordinator.handleReopen() } else { pendingReopen = true }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator else { return .terminateNow }
        Task { @MainActor in
            let allowed = await coordinator.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: allowed)
        }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let target = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let coordinator else {
            pendingURLs.append(contentsOf: urls.map { ($0, target) })
            return
        }
        for url in urls { coordinator.handle(url: url, target: target) }
    }
}
