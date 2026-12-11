import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: Coordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = Coordinator()
        // UI saves can carry image/RTF attachments; keep their encoding off
        // the main thread. Quit still flushes before the process exits.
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
