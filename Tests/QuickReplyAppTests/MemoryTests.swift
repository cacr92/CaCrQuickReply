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

    @Test func statusBarControllerDeallocatesAndRemovesStatusItem() {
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
            monitor.onDoubleTap = { _ in }
            monitor.start()
            weakMonitor = monitor
        }
        #expect(weakMonitor == nil)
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
            let coordinator = ScreenshotCoordinator()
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
            overlay.start { _ in }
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
}
