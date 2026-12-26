import AppKit
import QuickReplyCore
import SwiftUI
import Testing

@testable import QuickReply

/// Locks down resource ownership: every object that owns a timer, event
/// monitor, notification observer, Combine subscription or status item must
/// deallocate when released (i.e. no retain cycles and no system-side keeps).
@MainActor
struct MemoryTests {
    @Test func peekViewModelDeallocates() throws {
        let store = try TestSupport.makeStore()
        let history = TestSupport.makeHistory()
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
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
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
            let controller = PanelController(contentSize: NSSize(width: 10, height: 10), rootView: EmptyView())
            controller.onEnter = {}
            weakController = controller
        }
        #expect(weakController == nil)
    }

    @Test func statusBarControllerDeallocatesWithoutInstallingAnItem() {
        _ = NSApplication.shared
        weak var weakController: StatusBarController?
        do {
            let controller = StatusBarController()
            controller.onToggle = {}
            weakController = controller
        }
        #expect(weakController == nil)
    }

    @Test func doubleTapModifierMonitorDeallocatesAndRemovesEventMonitors() {
        _ = NSApplication.shared
        weak var weakMonitor: DoubleTapModifierMonitor?
        do {
            let monitor = DoubleTapModifierMonitor()
            monitor.installGlobal = TestSupport.installLocalKeyMonitor
            monitor.onDoubleTap = { _ in }
            monitor.start()
            weakMonitor = monitor
        }
        #expect(weakMonitor == nil)
    }

    @Test func isolatedReceiverIsReleasedWithItsPasteService() {
        _ = NSApplication.shared
        let board = NSPasteboard(name: .init("test.receiver.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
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
            let service = PasteService()
            service.onPasteBlocked = {}
            service.onPasteboardWrite = { _ in }
            weakService = service
        }
        #expect(weakService == nil)
    }

    @Test func coordinatorDeallocates() throws {
        _ = NSApplication.shared
        let store = try TestSupport.makeStore()
        let settings = TestSupport.makeSettings()
        let pasteboard = NSPasteboard(
            name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
        let history = ClipboardHistory(pasteboard: pasteboard)

        weak var weakCoordinator: Coordinator?
        do {
            let coordinator = Coordinator(store: store, settings: settings, history: history, paste: PasteService())
            coordinator.wireFlows()
            weakCoordinator = coordinator
        }
        #expect(weakCoordinator == nil)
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

    @Test func annotationEditorControllerDeallocates() {
        _ = NSApplication.shared
        weak var weakEditor: AnnotationEditorController?
        autoreleasepool {
            let editor = AnnotationEditorController(image: TestSupport.makeImage())
            weakEditor = editor
            editor.close()
        }
        #expect(weakEditor == nil)
    }

    @Test func scrollCaptureHUDControllerDeallocatesAfterCancel() {
        _ = NSApplication.shared
        weak var weakHUD: ScrollCaptureHUDController?
        do {
            let hud = ScrollCaptureHUDController()
            weakHUD = hud
            hud.cancel()
        }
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
    @Test func hungFrameCaptureDoesNotKeepTheControllerAlive() async {
        let image = TestSupport.makeImage()
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let hang = HangingTask(started: startedContinuation)
        let timeout = TimeoutActionBox()
        weak var weakController: ScrollCaptureController?
        var task: Task<Void, Never>?
        do {
            let controller = ScrollCaptureController(
                config: ScrollCaptureConfig(captureRect: .zero, displayID: 1))
            controller.sleepBeforeFrame = { _ in }
            controller.frameCaptureScheduleTimeout = { _, action in timeout.store(action) }
            controller.captureImageOverride = {
                // Ignores cancellation, like a hung ScreenCaptureKit call.
                await hang.suspend()
                return image
            }
            weakController = controller
            task = controller.start(onProgress: { _ in }, onComplete: { _, _, _ in })
        }

        var startedIterator = started.makeAsyncIterator()
        _ = await startedIterator.next()
        // Fire the scheduled timeout instead of waiting for the real delay.
        (await timeout.waitForAction())()
        await task?.value
        #expect(
            weakController == nil,
            "the timed-out capture task must not retain the controller")
        hang.resume()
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

/// Suspends like a hung system call and ignores cancellation, so a test can
/// observe what a timed-out operation still retains.
private final class HangingTask: @unchecked Sendable {
    private let lock = NSLock()
    private let started: AsyncStream<Void>.Continuation
    private var continuation: CheckedContinuation<Void, Never>?

    init(started: AsyncStream<Void>.Continuation) {
        self.started = started
    }

    func suspend() async {
        started.yield()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            self.continuation = continuation
            lock.unlock()
        }
    }

    func resume() {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}
