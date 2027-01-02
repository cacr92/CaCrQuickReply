import AppKit
import Carbon.HIToolbox
import CombineSchedulers
import QuickReplyCore
import Testing

@testable import QuickReply

/// Locks down the direct clipboard replacement → ⌘V → optional Return sequence
/// and the permission gate, with a private pasteboard, recorded events and
/// virtual time. The old clipboard is cleared instead of backed up.
@MainActor
struct PasteServiceTests {
    private let pasteboards = TestPasteboards()

    @Test(arguments: ["write", "race", "empty", "image"])
    func copyWithoutPasteOnlyIgnoresItsOwnCompletedWrite(scenario: String) throws {
        let board = pasteboards.make()
        let image = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let original = board.changeCount
        let paste = PasteService(
            pasteboard: board,
            checkAccess: {
                Issue.record("Copy requested access")
                return false
            },
            requestAccess: {
                Issue.record("Copy requested access")
                return false
            },
            postKey: { _, _ in
                Issue.record("Unexpected key")
                return false
            },
            write: { board, items in
                if scenario == "race" {
                    board.clearContents()
                    return board.setString("后来复制", forType: .string)
                }
                return scenario == "image" && board.writeObjects(items)
            })
        var ignored: [Int] = []
        paste.onPasteboardWrite = { ignored.append($0) }
        let copied = paste.copy("", imageData: scenario == "empty" ? nil : image)
        #expect(copied == (scenario == "image"))
        #expect(ignored == (copied ? [board.changeCount] : []))
        if scenario == "race" { #expect(board.string(forType: .string) == "后来复制") }
        if scenario == "empty" { #expect(board.changeCount == original) }
        if scenario == "image" {
            #expect(board.data(forType: .png) == image)
            #expect(board.string(forType: .string) == nil)
        }
    }

    @Test(arguments: ["legacy", "legacyDenied", "targetOnly", "otherOnly", "missing", "all", "empty"])
    func targetAccessIsScopedAndUnknownApplicationsRequireAnAllAppsGrant(_ scenario: String) {
        let legacy = scenario.hasPrefix("legacy")
        let id = scenario == "empty" ? " " : (["missing", "all"].contains(scenario) ? nil : "test.receiver")
        var queries: [String] = []
        let value = TargetAccess.evaluate(
            perApplication: !legacy, bundleID: id,
            general: {
                queries.append("general")
                return scenario != "legacyDenied" && scenario != "targetOnly"
            },
            target: { bundle in
                queries.append(bundle ?? "all")
                return scenario == "targetOnly" || scenario == "all"
            })
        let expected: TargetAccess =
            ["legacy", "targetOnly", "all"].contains(scenario)
            ? .granted : (["empty", "missing"].contains(scenario) ? .unknown : .notGranted)
        #expect(value == expected)
        #expect(queries == [legacy ? "general" : (id == "test.receiver" ? "test.receiver" : "all")])
    }

    @Test func targetAccessCanChangeWithoutChangingProcessOrApplication() {
        var allowed = true
        func access() -> TargetAccess {
            TargetAccess.evaluate(
                perApplication: true, bundleID: "test.receiver", general: { true }, target: { _ in allowed })
        }
        #expect(access() == .granted)
        allowed = false
        #expect(access() == .notGranted)
        #expect(TargetAccess.current(in: -1) == .unknown)
    }

    @Test func targetChecksNeverIncludeAnAuthorizationRequest() {
        guard #available(macOS 27.3, *) else { return }
        let target = kAXTrustedCheckOptionTargetBundleIdentifier as String
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        for id: String? in ["test.editor", nil] {
            let options = TargetAccess.options(for: id)
            #expect(options.count == 2)
            #expect(options[prompt] as? Bool == false)
            #expect(options[target] as? String == (id ?? kAXTrustedCheckTargetAllApplications as String))
        }
    }

    @Test func onlyAnAuthorizedTargetMayBeQueriedAndTheActualReadCanStillFail() {
        var checks: [pid_t] = []
        var queries: [pid_t] = []
        func read(_ pid: pid_t?, access: TargetAccess, value: String? = "焦点") -> String? {
            TargetAccess.read(
                in: pid,
                checking: { pid in
                    checks.append(pid)
                    return access
                },
                query: { pid in
                    queries.append(pid)
                    return value
                })
        }
        #expect(read(nil, access: .granted) == nil)
        #expect(read(0, access: .granted) == nil)
        #expect(read(23, access: .notGranted) == nil)
        #expect(read(45, access: .unknown) == nil)
        #expect(queries.isEmpty)
        #expect(read(45, access: .granted, value: nil) == nil)
        #expect(read(23, access: .granted) == "焦点")
        #expect(read(23, access: .notGranted) == nil)
        #expect(checks == [23, 45, 45, 23, 23])
        #expect(queries == [45, 23])
    }

    @Test func pasteGuidanceDistinguishesFailedReturnFromFailedPaste() {
        let report = FillReport(target: nil, focus: .unknown, outcome: .copied)
        var details = PermissionDiagnostics(report: report, doubleTapEnabled: true)
        #expect(details.targetDescription == "无法识别目标应用")
        #expect(details.monitorDescription == "全局监听未启动")
        details.monitorRunning = true
        #expect(details.monitorDescription == "已安装全局监听")
        #expect(PasteService.Failure.clipboard.title == "填入失败")
        #expect(PasteService.Failure.pasteKey.rawValue.contains("⌘V"))
        #expect(PasteService.Failure.returnKey.title == "未能自动按回车")
        #expect(PasteService.Failure.returnKey.rawValue.contains("先检查输入框"))
    }

    private func makeHarness(
        access: Bool = true,
        onRequestAccess: @escaping () -> Bool = { false },
        write: @escaping (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) -> (PasteService, NSPasteboard, KeyEventSpy, TestSchedulerOf<DispatchQueue>) {
        let pasteboard = pasteboards.make()
        let spy = KeyEventSpy()
        let scheduler = DispatchQueue.test
        let service = PasteService(
            pasteboard: pasteboard,
            checkAccess: { access },
            requestAccess: onRequestAccess,
            postKey: { key, flags in spy.record(key, flags) },
            write: write,
            scheduler: scheduler.eraseToAnyScheduler()
        )
        return (service, pasteboard, spy, scheduler)
    }

    @Test(arguments: [0, 1, 2, 3])
    func verifiedReturnRequiresEveryFocusObservation(_ missing: Int) {
        let (paste, _, spy, clock) = makeHarness()
        let field = NSObject()
        var observation = 0
        paste.focusedElement = { _ in
            observation += 1
            return missing == observation ? nil : field
        }
        #expect(paste.fill("测试", pressEnter: true, requireVerifiedFocus: true, targetPID: 101, expectedFocus: field))
        clock.advance(by: .milliseconds(60))
        #expect(spy.keys == (missing == 0 ? [PasteService.commandVKeyCode, 36] : [PasteService.commandVKeyCode]))
    }

    @Test func isolatedPasteTargetConsumesOnlyPasteAndRequestedReturn() throws {
        _ = NSApplication.shared
        let board = pasteboards.make()

        let target = UITestPasteTarget(board: board)
        defer { target.close() }
        let time = DispatchQueue.test
        let service = PasteService(
            pasteboard: board, checkAccess: { true },
            postKey: { key, flags in target.receive(key, flags: flags) },
            scheduler: time.eraseToAnyScheduler())
        #expect(!target.isVisible)
        #expect(!target.canBecomeKey && !target.canBecomeMain && target.ignoresMouseEvents)
        #expect(!target.receive(PasteService.commandVKeyCode, flags: []))
        #expect(!target.receive(36, flags: .maskCommand))
        #expect(service.fill("您好，Reply！\n第二行", pressEnter: true))
        #expect(target.field.string == "您好，Reply！\n第二行")
        time.advance(by: .milliseconds(60))
        #expect(target.field.string == "您好，Reply！\n第二行\n")
        #expect(board.string(forType: .string) == "您好，Reply！\n第二行")
        target.makeFirstResponder(nil)
        #expect(!target.receive(PasteService.commandVKeyCode, flags: .maskCommand))
    }

    @Test func fillClearsOldClipboardWritesTextAndPostsCommandV() {
        let (service, pasteboard, spy, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语内容", pressEnter: false)

        #expect(pasteboard.string(forType: .string) == "短语内容")
        #expect(spy.keys == [PasteService.commandVKeyCode])  // ⌘V
        #expect(spy.events.first?.flags == .maskCommand)

        // The old clipboard is gone for good; there is no scheduled restore.
        scheduler.advance(by: .seconds(1))
        #expect(pasteboard.string(forType: .string) == "短语内容")
    }

    @Test func writeFailureReportsFailureAfterClearingTheOldClipboard() {
        let (service, pasteboard, spy, _) = makeHarness(write: { _, _ in false })
        var pasteFailed = false
        service.onPasteFailed = { pasteFailed = $0 == .clipboard }
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        let didPaste = service.fill("新内容", pressEnter: false)

        #expect(!didPaste)
        #expect(pasteFailed)
        #expect(service.lastAttempt?.outcome == .writeFailed)
        #expect(pasteboard.string(forType: .string) == nil, "filling clears first without a backup")
        #expect(spy.keys.isEmpty)
    }

    /// A clipboard too large or unreadable to snapshot used to abort every fill;
    /// clearing it directly must let the fill proceed.
    @Test func unreadableClipboardDoesNotBlockFill() {
        let (service, pasteboard, spy, _) = makeHarness(write: { board, items in
            #expect(board.types?.isEmpty ?? true)
            return board.writeObjects(items)
        })
        let item = NSPasteboardItem()
        item.setDataProvider(
            UnreadableDataProvider(),
            forTypes: [NSPasteboard.PasteboardType("com.cacr92.test.unreadable")]
        )
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))

        let didPaste = service.fill("新内容", pressEnter: false)

        #expect(didPaste)
        #expect(pasteboard.string(forType: .string) == "新内容")
        #expect(spy.keys == [PasteService.commandVKeyCode])
    }

    @Test func privacyMarkedClipboardIsReplacedByFill() {
        let (service, pasteboard, spy, scheduler) = makeHarness()
        let item = NSPasteboardItem()
        item.setDataProvider(
            PrivacyMarkerDataProvider(),
            forTypes: [.string, PasteboardMarkers.concealedType]
        )
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))

        let didPaste = service.fill("新内容", pressEnter: false)

        #expect(didPaste)
        #expect(spy.keys == [PasteService.commandVKeyCode])
        scheduler.advance(by: .seconds(1))
        #expect(pasteboard.string(forType: .string) == "新内容")
        #expect(pasteboard.types?.contains(PasteboardMarkers.concealedType) != true)
    }

