import AppKit
import Testing
import QuickReplyCore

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

        backup.restore(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "原始内容")
    }

    @Test func restoreEmptyBackupClearsPasteboard() {
        let pasteboard = makePasteboard()
        let backup = PasteboardBackup.capture(from: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("临时", forType: .string)

        backup.restore(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == nil)
    }
}
