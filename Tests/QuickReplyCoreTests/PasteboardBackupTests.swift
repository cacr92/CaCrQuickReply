import AppKit
import QuickReplyCore
import Testing

@MainActor
struct PasteboardBackupTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
    }

    @Test func captureAndRestore() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("原始内容", forType: .string)

        let backup = PasteboardBackup.capture(from: pasteboard)
        #expect(!backup.isEmpty)

        pasteboard.clearContents()
        pasteboard.setString("临时内容", forType: .string)

        #expect(backup.restore(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "原始内容")
    }

    @Test func restoreEmptyBackupClearsPasteboard() {
        let pasteboard = makePasteboard()
        let backup = PasteboardBackup.capture(from: pasteboard)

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

        let backup = PasteboardBackup.capture(from: pasteboard)
        pasteboard.clearContents()
        #expect(backup.restore(to: pasteboard))

        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 2)
        #expect(items.map { $0.string(forType: .string) } == ["plain", "second"])
        #expect(items.first?.data(forType: .png) == Data([1, 2, 3]))
    }
}
