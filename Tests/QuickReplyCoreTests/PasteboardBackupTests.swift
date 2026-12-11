import AppKit
import QuickReplyCore
import Testing

@MainActor
struct PasteboardBackupTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
    }

    @Test func captureAndRestore() throws {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("原始内容", forType: .string)

        let backup = try #require(PasteboardBackup.capture(from: pasteboard))
        #expect(!backup.isEmpty)

        pasteboard.clearContents()
        pasteboard.setString("临时内容", forType: .string)

        #expect(backup.restore(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "原始内容")
    }

    @Test func restoreEmptyBackupClearsPasteboard() throws {
        let pasteboard = makePasteboard()
        let backup = try #require(PasteboardBackup.capture(from: pasteboard))

        pasteboard.clearContents()
        pasteboard.setString("临时", forType: .string)

        #expect(backup.restore(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func restoresEveryItemAndType() throws {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        let first = NSPasteboardItem()
        first.setString("plain", forType: .string)
        first.setData(Data([1, 2, 3]), forType: .png)
        let second = NSPasteboardItem()
        second.setString("second", forType: .string)
        pasteboard.writeObjects([first, second])

        let backup = try #require(PasteboardBackup.capture(from: pasteboard))
        pasteboard.clearContents()
        #expect(backup.restore(to: pasteboard))

        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 2)
        #expect(items.map { $0.string(forType: .string) } == ["plain", "second"])
        #expect(items.first?.data(forType: .png) == Data([1, 2, 3]))
    }

    @Test func restoreRetriesOnceAfterAWriteFailure() throws {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("原始内容", forType: .string)
        let backup = try #require(PasteboardBackup.capture(from: pasteboard))

        var attempts = 0
        let restored = backup.restore(to: pasteboard) { _, _ in
            attempts += 1
            return attempts == 2
        }

        #expect(restored)
        #expect(attempts == 2)
    }

    @Test func restoreReportsFailureAfterRetrying() throws {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("原始内容", forType: .string)
        let backup = try #require(PasteboardBackup.capture(from: pasteboard))

        var attempts = 0
        let restored = backup.restore(to: pasteboard) { _, _ in
            attempts += 1
            return false
        }

        #expect(!restored)
        #expect(attempts == 2)
    }

    @Test func oversizedPasteboardIsNotSnapshotted() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setData(Data(repeating: 1, count: 11), forType: .png)

        #expect(PasteboardBackup.capture(from: pasteboard, limit: 10) == nil)
    }

    /// macOS exposes images as an uncompressed TIFF, so copying a full-screen
    /// 4K Retina screenshot already puts ~33 MB on the pasteboard (PNG and
    /// TIFF representations together). The old 16 MB cap rejected that normal
    /// clipboard and blocked every fill; the production cap must stay above it.
    @Test func productionLimitCoversAFullScreenScreenshot() {
        #expect(PasteboardBackup.maxBytes >= 33_000_000)
    }

    @Test func pasteboardExactlyAtTheLimitIsSnapshotted() throws {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setData(Data(repeating: 1, count: 10), forType: .png)

        let backup = try #require(PasteboardBackup.capture(from: pasteboard, limit: 10))
        #expect(backup.restore(to: pasteboard))
        #expect(pasteboard.data(forType: .png)?.count == 10)
    }
}
