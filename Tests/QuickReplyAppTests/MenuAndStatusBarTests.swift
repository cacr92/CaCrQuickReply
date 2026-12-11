import AppKit
import Combine
import CombineSchedulers
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct MenuAndStatusBarTests {
    @Test func mainMenuContainsStandardCommands() {
        _ = NSApplication.shared
        let previousMainMenu = NSApp.mainMenu
        let previousWindowsMenu = NSApp.windowsMenu
        let previousServicesMenu = NSApp.servicesMenu
        defer {
            NSApp.mainMenu = previousMainMenu
            NSApp.windowsMenu = previousWindowsMenu
            NSApp.servicesMenu = previousServicesMenu
        }

        MainMenu.install(
            target: NSApplication.shared,
            openManager: #selector(NSApplication.terminate(_:)),
            openSettings: #selector(NSApplication.terminate(_:)),
            showAbout: #selector(NSApplication.terminate(_:))
        )

        let titles = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap { $0.items.map(\.title) }
        #expect(titles.contains("关于 \(AppInfo.displayName)"))
        #expect(titles.contains("管理短语…"))
        #expect(titles.contains("设置…"))
        #expect(titles.contains("退出 \(AppInfo.displayName)"))
        #expect(titles.contains("撤销"))
        #expect(titles.contains("剪切"))
        #expect(titles.contains("拷贝"))
        #expect(titles.contains("粘贴"))
        #expect(titles.contains("全选"))
        #expect(titles.contains("最小化"))
        #expect(titles.contains("关闭"))
        #expect(NSApp.windowsMenu === NSApp.mainMenu?.items[2].submenu)
    }

    @Test func mainMenuIncludesScreenshotCommandsWhenProvided() {
        _ = NSApplication.shared
        let previousMainMenu = NSApp.mainMenu
        let previousWindowsMenu = NSApp.windowsMenu
        let previousServicesMenu = NSApp.servicesMenu
        defer {
            NSApp.mainMenu = previousMainMenu
            NSApp.windowsMenu = previousWindowsMenu
            NSApp.servicesMenu = previousServicesMenu
        }

        MainMenu.install(
            target: NSApplication.shared,
            openManager: #selector(NSApplication.terminate(_:)),
            openSettings: #selector(NSApplication.terminate(_:)),
            showAbout: #selector(NSApplication.terminate(_:)),
            captureArea: #selector(NSApplication.terminate(_:)),
            captureScrolling: #selector(NSApplication.terminate(_:))
        )

        let titles = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap { $0.items.map(\.title) }
        #expect(titles.contains("截图…"))
        #expect(titles.contains("长截图…"))
    }

    @Test func mainMenuIncludesCheckForUpdatesWhenProvided() {
        _ = NSApplication.shared
        let previousMainMenu = NSApp.mainMenu
        let previousWindowsMenu = NSApp.windowsMenu
        let previousServicesMenu = NSApp.servicesMenu
        defer {
            NSApp.mainMenu = previousMainMenu
            NSApp.windowsMenu = previousWindowsMenu
            NSApp.servicesMenu = previousServicesMenu
        }

        MainMenu.install(
            target: NSApplication.shared,
            openManager: #selector(NSApplication.terminate(_:)),
            openSettings: #selector(NSApplication.terminate(_:)),
            showAbout: #selector(NSApplication.terminate(_:)),
            checkForUpdates: #selector(NSApplication.terminate(_:))
        )

        let titles = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap { $0.items.map(\.title) }
        #expect(titles.contains("检查更新…"))
    }

    @Test func phraseChangesAreDebouncedIntoOneBatch() throws {
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(),
            settings: TestSupport.makeSettings(),
            history: ClipboardHistory(),
            paste: PasteService()
        )
        let scheduler = DispatchQueue.test
        coordinator.scheduler = scheduler.eraseToAnyScheduler()
        var batches: [[Phrase]] = []
        let cancellable = coordinator.phraseChangePublisher().sink { batches.append($0) }

        coordinator.store.addNew(title: "a")
        coordinator.store.addNew(title: "b")
        scheduler.advance(by: .milliseconds(249))
        #expect(batches.isEmpty)

        scheduler.advance(by: .milliseconds(1))
        #expect(batches.count == 1)
        #expect(batches.last?.count == 2)
        withExtendedLifetime(cancellable) {}
    }

    @Test func statusBarMenuUsesTriggerDescriptionAndWiresActions() {
        _ = NSApplication.shared
        let controller = StatusBarController()
        controller.triggerDescription = { "搜索浮层（测试）" }

        var events: [String] = []
        controller.onToggle = { events.append("toggle") }
        controller.onCaptureArea = { events.append("capture") }
        controller.onCaptureScrolling = { events.append("scrolling") }
        controller.onManage = { events.append("manage") }
        controller.onSettings = { events.append("settings") }
        controller.onOpenDataFolder = { events.append("folder") }
        controller.onAbout = { events.append("about") }

        let menu = controller.makeContextMenu()
        let titles = menu.items.map(\.title)
        #expect(
            titles == [
                "搜索浮层（测试）", "", "截图…", "长截图…", "", "管理短语…", "设置…", "", "打开数据文件夹",
                "关于 \(AppInfo.displayName)", "", "退出 \(AppInfo.displayName)",
            ])

        for index in [0, 2, 3, 5, 6, 8, 9] {
            invoke(menu.item(at: index))
        }
        #expect(events == ["toggle", "capture", "scrolling", "manage", "settings", "folder", "about"])
    }

    @Test func statusBarCheckForUpdatesEntryAppearsOnlyWhenWired() {
        _ = NSApplication.shared
        let controller = StatusBarController()
        #expect(!controller.makeContextMenu().items.contains { $0.title == "检查更新…" })

        var checked = false
        controller.onCheckForUpdates = { checked = true }
        let menu = controller.makeContextMenu()
        let item = menu.items.first { $0.title == "检查更新…" }
        #expect(item != nil)
        invoke(item)
        #expect(checked)
    }

    @Test func statusBarPrimaryClickInvokesToggle() throws {
        _ = NSApplication.shared
        let controller = StatusBarController()
        var toggled = false
        controller.onToggle = { toggled = true }

        TestSupport.click(try #require(controller.button))

        #expect(toggled)
    }

    @Test func statusBarQuickPhrasesFillDirectly() {
        _ = NSApplication.shared
        let controller = StatusBarController()
        let id = UUID()
        controller.quickPhrases = [(title: "问候", id: id)]
        var filled: UUID?
        controller.onQuickFill = { filled = $0 }

        let menu = controller.makeContextMenu()
        let quickItem = menu.items.first { $0.title == "常用短语" }
        let submenu = quickItem?.submenu
        let entry = submenu?.items.first
        #expect(entry?.title == "问候")

        invoke(entry)
        #expect(filled == id)
    }

    private func invoke(_ item: NSMenuItem?) {
        guard let item, let action = item.action else { return }
        (item.target as? NSObject)?.perform(action, with: item)
    }
}
