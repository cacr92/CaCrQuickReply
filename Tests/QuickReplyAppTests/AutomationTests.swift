import Foundation
import Testing

@testable import QuickReply

struct AutomationTests {
    // The test manager can ask to enable an input method before the app sees a key.
    // Check the runner and guest-only helpers without exercising that system prompt.
    @Test func uiAutomationNeverRequestsConsentOrTypesThroughTestmanagerd() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("UITests")
        let enumerator = try #require(
            FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: nil))
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        try #require(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for forbidden in [
                #"\.\s*type(Key|Text)\s*\("#,
                #"\b(CGRequestPostEventAccess|CGRequestScreenCaptureAccess|AXIsProcessTrustedWithOptions)\s*\("#,
                #"\b(CGEvent|CGEventSource|CGPreflightPostEventAccess|XCTSkip\w*)\s*\("#,
                #"\.post\s*\(tap:"#,
                #"\bNSPasteboard\s*\.\s*general\b"#,
            ] {
                #expect(
                    source.range(of: forbidden, options: .regularExpression) == nil,
                    "\(file.lastPathComponent) uses \(forbidden)")
            }
        }
    }

    @Test func unknownTestAccessFailsClosed() {
        let environment = ["QUICKREPLY_SUPPORT_DIR": "/tmp/private-test", "QUICKREPLY_UITEST_ACCESSIBILITY": "invalid"]
        #expect(UITestMode.postEventAccessOverride(environment: environment) == false)
    }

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

    private func cleanupRuns() throws -> (root: URL, current: URL, old: URL) {
        let root = try TestSupport.makeTempDirectory()
        let current = root.appendingPathComponent("QuickReplyUITest-\(UUID())", isDirectory: true)
        let old = root.appendingPathComponent("QuickReplyUITest-\(UUID())", isDirectory: true)
        for dir in [old, current] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data().write(to: old.appendingPathComponent(".instance.lock"))
        return (root, current, old)
    }

    @Test func cleanupCannotDeleteUnrelatedSiblingsOfAnOverride() throws {
        let allowed = try cleanupRuns()
        let outside = try cleanupRuns()
        let environment = ["QUICKREPLY_SUPPORT_DIR": outside.current.path]
        UITestMode.cleanUpPreviousRuns(environment: environment, root: allowed.root)
        try #require(FileManager.default.fileExists(atPath: outside.old.path))
        try #require(FileManager.default.fileExists(atPath: allowed.old.path))

        // Only the approved parent changes. The same candidate must now be removable.
        UITestMode.cleanUpPreviousRuns(environment: environment, root: outside.root)
        #expect(!FileManager.default.fileExists(atPath: outside.old.path))
        #expect(FileManager.default.fileExists(atPath: allowed.old.path))
        #expect(FileManager.default.fileExists(atPath: outside.current.path))
    }

    @Test func uiTestModeCleansUpPreviousRunDataOnLaunch() throws {
        let (parent, current, old) = try cleanupRuns()
        let malformed = parent.appendingPathComponent("QuickReplyUITest-LEFT", isDirectory: true)
        let unrelated = parent.appendingPathComponent("OtherFolder", isDirectory: true)
        let active = parent.appendingPathComponent("QuickReplyUITest-\(UUID())", isDirectory: true)
        let unowned = parent.appendingPathComponent("QuickReplyUITest-\(UUID())", isDirectory: true)
        for dir in [malformed, unrelated, active, unowned] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data().write(to: malformed.appendingPathComponent(".instance.lock"))
        guard case .acquired(let lock) = SingleInstanceLock.acquire(at: active.appendingPathComponent(".instance.lock"))
        else {
            Issue.record("Could not acquire test lock")
            return
        }
        defer { lock.release() }
        let oldSuite = UITestMode.defaultsSuitePrefix + old.lastPathComponent
        UserDefaults.standard.removePersistentDomain(forName: oldSuite)
        defer { UserDefaults.standard.removePersistentDomain(forName: oldSuite) }
        let leaked = UserDefaults(suiteName: oldSuite)
        leaked?.set(true, forKey: "leaked")
        #expect(leaked?.bool(forKey: "leaked") == true)

        UITestMode.cleanUpPreviousRuns(environment: ["QUICKREPLY_SUPPORT_DIR": current.path], root: parent)
        #expect(FileManager.default.fileExists(atPath: active.path))
        #expect(FileManager.default.fileExists(atPath: unowned.path))

        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: current.path))
        #expect(FileManager.default.fileExists(atPath: malformed.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(UserDefaults(suiteName: oldSuite)?.object(forKey: "leaked") == nil)
    }

    @Test(arguments: [[String: String](), ["QUICKREPLY_SUPPORT_DIR": ""]])
    func uiTestModeCleanupSkipsRunsWithoutASupportDir(_ environment: [String: String]) throws {
        let (root, current, old) = try cleanupRuns()
        UITestMode.cleanUpPreviousRuns(environment: environment, root: root)
        try #require(FileManager.default.fileExists(atPath: old.path))
        UITestMode.cleanUpPreviousRuns(environment: ["QUICKREPLY_SUPPORT_DIR": current.path], root: root)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: current.path))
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
        #expect(UITestMode.postEventAccessOverride(environment: ["QUICKREPLY_SUPPORT_DIR": "/tmp/x"]) == false)
        // Production never pins the grant, even if the variable leaks in.
        #expect(UITestMode.postEventAccessOverride(environment: ["QUICKREPLY_UITEST_ACCESSIBILITY": "granted"]) == nil)
    }

    @Test(arguments: [nil, "denied", "unknown", "granted"] as [String?])
    func screenRecordingOverrideIsIndependentOfAccessibility(_ value: String?) {
        var environment = ["QUICKREPLY_UITEST_ACCESSIBILITY": value == "granted" ? "denied" : "granted"]
        environment["QUICKREPLY_UITEST_SCREEN_RECORDING"] = value
        #expect(UITestMode.screenRecordingAccessOverride(environment: environment) == nil)
        environment["QUICKREPLY_SUPPORT_DIR"] = ""
        #expect(UITestMode.screenRecordingAccessOverride(environment: environment) == nil)
        environment["QUICKREPLY_SUPPORT_DIR"] = "/tmp/x"
        #expect(UITestMode.screenRecordingAccessOverride(environment: environment) == (value == "granted"))
        #expect(UITestMode.postEventAccessOverride(environment: environment) == (value != "granted"))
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
        let fill = URLCommandQueue.Entry(command: .fill(id), target: 101)
        let search = URLCommandQueue.Entry(command: .search("nihao"), target: nil)
        #expect(queue.receive(fill) == nil)
        #expect(queue.receive(search) == nil)
        #expect(queue.markReady() == [fill, search])
        // Once ready, commands run immediately and are never replayed.
        let ready = URLCommandQueue.Entry(command: .search("now"), target: 202)
        #expect(queue.receive(ready) == ready)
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
