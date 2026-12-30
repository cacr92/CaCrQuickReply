import AppKit
import ServiceManagement
import SwiftUI
import Testing

@testable import QuickReply

struct SettingsViewTests {
    @MainActor @Test func settingsReadLoginStatusAgainOnActivation() {
        _ = NSApplication.shared
        var reads = 0
        let view = SettingsView(
            settings: TestSupport.makeSettings(),
            loginStatus: {
                reads += 1
                return .notRegistered
            })
        let frame = NSRect(x: 0, y: 0, width: 480, height: 620)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let before = reads
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        host.layoutSubtreeIfNeeded()
        #expect(reads > before)
    }

    @Test func externalApprovalClearsTheLoginWarningWithoutRegistering() {
        var login = LoginItemState()
        login.refresh(.requiresApproval)
        #expect(!login.enabled)
        #expect(login.error?.contains(AppInfo.displayName) == true)
        login.refresh(.enabled)
        #expect(login.enabled)
        #expect(login.error == nil)
        login.refresh(nil)
        #expect(login.enabled)
        login.refresh(.notRegistered)
        #expect(!login.enabled)
    }

    /// The coordinator must re-apply a double-tap trigger only when access
    /// actually becomes available, not on every settings refresh.
    @MainActor @Test func accessGrantIsReportedOnlyOnTransition() {
        #expect(SettingsView.didGrantAccess(wasGranted: false, isGranted: true))
        #expect(!SettingsView.didGrantAccess(wasGranted: true, isGranted: true))
        #expect(!SettingsView.didGrantAccess(wasGranted: false, isGranted: false))
        #expect(!SettingsView.didGrantAccess(wasGranted: true, isGranted: false))
    }
}
