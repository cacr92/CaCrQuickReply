import AppKit

/// Builds the standard menu bar an agent app needs once it opens windows:
/// text-editing and window commands are menu-driven on macOS.
@MainActor
enum MainMenu {
    static func install(
        target: AnyObject,
        openManager: Selector,
        openSettings: Selector,
        showAbout: Selector,
        checkForUpdates: Selector? = nil,
        captureArea: Selector? = nil,
        captureScrolling: Selector? = nil
    ) {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem(title: AppInfo.displayName, action: nil, keyEquivalent: "")
        mainMenu.addItem(appMenuItem)
        appMenuItem.submenu = makeAppMenu(
            target: target,
            openManager: openManager,
            openSettings: openSettings,
            showAbout: showAbout,
            checkForUpdates: checkForUpdates,
            captureArea: captureArea,
            captureScrolling: captureScrolling
        )

        let editMenuItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        mainMenu.addItem(editMenuItem)
        editMenuItem.submenu = makeEditMenu()

        let windowMenuItem = NSMenuItem(title: "窗口", action: nil, keyEquivalent: "")
        mainMenu.addItem(windowMenuItem)
        let windowMenu = makeWindowMenu()
        windowMenuItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
        #if QUICKREPLY_UI_TEST
            // A full XCTest snapshot otherwise resolves the system Apple menu's recent files and apps synchronously.
            mainMenu.setAccessibilityChildren(mainMenu.items)
        #endif
    }

    private static func makeAppMenu(
        target: AnyObject,
        openManager: Selector,
        openSettings: Selector,
        showAbout: Selector,
        checkForUpdates: Selector?,
        captureArea: Selector?,
        captureScrolling: Selector?
    ) -> NSMenu {
        let menu = NSMenu()

        let about = NSMenuItem(title: AppMenuCommand.about.title, action: showAbout, keyEquivalent: "")
        about.target = target
        menu.addItem(about)

        if let checkForUpdates {
            let updates = NSMenuItem(
                title: AppMenuCommand.checkForUpdates.title, action: checkForUpdates, keyEquivalent: "")
            updates.target = target
            menu.addItem(updates)
        }

        let servicesItem = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu()
        servicesItem.submenu = servicesMenu
        #if !QUICKREPLY_UI_TEST
            // XCTest inspects submenus on focus changes. Keep external service discovery out of those snapshots.
            NSApp.servicesMenu = servicesMenu
        #endif
        menu.addItem(servicesItem)

        menu.addItem(.separator())

        if let captureArea {
            let capture = NSMenuItem(
                title: AppMenuCommand.captureArea.title, action: captureArea, keyEquivalent: "")
            capture.target = target
            menu.addItem(capture)
        }
        if let captureScrolling {
            let scrolling = NSMenuItem(
                title: AppMenuCommand.captureScrolling.title, action: captureScrolling, keyEquivalent: "")
            scrolling.target = target
            menu.addItem(scrolling)
        }
        if captureArea != nil || captureScrolling != nil {
            menu.addItem(.separator())
        }

        let manager = NSMenuItem(title: AppMenuCommand.manage.title, action: openManager, keyEquivalent: "")
        manager.target = target
        menu.addItem(manager)

        let settings = NSMenuItem(title: AppMenuCommand.settings.title, action: openSettings, keyEquivalent: ",")
        settings.target = target
        menu.addItem(settings)

        menu.addItem(.separator())
        menu.addItem(
            withTitle: "隐藏 \(AppInfo.displayName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(
            title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(hideOthers)
        menu.addItem(
            withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")

        menu.addItem(.separator())
        menu.addItem(
            withTitle: AppMenuCommand.quit.title, action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        return menu
    }

    private static func makeEditMenu() -> NSMenu {
        let menu = NSMenu(title: "编辑")
        // Menu actions receive the sender: NSTextView/NSWindow answer `undo:`
        // and `redo:`, while UndoManager's zero-argument selectors never match.
        menu.addItem(withTitle: "撤销", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        let redo = NSMenuItem(
            title: "重做", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(redo)
        menu.addItem(.separator())
        menu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }

    private static func makeWindowMenu() -> NSMenu {
        let menu = NSMenu(title: "窗口")
        menu.addItem(
            withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return menu
    }
}
