import AppKit
import Combine
import CombineSchedulers
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct MenuAndStatusBarTests {
    private let pasteboards = TestPasteboards()

    @Test func variableAccessoryScrollsOnlyWhenNeededAndRetainsValues() throws {
        _ = NSApplication.shared
        let short = Coordinator.variableAccessory(["a"], defaults: ["a": "默认值"], previous: [:], maxHeight: 260)
        #expect(short.view is NSStackView)
        #expect(short.fields.first?.1.stringValue == "默认值")
        let protected = Coordinator.variableAccessory(
            ["客户"], defaults: ["客户": "来宾"], previous: ["客户": "隐私"], maxHeight: 260, excluded: ["客户"])
        #expect(protected.fields.first?.1.stringValue == "来宾")
        #expect(protected.exclusions["客户"]?.state == .on)
        #expect(short.exclusions["a"]?.state == .off)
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
        #expect(first.accessibilityLabel() == "field1")
        #expect(last.accessibilityLabel() == "field30")
        #expect(first.visibleRect.height > 0)
        last.scrollToVisible(last.bounds)
        #expect(last.visibleRect.height > 0)
    }

    @Test func cancelDismissesEditableAlertsWithoutConfirming() throws {
        _ = NSApplication.shared
        let prompt = AppAlert.make(message: "新增分组", buttons: ["创建", "取消"])
        #expect(prompt.buttons.last?.keyEquivalent == "\u{1b}")
        #expect(prompt.buttons.first?.keyEquivalent == "\r")
        #expect(prompt.window.isVisible == false)
    }

    @Test func destructiveAlertsDoNotDeleteOnReturn() throws {
        _ = NSApplication.shared
        let alert = AppAlert.make(message: "清空剪贴板历史？", buttons: ["清空", "取消"], destructive: true)
        alert.layout()
        let clear = try #require(alert.buttons.first)
        #expect(clear.hasDestructiveAction)
        #expect(clear.keyEquivalent.isEmpty)
        #expect(alert.window.defaultButtonCell !== clear.cell)
        #expect(alert.buttons.last?.keyEquivalent == "\u{1b}")
        #expect(!alert.window.isVisible)
        let notice = AppAlert.make(message: "提示", buttons: ["好"])
        #expect(notice.buttons.first?.keyEquivalent == "\r")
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

    private func withMainMenu(
        captures: Bool = false, updates: Bool = false, _ check: () throws -> Void
    ) rethrows {
        _ = NSApplication.shared
        let previousMainMenu = NSApp.mainMenu
        let previousWindowsMenu = NSApp.windowsMenu
        let previousServicesMenu = NSApp.servicesMenu
        defer {
            NSApp.mainMenu = previousMainMenu
            NSApp.windowsMenu = previousWindowsMenu
            NSApp.servicesMenu = previousServicesMenu
        }

        let command = #selector(NSApplication.terminate(_:))
        MainMenu.install(
            target: NSApplication.shared,
            openManager: command, openSettings: command, showAbout: command,
            checkForUpdates: updates ? command : nil,
            captureArea: captures ? command : nil, captureScrolling: captures ? command : nil)
        try check()
    }

    @Test func mainMenuContainsStandardCommands() throws {
        try withMainMenu {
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
    }

    @Test func mainMenuEditActionsUseResponderSelectors() throws {
        try withMainMenu {
            let items = try #require(NSApp.mainMenu?.items)
            try #require(items.count > 1)
            let editMenu = try #require(items[1].submenu)
            let undo = editMenu.items.first { $0.title == "撤销" }
            let redo = editMenu.items.first { $0.title == "重做" }
            #expect(undo?.action == NSSelectorFromString("undo:"))
            #expect(redo?.action == NSSelectorFromString("redo:"))
        }
    }

    @Test func mainMenuRootTitlesMatchVisibleMenus() {
        withMainMenu {
            let titles = (NSApp.mainMenu?.items ?? []).map(\.title)
            #expect(titles == [AppInfo.displayName, "编辑", "窗口"])
        }
    }

    @Test func mainMenuIncludesScreenshotCommandsWhenProvided() {
        withMainMenu(captures: true) {
            let titles = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap { $0.items.map(\.title) }
            #expect(titles.contains("截图…"))
            #expect(titles.contains("长截图…"))
        }
    }

    @Test func mainMenuIncludesCheckForUpdatesWhenProvided() {
        withMainMenu(updates: true) {
            let titles = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap { $0.items.map(\.title) }
            #expect(titles.contains("检查更新…"))
        }
    }

    @Test func mainMenuOmitsCheckForUpdatesWithoutAFeed() {
        withMainMenu {
            let titles = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap { $0.items.map(\.title) }
            #expect(!titles.contains("检查更新…"))
        }
    }

    @Test func phraseChangesAreDebouncedIntoOneBatch() throws {
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(),
            settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation()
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

    @Test func clipboardMenuShowsLiveChecksAndOpensExistingApplicationRules() throws {
        _ = NSApplication.shared
        let settings = TestSupport.makeSettings()
        let bar = StatusBarController()
        bar.clipboardSettings = settings
        var opened = 0
        bar.onClipboardRules = { opened += 1 }
        func click(_ command: ClipboardCommand) throws {
            let menu = bar.makeContextMenu()
            let privacy = try #require(menu.item(withTitle: "剪贴板隐私"))
            let action = try #require(privacy.submenu?.item(withTitle: command.rawValue))
            #expect((privacy.badge != nil) == (settings.ignoreNextCopy || settings.clipboardHistoryPaused))
            if let checked = settings.clipboardCheckmark(command) {
                #expect(action.state == (checked ? .on : .off))
            }
            invoke(action)
        }
        try click(.ignore)
        #expect(settings.ignoreNextCopy)
        try click(.cancelIgnore)
        #expect(!settings.ignoreNextCopy)
        try click(.fiveMinutes)
        #expect(settings.clipboardHistoryPaused)
        try click(.resume)
        #expect(!settings.clipboardHistoryPaused)
        try click(.sensitive)
        try click(.plainText)
        #expect(settings.clipboardPlainTextOnly && !settings.skipSensitiveCopies)
        try click(.applications)
        #expect(settings.showingApplicationRules && opened == 1)
    }

    @Test func statusBarMenuGroupsCommandsAndWiresActions() {
        _ = NSApplication.shared
        let controller = StatusBarController()
        controller.shortcutHints = { ("双击 ⌥", nil) }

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
                "快捷短语", "搜索短语", "管理短语…", "", "截图工具", "截图…", "长截图…", "", "应用", "设置…", "打开数据文件夹",
                "关于 \(AppInfo.displayName)", "", "退出 \(AppInfo.displayName)",
            ])

        #expect(menu.items.filter(\.isSectionHeader).map(\.title) == ["快捷短语", "截图工具", "应用"])
        for title in ["搜索短语", "截图…", "长截图…", "管理短语…", "设置…", "打开数据文件夹", "关于 \(AppInfo.displayName)"] {
            let item = menu.item(withTitle: title)
            #expect(item?.image != nil)
            if #available(macOS 27, *) { #expect(item?.preferredImageVisibility == .visible) }
            invoke(item)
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

    @Test func menuReflectsLiveRegistrationWithoutChangingStoredShortcuts() throws {
        let settings = TestSupport.makeSettings()
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(), settings: settings, history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation())
        TestSupport.isolateShortcuts(coordinator.managerVM)
        coordinator.managerVM.setShortcut(HotKeys.defaultShortcut, .togglePeek)
        coordinator.managerVM.setShortcut(HotKeys.defaultScreenshotShortcut, .screenshot)
        coordinator.wireFlows()
        var searchEnabled = false
        var captureEnabled = true
        coordinator.isShortcutEnabled = { $0 == .togglePeek ? searchEnabled : captureEnabled }
        let menu = coordinator.statusBar.makeContextMenu()
        let search = try #require(menu.item(withTitle: "搜索短语"))
        #expect(search.badge == nil && search.isEnabled && search.keyEquivalent.isEmpty)
        #expect(menu.item(withTitle: "截图…")?.badge?.stringValue == HotKeys.defaultScreenshotShortcut.description)
        searchEnabled = true
        captureEnabled = false
        let changed = coordinator.statusBar.makeContextMenu()
        #expect(changed.item(withTitle: "搜索短语")?.badge?.stringValue == HotKeys.defaultShortcut.description)
        let capture = try #require(changed.item(withTitle: "截图…"))
        #expect(capture.badge == nil && capture.isEnabled && capture.keyEquivalent.isEmpty)
        settings.hotKeyTrigger = .doubleTapModifier
        settings.doubleTapModifier = .option
        searchEnabled = false
        #expect(coordinator.statusBar.makeContextMenu().item(withTitle: "搜索短语")?.badge?.stringValue == "双击 ⌥")
        #expect(coordinator.managerVM.getShortcut(.togglePeek) == HotKeys.defaultShortcut)
        #expect(coordinator.managerVM.getShortcut(.screenshot) == HotKeys.defaultScreenshotShortcut)
        #expect(coordinator.statusBar.button == nil)
    }

    @Test func statusMenuKeepsLiveShortcutHintsSeparateFromCommands() throws {
        let settings = TestSupport.makeSettings()
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(), settings: settings, history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation())
        TestSupport.isolateShortcuts(coordinator.managerVM)
        coordinator.isShortcutEnabled = { _ in true }
        coordinator.wireFlows()
        coordinator.managerVM.setShortcut(HotKeys.defaultShortcut, .togglePeek)
        coordinator.managerVM.setShortcut(HotKeys.defaultScreenshotShortcut, .screenshot)
        let menu = coordinator.statusBar.makeContextMenu()
        let search = try #require(menu.item(withTitle: "搜索短语"))
        #expect(search.keyEquivalent.isEmpty)
        #expect(search.badge?.stringValue == HotKeys.defaultShortcut.description)
        #expect(menu.item(withTitle: "截图…")?.badge?.stringValue == HotKeys.defaultScreenshotShortcut.description)
        coordinator.managerVM.setShortcut(nil, .togglePeek)
        coordinator.managerVM.setShortcut(nil, .screenshot)
        let cleared = coordinator.statusBar.makeContextMenu()
        #expect(cleared.item(withTitle: "搜索短语")?.badge == nil)
        #expect(cleared.item(withTitle: "截图…")?.badge == nil)
        settings.hotKeyTrigger = .doubleTapModifier
        settings.doubleTapModifier = .option
        #expect(coordinator.statusBar.makeContextMenu().item(withTitle: "搜索短语")?.badge?.stringValue == "双击 ⌥")
    }

    @Test func statusBarPrimaryClickInvokesToggle() throws {
        _ = NSApplication.shared
        let controller = StatusBarController()
        var toggled = false
        controller.onToggle = { toggled = true }

        #expect(controller.button == nil)
        let button = NSButton()
        controller.configureButton(button)
        TestSupport.click(button)
        #expect(button.window == nil)

        #expect(toggled)
    }

    @Test func statusBarQuickGroupsFillDirectly() {
        _ = NSApplication.shared
        let controller = StatusBarController()
        let id = UUID()
        controller.quickGroups = Coordinator.quickGroups(for: [
            Phrase(id: id, title: "问候", group: "常用", isFavorite: true)
        ])
        #expect(controller.quickGroups.first?.phrases.first?.isFavorite == true)
        var filled: UUID?
        controller.onQuickFill = { filled = $0 }

        let menu = controller.makeContextMenu()
        let quickItem = menu.items.first { $0.title == "常用短语" }
        #expect(quickItem?.accessibilityIdentifier() == "quickPhrases")
        #expect(quickItem?.badge?.itemCount == 1)
        let submenu = quickItem?.submenu
        let group = submenu?.items.first
        #expect(group?.title == "常用")
        #expect(group?.accessibilityIdentifier() == "quickGroup_常用")
        #expect(group?.badge?.itemCount == 1)
        let entry = group?.submenu?.items.first
        #expect(entry?.title == "问候")
        #expect(entry?.image != nil)

        invoke(entry)
        #expect(filled == id)
    }

    @Test func quickMenuBoundsLongLabelsAndPreservesTheirFullNames() throws {
        let controller = StatusBarController()
        let title = "第一行\n" + String(repeating: "邮件", count: 32)
        let group = String(repeating: "项目", count: 18)
        controller.quickGroups = Coordinator.quickGroups(for: [Phrase(title: title, group: group)])
        let menu = controller.makeContextMenu()
        let folder = try #require(menu.item(withTitle: "常用短语")?.submenu?.items.first)
        let phrase = try #require(folder.submenu?.items.first)
        #expect(folder.title.hasSuffix("…") && folder.toolTip == group)
        #expect(phrase.title.hasSuffix("…") && !phrase.title.contains("\n"))
        #expect(phrase.toolTip == title)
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
