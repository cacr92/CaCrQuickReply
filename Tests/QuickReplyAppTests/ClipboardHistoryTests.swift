import AppKit
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct ClipboardHistoryTests {
    private let pasteboards = TestPasteboards()

    @Test(arguments: [
        "OTP 1234", "動態碼為123456", "您的验证码是 2451", "314159 is your security code",
        "密码：临时值", "Password = sample", "api_key: example", "-----BEGIN PRIVATE KEY-----",
    ])
    func sensitiveFilterIsLocalAndOptional(_ sample: String) {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        #expect(ClipboardPrivacy.looksSensitive(sample))
        board.clearContents()
        board.setString(sample, forType: .string)
        history.refresh()
        #expect(history.items.isEmpty)
        history.skipSensitive = false
        history.refresh()
        #expect(history.items.isEmpty)
        board.clearContents()
        board.setString(sample, forType: .string)
        history.refresh()
        #expect(history.items == [sample])
    }

    @Test(arguments: ["123456", "编号：123456", "验证码说明", "密码设置", "OTP 123", "验证码 123456789", "订单 20270101"])
    func ordinaryNumbersAndPromptsRemainSearchable(_ text: String) {
        #expect(!ClipboardPrivacy.looksSensitive(text))
    }

    @Test(arguments: [NSPasteboard.PasteboardType.rtf, .rtfd, .html, .URL, .fileURL, .pdf, .png, .tiff])
    func plainTextFilterRejectsMixedFormatsBeforeReading(_ type: NSPasteboard.PasteboardType) throws {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        history.plainTextOnly = true
        board.declareTypes([.string, type], owner: nil)
        try #require(board.setString("格式文字", forType: .string))
        history.refresh { _ in
            Issue.record("Unexpected read")
            return nil
        }
        history.plainTextOnly = false
        history.refresh()
        #expect(history.items.isEmpty)
        history.plainTextOnly = true
        board.clearContents()
        board.setString("普通文字", forType: .string)
        history.refresh()
        #expect(history.items == ["普通文字"])
    }

    @Test(arguments: ["own", "ownFast", "private", "secure", "empty", "paused", "excluded", "image", "link"])
    func singleExclusionWaitsForTheNextEligibleExternalCopy(_ phase: String) throws {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        board.clearContents()
        board.setString("已有内容", forType: .string)
        var skipped = 0
        history.onIgnoredCopy = { skipped += 1 }
        history.ignoreNext = true
        history.refresh()
        #expect(history.items == ["已有内容"] && history.ignoreNext)
        let version = board.clearContents()
        switch phase {
        case "own", "ownFast":
            board.setString("填入", forType: .string)
            history.ignore(changeCount: version)
        case "private":
            board.declareTypes([.string, ClipboardHistory.concealedType], owner: nil)
            board.setString("私密", forType: .string)
        case "image": board.setData(Data([1]), forType: .png)
        case "secure", "paused", "excluded":
            history.isSecureInputEnabled = { phase == "secure" }
            history.isPaused = phase == "paused"
            if phase == "excluded" {
                history.frontmostBundleID = { "blocked" }
                history.excludedBundleIDs = ["blocked"]
                board.clearContents()
            }
            board.setString("临时文字", forType: .string)
        default: break
        }
        if phase != "ownFast" {
            history.refresh { _ in
                Issue.record("Read forbidden")
                return nil
            }
        }
        #expect(history.ignoreNext && skipped == 0)
        history.isSecureInputEnabled = { false }
        history.isPaused = false
        history.excludedBundleIDs = []
        if phase != "empty" { board.clearContents() }
        board.setString("https://example.org/skip", forType: phase == "link" ? .URL : .string)
        history.refresh { _ in
            Issue.record("Skipped copy body was read")
            return nil
        }
        history.refresh()
        #expect(!history.ignoreNext && skipped == 1)
        #expect(history.items == ["已有内容"])
        board.clearContents()
        board.setString("后续", forType: .string)
        history.refresh()
        #expect(history.items == ["后续", "已有内容"])
    }

    @Test func labelledPasscodesAreFilteredWithoutHidingOrdinaryOrderNumbers() {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        for text in ["订单编号 582701", "验证码：582701，五分钟有效", "Your verification code is 394855"] {
            board.clearContents()
            board.setString(text, forType: .string)
            history.refresh()
        }
        #expect(history.items == ["订单编号 582701"])
    }

    @Test(arguments: ["text", "url", "deferred", "beforeRead", "duringRead"])
    func secureInputSkipsTheObservedVersionWithoutReplayingIt(_ phase: String) throws {
        let board = pasteboards.make()
        var secure = false
        var permissionChecks = 0
        let history = ClipboardHistory(pasteboard: board) { _ in
            permissionChecks += 1
            if phase == "beforeRead" && permissionChecks == 2 { secure = true }
            return true
        }
        history.isSecureInputEnabled = { secure }
        board.clearContents()
        board.setString("已有条目", forType: .string)
        history.refresh()
        let version = board.clearContents()
        if phase == "deferred" { history.refresh() }
        secure = !["beforeRead", "duringRead"].contains(phase)
        if phase != "deferred" {
            try #require(board.setString("https://example.org/secret", forType: phase == "url" ? .URL : .string))
        }
        history.refresh { _ in
            #expect(phase == "duringRead")
            secure = true
            return "敏感内容"
        }
        if phase == "url" || phase == "text" { #expect(permissionChecks == 1) }
        secure = false
        if phase == "deferred" {
            try #require(board.setString("延迟写入", forType: .string))
            try #require(board.changeCount == version)
        }
        history.refresh()
        #expect(history.items == ["已有条目"])
        board.clearContents()
        board.setString("后续复制", forType: .string)
        history.refresh()
        #expect(history.items == ["后续复制", "已有条目"])
    }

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

    @Test func webAddressFallbackPrefersExistingTextAndKeepsTheExactURL() {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        let address = "https://example.org/文档?q=%2F#part"
        board.clearContents()
        board.setString(address, forType: .URL)
        #expect(board.types?.contains(.string) == false)
        history.refresh()
        #expect(history.items == [address])

        for text in ["", "网页标题"] {
            board.clearContents()
            board.setString("https://example.com/private", forType: .URL)
            board.setString(text, forType: .string)
            history.refresh()
        }
        #expect(history.items == ["网页标题", address])
        board.clearContents()
        board.setString("HTTP://example.org:8080/", forType: .URL)
        history.refresh()
        #expect(history.items.first == "HTTP://example.org:8080/")
    }

    @Test func templateMarkersNormalizeOnlyKnownTypesAndKeepTheirSemantics() {
        let legacy = NSPasteboard.PasteboardType("com.agilebits.onepassword")
        #expect(ClipboardPrivacy.templateMarkers(for: [legacy]) == [PasteboardMarkers.concealedType])
        #expect(
            ClipboardPrivacy.templateMarkers(for: [.string, .init("com.typeit4me.clipping")]) == [
                PasteboardMarkers.autoGeneratedType
            ])
        let mixed: [NSPasteboard.PasteboardType] = [
            legacy, .init("net.antelle.keeweb"), .init("Pasteboard generator type"), PasteboardMarkers.transientType,
        ]
        #expect(ClipboardPrivacy.templateMarkers(for: mixed) == PasteboardMarkers.all)
        #expect(ClipboardPrivacy.templateMarkers(for: [.init("com.example.private")]).isEmpty)
        #expect(!PasteboardMarkers.all.contains(legacy))
    }

    @Test func webAddressFallbackRejectsPrivateResourcesAndMixedImages() {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        for url in [
            "file:///tmp/test", "mailto:user@example.org", "quickreply://open", "ftp://example.org/",
            "https://user:pass@example.org/", "https://user@example.org", "https:///no-host", "/relative",
            "https://example.org:99999", "https://%20/", "https://invalid host/", "https://example.org/%0A test",
            "https://example.org/" + String(repeating: "x", count: ClipboardHistory.maxItemBytes),
        ] {
            board.clearContents()
            board.setString(url, forType: .URL)
            history.refresh()
        }
        for type in [
            NSPasteboard.PasteboardType.fileURL, .png, .tiff, .init("public.jpeg"),
            ClipboardHistory.concealedType, ClipboardHistory.autoGeneratedType, ClipboardHistory.transientType,
        ] {
            board.clearContents()
            board.setString("https://example.org/", forType: .URL)
            board.setData(Data([1]), forType: type)
            history.refresh()
        }
        #expect(history.items.isEmpty)
        board.clearContents()
        board.setString("https://example.org/ignore", forType: .URL)
        history.ignore(changeCount: board.changeCount)
        history.refresh()
        history.isPaused = true
        board.clearContents()
        board.setString("https://example.org/pause", forType: .URL)
        history.refresh()
        history.isPaused = false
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

    @Test func onlyAnExplicitImportCanUseTheSystemAskPolicy() {
        guard #available(macOS 15.4, *) else { return }
        #expect(ClipboardPrivacy.permitsManualRead(.default))
        #expect(ClipboardPrivacy.permitsManualRead(.alwaysAllow))
        #expect(ClipboardPrivacy.permitsManualRead(.ask))
        #expect(!ClipboardPrivacy.permitsManualRead(.alwaysDeny))
        #expect(!ClipboardHistory.permitsBackgroundRead(.ask))
        #expect(!ClipboardHistory.permitsBackgroundRead(.alwaysDeny))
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
