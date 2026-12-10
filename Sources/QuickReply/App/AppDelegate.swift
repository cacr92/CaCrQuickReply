import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: Coordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = Coordinator()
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
