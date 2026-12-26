import AppKit
import Testing

@testable import QuickReply

@MainActor
struct ClipboardHistoryTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
    }

    @Test func readRejectsChangedClipboard() {
        let board = makePasteboard()
        let history = ClipboardHistory(pasteboard: board)
        board.clearContents()
        board.setString("普通", forType: .string)
        history.refresh { board in
            let secret = NSPasteboardItem()
            secret.setString("隐藏", forType: .string)
            secret.setData(Data(), forType: ClipboardHistory.concealedType)
            board.clearContents()
            board.writeObjects([secret])
            return board.string(forType: .string)
        }
        history.refresh()
        #expect(history.items.isEmpty)
    }

    @Test func recordsNewStringsNewestFirst() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("A", forType: .string)
        history.refresh()
        #expect(history.items == ["A"])

        pasteboard.clearContents()
        pasteboard.setString("B", forType: .string)
        history.refresh()
        #expect(history.items == ["B", "A"])
    }

    @Test func skipsOversizedEntriesButKeepsTheLimit() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(
            String(repeating: "a", count: ClipboardHistory.maxItemBytes + 1),
            forType: .string
        )
        history.refresh()
        #expect(history.items.isEmpty)

        pasteboard.clearContents()
        pasteboard.setString(
            String(repeating: "b", count: ClipboardHistory.maxItemBytes),
            forType: .string
        )
        history.refresh()
        #expect(history.items.count == 1)
    }

    @Test func dedupesExistingEntries() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)
        for text in ["A", "B"] {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            history.refresh()
        }

        pasteboard.clearContents()
        pasteboard.setString("A", forType: .string)
        history.refresh()
        #expect(history.items == ["A", "B"])
    }

    @Test func ignoresOwnWriteButRecordsAUserCopyRightAfter() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("短语内容", forType: .string)
        history.ignore(changeCount: pasteboard.changeCount)
        history.refresh()
        #expect(history.items.isEmpty)

        // Previously a 1.5 s wall-clock window swallowed this user copy.
        pasteboard.clearContents()
        pasteboard.setString("用户复制", forType: .string)
        history.refresh()
        #expect(history.items == ["用户复制"])
    }

    @Test func aUserCopyBeforeTheNextPollIsStillRecorded() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("短语内容", forType: .string)
        history.ignore(changeCount: pasteboard.changeCount)

        // The poll never sees our write; the ignored count must not hide the
        // later user copy.
        pasteboard.clearContents()
        pasteboard.setString("用户复制", forType: .string)
        history.refresh()

        #expect(history.items == ["用户复制"])
    }

    @Test func ignoresEmptyStrings() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        history.refresh()

        #expect(history.items.isEmpty)
    }

    @Test func capsHistoryAtFiftyItems() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        for index in 0..<55 {
            pasteboard.clearContents()
            pasteboard.setString("item-\(index)", forType: .string)
            history.refresh()
        }

        #expect(history.items.count == 50)
        #expect(history.items.first == "item-54")
        #expect(history.items.last == "item-5")
    }

    @Test func clearIgnoresPendingCopyAndKeepsClipboard() {
        let board = makePasteboard()
        let history = ClipboardHistory(pasteboard: board)
        board.clearContents()
        board.setString("清空之前", forType: .string)
        history.clear()
        history.refresh()
        #expect(history.items.isEmpty)
        #expect(board.string(forType: .string) == "清空之前")
        board.clearContents()
        board.setString("清空之后", forType: .string)
        history.refresh()
        #expect(history.items == ["清空之后"])
    }

    @Test func removeAndClear() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)
        for text in ["A", "B"] {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            history.refresh()
        }

        history.remove("A")
        #expect(history.items == ["B"])

        history.clear()
        #expect(history.items.isEmpty)
    }

    @Test(arguments: [
        ClipboardHistory.concealedType,
        ClipboardHistory.transientType,
        ClipboardHistory.autoGeneratedType,
    ])
    func skipsSensitivePasteboardTypes(type: NSPasteboard.PasteboardType) {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)
        let item = NSPasteboardItem()
        item.setString("secret", forType: .string)
        item.setData(Data(), forType: type)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        history.refresh()

        #expect(history.items.isEmpty)
    }

    @Test func pausedRecordingSkipsButResumes() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)
        history.isPaused = true

        pasteboard.clearContents()
        pasteboard.setString("暂停时复制", forType: .string)
        history.refresh()
        #expect(history.items.isEmpty)

        history.isPaused = false
        pasteboard.clearContents()
        pasteboard.setString("恢复后复制", forType: .string)
        history.refresh()
        #expect(history.items == ["恢复后复制"])
    }
}
