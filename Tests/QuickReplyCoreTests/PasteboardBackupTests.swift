import AppKit
import QuickReplyCore
import Testing

@MainActor
final class PasteboardBackupTests {
    private let privateBoard = NSPasteboard.withUniqueName()

    deinit {
        privateBoard.releaseGlobally()
    }

    @Test func captureAndRestore() throws {
        let pasteboard = privateBoard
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
        let pasteboard = privateBoard
        let backup = try #require(PasteboardBackup.capture(from: pasteboard))

        pasteboard.clearContents()
        pasteboard.setString("临时", forType: .string)

        #expect(backup.restore(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func restoresEveryItemAndType() throws {
        let pasteboard = privateBoard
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

    /// AppKit joins the text of every item with newlines and skips items
    /// without a text representation; the backup must expose the same text.
    @Test func stringJoinsEveryTextItemLikeAppKit() throws {
        let pasteboard = privateBoard
        pasteboard.clearContents()
        let first = NSPasteboardItem()
        first.setString("第一项", forType: .string)
        let image = NSPasteboardItem()
        image.setData(Data([1, 2, 3]), forType: .png)
        let second = NSPasteboardItem()
        second.setString("第二项", forType: .string)
        pasteboard.writeObjects([first, image, second])

        let backup = try #require(PasteboardBackup.capture(from: pasteboard))
        #expect(backup.string == pasteboard.string(forType: .string))
        #expect(backup.string == "第一项\n第二项")

        let imageOnly = PasteboardBackup(items: [.init(values: [.png: Data([1, 2, 3])])])
        #expect(imageOnly.string == nil)
    }

    @Test func failedWritePreservesANewerCopy() throws {
        let board = privateBoard
        board.clearContents()
        board.setString("原始内容", forType: .string)
        let backup = try #require(PasteboardBackup.capture(from: board))
        let result = PasteboardTransaction.replace(board, with: [], backup: backup) { board, _ in
            board.clearContents()
            board.setString("其他应用", forType: .string)
            return false
        }
        #expect(result == .clipboardChanged)
        #expect(board.string(forType: .string) == "其他应用")
    }

    @Test func retryStopsWhenAnotherAppCopiesDuringRestore() {
        let board = privateBoard
        let backup = PasteboardBackup(items: [.init(values: [.string: Data("A".utf8)])])
        var attempts = 0
        let success = backup.restore(to: board) { board, _ in
            attempts += 1
            board.clearContents()
            board.setString("B", forType: .string)
            return false
        }
        #expect(!success)
        #expect(attempts == 1)
        #expect(board.string(forType: .string) == "B")
    }

    @Test func restoreRetriesOnceAfterAWriteFailure() throws {
        let pasteboard = privateBoard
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
        let pasteboard = privateBoard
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

    /// A type the board advertises but cannot supply means the snapshot is
    /// incomplete; restoring it would silently drop that representation.
    @Test func partialSnapshotIsRefused() {
        let pasteboard = privateBoard
        let item = NSPasteboardItem()
        item.setDataProvider(PartialDataProvider(), forTypes: [.string, .rtf])
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))

        let stored = try? #require(pasteboard.pasteboardItems?.first)
        #expect(stored?.types.contains(.rtf) == true)
        #expect(stored?.data(forType: .rtf) == nil)
        #expect(PasteboardBackup.capture(from: pasteboard) == nil)
    }

