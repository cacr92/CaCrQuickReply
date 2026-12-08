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
            let viewModel = PeekViewModel(store: store, history: history)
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
            service.onWillWritePasteboard = {}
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
}
