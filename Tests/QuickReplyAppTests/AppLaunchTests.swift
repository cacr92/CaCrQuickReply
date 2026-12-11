import Foundation
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct AppLaunchTests {
    @Test func startRunsAfterTheInitialSnapshotLoads() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("phrases.json")
        let seed = PhraseStore(fileURL: url)
        seed.addNew(title: "标题", content: "内容")

        let store = PhraseStore(fileURL: url, loadsAsynchronously: true)
        var startedAfterLoad = false
        await AppLaunch.start(store: store) {
            startedAfterLoad = store.isLoaded && store.phrases.contains { $0.title == "标题" }
        }
        #expect(startedAfterLoad)
    }
}
