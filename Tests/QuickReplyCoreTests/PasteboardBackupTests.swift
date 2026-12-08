import XCTest
import AppKit
import QuickReplyCore

final class PasteboardBackupTests: XCTestCase {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
    }

    func testCaptureAndRestore() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("原始内容", forType: .string)

        let backup = PasteboardBackup.capture(from: pasteboard)
        XCTAssertFalse(backup.isEmpty)

        pasteboard.clearContents()
        pasteboard.setString("临时内容", forType: .string)

        backup.restore(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "原始内容")
    }

    func testRestoreEmptyBackupClearsPasteboard() {
        let pasteboard = makePasteboard()
        let backup = PasteboardBackup.capture(from: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("临时", forType: .string)

        backup.restore(to: pasteboard)
        XCTAssertNil(pasteboard.string(forType: .string))
    }
}