    @Test func clipboardTemplateStringReadsTheLivePasteboard() {
        let (service, pasteboard, _, _) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("用户复制的内容", forType: .string)
        #expect(service.clipboardTemplate?.text == "用户复制的内容")

        service.fill("新短语", pressEnter: false)
        #expect(service.clipboardTemplate?.text == "新短语")
    }

    @Test func emptyPayloadSkipsPermissionCheck() {
        let board = pasteboards.make()

        let service = PasteService(
            pasteboard: board,
            checkAccess: {
                Issue.record("Unexpected permission check")
                return false
            },
            requestAccess: { false },
            postKey: { _, _ in
                Issue.record("Unexpected key")
                return false
            })
        #expect(!service.fill("", rtfData: Data(), imageData: Data(), pressEnter: true))
    }

    @Test func consecutiveFillsReplaceClipboardWithLatestPhrase() {
        let (service, pasteboard, _, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语 A", pressEnter: false)
        service.fill("短语 B", pressEnter: false)
        #expect(pasteboard.string(forType: .string) == "短语 B")

        scheduler.advance(by: .seconds(1))
        #expect(pasteboard.string(forType: .string) == "短语 B")
    }

    @Test func ownershipVersionSurvivesNormalWrite() {
        let board = pasteboards.make()

        let item = NSPasteboardItem()
        item.setString("短语", forType: .string)
        let claimed = board.clearContents()
        #expect(board.writeObjects([item]))
        #expect(board.changeCount == claimed)
    }

    @Test(arguments: [true, false])
    func copyDuringPasteWritePreventsPasteAndReturn(duringWrite: Bool) {
        let (service, board, spy, scheduler) = makeHarness(write: { board, items in
            let success = board.writeObjects(items)
            if duringWrite {
                board.clearContents()
                board.setString("外部复制", forType: .string)
            }
            return success
        })

        var ignored: Int?
        service.onPasteboardWrite = { version in
            ignored = version
            if !duringWrite {
                board.clearContents()
                board.setString("外部复制", forType: .string)
            }
        }
        #expect(!service.fill("内容", pressEnter: true))
        scheduler.advance(by: .seconds(1))
        #expect(spy.keys.isEmpty)
        #expect(ignored != board.changeCount)
        #expect(board.string(forType: .string) == "外部复制")
        #expect(service.lastAttempt?.outcome == .clipboardChanged)
    }

    @Test(arguments: ["same", "firstUnavailable", "secondUnavailable", "focusChanged", "copy", "target", "ordinary"])
    func checksFocusOnlyForRequestedReturns(_ scenario: String) {
        let (service, board, spy, scheduler) = makeHarness()
        let first = NSObject()
        var current = true
        var reads = 0
        service.focusedElement = { pid in
            #expect(pid == 42)
            reads += 1
            if reads == 1 { return scenario == "firstUnavailable" ? nil : first }
            switch scenario {
            case "secondUnavailable": return nil
            case "focusChanged": return NSObject()
            case "copy": board.clearContents()
            case "target": current = false
            default: break
            }
            return first
        }
        #expect(service.fill("内容", pressEnter: scenario != "ordinary", targetPID: 42, targetIsCurrent: { current }))
        scheduler.advance(by: .milliseconds(60))
        #expect(reads == (scenario == "ordinary" ? 0 : (scenario == "firstUnavailable" ? 1 : 2)))
        let submit = ["same", "firstUnavailable", "secondUnavailable"].contains(scenario)
        #expect(spy.keys == (submit ? [PasteService.commandVKeyCode, 36] : [PasteService.commandVKeyCode]))
    }

    @Test func newerCopyDuringPreWriteCheckIsPreserved() {
        let (service, board, spy, scheduler) = makeHarness()
        let expected = NSObject()
        service.focusedElement = { _ in
            board.clearContents()
            board.setString("新的复制", forType: .string)
            return expected
        }
        #expect(!service.fill("正文", pressEnter: true, targetPID: 42, expectedFocus: expected))
        scheduler.advance(by: .seconds(1))
        #expect(board.string(forType: .string) == "新的复制")
        #expect(spy.keys.isEmpty)
    }

    @Test func focusLookupCannotPasteAfterANewerCopy() {
        #expect(PasteService.currentFocus(in: 0) == nil)
        let (service, board, spy, scheduler) = makeHarness()
        service.focusedElement = { _ in
            board.clearContents()
            board.setString("新复制的内容", forType: .string)
            return NSObject()
        }
        #expect(!service.fill("待填入", pressEnter: true, targetPID: 42))
        scheduler.advance(by: .milliseconds(60))
        #expect(spy.keys.isEmpty)
        #expect(board.string(forType: .string) == "新复制的内容")
    }

    @Test func externalCopyCancelsReturn() {
        let (service, board, spy, scheduler) = makeHarness()
        #expect(service.fill("正文", pressEnter: true))
        board.clearContents()
        board.setString("新的复制", forType: .string)
        scheduler.advance(by: .milliseconds(60))
        #expect(spy.keys == [PasteService.commandVKeyCode])
        #expect(board.string(forType: .string) == "新的复制")
    }

    @Test(arguments: [true, false]) func incompleteKeyPairsAreNeverPosted(missingDown: Bool) {
        var posts = 0
        let success = PasteService.postKeyToSystem(
            PasteService.commandVKeyCode, .maskCommand,
            make: { _, _, isDown in isDown == missingDown ? nil : CGEvent(source: nil) },
            post: { _ in posts += 1 })
        #expect(!success)
        #expect(posts == 0)
    }

    @Test func completeKeyPairsCarryFlagsInOrder() {
        var events: [CGEvent] = []
        let success = PasteService.postKeyToSystem(
            PasteService.commandVKeyCode, .maskCommand, post: { events.append($0) })
        #expect(success)
        #expect(events.map(\.type) == [.keyDown, .keyUp])
        #expect(events.allSatisfy { $0.flags == .maskCommand })
    }

    @Test func failedReturnReportsFailureWithoutRetryingThePaste() {
        let (service, board, spy, scheduler) = makeHarness()
        var failed = false
        service.onPasteFailed = { failed = $0 == .returnKey }
        spy.failingKey = 36
        #expect(service.fill("正常粘贴", pressEnter: true))
        scheduler.advance(by: .seconds(1))
        #expect(spy.keys == [PasteService.commandVKeyCode])
        #expect(board.string(forType: .string) == "正常粘贴")
        #expect(failed)
    }

    @Test func fillWithEnterPostsReturnAfterCommandV() {
        let (service, pasteboard, spy, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("内容", pressEnter: true)

        #expect(spy.keys == [PasteService.commandVKeyCode])
        scheduler.advance(by: .milliseconds(50))
        #expect(spy.keys == [PasteService.commandVKeyCode])
        scheduler.advance(by: .milliseconds(20))  // 0.06
        #expect(spy.keys == [PasteService.commandVKeyCode, 36])  // Return
        #expect(spy.events.last?.flags == [])

        scheduler.advance(by: .seconds(1))
        #expect(pasteboard.string(forType: .string) == "内容")
    }

    @Test func reportsOwnWriteChangeCountsForHistory() {
        let (service, pasteboard, _, scheduler) = makeHarness()
        var counts: [Int] = []
        service.onPasteboardWrite = { counts.append($0) }
        pasteboard.clearContents()
        pasteboard.setString("原始", forType: .string)

        service.fill("新内容", pressEnter: false)
        #expect(counts == [pasteboard.changeCount])

        scheduler.advance(by: .seconds(1))
        #expect(counts.count == 1, "no restore write should follow")
    }

    @Test func blockedAccessRequestsPermissionWithoutTouchingPasteboard() {
        var requested = false
        var blocked = false
        let (service, pasteboard, spy, scheduler) = makeHarness(access: false) {
            requested = true
            return false
        }
        service.onPasteBlocked = { blocked = true }
        pasteboard.clearContents()
        pasteboard.setString("原始", forType: .string)

        service.fill("新内容", pressEnter: false)
        scheduler.advance(by: .seconds(10))

        #expect(requested)
        #expect(blocked)
        #expect(service.hasPostEventAccess == false)
        #expect(pasteboard.string(forType: .string) == "原始")
        #expect(spy.events.isEmpty)
    }

    @Test(arguments: [("ABC", 9), ("Dvorak", 47), ("DVORAK-QWERTYCMD", 9)])
    func pasteUsesCommandLayout(id: String, expected: Int) throws {
        // Read installed layout data without selecting an input source or posting events.
        let filter = [kTISPropertyInputSourceID: "com.apple.keylayout.\(id)"] as CFDictionary
        let layouts = TISCreateInputSourceList(filter, true).takeRetainedValue() as NSArray
        let source = try #require((layouts as? [TISInputSource])?.first)
        #expect(PasteService.keyCode(for: "v", source: source) == CGKeyCode(expected))
    }

    @Test func pasteKeyCodeComesFromTheActiveKeyboardLayout() {
        let code = PasteService.keyCode(for: "v")
        #expect(code != nil)
        #expect((code ?? 128) < 128)
    }

    @Test func accessibilityStatusUsesTheAuthoritativeRequest() {
        var requested = false
        #expect(
            AccessibilityPermission.ensure(
                hasAccess: { false },
                requestAccess: {
                    requested = true
                    return true
                }
            ))
        #expect(requested)

        requested = false
        #expect(
            AccessibilityPermission.ensure(
                hasAccess: { true },
                requestAccess: {
                    requested = true
                    return false
                }
            ))
        #expect(!requested)
    }

