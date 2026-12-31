import AppKit
import CoreGraphics
import Foundation

/// UI tests launch with an isolated support dir. Anything that would block an
/// unattended run — system TCC consent prompts, onboarding — keys off this.
enum UITestMode {
    /// Shared with the runner's support-dir naming in QuickReplyUITests.swift.
    static let supportDirectoryPrefix = UITestHost.prefix
    static let defaultsSuitePrefix = "com.cacr92.quickreply.uitest.defaults."

    static func isActive(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        // An empty value is not a usable isolated directory; PhraseStore falls
        // back to the real support folder in that case, so tests must not be
        // treated as active while they write production data.
        #if QUICKREPLY_DISTRIBUTION
            false
        #else
            environment["QUICKREPLY_SUPPORT_DIR"]?.isEmpty == false
        #endif
    }

    // The runner opens the same uniquely named board and releases it after app termination.
    static let pasteboard: NSPasteboard = {
        guard let directory = savePanelDirectory() else { return .general }
        return NSPasteboard(name: .init(directory.lastPathComponent))
    }()

    /// The test app keeps one fixed bundle-id defaults domain across runs, so a
    /// toggle left on by one run leaks into the next. Deriving the suite from the
    /// per-run support dir gives every run factory settings.
    static func defaultsSuite(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        savePanelDirectory(environment: environment).map { defaultsSuitePrefix + $0.lastPathComponent }
    }

    // Only the test app can remove the sandboxed runner's data. The lock
    // identifies created runs and protects any still active in another task.
    static func cleanUpPreviousRuns(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        root: URL = URL(fileURLWithPath: UITestHost.root, isDirectory: true)
    ) {
        let fm = FileManager.default
        func isRun(_ url: URL) -> Bool {
            let name = url.lastPathComponent
            guard name.hasPrefix(supportDirectoryPrefix),
                let id = UUID(uuidString: String(name.dropFirst(supportDirectoryPrefix.count)))
            else { return false }
            return name == supportDirectoryPrefix + id.uuidString
                && (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
        }
        guard let current = savePanelDirectory(environment: environment), isRun(current),
            current.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
            let attributes = try? fm.attributesOfItem(atPath: root.path),
            attributes[.type] as? FileAttributeType == .typeDirectory,
            (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
            let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        for entry in entries where entry.lastPathComponent != current.lastPathComponent && isRun(entry) {
            let marker = entry.appendingPathComponent(".instance.lock")
            guard (try? fm.attributesOfItem(atPath: marker.path)[.type] as? FileAttributeType) == .typeRegular,
                case .acquired(let lock) = SingleInstanceLock.acquire(at: marker)
            else { continue }
            defer { lock.release() }
            do { try fm.removeItem(at: entry) } catch { continue }
            UserDefaults.standard.removePersistentDomain(forName: defaultsSuitePrefix + entry.lastPathComponent)
        }
    }

    /// UI tests pin the Accessibility grant so the guide and the granted fill
    /// path run the same on every machine, whatever its real TCC state.
    static func postEventAccessOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool? {
        guard isActive(environment: environment) else { return nil }
        return environment["QUICKREPLY_UITEST_ACCESSIBILITY"] == "granted"
    }

    static func screenRecordingAccessOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool? {
        guard isActive(environment: environment) else { return nil }
        return environment["QUICKREPLY_UITEST_SCREEN_RECORDING"] == "granted"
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
        #if QUICKREPLY_UI_TEST
            if environment["QUICKREPLY_UITEST_SCROLL_CAPTURE"] == "reverse" {
                return scrollingPageProvider()
            }
        #endif
        if environment["QUICKREPLY_UITEST_SCROLL_CAPTURE"] == "seam" {
            // Three unrelated frames trigger a single blind append; the final frame is stationary.
            let frames = [0.9, 0.6, 0.3, 0.1].compactMap { syntheticScrollFrame(width: 320, height: 240, shade: $0) }
            let stream = AsyncStream<CGImage> { continuation in
                for frame in frames { continuation.yield(frame) }
                continuation.finish()
            }
            return {
                for await frame in stream { return frame }
                return frames.last
            }
        }
        let frame = syntheticScrollFrame(width: 320, height: 240)
        return { frame }
    }

    #if QUICKREPLY_UI_TEST
        static func textSample() -> CGImage? {
            guard let image = try? ScreenshotService.syntheticImage(size: CGSize(width: 860, height: 260)) else {
                return nil
            }
            guard ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_OCR"] == "sample" else { return image }
            let label = TextObject(
                text: "Reply 5827", origin: CGPoint(x: 44, y: 34), fontSize: 80, style: StrokeStyle(color: .black))
            return AnnotationRenderer.render(sourceImage: image, objects: [label])
        }
    #endif

    private static func syntheticScrollFrame(width: Int, height: Int, shade: CGFloat = 0.95) -> CGImage? {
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
        context.setFillColor(CGColor(red: shade, green: 0.97, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.8, alpha: 1))
        for row in stride(from: 16, to: height - 8, by: 24) {
            context.fill(CGRect(x: 16, y: row, width: width - 32, height: 8))
        }
        return context.makeImage()
    }
}

#if !QUICKREPLY_DISTRIBUTION
    /// Local destination for the UI-test app only. Consume the same paste command
    /// and private item as a native field, without dispatching any system events.
    @MainActor
    final class UITestPasteTarget: NSPanel {
        // The field accepts only the injected local command, never keyboard input from the desktop.
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 84))
        private let board: NSPasteboard

        init(board: NSPasteboard) {
            self.board = board
            super.init(
                contentRect: field.frame, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            title = "填入测试"
            ignoresMouseEvents = true
            isReleasedWhenClosed = false
            hidesOnDeactivate = false
            field.isRichText = false
            field.setAccessibilityIdentifier("isolatedPasteTarget")
            contentView = field
            makeFirstResponder(field)
            if let frame = NSScreen.main?.visibleFrame {
                setFrameTopLeftPoint(NSPoint(x: frame.minX + 20, y: frame.maxY - 20))
            }
        }

        func receive(_ key: CGKeyCode, flags: CGEventFlags) -> Bool {
            guard firstResponder === field else { return false }
            if key == PasteService.commandVKeyCode, flags == .maskCommand {
                return field.readSelection(from: board, type: .string)
            }
            guard key == 36, flags.isEmpty else { return false }
            field.insertNewline(nil)
            return true
        }
    }
#endif
