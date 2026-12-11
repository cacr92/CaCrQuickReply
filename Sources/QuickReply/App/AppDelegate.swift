import AppKit
import QuickReplyCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: Coordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Large libraries (image/RTF attachments) decode at launch and encode
        // on save; neither should block the main thread.
        let coordinator = Coordinator(store: PhraseStore(loadsAsynchronously: true))
        coordinator.store.savesInBackground = true
        coordinator.start()
        self.coordinator = coordinator
        NSApp.servicesProvider = coordinator
        NSUpdateDynamicServices()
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