    @Test func accessibilityPermissionReusesOneSettingsEntry() throws {
        let url = try #require(AccessibilityPermission.settingsURL)
        #expect(url.scheme == "x-apple.systempreferences")
        #expect(url.query == "Privacy_Accessibility")
    }

    @Test func accessibilityRequestStaysSilentInUITestMode() {
        // The pinned answer drives the UI; no real TCC dialog may be raised.
        #expect(
            !AccessibilityPermission.requestIfNeeded(
                environment: ["QUICKREPLY_SUPPORT_DIR": "/tmp/x"]))
        #expect(
            AccessibilityPermission.hasAccess(
                environment: [
                    "QUICKREPLY_SUPPORT_DIR": "/tmp/x", "QUICKREPLY_UITEST_ACCESSIBILITY": "granted",
                ]))
        #expect(
            !AccessibilityPermission.hasAccess(
                environment: [
                    "QUICKREPLY_SUPPORT_DIR": "/tmp/x", "QUICKREPLY_UITEST_ACCESSIBILITY": "denied",
                ]))
    }

    @Test(arguments: [true, false])
    func permissionPromptCanLoseItsTargetBeforeAnyCopy(_ allowed: Bool) {
        var sameTarget = true
        let (service, pasteboard, spy, _) = makeHarness(access: false) {
            sameTarget = false
            return allowed
        }
        service.onPasteBlocked = { Issue.record("Do not bring up a guide in a different app") }
        let version = pasteboard.changeCount
        #expect(!service.fill("未发送", pressEnter: true, targetPID: 123, targetIsCurrent: { sameTarget }))
        #expect(service.lastAttempt?.outcome == .cancelled)
        #expect(pasteboard.changeCount == version && spy.keys.isEmpty)
    }

    @Test func blockedFillReportsFailure() {
        let (service, _, spy, _) = makeHarness(access: false) { false }
        service.onPasteBlocked = {}

        let didPaste = service.fill("不会填入", pressEnter: false)

        #expect(!didPaste)
        #expect(spy.keys.isEmpty)
    }

    @Test func grantedRequestAfterDeniedPreflightStillFills() {
        let (service, pasteboard, spy, _) = makeHarness(access: false) { true }
        var blocked = false
        service.onPasteBlocked = { blocked = true }
        pasteboard.clearContents()

        service.fill("新内容", pressEnter: false)

        #expect(!blocked)
        #expect(service.lastAttempt?.outcome == .sent)
        #expect(pasteboard.string(forType: .string) == "新内容")
        #expect(spy.keys == [PasteService.commandVKeyCode])
    }

    @Test func fillWritesRichTextAndImagePayloads() {
        let (service, pasteboard, spy, _) = makeHarness()
        let rtf = Data("rtf-payload".utf8)
        let tiff = Data("tiff-payload".utf8)

        service.fill(
            "格式文本",
            rtfData: rtf,
            imageData: tiff,
            pressEnter: false
        )

        #expect(pasteboard.string(forType: .string) == "格式文本")
        #expect(pasteboard.data(forType: .rtf) == rtf)
        #expect(pasteboard.data(forType: .tiff) == tiff)
        #expect(spy.keys == [PasteService.commandVKeyCode])
    }

    @Test func richTextOnlyPhraseOmitsEmptyPlainText() {
        let (service, pasteboard, _, _) = makeHarness()
        let rtf = Data("rtf-payload".utf8)

        service.fill(
            "",
            rtfData: rtf,
            pressEnter: false
        )

        #expect(pasteboard.string(forType: .string) == nil)
        #expect(pasteboard.data(forType: .rtf) == rtf)
    }

    @Test func imageOnlyPhraseOmitsEmptyPlainText() {
        let (service, pasteboard, _, _) = makeHarness()

        service.fill(
            "",
            imageData: Data("tiff".utf8),
            pressEnter: false
        )

        #expect(pasteboard.string(forType: .string) == nil)
        #expect(pasteboard.data(forType: .tiff) == Data("tiff".utf8))
    }

    @Test func imagePasteboardTypeFollowsPayloadSignature() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        #expect(PasteService.imagePasteboardType(for: png) == .png)
        #expect(PasteService.imagePasteboardType(for: Data("tiff".utf8)) == .tiff)
    }

    @Test func pngImagePayloadUsesPNGPasteboardType() {
        let (service, pasteboard, _, _) = makeHarness()
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])

        service.fill(
            "",
            imageData: png,
            pressEnter: false
        )

        #expect(pasteboard.data(forType: .png) == png)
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

private final class UnreadableDataProvider: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
    ) {
        Issue.record("A normal fill must not request the previous clipboard's data")
    }
}
