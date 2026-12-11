import Foundation

/// UI tests launch with an isolated support dir. Anything that would block an
/// unattended run — system TCC consent prompts, onboarding — keys off this.
enum UITestMode {
    static func isActive(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment["QUICKREPLY_SUPPORT_DIR"] != nil
    }

    /// The test app keeps one fixed bundle-id defaults domain across runs, so a
    /// toggle left on by one run leaks into the next. Deriving the suite from the
    /// per-run support dir gives every run factory settings.
    static func defaultsSuite(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard let dir = environment["QUICKREPLY_SUPPORT_DIR"] else { return nil }
        return "com.cacr92.quickreply.uitest.defaults." + URL(fileURLWithPath: dir).lastPathComponent
    }

    /// UI tests pin the Accessibility grant so the guide and the granted fill
    /// path run the same on every machine, whatever its real TCC state.
    static func postEventAccessOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool? {
        guard isActive(environment: environment) else { return nil }
        switch environment["QUICKREPLY_UITEST_ACCESSIBILITY"] {
        case "granted": return true
        case "denied": return false
        default: return nil
        }
    }
}
