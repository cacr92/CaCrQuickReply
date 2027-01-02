import AppKit
import CombineSchedulers
import QuickReplyCore
import SwiftUI
import Testing

@testable import QuickReply

/// Locks down resource ownership: every object that owns a timer, event
/// monitor, notification observer, Combine subscription or status item must
/// deallocate when released (i.e. no retain cycles and no system-side keeps).
@MainActor
struct MemoryTests {
    private let pasteboards = TestPasteboards()

    @Test func scheduledClipboardResumeDoesNotRetainSettings() {
        let scheduler = DispatchQueue.test
        weak var released: SettingsStore?
        do {
            let settings = SettingsStore(
                defaults: TestSupport.makeDefaults(), scheduler: scheduler.eraseToAnyScheduler())
            settings.performClipboardCommand(.oneHour)
            released = settings
        }
        #expect(released == nil)
        scheduler.advance(by: .seconds(3600))
    }

    @Test func formModelReleasesClipboardProviderAndIgnoresHiddenValues() throws {
        weak var released: TemplateFormViewModel?
        weak var releasedAction: FormFieldButton.FieldAction?
        let button = FormFieldButton.exclusion(for: "内容", excluded: ["内容"])
        var reads = 0
        let form = try TemplateEngine.Form("{#表单}{#可选:附言}{内容}{clipboard}{#结束}")
        do {
            let model = TemplateFormViewModel(
                form: form, previous: ["内容": "历史"], excluded: ["内容"],
                readClipboard: {
                    reads += 1
                    return .init(text: "剪", markers: [PasteboardMarkers.concealedType], version: 17)
                })
            released = model
            #expect(model.state.text.isEmpty && reads == 0)
            model.update("不应写入", for: "内容")
            model.update("是", for: "附言")
            #expect(model.state.text == "剪")
            model.update("新", for: "内容")
            #expect(model.state.text == "新剪")
            #expect(model.activeInput?.version == 17)
            let action = FormFieldButton(name: "内容", model: model).makeCoordinator()
            releasedAction = action
            action.model = model
            action.name = "内容"
            button.target = action
            button.action = #selector(FormFieldButton.FieldAction.changed(_:))
            #expect(button.state == .on && button.accessibilityLabel() == "内容 不记忆")
            button.state = .off
            action.changed(button)
            #expect(model.submittedExclusions.isEmpty)
            button.state = .on
            action.changed(button)
            #expect(model.submittedExclusions == ["内容"])
            button.state = .off
            action.changed(button)
            model.update("否", for: "附言")
            button.state = .on
            action.changed(button)
            #expect(!model.excluded.contains("内容"))
            #expect(model.submittedExclusions == ["内容"])
            #expect(model.activeInput == nil && reads == 1)
            #expect(TemplateFormViewModel.feedback(model.state) != nil)
        }
        #expect(released == nil && releasedAction == nil && button.target == nil)
    }

    @Test func windowDiscoveryDoesNotRetainCompletedQueries() async throws {
        final class Probe: Sendable { let value = 42 }
        weak var released: WindowDiscovery?
        weak var captured: Probe?
        do {
            let discovery = WindowDiscovery()
            let probe = Probe()
            released = discovery
            captured = probe
            let value = try await discovery.perform(.capture) { probe.value }
            #expect(value == 42)
        }
        #expect(released == nil)
        #expect(captured == nil)
    }

    @Test func privatePasteboardsAreDistinctAndReleasedWithTheirOwner() throws {
        weak var owner: TestPasteboards?
        let name: NSPasteboard.Name
        do {
            let fixture = TestPasteboards()
            owner = fixture
            let first = fixture.make()
            let second = fixture.make()
            name = first.name
            #expect(name != second.name)
            try #require(first.setString("仅本用例", forType: .string))
            #expect(first.string(forType: .string) == "仅本用例")
            #expect(second.string(forType: .string) == nil)
        }
        #expect(owner == nil)
        let reopened = NSPasteboard(name: name)
        defer { reopened.releaseGlobally() }
        #expect(reopened.string(forType: .string) == nil)
    }

    @Test func peekViewModelDeallocates() throws {
        let store = try TestSupport.makeStore()
        let history = pasteboards.makeHistory()
        weak var weakViewModel: PeekViewModel?
        do {
            let viewModel = PeekViewModel(store: store, history: history, settings: TestSupport.makeSettings())
            viewModel.onFill = { _, _ in }
            weakViewModel = viewModel
        }
        #expect(weakViewModel == nil)
    }

    @Test func managerViewModelDeallocates() throws {
        let store = try TestSupport.makeStore()
        let settings = TestSupport.makeSettings()
        weak var weakViewModel: ManagerViewModel?
        do {
            let viewModel = ManagerViewModel(store: store, settings: settings)
            weakViewModel = viewModel
        }
        #expect(weakViewModel == nil)
    }

