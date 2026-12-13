import Testing

@testable import QuickReply

struct SettingsViewTests {
    /// The coordinator must re-apply a double-tap trigger only when access
    /// actually becomes available, not on every settings refresh.
    @Test func accessGrantIsReportedOnlyOnTransition() {
        #expect(SettingsView.didGrantAccess(wasGranted: false, isGranted: true))
        #expect(!SettingsView.didGrantAccess(wasGranted: true, isGranted: true))
        #expect(!SettingsView.didGrantAccess(wasGranted: false, isGranted: false))
        #expect(!SettingsView.didGrantAccess(wasGranted: true, isGranted: false))
    }
}
