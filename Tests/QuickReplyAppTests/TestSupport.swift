import AppKit
import CombineSchedulers
import Foundation
import KeyboardShortcuts
import QuickReplyCore
import Testing

@testable import QuickReply

/// Per-run temp root and defaults suite names, removed when `swift test` exits.
/// Without this every run leaves a `QuickReplyTests-*` directory and a
/// `com.cacr92.quickreply.tests.*` preferences domain behind.
private final class TestRunResources: @unchecked Sendable {
    let directory: URL
    private let lock = NSLock()
    private var defaultsSuites: [String] = []

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        atexit(cleanUpTestRunResources)
    }

    func recordDefaultsSuite(_ name: String) {
        lock.lock()
        defer { lock.unlock() }
        defaultsSuites.append(name)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
        lock.lock()
        let suites = defaultsSuites
        defaultsSuites.removeAll()
        lock.unlock()
        for suite in suites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }
}

private let testRunResources = TestRunResources()

private func cleanUpTestRunResources() {
    testRunResources.cleanUp()
}

/// Swift Testing makes a fresh suite instance per case. Keep its boards alive until all consumers finish.
@MainActor
final class TestPasteboards {
    private var boards: [NSPasteboard] = []

    func make() -> NSPasteboard {
        let board = NSPasteboard.withUniqueName()
        boards.append(board)
        return board
    }

    func makeHistory() -> ClipboardHistory {
        ClipboardHistory(pasteboard: make())
    }

    func makePasteService() -> PasteService {
        PasteService(
            pasteboard: make(), checkAccess: { false }, requestAccess: { false },
            postKey: { _, _ in
                Issue.record("Unexpected system key")
                return false
            })
    }

    deinit {
        for board in boards { board.releaseGlobally() }
    }
}

/// Shared fixtures for the app-target test suites.
enum TestSupport {
    @MainActor
    static func offscreenPresentation(_ windows: NSHashTable<NSWindow> = .weakObjects()) -> WindowPresentation {
        WindowPresentation(
            show: { windows.add($0) }, hide: { windows.remove($0) }, isVisible: { windows.contains($0) })
    }

    @MainActor
    static func isolateShortcuts(_ viewModel: ManagerViewModel) {
        var shortcuts: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut] = [:]
        viewModel.getShortcut = { shortcuts[$0] }
        viewModel.setShortcut = { shortcut, name in shortcuts[name] = shortcut }
    }

    // These events are passed directly to offscreen views, never to the system event queue.
    @MainActor static func mouseEvent(
        _ type: NSEvent.EventType, location: CGPoint, window: NSWindow?,
        modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: modifiers, timestamp: timestamp,
            windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: clickCount, pressure: 1)!
    }

    @MainActor static func keyEvent(
        _ keyCode: UInt16, characters: String? = nil, modifiers: NSEvent.ModifierFlags = [],
        window: NSWindow? = nil, isARepeat: Bool = false,
        type: NSEvent.EventType = .keyDown, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> NSEvent {
        let text = characters ?? [36: "\r", 37: "l", 53: "\u{1b}"][keyCode] ?? ""
        return NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: timestamp,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: isARepeat, keyCode: keyCode)!
    }

    // Use a removable AppKit token without observing keys from any other process.
    static func installLocalKeyMonitor(_ handler: @escaping (NSEvent) -> Void) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .appKitDefined) { event in event }
    }

    static func makeTempDirectory() throws -> URL {
        let dir = testRunResources.directory
            .appendingPathComponent("QuickReplyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A PhraseStore backed by a fresh temp file (no seed data).
    static func makeStore() throws -> PhraseStore {
        let url = try makeTempDirectory().appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: url)
        return PhraseStore(fileURL: url)
    }

    /// Isolated UserDefaults suite, removed when `swift test` exits.
    static func makeDefaults() -> UserDefaults {
        let suite = "com.cacr92.quickreply.tests.\(UUID().uuidString)"
        testRunResources.recordDefaultsSuite(suite)
        return UserDefaults(suiteName: suite)!
    }

    /// SettingsStore backed by an isolated UserDefaults suite.
    static func makeSettings() -> SettingsStore {
        SettingsStore(defaults: makeDefaults())
    }

    /// Sends a button's action directly. `performClick` posts an event into
    /// AppKit's global queue, and dequeuing it calls CFRunLoopStop, which ends
    /// the whole `swift test` run early (abandoning the remaining tests).
    @MainActor
    static func click(_ button: NSButton) {
        guard let action = button.action else {
            Issue.record("Button has no action")
            return
        }
        guard NSApp.sendAction(action, to: button.target, from: button) else {
            Issue.record("Button action was not handled")
            return
        }
    }

    /// Solid-color image used by screenshot and annotation tests.
    static func makeImage(
        width: Int = 64,
        height: Int = 48,
        color: NSColor = .systemBlue
    ) -> CGImage {
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { fatalError("Unable to create test image context") }
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            fatalError("Unable to render test image")
        }
        return image
    }

    /// Every row is a distinct red value (`firstRow + y`), so stitching tests
    /// can verify row order by reading pixels instead of comparing textures.
    static func makeRowIndexedImage(
        width: Int = 32,
        height: Int,
        firstRow: Int = 0
    ) -> CGImage {
        makeRowImage(
            width: width,
            rowValues: (0..<height).map { UInt8((firstRow + $0) % 256) }
        )
    }

    /// One red value per row; lets frame-comparison tests control exactly
    /// which rows match between two images.
    static func makeRowImage(width: Int = 32, rowValues: [UInt8]) -> CGImage {
        let height = rowValues.count
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        for (y, value) in rowValues.enumerated() {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                bytes[offset] = value
                bytes[offset + 1] = 0
                bytes[offset + 2] = 0
                bytes[offset + 3] = 255
            }
        }
        guard
            let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else { fatalError("Unable to create row-indexed test image") }
        return image
    }

    /// Device-RGB color of one pixel (top-left origin), or nil without bitmap data.
    static func color(of image: CGImage, x: Int, y: Int) -> NSColor? {
        NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
    }

    static func captureTimeout(after seconds: TimeInterval) -> (
        schedule: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void,
        advance: () async -> Void
    ) {
        let scheduler = DispatchQueue.test
        let (registered, signal) = AsyncStream<Void>.makeStream()
        return (
            { delay, action in
                #expect(delay == seconds)
                scheduler.schedule(after: scheduler.now.advanced(by: .seconds(delay)), action)
                signal.finish()
            },
            {
                // Capture runs in a separate task and can register its deadline after the test starts.
                for await _ in registered {}
                await scheduler.run()
            }
        )
    }
}
