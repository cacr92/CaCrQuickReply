import AppKit
import Foundation

/// Two copies of the app (for example /Applications plus a debug build with the
/// same bundle id) share one phrases.json and each saves a full snapshot, so the
/// last writer silently discards the other copy's edits. Only one may run.
enum SingleInstanceGuard {
    struct RunningInstance {
        let bundleIdentifier: String?
        let processIdentifier: pid_t
        let isTerminated: Bool
        let application: NSRunningApplication?
    }

    /// The first other live instance with the same bundle id, if any.
    static func otherInstance(
        bundleIdentifier: String?,
        currentPID: pid_t,
        running: [RunningInstance]
    ) -> RunningInstance? {
        guard let bundleIdentifier else { return nil }
        return running.first {
            $0.bundleIdentifier == bundleIdentifier
                && $0.processIdentifier != currentPID
                && !$0.isTerminated
        }
    }

    /// Current instances of `bundleIdentifier`, including this process.
    static func runningInstances(bundleIdentifier: String?) -> [RunningInstance] {
        guard let bundleIdentifier else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .map {
                RunningInstance(
                    bundleIdentifier: $0.bundleIdentifier,
                    processIdentifier: $0.processIdentifier,
                    isTerminated: $0.isTerminated,
                    application: $0)
            }
    }
}
