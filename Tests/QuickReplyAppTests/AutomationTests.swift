import Foundation
import Testing

@testable import QuickReply

struct AutomationTests {
    @Test func uiTestModeKeysOffTheIsolatedSupportDir() {
        #expect(UITestMode.isActive(environment: ["QUICKREPLY_SUPPORT_DIR": "/tmp/x"]))
        #expect(!UITestMode.isActive(environment: [:]))
        #expect(!UITestMode.isActive(environment: ["QUICKREPLY_SUPPORT_DIR": ""]))
    }

    @Test func uiTestModeDefaultsSuiteIsPerRun() {
        let first = UITestMode.defaultsSuite(environment: ["QUICKREPLY_SUPPORT_DIR": "/tmp/QuickReplyUITest-A"])
        let second = UITestMode.defaultsSuite(environment: ["QUICKREPLY_SUPPORT_DIR": "/tmp/QuickReplyUITest-B"])
        #expect(first == "com.cacr92.quickreply.uitest.defaults.QuickReplyUITest-A")
        #expect(first != second)
        #expect(UITestMode.defaultsSuite(environment: [:]) == nil)
        #expect(UITestMode.defaultsSuite(environment: ["QUICKREPLY_SUPPORT_DIR": ""]) == nil)
    }

    @Test func uiTestModePinsSavePanelDirectory() {
        #expect(
            UITestMode.savePanelDirectory(environment: ["QUICKREPLY_SUPPORT_DIR": "/tmp/x"])?.path
                == "/tmp/x")
        #expect(UITestMode.savePanelDirectory(environment: [:]) == nil)
        #expect(UITestMode.savePanelDirectory(environment: ["QUICKREPLY_SUPPORT_DIR": ""]) == nil)
    }

    @Test func uiTestModePinsAccessibilityOnlyWhenActive() {
        #expect(
            UITestMode.postEventAccessOverride(
                environment: [
                    "QUICKREPLY_SUPPORT_DIR": "/tmp/x", "QUICKREPLY_UITEST_ACCESSIBILITY": "granted",
                ]) == true)
        #expect(
            UITestMode.postEventAccessOverride(
                environment: [
                    "QUICKREPLY_SUPPORT_DIR": "/tmp/x", "QUICKREPLY_UITEST_ACCESSIBILITY": "denied",
                ]) == false)
        #expect(UITestMode.postEventAccessOverride(environment: ["QUICKREPLY_SUPPORT_DIR": "/tmp/x"]) == nil)
        // Production never pins the grant, even if the variable leaks in.
        #expect(UITestMode.postEventAccessOverride(environment: ["QUICKREPLY_UITEST_ACCESSIBILITY": "granted"]) == nil)
    }

    @Test func uiTestModeFeedsSyntheticScrollFrames() async {
        let environment = ["QUICKREPLY_SUPPORT_DIR": "/tmp/x"]
        let provider = UITestMode.scrollCaptureFrameProvider(environment: environment)
        let frame = await provider?()
        #expect(frame?.width == 320)
        #expect(frame?.height == 240)
        #expect(UITestMode.scrollCaptureFrameProvider(environment: [:]) == nil)

        let failing = UITestMode.scrollCaptureFrameProvider(
            environment: [
                "QUICKREPLY_SUPPORT_DIR": "/tmp/x", "QUICKREPLY_UITEST_SCROLL_CAPTURE": "fail",
            ])
        #expect(await failing?() == nil)
    }

    @Test func urlCommandsWaitForLaunchWiring() {
        var queue = URLCommandQueue()
        let id = UUID()
        // Cold start: these arrive before the store has loaded and the status
        // bar exists, so they must be held, not dropped.
        #expect(queue.receive(.fill(id)) == nil)
        #expect(queue.receive(.search("nihao")) == nil)
        #expect(queue.markReady() == [.fill(id), .search("nihao")])
        // Once ready, commands run immediately and are never replayed.
        #expect(queue.receive(.search("now")) == .search("now"))
        #expect(queue.markReady().isEmpty)
    }

    @Test func parsesFillURL() {
        let id = UUID()
        let url = URL(string: "quickreply://fill?id=\(id.uuidString)")!
        #expect(QuickReplyURL.parse(url) == .fill(id))
    }

    @Test func parsesSearchURLIncludingEmptyQuery() {
        #expect(
            QuickReplyURL.parse(URL(string: "quickreply://search?q=nihao")!) == .search("nihao"))
        #expect(QuickReplyURL.parse(URL(string: "quickreply://search")!) == .search(""))
    }

    @Test func rejectsUnknownSchemeHostAndBadUUID() {
        #expect(
            QuickReplyURL.parse(URL(string: "https://example.com/fill?id=\(UUID().uuidString)")!) == nil)
        #expect(QuickReplyURL.parse(URL(string: "quickreply://unknown")!) == nil)
        #expect(QuickReplyURL.parse(URL(string: "quickreply://fill?id=not-a-uuid")!) == nil)
    }

    @Test func acceptsPathStyleAction() {
        let id = UUID()
        let url = URL(string: "quickreply:///fill?id=\(id.uuidString)")!
        #expect(QuickReplyURL.parse(url) == .fill(id))
    }
}
