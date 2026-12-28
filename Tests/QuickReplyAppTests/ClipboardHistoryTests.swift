import AppKit
import Testing

@testable import QuickReply

@MainActor
struct ClipboardHistoryTests {
    private let pasteboards = TestPasteboards()

    @Test func readRejectsChangedClipboard() {
        let board = pasteboards.make()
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
        let pasteboard = pasteboards.make()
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
        let pasteboard = pasteboards.make()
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
        let pasteboard = pasteboards.make()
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
        let pasteboard = pasteboards.make()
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
        let pasteboard = pasteboards.make()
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

    @Test func recordsDelayedContentFromTheSameOwnerOnce() throws {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        let version = board.clearContents()
        history.refresh()
        history.refresh()
        try #require(board.setString("稍后写入", forType: .string))
        try #require(board.changeCount == version)
        history.refresh()
        #expect(history.items == ["稍后写入"])
        history.refresh { _ in
            Issue.record("Already collected")
            return nil
        }
    }

    @Test(arguments: ["expired", "clear", "pause", "own", "private", "nontext", "replaced"])
    func emptyPollsRespectHistoryBoundaries(_ reason: String) throws {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        let version = board.clearContents()
        history.refresh { _ in
            Issue.record("No types yet")
            return nil
        }
        switch reason {
        case "expired":
            history.refresh()
            history.refresh()
        case "clear": history.clear()
        case "pause":
            history.isPaused = true
            history.isPaused = false
        case "own": history.ignore(changeCount: version)
        case "private": board.setData(Data(), forType: ClipboardHistory.transientType)
        case "nontext":
            board.setData(Data([1]), forType: .png)
            history.refresh()
        default: board.clearContents()
        }
        try #require(board.setString("已写入", forType: .string))
        history.refresh()
        #expect(history.items == (reason == "replaced" ? ["已写入"] : []))
        board.clearContents()
        board.setString("下一次", forType: .string)
        history.refresh()
        #expect(history.items.first == "下一次")
    }

    @Test func ignoresEmptyStrings() {
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        history.refresh()

        #expect(history.items.isEmpty)
    }

    @Test func capsHistoryAtFiftyItems() {
        let pasteboard = pasteboards.make()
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
        let board = pasteboards.make()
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
        let pasteboard = pasteboards.make()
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
        .init("com.agilebits.onepassword"),
        .init("net.antelle.keeweb"),
        .init("de.petermaurer.TransientPasteboardType"),
        .init("com.typeit4me.clipping"),
        .init("Pasteboard generator type"),
    ])
    func skipsSensitivePasteboardTypes(type: NSPasteboard.PasteboardType) throws {
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)
        // NSPasteboardItem only accepts UTIs; legacy writers declare arbitrary type names.
        pasteboard.declareTypes([.string, type], owner: nil)
        try #require(pasteboard.setString("secret", forType: .string))
        try #require(pasteboard.setData(Data(), forType: type))
        try #require(pasteboard.types?.contains(type) == true)

        history.refresh { _ in
            Issue.record("A marked item must never be read")
            return "secret"
        }
        #expect(history.items.isEmpty)
        pasteboard.clearContents()
        pasteboard.setString("可记录", forType: .string)
        history.refresh()
        #expect(history.items == ["可记录"])
    }

    @Test func backgroundAccessIsCheckedBeforeReadingAndNeverReplaysDeniedCopies() {
        guard #available(macOS 15.4, *) else { return }
        let board = pasteboards.make()
        for behavior in [NSPasteboard.AccessBehavior.ask, .alwaysDeny] {
            var policy = behavior
            let history = ClipboardHistory(pasteboard: board) { _ in ClipboardHistory.permitsBackgroundRead(policy) }
            board.clearContents()
            board.setString("不收录", forType: .string)
            history.refresh { _ in
                Issue.record("Access is blocked")
                return "不收录"
            }
            policy = .alwaysAllow
            history.refresh()
            #expect(history.items.isEmpty)
            board.clearContents()
            board.setString("新复制", forType: .string)
            history.refresh()
            #expect(history.items == ["新复制"])
        }
        #expect(ClipboardHistory.permitsBackgroundRead(.default))
    }

    @Test func pausedRecordingSkipsButResumes() {
        let pasteboard = pasteboards.make()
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
