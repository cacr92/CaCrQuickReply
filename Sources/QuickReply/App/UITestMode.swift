import CoreGraphics
import Foundation

/// UI tests launch with an isolated support dir. Anything that would block an
/// unattended run — system TCC consent prompts, onboarding — keys off this.
enum UITestMode {
    /// Shared with the runner's support-dir naming in QuickReplyUITests.swift.
    static let supportDirectoryPrefix = "QuickReplyUITest-"
    static let defaultsSuitePrefix = "com.cacr92.quickreply.uitest.defaults."

    static func isActive(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        // An empty value is not a usable isolated directory; PhraseStore falls
        // back to the real support folder in that case, so tests must not be
        // treated as active while they write production data.
        environment["QUICKREPLY_SUPPORT_DIR"]?.isEmpty == false
    }

    /// The test app keeps one fixed bundle-id defaults domain across runs, so a
    /// toggle left on by one run leaks into the next. Deriving the suite from the
    /// per-run support dir gives every run factory settings.
    static func defaultsSuite(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard let dir = environment["QUICKREPLY_SUPPORT_DIR"], !dir.isEmpty else { return nil }
        return defaultsSuitePrefix + URL(fileURLWithPath: dir).lastPathComponent
    }

    /// The runner is sandboxed and cannot delete anything under /tmp, so the
    /// test app removes support dirs and per-run defaults suites left by
    /// earlier runs at launch instead. Runs never overlap: XCUITest owns the
    /// screen and the pointer.
    static func cleanUpPreviousRuns(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        guard isActive(environment: environment),
            let dir = environment["QUICKREPLY_SUPPORT_DIR"]
        else { return }
        let current = URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL
        let parent = current.deletingLastPathComponent()
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil)) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix(supportDirectoryPrefix) {
            guard entry.standardizedFileURL != current else { continue }
            try? FileManager.default.removeItem(at: entry)
            UserDefaults.standard.removePersistentDomain(
                forName: defaultsSuitePrefix + entry.lastPathComponent)
        }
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

    /// Saving an annotated screenshot must not leave files in the real user's
    /// last-used folder; pin the panel to the per-run support dir so the test
    /// can accept the default name and clean up with it.
    static func savePanelDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard isActive(environment: environment),
            let dir = environment["QUICKREPLY_SUPPORT_DIR"]
        else { return nil }
        return URL(fileURLWithPath: dir, isDirectory: true)
    }

    /// Scrolling capture normally needs ScreenCaptureKit and real scrolling, so
    /// UI-test mode feeds a still synthetic frame instead; `fail` exercises the
    /// HUD's error path. Returns nil outside UI-test mode.
    static func scrollCaptureFrameProvider(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (@Sendable () async -> CGImage?)? {
        guard isActive(environment: environment) else { return nil }
        if environment["QUICKREPLY_UITEST_SCROLL_CAPTURE"] == "fail" {
            return { nil }
        }
        let frame = syntheticScrollFrame(width: 320, height: 240)
        return { frame }
    }

    private static func syntheticScrollFrame(width: Int, height: Int) -> CGImage? {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        context.setFillColor(CGColor(red: 0.95, green: 0.97, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.8, alpha: 1))
        for row in stride(from: 16, to: height - 8, by: 24) {
            context.fill(CGRect(x: 16, y: row, width: width - 32, height: 8))
        }
        return context.makeImage()
    }
}
