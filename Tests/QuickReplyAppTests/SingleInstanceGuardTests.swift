import Foundation
import Testing

@testable import QuickReply

struct SingleInstanceGuardTests {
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
}