    @Test func phraseStoreDeallocatesAndCancelsPendingSave() throws {
        weak var weakStore: PhraseStore?
        do {
            let store = try TestSupport.makeStore()
            store.scheduleSave()
            weakStore = store
        }
        #expect(weakStore == nil)
    }

    @Test func singleInstanceLockDeallocatesAndReleasesLock() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickreply-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }

        weak var weakLock: SingleInstanceLock?
        do {
            guard case .acquired(let lock) = SingleInstanceLock.acquire(at: url) else {
                Issue.record("expected to acquire an unused lock file")
                return
            }
            weakLock = lock
        }
        #expect(weakLock == nil)

        // deinit must release the kernel lock, not just close the object.
        guard case .acquired(let reacquired) = SingleInstanceLock.acquire(at: url) else {
            Issue.record("deinit must release the file lock")
            return
        }
        reacquired.release()
    }

    @Test func clipboardHistoryDeallocatesAndStopsTimer() {
        let pasteboard = pasteboards.make()
        weak var weakHistory: ClipboardHistory?
        do {
            let history = ClipboardHistory(pasteboard: pasteboard)
            history.start()
            weakHistory = history
        }
        #expect(weakHistory == nil)
    }

    @Test func panelControllerDeallocatesAndRemovesEventMonitor() {
        _ = NSApplication.shared
        weak var weakController: PanelController?
        do {
            let controller = PanelController(
                contentSize: NSSize(width: 10, height: 10), rootView: EmptyView(),
                presentation: TestSupport.offscreenPresentation())
            controller.onEnter = {}
            weakController = controller
        }
        #expect(weakController == nil)
    }

    @Test func statusBarControllerDeallocatesWithoutInstallingAnItem() {
        _ = NSApplication.shared
        let button = NSButton()
        weak var weakController: StatusBarController?
        do {
            let controller = StatusBarController()
            controller.configureButton(button)
            controller.onToggle = {}
            weakController = controller
        }
        #expect(weakController == nil)
        #expect(button.target == nil)
    }

    @Test func doubleTapModifierMonitorDeallocatesAndRemovesEventMonitors() {
        _ = NSApplication.shared
        weak var weakMonitor: DoubleTapModifierMonitor?
        do {
            let monitor = DoubleTapModifierMonitor()
            monitor.readModifierFlags = { [] }
            monitor.installGlobal = TestSupport.installLocalKeyMonitor
            monitor.onDoubleTap = { _ in }
            monitor.start()
            weakMonitor = monitor
        }
        #expect(weakMonitor == nil)
    }

    @Test func isolatedReceiverIsReleasedWithItsPasteService() {
        _ = NSApplication.shared
        let board = pasteboards.make()

        weak var released: UITestPasteTarget?
        autoreleasepool {
            let target = UITestPasteTarget(board: board)
            released = target
            let service = PasteService(pasteboard: board, postKey: { key, flags in target.receive(key, flags: flags) })
            withExtendedLifetime(service) { target.close() }
        }
        #expect(released == nil)
    }

    @Test func pasteServiceDeallocates() {
        weak var weakService: PasteService?
        do {
            let service = pasteboards.makePasteService()
            service.onPasteBlocked = {}
            service.onPasteboardWrite = { _ in }
            weakService = service
        }
        #expect(weakService == nil)
    }

    @Test func screenshotReplyReleasesDraftOnReplacementAndDismissal() {
        weak var model: ScreenshotReplyModel?
        weak var editor: TemplateFormViewModel?
        weak var second: TemplateFormViewModel?
        do {
            let draft = ScreenshotReplyModel(text: "临时文字", phrases: [], date: Date())
            model = draft
            editor = draft.editor
            #expect(editor != nil)
            draft.choose(nil)
            #expect(editor == nil)
            second = draft.editor
            #expect(second != nil)
        }
        #expect(model == nil && second == nil)
    }

    @Test func coordinatorDeallocates() throws {
        _ = NSApplication.shared
        let store = try TestSupport.makeStore()
        let settings = TestSupport.makeSettings()
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)

        var reply: ((String, Int) -> Void)?
        var preview: (() -> PeekPreviewPlacement)?
        var copy: ((PeekEntry) -> Bool)?
        var plain: ((Phrase) -> Void)?
        weak var weakCoordinator: Coordinator?
        do {
            let coordinator = Coordinator(
                store: store, settings: settings, history: history, paste: pasteboards.makePasteService(),
                presentation: TestSupport.offscreenPresentation())
            coordinator.frontmostPID = { 101 }
            coordinator.wireFlows()
            coordinator.handleReopen()
            #expect(coordinator.peekVM.onFill != nil)
            preview = coordinator.peekVM.previewPlacement
            copy = coordinator.peekVM.onCopy
            plain = coordinator.peekVM.onPlainFill
            reply = coordinator.prepareScreenshotReply()
            weakCoordinator = coordinator
        }
        #expect(weakCoordinator == nil)
        #expect(preview?() == .inline)
        #expect(copy?(.clipboard("迟到")) == false)
        plain?(Phrase(content: "迟到"))
        reply?("迟到", 0)
    }

    @Test func screenshotCoordinatorDeallocates() {
        _ = NSApplication.shared
        weak var weakCoordinator: ScreenshotCoordinator?
        do {
            // Hold it through the scope: assigning a temporary straight to the
            // weak var deallocates it immediately and can never fail.
            let coordinator = ScreenshotCoordinator(settings: TestSupport.makeSettings())
            coordinator.onPermissionDenied = {}
            weakCoordinator = coordinator
        }
        #expect(weakCoordinator == nil)
    }

    @Test func extractingOverlayIsReleasedDuringCancellation() throws {
        _ = NSApplication.shared
        weak var released: CaptureOverlayController?
        do {
            let overlay = CaptureOverlayController()
            overlay.clipboardVersion = { 10 }
            overlay.recognize = { _ in
                Issue.record("Cancelled recognition should not start")
                return ""
            }
            overlay.start(presentOnScreen: false) { result in #expect(result == nil) }
            let view = try #require(overlay.views.first)
            view.onExtractText?(CGRect(x: 2, y: 2, width: 24, height: 24), [], .copy)
            #expect(overlay.extractionTask != nil)
            released = overlay
            overlay.cancel()
        }
        #expect(released == nil)
    }

    @Test func captureOverlayReleasesScreenObserverEvenWithoutCancel() {
        _ = NSApplication.shared
        let center = NotificationCenter()
        weak var released: CaptureOverlayController?
        do {
            let overlay = CaptureOverlayController()
            overlay.screenNotifications = center
            overlay.start(presentOnScreen: false) { _ in }
            released = overlay
        }
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(released == nil)
    }

    @Test func captureOverlayControllerDeallocatesAfterCancel() {
        _ = NSApplication.shared
        weak var weakOverlay: CaptureOverlayController?
        do {
            let overlay = CaptureOverlayController()
            weakOverlay = overlay
            overlay.start(presentOnScreen: false) { _ in }
            overlay.cancel()
        }
        #expect(weakOverlay == nil)
    }

    @Test func captureQuickBarViewDeallocates() {
        _ = NSApplication.shared
        weak var weakBar: CaptureQuickBarView?
        autoreleasepool {
            let bar = CaptureQuickBarView(model: CaptureQuickBarModel())
            weakBar = bar
            bar.onCopy = { [weak bar] in _ = bar }
        }
        #expect(weakBar == nil)
    }

    @Test func closingPrivacyReviewReleasesTheEditorAndItsHostingView() throws {
        _ = NSApplication.shared
        weak var weakEditor: AnnotationEditorController?
        weak var weakReview: NSView?
        try autoreleasepool {
            let editor = AnnotationEditorController(image: TestSupport.makeImage())
            let content = try #require(editor.window.contentView)
            let button = try #require(
                content.subviews.flatMap(\.subviews).first {
                    $0.accessibilityIdentifier() == "redact"
                } as? NSButton)
            TestSupport.click(button)
            weakReview = content.subviews.first { $0.accessibilityIdentifier() == "privacyReview" }
            weakEditor = editor
            #expect(weakReview != nil && weakEditor != nil)
            editor.close()
        }
        #expect(weakReview == nil && weakEditor == nil)
    }

    @Test func scrollSeamReviewReleasesItsEditorAndPreview() {
        _ = NSApplication.shared
        weak var weakEditor: AnnotationEditorController?
        weak var weakDetail: NSView?
        autoreleasepool {
            let editor = AnnotationEditorController(
                image: TestSupport.makeRowIndexedImage(height: 480), unverifiedJoins: [240])
            let detail = editor.seamDetail(at: 240)
            weakDetail = detail
            weakEditor = editor
            #expect(weakDetail != nil && weakEditor != nil)
            editor.close()
        }
        #expect(weakDetail == nil && weakEditor == nil)
    }

    @Test func annotationEditorControllerDeallocates() {
        _ = NSApplication.shared
        weak var weakEditor: AnnotationEditorController?
        weak var weakColorWell: NSColorWell?
        autoreleasepool {
            let editor = AnnotationEditorController(image: TestSupport.makeImage())
            weakEditor = editor
            weakColorWell = editor.colorWell
            #expect(weakColorWell != nil)
            editor.close()
        }
        #expect(weakEditor == nil)
        #expect(weakColorWell == nil)
    }

    @Test func updaterReleasesItsBackendAndPromptDependencies() {
        final class Probe { var count = 0 }
        weak var captured: Probe?
        weak var weakBackend: TestUpdaterBackend?
        do {
            let probe = Probe()
            captured = probe
            let backend = TestUpdaterBackend()
            weakBackend = backend
            let updater = AppUpdater(
                feedURL: "https://example.invalid/appcast.xml",
                makeBackend: { backend },
                prompt: { _ in
                    probe.count += 1
                    return .installOnQuit
                })
            updater?.checkForUpdates()
            #expect(backend.checkCount == 1)
            #expect(probe.count == 0)
            #expect(backend.readyToInstall(version: "1.0.3", immediateInstall: {}) == false)
            #expect(probe.count == 1)
        }
        #expect(captured == nil)
        #expect(weakBackend == nil)
    }

    @Test(arguments: [true, false]) func scrollCaptureHUDControllerDeallocates(cancel: Bool) {
        _ = NSApplication.shared
        weak var weakHUD: ScrollCaptureHUDController?
        weak var weakPanel: NSPanel?
        weak var weakRegion: NSPanel?
        autoreleasepool {
            let hud = ScrollCaptureHUDController()
            weakHUD = hud
            let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)
            let selection = ScreenshotSelection(
                rect: CGRect(x: 100, y: 100, width: 400, height: 300),
                displayID: 0, scale: 2, screenFrame: screen, screenVisibleFrame: screen)
            hud.monitorDisplay(selection)
            hud.buildPanel(selection: selection)
            weakPanel = hud.panel
            weakRegion = hud.regionPanel
            #expect(weakPanel != nil && weakRegion != nil)
            if cancel {
                hud.cancel()
                #expect(hud.panel == nil && hud.regionPanel == nil)
            }
        }
        #expect(weakPanel == nil)
        #expect(weakRegion == nil)
        #expect(weakHUD == nil)
    }

    @Test func scrollCaptureControllerDeallocatesAfterTheLoopEnds() async {
        weak var weakController: ScrollCaptureController?
        var task: Task<Void, Never>?
        do {
            let controller = ScrollCaptureController(
                config: ScrollCaptureConfig(captureRect: .zero, displayID: 0))
            controller.sleepBeforeFrame = { _ in }
            controller.captureFrameOverride = { nil }
            weakController = controller
            task = controller.start(onProgress: { _ in }, onComplete: { _, _, _ in })
        }
        // The detached loop holds the controller until it returns.
        await task?.value
        #expect(weakController == nil)
    }

    /// A capture task that outlives the timeout (ScreenCaptureKit cannot be
    /// cancelled) must not keep the controller alive through the operation.
    @Test(arguments: 0..<16)
    func hungFrameCaptureDoesNotKeepTheControllerAlive(_ iteration: Int) async throws {
        let image = TestSupport.makeImage()
        let (started, startedContinuation) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let (completed, didComplete) = AsyncStream<Bool>.makeStream()
        let timeout = TestSupport.captureTimeout(after: 3)
        weak var weakController: ScrollCaptureController?
        var task: Task<Void, Never>?
        do {
            let controller = ScrollCaptureController(
                config: ScrollCaptureConfig(captureRect: .zero, displayID: 1))
            controller.sleepBeforeFrame = { _ in }
            controller.frameCaptureScheduleTimeout = timeout.schedule
            controller.captureImageOverride = {
                // Ignores cancellation, like a hung ScreenCaptureKit call.
                await withCheckedContinuation { pending in
                    startedContinuation.yield(pending)
                    startedContinuation.finish()
                }
                didComplete.yield(Task.isCancelled)
                didComplete.finish()
                return image
            }
            weakController = controller
            task = controller.start(onProgress: { _ in }, onComplete: { _, _, _ in })
        }

        var startedIterator = started.makeAsyncIterator()
        let pending = try #require(await startedIterator.next())
        await timeout.advance()
        await task?.value
        #expect(
            weakController == nil,
            "the timed-out capture task must not retain the controller")
        pending.resume()
        var completion = completed.makeAsyncIterator()
        #expect(await completion.next() == true)
        #expect(weakController == nil)
    }

    @Test func annotationCanvasViewDeallocates() {
        _ = NSApplication.shared
        weak var weakView: AnnotationCanvasView?
        // wantsLayer makes AppKit autorelease backing-store objects; drain the
        // pool before asserting release.
        autoreleasepool {
            let view = AnnotationCanvasView(
                sourceImage: TestSupport.makeImage(width: 40, height: 30))
            weakView = view
        }
        #expect(weakView == nil)
    }
}
