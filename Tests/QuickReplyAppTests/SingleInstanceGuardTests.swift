import Foundation
import Testing

@testable import QuickReply

struct SingleInstanceGuardTests {
    @MainActor @Test func unavailableLockStopsLaunchEvenInAWritableDirectory() throws {
        let root = try TestSupport.makeTempDirectory()
        let url = root.appendingPathComponent(".instance.lock")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let app = AppDelegate()
        var error: Int32?
        #expect(!app.acquireInstanceLock(at: url) { error = $0 })
        #expect(error != nil)
        try FileManager.default.removeItem(at: url)
        #expect(app.acquireInstanceLock(at: url) { _ in Issue.record("Unexpected lock error") })
    }

    private func instance(
        _ identifier: String?,
        pid: pid_t,
        terminated: Bool = false
    ) -> SingleInstanceGuard.RunningInstance {
        SingleInstanceGuard.RunningInstance(
            bundleIdentifier: identifier,
            processIdentifier: pid,
            isTerminated: terminated,
            application: nil)
    }

    @Test func anotherLiveProcessWithTheSameBundleIDBlocksLaunch() {
        let existing = SingleInstanceGuard.otherInstance(
            bundleIdentifier: "com.cacr92.quickreply",
            currentPID: 10,
            running: [
                instance("com.cacr92.quickreply", pid: 20),
                instance("com.cacr92.quickreply", pid: 10),
            ])
        #expect(existing?.processIdentifier == 20)
    }

    @Test func currentProcessTerminatedAndDifferentBundleIDsDoNotBlock() {
        #expect(
            SingleInstanceGuard.otherInstance(
                bundleIdentifier: "com.cacr92.quickreply",
                currentPID: 10,
                running: [instance("com.cacr92.quickreply", pid: 10)]
            ) == nil)
        #expect(
            SingleInstanceGuard.otherInstance(
                bundleIdentifier: "com.cacr92.quickreply",
                currentPID: 10,
                running: [instance("com.cacr92.quickreply", pid: 20, terminated: true)]
            ) == nil)
        #expect(
            SingleInstanceGuard.otherInstance(
                bundleIdentifier: "com.cacr92.quickreply",
                currentPID: 10,
                running: [instance("com.cacr92.quickreply.uitest", pid: 20)]
            ) == nil)
    }

    @Test func missingBundleIdentifierNeverBlocks() {
        #expect(
            SingleInstanceGuard.otherInstance(
                bundleIdentifier: nil,
                currentPID: 10,
                running: [instance(nil, pid: 20)]
            ) == nil)
    }

    @Test func fileLockRejectsASecondHolderUntilReleased() throws {
        let url = try TestSupport.makeTempDirectory().appendingPathComponent(".instance.lock")
        let first: SingleInstanceLock
        switch SingleInstanceLock.acquire(at: url) {
        case .acquired(let lock):
            first = lock
        case .alreadyRunning, .unavailable:
            Issue.record("首次获取文件锁失败")
            return
        }

        if case .alreadyRunning = SingleInstanceLock.acquire(at: url) {
        } else {
            Issue.record("第二个实例应被文件锁拒绝")
        }

        first.release()

        switch SingleInstanceLock.acquire(at: url) {
        case .acquired(let second):
            second.release()
        case .alreadyRunning, .unavailable:
            Issue.record("释放后应能重新获取文件锁")
        }
    }
}