    @Test func emptyPrivacyMarkerDoesNotRejectTheClipboard() throws {
        let pasteboard = privateBoard
        let item = NSPasteboardItem()
        item.setDataProvider(
            PrivacyMarkerDataProvider(),
            forTypes: [.string, PasteboardBackup.concealedType]
        )
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))

        let backup = try #require(PasteboardBackup.capture(from: pasteboard))
        pasteboard.clearContents()

        #expect(backup.restore(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "secret")
        #expect(pasteboard.types?.contains(PasteboardBackup.concealedType) == true)
    }

    @Test func oversizedPasteboardIsNotSnapshotted() {
        let pasteboard = privateBoard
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
        let pasteboard = privateBoard
        pasteboard.clearContents()
        pasteboard.setData(Data(repeating: 1, count: 10), forType: .png)

        let backup = try #require(PasteboardBackup.capture(from: pasteboard, limit: 10))
        #expect(backup.restore(to: pasteboard))
        #expect(pasteboard.data(forType: .png)?.count == 10)
    }

    @Test func successfulWriteDoesNotClaimASubsequentUserCopy() throws {
        let board = privateBoard
        board.clearContents()
        board.setString("原始", forType: .string)
        let backup = try #require(PasteboardBackup.capture(from: board))
        let item = NSPasteboardItem()
        item.setString("识别结果", forType: .string)
        let outcome = PasteboardTransaction.replace(board, with: [item], backup: backup) { board, items in
            let success = board.writeObjects(items)
            board.clearContents()
            board.setString("另一次复制", forType: .string)
            return success
        }
        #expect(outcome == .clipboardChanged)
        #expect(board.string(forType: .string) == "另一次复制")
    }

    @Test func transactionWritesAndReportsItsChangeCount() throws {
        let pasteboard = privateBoard
        pasteboard.clearContents()
        pasteboard.setString("原始", forType: .string)
        let backup = try #require(PasteboardBackup.capture(from: pasteboard))
        let item = NSPasteboardItem()
        item.setString("新内容", forType: .string)

        let outcome = PasteboardTransaction.replace(pasteboard, with: [item], backup: backup)

        #expect(pasteboard.string(forType: .string) == "新内容")
        guard case .written(let changeCount) = outcome else {
            Issue.record("expected the write to succeed")
            return
        }
        #expect(changeCount == pasteboard.changeCount)
    }

    @Test func transactionRestoresClipboardWhenTheWriteFails() throws {
        let pasteboard = privateBoard
        pasteboard.clearContents()
        pasteboard.setString("原始", forType: .string)
        let backup = try #require(PasteboardBackup.capture(from: pasteboard))

        let outcome = PasteboardTransaction.replace(
            pasteboard, with: [], backup: backup, write: { _, _ in false })

        #expect(outcome == .writeFailedRolledBack)
        #expect(pasteboard.string(forType: .string) == "原始")
    }

    @Test func transactionReportsLostBackupWhenRestoreAlsoFails() {
        let pasteboard = privateBoard
        pasteboard.clearContents()
        let backup = PasteboardBackup(items: [
            .init(values: [.string: Data("原始".utf8)])
        ])

        let outcome = PasteboardTransaction.replace(
            pasteboard,
            with: [],
            backup: backup,
            write: { _, _ in false },
            restore: { _, _ in false })

        #expect(outcome == .writeFailedAndLostBackup)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    /// Another app may copy between the snapshot and our clear; the newer
    /// clipboard content must win over the stale fill.
    @Test func transactionAbortsWhenTheClipboardChangedAfterTheSnapshot() throws {
        let pasteboard = privateBoard
        pasteboard.clearContents()
        pasteboard.setString("原始", forType: .string)
        let backup = try #require(PasteboardBackup.capture(from: pasteboard))

        pasteboard.clearContents()
        pasteboard.setString("外部新内容", forType: .string)

        let item = NSPasteboardItem()
        item.setString("要填入的内容", forType: .string)
        var wrote = false
        let outcome = PasteboardTransaction.replace(
            pasteboard,
            with: [item],
            backup: backup,
            write: { _, _ in
                wrote = true
                return true
            })

        #expect(outcome == .clipboardChanged)
        #expect(!wrote, "a stale snapshot must not clear or overwrite the clipboard")
        #expect(pasteboard.string(forType: .string) == "外部新内容")
    }
}

/// Supplies plain text but not the RTF type it also advertises.
private final class PartialDataProvider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
    ) {
        guard type == .string else { return }
        item.setData(Data("text".utf8), forType: .string)
    }
}

private final class PrivacyMarkerDataProvider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
    ) {
        guard type == .string else { return }
        item.setData(Data("secret".utf8), forType: .string)
    }
}
