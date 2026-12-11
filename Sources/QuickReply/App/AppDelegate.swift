import AppKit
import QuickReplyCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: Coordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Large libraries (image/RTF attachments) decode at launch and encode
        // on save; neither should block the main thread.
        let store = PhraseStore(loadsAsynchronously: true)
        let coordinator = Coordinator(store: store)
        // UI tests assert the file right after a click; keep save completion
        // synchronous there so the check is deterministic.
        coordinator.store.savesInBackground = !UITestMode.isActive()
        self.coordinator = coordinator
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.flushPendingWrites()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        coordinator?.handle(urls: urls)
    }
}
