import Foundation
import QuickReplyCore

/// Everything Core tests create lives under one per-run directory that is
/// deleted when `swift test` exits, instead of leaving a directory per test.
private final class CoreTestRunResources: @unchecked Sendable {
    let directory: URL

    init() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyCoreTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        atexit(cleanUpCoreTestRunResources)
    }
}

private let coreTestRunResources = CoreTestRunResources()

private func cleanUpCoreTestRunResources() {
    try? FileManager.default.removeItem(at: coreTestRunResources.directory)
}

/// Shared Core fixtures.
enum TestSupport {
    static func makeTempDirectory() throws -> URL {
        let dir = coreTestRunResources.directory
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
}
