import AppKit
import Foundation
import QuickReplyCore

@testable import QuickReply

/// Shared fixtures for the app-target test suites.
enum TestSupport {
    static func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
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

    /// SettingsStore backed by an isolated UserDefaults suite.
    static func makeSettings() -> SettingsStore {
        let suite = "com.cacr92.quickreply.tests.\(UUID().uuidString)"
        return SettingsStore(defaults: UserDefaults(suiteName: suite)!)
    }

    /// ClipboardHistory backed by a private pasteboard.
    static func makeHistory() -> ClipboardHistory {
        ClipboardHistory(
            pasteboard: NSPasteboard(name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)")))
    }
}
