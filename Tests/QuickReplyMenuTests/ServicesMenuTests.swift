import AppKit
import Testing

@testable import QuickReply

/// AppKit caches Services across menu replacements. SwiftPM starts this bundle in a fresh, instrumented process.
@MainActor
struct ServicesMenuTests {
    @Test func standardBuildRegistersTheSystemServicesSubmenu() throws {
        let app = NSApplication.shared
        let previousMain = app.mainMenu
        let previousServices = app.servicesMenu
        let previousWindows = app.windowsMenu
        defer {
            app.mainMenu = previousMain
            app.servicesMenu = previousServices
            app.windowsMenu = previousWindows
        }

        let action = #selector(NSApplication.terminate(_:))
        MainMenu.install(target: app, openManager: action, openSettings: action, showAbout: action)
        let menu = try #require(app.mainMenu?.items.first?.submenu)
        let services = try #require(menu.item(withTitle: "服务")?.submenu)
        #expect(app.servicesMenu === services)
    }
}
