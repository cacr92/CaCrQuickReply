import AppKit
import Darwin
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

/// Holds an exclusive kernel lock for the process lifetime. `flock` has no
/// election race: whichever process opens it first wins, and the kernel drops
/// the lock on exit, so a crash never leaves a stale lock behind.
final class SingleInstanceLock {
    enum Outcome {
        case acquired(SingleInstanceLock)
        case alreadyRunning
        case unavailable(Int32)
    }

    private var descriptor: Int32?

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    static func acquire(at url: URL) -> Outcome {
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { return .unavailable(errno) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            return code == EWOULDBLOCK ? .alreadyRunning : .unavailable(code)
        }
        return .acquired(SingleInstanceLock(descriptor: descriptor))
    }

    func release() {
        guard let descriptor else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        self.descriptor = nil
    }

    deinit {
        release()
    }
}
