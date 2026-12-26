import AppKit
import Combine
import CombineSchedulers
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct MenuAndStatusBarTests {
    @Test func variableAccessoryScrollsOnlyWhenNeededAndRetainsValues() throws {
        _ = NSApplication.shared
        let short = Coordinator.variableAccessory(["a"], defaults: ["a": "默认值"], previous: [:], maxHeight: 260)
        #expect(short.view is NSStackView)
        #expect(short.fields.first?.1.stringValue == "默认值")
        let names = (1...30).map { "field\($0)" }
        let long = Coordinator.variableAccessory(
            names, defaults: ["field1": "默认值"], previous: ["field1": "上次"], maxHeight: 260)
        let scroll = try #require(long.view as? NSScrollView)
        #expect(scroll.frame.height == 260)
        #expect(scroll.hasVerticalScroller)
        #expect(long.fields.count == names.count)
        let first = try #require(long.fields.first?.1)
        let last = try #require(long.fields.last?.1)
        #expect(first.stringValue == "上次")
        #expect(first.visibleRect.height > 0)
        last.scrollToVisible(last.bounds)
        #expect(last.visibleRect.height > 0)
    }

    @Test func appInfoVersionIsNeverEmpty() {
        #expect(!AppInfo.version.isEmpty)
        #expect(!AppInfo.displayName.isEmpty)
    }

    /// Both the main menu and the status menu read these labels, so a missing
    /// or duplicated title would silently rename one surface.
    @Test func appMenuCommandsHaveUniqueTitlesAndIcons() {
        #expect(AppMenuCommand.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty })
        #expect(Set(AppMenuCommand.allCases.map(\.title)).count == AppMenuCommand.allCases.count)
    }

    @Test func mainMenuContainsStandardCommands() throws {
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
        // Require the expected depth first so a menu-layout change fails the
        // test instead of trapping on an out-of-range index.
        let items = try #require(NSApp.mainMenu?.items)
        try #require(items.count > 2)
        #expect(NSApp.windowsMenu === items[2].submenu)
    }

    @Test func mainMenuEditActionsUseResponderSelectors() throws {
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

        let items = try #require(NSApp.mainMenu?.items)
        try #require(items.count > 1)
        let editMenu = try #require(items[1].submenu)
        let undo = editMenu.items.first { $0.title == "撤销" }
        let redo = editMenu.items.first { $0.title == "重做" }
        #expect(undo?.action == NSSelectorFromString("undo:"))
        #expect(redo?.action == NSSelectorFromString("redo:"))
    }

    @Test func mainMenuRootTitlesMatchVisibleMenus() {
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

        let titles = (NSApp.mainMenu?.items ?? []).map(\.title)
        #expect(titles == [AppInfo.displayName, "编辑", "窗口"])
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

    @Test func mainMenuOmitsCheckForUpdatesWithoutAFeed() {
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
        #expect(!titles.contains("检查更新…"))
    }

    @Test func phraseChangesAreDebouncedIntoOneBatch() throws {
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(),
            settings: TestSupport.makeSettings(),
            history: TestSupport.makeHistory(),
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

        let button = NSButton()
        controller.configureButton(button)
        TestSupport.click(button)

        #expect(toggled)
    }

    @Test func statusBarQuickGroupsFillDirectly() {
        _ = NSApplication.shared
        let controller = StatusBarController()
        let id = UUID()
        controller.quickGroups = [
            QuickPhraseGroup(title: "常用", phrases: [(title: "问候", id: id)])
        ]
        var filled: UUID?
        controller.onQuickFill = { filled = $0 }

        let menu = controller.makeContextMenu()
        let quickItem = menu.items.first { $0.title == "常用短语" }
        let submenu = quickItem?.submenu
        let group = submenu?.items.first
        #expect(group?.title == "常用")
        let entry = group?.submenu?.items.first
        #expect(entry?.title == "问候")

        invoke(entry)
        #expect(filled == id)
    }

    @Test func quickGroupsPlaceEveryRowOnceAcrossManyGroups() throws {
        let rows = (0..<200).map { index in
            Phrase(content: "\(index)", group: " 项目\(index % 100) ", sortOrder: index)
        }
        let groups = Coordinator.quickGroups(for: rows.reversed())
        #expect(groups.count == 100)
        #expect(Set(groups.flatMap { $0.phrases.map(\.id) }) == Set(rows.map(\.id)))
        let first = try #require(groups.first { $0.title == "项目0" })
        #expect(first.phrases.map(\.title) == ["0", "100"])
    }

    @Test func quickGroupsKeepLargeLibrariesInManualOrder() {
        var phrases: [Phrase] = []
        for index in 0..<200 {
            phrases.append(Phrase(title: "后", group: " 分组\(index) ", sortOrder: 3))
            phrases.append(Phrase(title: "先", group: "分组\(index)", sortOrder: 1))
        }
        phrases.append(Phrase(title: "无分组", group: "  "))
        let result = Coordinator.quickGroups(for: phrases)
        #expect(result.count == 201)
        #expect(result.dropLast().map(\.title) == (0..<200).map { "分组\($0)" }.sorted())
        #expect(result.dropLast().allSatisfy { $0.phrases.map(\.title) == ["先", "后"] })
        #expect(result.last?.phrases.first?.title == "无分组")
    }

    @Test func quickGroupsMirrorSidebarGroupsInManualOrder() throws {
        let a = Phrase(title: "A", content: "a", group: "常用", sortOrder: 2)
        let b = Phrase(title: "B", content: "b", group: "工作", sortOrder: 1)
        let c = Phrase(title: "C", content: "c", group: "常用", sortOrder: 3)
        let ungrouped = Phrase(title: "D", content: "d", sortOrder: 4)

        let groups = Coordinator.quickGroups(for: [c, ungrouped, a, b])

        try #require(groups.map(\.title) == ["工作", "常用", "未分组"])
        #expect(groups[1].phrases.map(\.title) == ["A", "C"])
        #expect(groups[2].phrases.map(\.title) == ["D"])
    }

    private func invoke(_ item: NSMenuItem?) {
        guard let item, let action = item.action else { return }
        (item.target as? NSObject)?.perform(action, with: item)
    }
}
