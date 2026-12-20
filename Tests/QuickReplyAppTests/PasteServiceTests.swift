import AppKit
import CombineSchedulers
import QuickReplyCore
import Testing

@testable import QuickReply

/// Locks down the clipboard → ⌘V → optional Return → restore sequence and the
/// permission gate, with a private pasteboard, recorded events and virtual time.
@MainActor
struct PasteServiceTests {
    private func makeHarness(
        access: Bool = true,
        onRequestAccess: @escaping () -> Bool = { false },
        write: @escaping (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) },
        captureBackup: @escaping (NSPasteboard) -> PasteboardBackup? = {
            PasteboardBackup.capture(from: $0)
        },
        restoreBackup: @escaping (PasteboardBackup, NSPasteboard) -> Bool = {
            $0.restore(to: $1)
        }
    ) -> (PasteService, NSPasteboard, KeyEventSpy, TestSchedulerOf<DispatchQueue>) {
        let pasteboard = NSPasteboard(
            name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
        let spy = KeyEventSpy()
        let scheduler = DispatchQueue.test
        let service = PasteService(
            pasteboard: pasteboard,
            checkAccess: { access },
            requestAccess: onRequestAccess,
            postKey: { key, flags in spy.record(key, flags) },
            write: write,
            captureBackup: captureBackup,
            restoreBackup: restoreBackup,
            scheduler: scheduler.eraseToAnyScheduler()
        )
        return (service, pasteboard, spy, scheduler)
    }

    @Test func fillWritesTextAndPostsCommandV() {
        let (service, pasteboard, spy, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)

        #expect(pasteboard.string(forType: .string) == "短语内容")
        #expect(spy.keys == [PasteService.commandVKeyCode])  // ⌘V
        #expect(spy.events.first?.flags == .maskCommand)

        scheduler.advance(by: .milliseconds(240))
        #expect(pasteboard.string(forType: .string) == "短语内容")
        scheduler.advance(by: .milliseconds(20))
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")
    }

    @Test func writeFailureWithoutRestoreKeepsTheOriginalClipboard() {
        let (service, pasteboard, spy, _) = makeHarness(write: { _, _ in false })
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        let didPaste = service.fill(
            "新内容", pressEnter: false, restoreClipboard: false, restoreDelay: 0.25)

        #expect(!didPaste)
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")
        #expect(spy.keys.isEmpty)
    }

    @Test func writeAndRollbackFailureReportsTheLostClipboard() {
        let (service, pasteboard, spy, _) = makeHarness(
            write: { _, _ in false },
            restoreBackup: { _, _ in false }
        )
        var rollbackFailed = false
        var pasteFailed = false
        service.onPasteRollbackFailed = { rollbackFailed = true }
        service.onPasteFailed = { pasteFailed = true }
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        let didPaste = service.fill(
            "新内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)

        #expect(!didPaste)
        #expect(rollbackFailed)
        #expect(!pasteFailed, "a failed rollback needs its own notice, not the fill-failure one")
        #expect(spy.keys.isEmpty)
    }

    /// A fill whose snapshot went stale while another app wrote the clipboard
    /// must abort instead of replacing the newer content.
    @Test func externalClipboardChangeAbortsTheFill() {
        let (service, pasteboard, spy, _) = makeHarness(
            captureBackup: { board in
                let backup = PasteboardBackup.capture(from: board)
                board.clearContents()
                board.setString("外部新内容", forType: .string)
                return backup
            }
        )
        var pasteFailed = false
        service.onPasteFailed = { pasteFailed = true }
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        let didPaste = service.fill(
            "新内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)

        #expect(!didPaste)
        #expect(pasteFailed)
        #expect(pasteboard.string(forType: .string) == "外部新内容")
        #expect(spy.keys.isEmpty)
    }

    @Test func oversizedClipboardIsNotClearedWhenWriteFails() {
        let (service, pasteboard, spy, _) = makeHarness(
            write: { _, _ in false },
            captureBackup: { _ in nil }
        )
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        let didPaste = service.fill(
            "新内容", pressEnter: false, restoreClipboard: false, restoreDelay: 0.25)

        #expect(!didPaste)
        #expect(spy.keys.isEmpty)
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")
    }

    @Test func emptyPrivacyMarkerDoesNotBlockFill() {
        let (service, pasteboard, spy, scheduler) = makeHarness()
        let item = NSPasteboardItem()
        item.setDataProvider(
            PrivacyMarkerDataProvider(),
            forTypes: [.string, PasteboardBackup.concealedType]
        )
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))

        var unavailable = false
        service.onClipboardUnavailable = { unavailable = true }
        let didPaste = service.fill(
            "新内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)

        #expect(didPaste)
        #expect(!unavailable)
        #expect(spy.keys == [PasteService.commandVKeyCode])
        scheduler.advance(by: .seconds(1))
        #expect(pasteboard.string(forType: .string) == "secret")
        #expect(pasteboard.types?.contains(PasteboardBackup.concealedType) == true)
    }

    @Test func oversizedClipboardBlocksFillInsteadOfLosingTheOriginal() {
        let (service, pasteboard, spy, scheduler) = makeHarness(captureBackup: { _ in nil })
        var unavailable = false
        service.onClipboardUnavailable = { unavailable = true }
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        let didPaste = service.fill(
            "新内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)

        #expect(!didPaste)
        #expect(unavailable)
        #expect(spy.keys.isEmpty)
        scheduler.advance(by: .seconds(1))
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")
    }

    /// The scheduled restore used to ignore the failure result, silently
    /// leaving the clipboard cleared after a successful paste.
    @Test func scheduledRestoreFailureNotifiesTheUser() {
        let (service, pasteboard, _, scheduler) = makeHarness(restoreBackup: { _, _ in false })
        var restoreFailed = false
        service.onClipboardRestoreFailed = { restoreFailed = true }
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)
        #expect(!restoreFailed)
        scheduler.advance(by: .seconds(1))
        #expect(restoreFailed)
    }

    @Test func externalClipboardChangeWinsOverScheduledRestore() {
        let (service, pasteboard, _, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)
        #expect(pasteboard.string(forType: .string) == "短语内容")

        // A screenshot copy replaces the phrase before the restore fires.
        let screenshot = Data("png-payload".utf8)
        let item = NSPasteboardItem()
        item.setData(screenshot, forType: .png)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        scheduler.advance(by: .seconds(1))

        // The screenshot survives; the stale backup is not restored over it.
        #expect(pasteboard.data(forType: .png) == screenshot)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    /// A second fill inside the first restore window must still bring back the
    /// user's clipboard, not the first phrase we wrote there.
    @Test func secondFillBeforeRestoreKeepsTheOriginalClipboard() {
        let (service, pasteboard, _, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语 A", pressEnter: false, restoreClipboard: true, restoreDelay: 0.5)
        scheduler.advance(by: .milliseconds(100))
        service.fill("短语 B", pressEnter: false, restoreClipboard: true, restoreDelay: 0.5)
        #expect(pasteboard.string(forType: .string) == "短语 B")

        // The first timer fires while the second restore is still pending and
        // must leave the clipboard alone.
        scheduler.advance(by: .milliseconds(410))
        #expect(pasteboard.string(forType: .string) == "短语 B")

        // The second timer restores the snapshot taken before either fill.
        scheduler.advance(by: .milliseconds(110))
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")
    }

    @Test func terminationFlushRestoresPendingClipboard() {
        let (service, pasteboard, _, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)
        #expect(service.restorePendingClipboardIfNeeded())
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")

        // The scheduled timer must not restore a second time or report an error.
        scheduler.advance(by: .seconds(1))
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")
    }

    @Test func terminationFlushKeepsClipboardChangedMeanwhile() {
        let (service, pasteboard, _, _) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("短语内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)
        pasteboard.clearContents()
        pasteboard.setString("截图内容", forType: .string)

        #expect(!service.restorePendingClipboardIfNeeded())
        #expect(pasteboard.string(forType: .string) == "截图内容")
    }

    @Test func fillWithEnterPostsReturnAfterCommandV() {
        let (service, pasteboard, spy, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始剪贴板", forType: .string)

        service.fill("内容", pressEnter: true, restoreClipboard: true, restoreDelay: 0.2)

        #expect(spy.keys == [PasteService.commandVKeyCode])
        scheduler.advance(by: .milliseconds(50))
        #expect(spy.keys == [PasteService.commandVKeyCode])
        scheduler.advance(by: .milliseconds(20))  // 0.06
        #expect(spy.keys == [PasteService.commandVKeyCode, 36])  // Return
        #expect(spy.events.last?.flags == [])

        scheduler.advance(by: .milliseconds(180))  // 0.25
        #expect(pasteboard.string(forType: .string) == "内容")
        scheduler.advance(by: .milliseconds(20))  // 0.26
        #expect(pasteboard.string(forType: .string) == "原始剪贴板")
    }

    @Test func fillWithoutRestoreLeavesTextInPlace() {
        let (service, pasteboard, spy, scheduler) = makeHarness()

        service.fill("内容", pressEnter: true, restoreClipboard: false, restoreDelay: 0.25)
        scheduler.advance(by: .seconds(10))

        #expect(pasteboard.string(forType: .string) == "内容")
        #expect(spy.keys == [PasteService.commandVKeyCode, 36])
    }

    @Test func restoreDelayHasMinimum() {
        let (service, pasteboard, _, scheduler) = makeHarness()
        pasteboard.clearContents()
        pasteboard.setString("原始", forType: .string)

        service.fill("内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.01)

        scheduler.advance(by: .milliseconds(140))
        #expect(pasteboard.string(forType: .string) == "内容")
        scheduler.advance(by: .milliseconds(20))  // clamped to 0.15
        #expect(pasteboard.string(forType: .string) == "原始")
    }

    @Test func reportsOwnWriteChangeCountsForHistory() {
        let (service, pasteboard, _, scheduler) = makeHarness()
        var counts: [Int] = []
        service.onPasteboardWrite = { counts.append($0) }
        pasteboard.clearContents()
        pasteboard.setString("原始", forType: .string)

        service.fill("新内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)
        #expect(counts == [pasteboard.changeCount])

        scheduler.advance(by: .seconds(1))
        #expect(counts.count == 2)
        #expect(counts.last == pasteboard.changeCount)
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

        service.fill("新内容", pressEnter: false, restoreClipboard: true, restoreDelay: 0.25)
        scheduler.advance(by: .seconds(10))

        #expect(requested)
        #expect(blocked)
        #expect(service.hasPostEventAccess == false)
        #expect(pasteboard.string(forType: .string) == "原始")
        #expect(spy.events.isEmpty)
    }

    /// The preflight can lag behind the grant; a granted request must paste.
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

    @Test func blockedFillReportsFailure() {
        let (service, _, spy, _) = makeHarness(access: false) { false }
        service.onPasteBlocked = {}

        let didPaste = service.fill(
            "不会填入", pressEnter: false, restoreClipboard: false, restoreDelay: 0.25)

        #expect(!didPaste)
        #expect(spy.keys.isEmpty)
    }

    @Test func grantedRequestAfterDeniedPreflightStillFills() {
        let (service, pasteboard, spy, _) = makeHarness(access: false) { true }
        var blocked = false
        service.onPasteBlocked = { blocked = true }
        pasteboard.clearContents()

        service.fill("新内容", pressEnter: false, restoreClipboard: false, restoreDelay: 0.25)

        #expect(!blocked)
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
            pressEnter: false,
            restoreClipboard: false,
            restoreDelay: 0.25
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
            pressEnter: false,
            restoreClipboard: false,
            restoreDelay: 0.25
        )

        #expect(pasteboard.string(forType: .string) == nil)
        #expect(pasteboard.data(forType: .rtf) == rtf)
    }

    @Test func imageOnlyPhraseOmitsEmptyPlainText() {
        let (service, pasteboard, _, _) = makeHarness()

        service.fill(
            "",
            imageData: Data("tiff".utf8),
            pressEnter: false,
            restoreClipboard: false,
            restoreDelay: 0.25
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
            pressEnter: false,
            restoreClipboard: false,
            restoreDelay: 0.25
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
