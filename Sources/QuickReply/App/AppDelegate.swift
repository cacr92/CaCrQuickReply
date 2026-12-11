import AppKit
import QuickReplyCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: Coordinator?
    /// URLs delivered before the coordinator exists (cold launch via scheme).
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy with the same bundle id would overwrite this one's
        // whole-file phrase saves; hand over to the instance already running.
        if yieldToExistingInstance() { return }
        // Large libraries (image/RTF attachments) decode at launch and encode
        // on save; neither should block the main thread.
        let store = PhraseStore(loadsAsynchronously: true)
        let coordinator = Coordinator(store: store)
        // UI tests assert the file right after a click; keep save completion
        // synchronous there so the check is deterministic.
        coordinator.store.savesInBackground = !UITestMode.isActive()
        self.coordinator = coordinator
        if !pendingURLs.isEmpty {
            coordinator.handle(urls: pendingURLs)
            pendingURLs.removeAll()
        }
        // No writable UI may exist before the snapshot lands, or an edit made
        // during decoding would be overwritten when the load completes.
        Task { @MainActor in
            await AppLaunch.start(store: store) {
                coordinator.start()
                NSApp.servicesProvider = coordinator
                NSUpdateDynamicServices()
            }
        }
    }

    private func yieldToExistingInstance() -> Bool {
        let identifier = Bundle.main.bundleIdentifier
        let existing = SingleInstanceGuard.otherInstance(
            bundleIdentifier: identifier,
            currentPID: ProcessInfo.processInfo.processIdentifier,
            running: SingleInstanceGuard.runningInstances(bundleIdentifier: identifier)
        )
        guard let existing else { return false }
        existing.application?.activate()
        NSApp.terminate(nil)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.flushPendingWrites()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let coordinator else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        coordinator.handle(urls: urls)
    }
}
