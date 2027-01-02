import AppKit
import XCTest

/// Real-UI end-to-end tests: launches the UI-test build (separate bundle id,
/// temp data dir) and drives its actual windows, menus and controls.
final class QuickReplyUITests: XCTestCase {
    private var app: XCUIApplication!
    private var supportDir: URL!
    private var testPasteboard: NSPasteboard!
    /// CFBundleDisplayName of the UI-test build (see UITests/UITestApp-Info.plist).
    private let appDisplayName = "CaCrQuickReply UITest"

    override func setUpWithError() throws {
        continueAfterFailure = false
        // The runner is sandboxed: its own temporaryDirectory is inside its
        // container (the app under test cannot write there) and it cannot write
        // /tmp at all. Point both at /tmp and let the unsandboxed app create it;
        // the runner only reads it, which its read-only "/" exception allows.
        supportDir = URL(fileURLWithPath: UITestHost.root, isDirectory: true)
            .appendingPathComponent(UITestHost.prefix + UUID().uuidString, isDirectory: true)
        guard UITestHost.allowsLaunch(model: UITestHost.model, support: supportDir.path) else {
            throw NSError(
                domain: "QuickReplyUITests", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "拒绝在宿主机运行 UI 测试。"])
        }

        testPasteboard = NSPasteboard(name: .init(supportDir.lastPathComponent))
        testPasteboard.clearContents()
        app = XCUIApplication()
        app.launchEnvironment["QUICKREPLY_SUPPORT_DIR"] = supportDir.path
        // Pin the Accessibility grant negative so the guide path never depends
        // on this machine's real TCC state; the granted test relaunches pinned
        // the other way.
        app.launchEnvironment["QUICKREPLY_UITEST_ACCESSIBILITY"] = "denied"
        app.launchEnvironment["QUICKREPLY_UITEST_SCREEN_RECORDING"] = "granted"
        // A non-default shortcut keeps this build from competing with the
        // production app's global hotkey while both are running.
        app.launchArguments += [
            "-KeyboardShortcuts_togglePeek",
            // The argument domain parses a plist string. Its inner JSON quotes must be escaped.
            #""{\"carbonKeyCode\":40,\"carbonModifiers\":6400}""#,
            // Keep the test build off the production screenshot shortcut too.
            "-KeyboardShortcuts_screenshot",
            #""{\"carbonKeyCode\":7,\"carbonModifiers\":6400}""#,
        ]
        app.launch()
        // Wait until the status item is hittable; clicking a not-yet-settled
        // item lands outside it.
        _ = statusItem()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        testPasteboard?.releaseGlobally()
        // The sandboxed runner cannot delete /tmp; the test app removes the
        // previous run's support dirs (and defaults suites) on its next launch.
    }

    func testQuittingFromMenuConfirmsUnsavedAnnotation() {
        let editor = openDrawingEditor(tool: .rectangle)
        drawCenteredShape(in: editor)
        keepAppearance(of: editor, name: "QuitEditedDrawing")
        statusMenuItem("quitClicked", name: "quit").click()
        let resume = app.buttons["继续编辑"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        keepAppearance(of: editor, name: "QuitConfirmation")
        resume.click()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
        XCTAssertTrue(editor.buttons["撤销"].isEnabled)
        statusMenuItem("quitClicked", name: "quit-again").click()
        let discard = app.buttons["放弃修改"]
        XCTAssertTrue(discard.wait(for: \.isHittable, toEqual: true, timeout: 5))
        discard.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
    }

    func testQuittingFromMenuFinishesSavingBeforeExit() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_PENDING_WRITE": "1"])
        let file = supportDir.appendingPathComponent("phrases.json")
        let original = try Data(contentsOf: file)
        let count = try storedPhrases().count
        let lock = try FileHandle(forReadingFrom: file)
        defer { try? lock.close() }
        XCTAssertEqual(flock(lock.fileDescriptor, LOCK_SH | LOCK_NB), 0)
        func waitForMarker(_ name: String) {
            let marker = supportDir.appendingPathComponent(name)
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: marker.path) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, name)
        }

        openManager()
        let add = app.buttons["新增短语"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        XCTAssertEqual(try Data(contentsOf: file), original)
        waitForMarker("write-started")
        statusMenuItem("quitClicked", name: "quit").click()
        waitForMarker("waiting-for-writes")
        XCTAssertNotEqual(app.state, .notRunning)
        XCTAssertEqual(try Data(contentsOf: file), original)

        XCTAssertEqual(flock(lock.fileDescriptor, LOCK_UN), 0)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        XCTAssertEqual(try storedPhrases().count, count + 1)
    }

    func testUnavailableLockStopsLaunch() throws {
        let file = supportDir.appendingPathComponent("phrases.json")
        app.terminate()
        let original = try Data(contentsOf: file)
        // A regular file as the parent makes opening .instance.lock fail deterministically.
        app.launchEnvironment["QUICKREPLY_SUPPORT_DIR"] = file.path
        app.launch()
        XCTAssertTrue(app.staticTexts["无法锁定短语库"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.statusItems.firstMatch.exists)
        app.buttons["退出"].firstMatch.click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 6))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testStatusItemTogglesPanelClosed() {
        openPeek()

        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "peek panel should show its search field")

        // Click the status item to toggle; typeKey would trip the system IME
        // consent dialog for the machine's input source.
        statusItem().click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 2), "clicking the status item again should close the panel")
    }

    /// Unit tests inspect the NSMenu tree; this drives the real menu bar that
    /// appears once the app has a window (the app is LSUIElement otherwise).
    func testMainMenuBarExposesEditAndWindowMenus() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        // The test build is LSUIElement, so its menu bar never becomes hittable
        // (the item stays 0×0 while another app owns the system menu bar).
        // Assert the AX tree instead: the real app installed app/edit/window
        // menus with the expected commands; actions are covered by the unit
        // menu tests.
        app.activate()
        let menuBar = app.menuBars.firstMatch
        XCTAssertTrue(menuBar.waitForExistence(timeout: 5), "manager window should install the app's main menu")
        XCTAssertTrue(
            menuBar.menuBarItems[appDisplayName].waitForExistence(timeout: 3),
            "app menu should be titled with the display name")
        XCTAssertTrue(menuBar.menuBarItems["编辑"].waitForExistence(timeout: 3))
        XCTAssertTrue(menuBar.menuBarItems["窗口"].exists)
        XCTAssertEqual(menuBar.menuBarItems.count, 3, "snapshots should traverse only the app's own menus")
        // Submenu contents are only published once a menu opens, which an
        // accessory app cannot do here; MenuAndStatusBarTests covers them.
    }

    func testOversizedTemplateLeavesClipboardAndUsageUntouched() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_TEMPLATE": "{clipboard}{clipboard}"])
        let board = try XCTUnwrap(testPasteboard)
        board.clearContents()
        XCTAssertTrue(board.setString(String(repeating: "大", count: 175_000), forType: .string))
        let version = board.changeCount
        statusItem().rightClick()
        app.menuItems["quickPhrases"].click()
        app.menuItems["quickGroup_模板验证"].click()
        app.menuItems["多变量模板"].click()
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        keepAppearance(of: alert, name: "OversizedTemplate")
        XCTAssertTrue(alert.staticTexts["填入失败"].exists)
        XCTAssertTrue(alert.staticTexts["模板展开后超过 1 MiB，未填入。请缩短变量、剪贴板内容或模板正文后重试。"].exists)
        XCTAssertFalse(app.staticTexts["需要“辅助功能”权限"].exists)
        alert.buttons["好"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertEqual(board.changeCount, version)
        XCTAssertEqual(try storedUseCount(of: "多变量模板"), 0)
    }

    func testLongVariableDialogKeepsActionsReachable() throws {
        try checkLongVariableDialog()
    }

    func testExportAndVariableChoicesInDarkAppearance() throws {
        selectAnnotationAppearance(dark: true)
        relaunch()
        openAndCancelFilePanel(menuID: "exportMenu", itemTitle: "分享全部短语…")
        try checkLongVariableDialog()
    }

    private func checkLongVariableDialog() throws {
        let template = (1...30).map { "{field\($0)}" }.joined(separator: " ")
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_TEMPLATE": template])
        statusItem().rightClick()
        let quick = app.menuItems["quickPhrases"]
        XCTAssertTrue(quick.waitForExistence(timeout: 5))
        quick.click()
        app.menuItems["quickGroup_模板验证"].click()
        app.menuItems["多变量模板"].click()
        let dialog = app.dialogs.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        XCTAssertTrue(dialog.staticTexts["填写短语变量"].exists)
        XCTAssertTrue(dialog.scrollViews.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(dialog.buttons["填入"].isHittable)
        let cancel = dialog.buttons["取消"]
        XCTAssertTrue(cancel.isHittable)
        keepAppearance(of: dialog, name: "Variables")
        XCTAssertTrue(dialog.staticTexts["短语将填入原输入框。勾选“不记忆”可清除该项旧值并停止记忆。"].exists)
        XCTAssertTrue(dialog.checkBoxes["记住此次填写"].isHittable)
        XCTAssertTrue(dialog.checkBoxes["field1 不记忆"].isHittable)
        XCTAssertTrue(dialog.textFields["field1"].isHittable)
        cancel.click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 3))
        XCTAssertEqual(try storedUseCount(of: "多变量模板"), 0)
    }

    func testInactiveShortcutsKeepSearchMenuAvailable() {
        checkInactiveShortcutMenu(theme: "浅色", name: "Inactive-Light").search.click()
        XCTAssertTrue(app.textFields["搜索短语"].waitForExistence(timeout: 5))
    }

    func testInactiveShortcutsKeepCaptureMenuAvailable() {
        checkInactiveShortcutMenu(theme: "深色", name: "Inactive-Dark").capture.click()
        let overlay = app.descendants(matching: .any)["captureOverlay"]
        XCTAssertTrue(overlay.waitForExistence(timeout: 5))
        overlay.rightClick()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
    }

    private func checkInactiveShortcutMenu(theme: String, name: String) -> (search: XCUIElement, capture: XCUIElement) {
        openSettings()
        let picker = app.windows["\(appDisplayName) 设置"].popUpButtons["appThemePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems[theme].click()
        XCTAssertEqual(picker.value as? String, theme)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_INACTIVE_SHORTCUTS": "1"])
        let search = statusMenuItem("toggleClicked", name: "search")
        let capture = app.menuItems["captureAreaClicked"]
        XCTAssertTrue(capture.waitForExistence(timeout: 3))
        keepAppearance(of: app.menus.containing(.menuItem, identifier: "quickPhrases").firstMatch, name: name)
        XCTAssertEqual(search.title, "搜索短语")
        XCTAssertEqual(capture.title, "截图…")
        XCTAssertTrue(search.isEnabled && capture.isEnabled)
        return (search, capture)
    }

    func testStatusMenuQuickPhrasesMirrorGroups() throws {
        statusItem().rightClick()
        let quick = app.menuItems["quickPhrases"]
        XCTAssertTrue(quick.waitForExistence(timeout: 3))
        XCTAssertTrue(quick.title.hasPrefix("常用短语") && quick.title.hasSuffix("3"))
        let search = app.menuItems["toggleClicked"]
        XCTAssertTrue(search.title.hasPrefix("搜索短语") && search.title.contains("⌃⌥⌘K"))
        XCTAssertTrue(app.menuItems["captureAreaClicked"].title.contains("⌃⌥⌘X"))
        keepAppearance(of: app.menus.containing(.menuItem, identifier: "quickPhrases").firstMatch, name: "Menu")
        quick.click()

        let group = app.menuItems["quickGroup_常用"]
        XCTAssertTrue(group.waitForExistence(timeout: 3), "used group should appear in the menu")
        XCTAssertTrue(group.title.hasPrefix("常用") && group.title.hasSuffix("3"))
        let groups = app.menus.containing(.menuItem, identifier: "quickGroup_常用").allElementsBoundByIndex
        keepAppearance(of: try XCTUnwrap(groups.last), name: "Groups")
        group.click()

        XCTAssertTrue(
            app.menuItems["稍后回复"].waitForExistence(timeout: 3),
            "group submenu should list its phrases")
        let phrases = app.menus.containing(.menuItem, identifier: "稍后回复").allElementsBoundByIndex
        keepAppearance(of: try XCTUnwrap(phrases.last), name: "Quick-Phrases")

        // Clicking a phrase fills it directly, bypassing the peek panel. With
        // the pinned denied grant the pipeline must surface the guide instead
        // of failing silently; the granted branch is covered by the peek test.
        app.menuItems["稍后回复"].click()
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(
            alert.waitForExistence(timeout: 5), "quick fill should surface the permission guide")
        XCTAssertTrue(alert.staticTexts["需要“辅助功能”权限"].exists)
        keepAppearance(of: alert, name: "Permission")
        XCTAssertFalse(
            app.textFields["搜索短语"].exists, "quick fill must not open the peek panel")
        // Reacquire the test app after menu dismissal before resolving the dialog button.
        app.activate()
        let later = app.dialogs.firstMatch.buttons["稍后"]
        XCTAssertTrue(later.wait(for: \.isHittable, toEqual: true, timeout: 5))
        later.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
    }

    /// Typing into fields is covered by ManagerViewModelTests: synthesized
    /// keystrokes trip the system IME permission dialog (see the filter test
    /// below), so this only exercises the button → store wiring.
    func testManagerCreatesAndSavesPhraseToIsolatedStore() throws {
        openManager()

        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5), "manager window should open")

        let before = try storedPhrases().count
        let add = app.buttons["新增短语"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.click()

        let save = app.buttons["保存"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.click()

        // Creating a draft already changes the count. Only a completed save shows this feedback.
        let saved = window.staticTexts["已保存"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(try storedPhrases().count, before + 1)

        let toggle = window.switches["pressEnterToggle"]
        XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 3))
        let initial = isOn(toggle)
        toggle.click()
        XCTAssertEqual(isOn(toggle), !initial)
        XCTAssertTrue(saved.waitForNonExistence(timeout: 3), "A new edit invalidates the previous save feedback")
    }

    func testAliasAndBodySearchShowsContextThenEditsTheSamePhrase() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SEARCH_CONTEXT": "1"])
        let entry = peekEntry("售后进度")
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 条"].exists)
        XCTAssertTrue(peekEntry("退款预计三天内到账").exists)
        XCTAssertTrue(peekEntry("别名 /tk").exists)
        entry.rightClick()
        let edit = app.menuItems["在管理中编辑…"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        edit.click()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        let field = window.textFields["phraseAliases"]
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5))
        field.click()
        XCTAssertEqual(field.value as? String, "/tk，退款查询")
        XCTAssertEqual(window.textFields["给短语起个名字（可留空）"].value as? String, "售后进度")
        window.buttons["保存"].click()
        XCTAssertTrue(window.staticTexts["已保存"].waitForExistence(timeout: 5))
        let saved = try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == "售后进度" })
        XCTAssertEqual(saved["searchAliases"] as? String, "/tk，退款查询")
    }

    func testManagerRowClickSelectsPhrase() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let rows = window.outlines.element(boundBy: 1).outlineRows
        XCTAssertTrue(rows.element(boundBy: 2).waitForExistence(timeout: 3))
        rows.element(boundBy: 2).coordinate(
            withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)
        ).click()

        let title = window.textFields["给短语起个名字（可留空）"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertEqual(title.value as? String, "带日期", "row click should select that phrase")
        XCTAssertTrue(window.buttons["保存"].isHittable)
        keepAppearance(of: window, name: "Manager")
        let right = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(
            CGVector(dx: -1, dy: 0))
        right.click(forDuration: 0.1, thenDragTo: right.withOffset(CGVector(dx: -80, dy: 0)))
        let bottom = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(
            CGVector(dx: 0, dy: -1))
        bottom.click(forDuration: 0.1, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -20)))
        keepAppearance(of: window, name: "Manager-Compact")
        XCTAssertEqual(window.frame.width, 900, accuracy: 1)
        XCTAssertTrue(window.buttons["保存"].isHittable)
        let shortcut = window.searchFields["phraseShortcutRecorder"]
        let heading = window.staticTexts["全局快捷键"]
        let hint = window.staticTexts["无需打开浮层即可填入此短语"]
        XCTAssertTrue(shortcut.isHittable)
        XCTAssertEqual(shortcut.placeholderValue, "设置快捷键")
        XCTAssertTrue(heading.exists && hint.exists)
        XCTAssertLessThanOrEqual(hint.frame.height, 20, "the shortcut hint must fit on one line")
        XCTAssertLessThanOrEqual(hint.frame.maxX + 6, shortcut.frame.minX)
        XCTAssertEqual(heading.frame.minX, hint.frame.minX, accuracy: 2)
        XCTAssertEqual(shortcut.frame.midY, (heading.frame.minY + hint.frame.maxY) / 2, accuracy: 4)
    }

    func testManagerDragReorderPersistsInGlobalOrder() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        // Dragging only starts in the active app; a click alone leaves this
        // agent app inactive.
        app.activate()

        // The store seeds three phrases; drag the last row above the first.
        let rows = window.outlines.element(boundBy: 1).outlineRows
        XCTAssertTrue(rows.element(boundBy: 2).waitForExistence(timeout: 3))
        let source = rows.element(boundBy: 2).coordinate(
            withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let destination = rows.element(boundBy: 0).coordinate(
            withNormalizedOffset: CGVector(dx: 0.2, dy: 0.1))
        source.click(
            forDuration: 0.1,
            thenDragTo: destination,
            withVelocity: .default,
            thenHoldForDuration: 0.2
        )

        // The reorder persists on drop; no Save click needed.
        let file = supportDir.appendingPathComponent("phrases.json")
        let data = try Data(contentsOf: file)
        let stored = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let titles =
            stored
            .sorted { ($0["sortOrder"] as? Int ?? 0) < ($1["sortOrder"] as? Int ?? 0) }
            .compactMap { $0["title"] as? String }
        XCTAssertEqual(titles, ["带日期", "问候开场", "稍后回复"])
    }

    func testManagerFavoriteButtonUpdatesStore() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        // The seeded first phrase is a favorite, so the header offers "取消收藏".
        XCTAssertTrue(
            window.images["已收藏"].waitForExistence(timeout: 3),
            "row badge must expose a label for VoiceOver")
        let favorite = app.buttons["取消收藏"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 3))
        favorite.click()

        let rows = try storedPhrases()
        let greeting = try XCTUnwrap(rows.first { ($0["title"] as? String) == "问候开场" })
        XCTAssertEqual(greeting["isFavorite"] as? Bool, false)
    }

    /// A filtered-empty list must name the filter instead of claiming the whole
    /// library is empty; the "新建短语" button only belongs to the true empty state.
    func testManagerEmptyFavoritesStateNamesTheFilter() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let unfavorite = app.buttons["取消收藏"]
        XCTAssertTrue(unfavorite.waitForExistence(timeout: 3))
        unfavorite.click()

        let favoritesFilter = app.descendants(matching: .any)["sidebarFilter_favorites"]
        XCTAssertTrue(favoritesFilter.waitForExistence(timeout: 3))
        favoritesFilter.click()

        XCTAssertTrue(
            window.staticTexts["还没有收藏"].waitForExistence(timeout: 3),
            "empty favorites list should name the active filter")
        XCTAssertFalse(app.buttons["新建短语"].exists)
        keepAppearance(of: window, name: "Manager-Empty")
    }

    /// Typing the name is covered by ManagerViewModelTests; synthesized text
    /// input would trip the system IME permission dialog, so this covers the
    /// dropdown wiring plus cancelling the prompt without changing the store.
    func testManagerGroupDropdownPromptsForNewGroupAndCancels() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let groupMenu = app.descendants(matching: .any)["groupMenuButton"]
        XCTAssertTrue(groupMenu.waitForExistence(timeout: 3))
        groupMenu.click()

        // Only groups used by phrases are offered; empty defaults are gone.
        let add = app.menuItems["新增分组…"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        XCTAssertTrue(app.menuItems["常用"].exists, "used group should appear")
        XCTAssertFalse(app.menuItems["工作"].exists, "unused group must not appear")
        add.click()

        let name = app.dialogs.firstMatch.textFields["分组名称"]
        XCTAssertTrue(name.waitForExistence(timeout: 3), "new-group prompt should offer a name field")
        XCTAssertEqual(name.placeholderValue, "例如：售后")
        let cancel = app.buttons["取消"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 2))
        keepAppearance(of: app.dialogs.firstMatch, name: "Group")
        cancel.click()

        XCTAssertTrue(name.waitForNonExistence(timeout: 2), "cancel should close the prompt")
        let groups = Set(try storedPhrases().compactMap { $0["group"] as? String })
        XCTAssertEqual(groups, ["常用"], "cancelling must not create a group")
    }

    func testMovingLastUngroupedPhraseRestoresAllRows() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_GROUPS": #"[""]"#])
        openManager()
        let ungrouped = app.descendants(matching: .any)["sidebarFilter_ungrouped"]
        XCTAssertTrue(ungrouped.waitForExistence(timeout: 5))
        ungrouped.click()
        XCTAssertTrue(app.staticTexts["导入样例0"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["稍后回复"].exists)
        app.descendants(matching: .any)["groupMenuButton"].click()
        let common = app.menuItems["常用"]
        XCTAssertTrue(common.waitForExistence(timeout: 3))
        common.click()
        XCTAssertNotNil(try waitForStoredGroup(of: "导入样例0", toEqual: "常用"))
        XCTAssertTrue(ungrouped.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["稍后回复"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["导入样例0"].exists)
    }

    func testImportedGroupIsDistinctFromUngrouped() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_GROUPS": #"["未分组",""]"#])
        openManager()
        let groupMenu = app.descendants(matching: .any)["groupMenuButton"]
        XCTAssertTrue(groupMenu.waitForExistence(timeout: 5))
        groupMenu.click()
        XCTAssertTrue(app.menuItems["未分组"].waitForExistence(timeout: 3))
        let imported = app.menuItems["未分组（分组）"]
        XCTAssertTrue(imported.waitForExistence(timeout: 3))
        imported.click()
        XCTAssertNotNil(try waitForStoredGroup(of: "问候开场", toEqual: "未分组"))
        app.descendants(matching: .any)["sidebarFilter_ungrouped"].click()
        XCTAssertTrue(app.staticTexts["导入样例1"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["导入样例0"].exists)
    }

    /// Selecting a group applies it in one click: the dropdown used to open a
    /// single-item submenu ("使用此分组"), now the group itself is the choice.
    func testManagerGroupDropdownAssignsGroupOnSingleClick() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let initial = try XCTUnwrap(try waitForStoredGroup(of: "问候开场", toEqual: "常用", timeout: 0))
        XCTAssertEqual(initial["group"] as? String, "常用")
        // Reading the old row before the click must not count as a completed ungrouping.
        XCTAssertNil(try waitForStoredGroup(of: "问候开场", toEqual: nil, timeout: 0))
        // The editor shows the first seeded phrase (group "常用").
        let groupMenu = app.descendants(matching: .any)["groupMenuButton"]
        XCTAssertTrue(groupMenu.waitForExistence(timeout: 3))
        groupMenu.click()

        XCTAssertFalse(app.menuItems["使用此分组"].exists, "group must be a direct choice, not a submenu")
        let ungrouped = app.menuItems["未分组"]
        XCTAssertTrue(ungrouped.waitForExistence(timeout: 3))
        ungrouped.click()

        // Draft saves are debounced (PhraseStore.draftSaveDelay).
        let greeting = try XCTUnwrap(try waitForStoredGroup(of: "问候开场", toEqual: nil))
        XCTAssertNil(greeting["group"], "one click should assign 未分组")

        // One click back onto a real group applies it as well.
        groupMenu.click()
        let common = app.menuItems["常用"]
        XCTAssertTrue(common.waitForExistence(timeout: 3))
        common.click()

        let updated = try XCTUnwrap(try waitForStoredGroup(of: "问候开场", toEqual: "常用"))
        XCTAssertEqual(updated["group"] as? String, "常用", "one click should assign the group")
    }

    func testManagerSidebarGroupDeletesGroup() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let groupRow = app.descendants(matching: .any)["sidebarGroup_常用"]
        XCTAssertTrue(groupRow.waitForExistence(timeout: 3))
        groupRow.rightClick()

        let delete = app.menuItems["删除分组（保留短语）"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.click()

        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "group delete must ask for confirmation")
        XCTAssertTrue(alert.staticTexts["删除分组「常用」？"].exists)
        keepAppearance(of: alert, name: "Delete-Group")
        XCTAssertTrue(alert.staticTexts["3 条短语将移至“未分组”。"].exists)
        alert.buttons["删除分组"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))

        let rows = try storedPhrases()
        XCTAssertEqual(rows.count, 3, "deleting a group must keep its phrases")
        XCTAssertTrue(rows.allSatisfy { ($0["group"] as? String) == nil })
    }

    func testManagerDeleteUsesConfirmationAlert() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let original = try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == "稍后回复" })
        let originalID = try XCTUnwrap(original["id"] as? String)
        window.staticTexts["稍后回复"].click()
        let delete = app.buttons["删除短语"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.click()

        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "delete must ask for confirmation")
        keepAppearance(of: alert, name: "Delete-Phrase")
        XCTAssertTrue(alert.staticTexts["删除短语「稍后回复」？"].exists)
        XCTAssertTrue(alert.staticTexts["可在列表底部撤销本次删除。"].exists)
        alert.buttons["删除"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))

        let titles = try storedPhrases().compactMap { $0["title"] as? String }
        XCTAssertFalse(titles.contains("稍后回复"))
        XCTAssertEqual(titles.count, 2)

        let undo = window.buttons["撤销"]
        XCTAssertTrue(undo.wait(for: \.isHittable, toEqual: true, timeout: 3))
        undo.click()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts["稍后回复"].waitForExistence(timeout: 3))
        XCTAssertEqual(window.textFields["给短语起个名字（可留空）"].value as? String, "稍后回复")
        let restored = try XCTUnwrap(try waitForStoredGroup(of: "稍后回复", toEqual: "常用"))
        XCTAssertEqual(restored["id"] as? String, originalID)
        XCTAssertEqual(restored["content"] as? String, original["content"] as? String)
        XCTAssertEqual(try storedPhrases().count, 3)
    }

    func testManagerDuplicatesFromEditorToolbar() throws {
        try checkDuplicate(of: "问候开场") { window in
            let duplicate = window.buttons["创建副本"]
            XCTAssertTrue(duplicate.wait(for: \.isHittable, toEqual: true, timeout: 3))
            duplicate.click()
        }
    }

    func testManagerDuplicatesFromRowMenu() throws {
        try checkDuplicate(of: "稍后回复") { window in
            window.staticTexts["稍后回复"].rightClick()
            let duplicate = app.menuItems["创建副本"]
            XCTAssertTrue(duplicate.wait(for: \.isHittable, toEqual: true, timeout: 3))
            duplicate.click()
            XCTAssertTrue(duplicate.waitForNonExistence(timeout: 3))
        }
    }

    private func checkDuplicate(of title: String, perform: (XCUIElement) -> Void) throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.staticTexts[title].waitForExistence(timeout: 5))
        let field = window.textFields["给短语起个名字（可留空）"]
        XCTAssertEqual(field.value as? String, "问候开场")
        let before = try storedPhrases()
        let source = try XCTUnwrap(before.first { $0["title"] as? String == title })
        let originalID = try XCTUnwrap(source["id"] as? String)
        let content = try XCTUnwrap(source["content"] as? String)

        perform(window)

        let name = "\(title) 副本"
        XCTAssertTrue(window.staticTexts[name].waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, name)
        let copy = try XCTUnwrap(try waitForStoredGroup(of: name, toEqual: "常用"))
        XCTAssertNotEqual(try XCTUnwrap(copy["id"] as? String), originalID)
        XCTAssertEqual(copy["content"] as? String, content)
        XCTAssertEqual(copy["isFavorite"] as? Bool, false)
        let after = try storedPhrases()
        XCTAssertEqual(after.count, before.count + 1)
        let original = try XCTUnwrap(after.first { $0["id"] as? String == originalID })
        XCTAssertEqual(original["title"] as? String, title)
        XCTAssertEqual(original["isFavorite"] as? Bool, source["isFavorite"] as? Bool)
    }

    /// Persistence must survive a cold start, not just a window reopen: the
    /// in-memory store would hide a missed UserDefaults write.
    func testApplicationRulesPersistAndReset() throws {
        openSettings()
        let open = app.descendants(matching: .any)["applicationRulesButton"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        let target = app.popUpButtons["ruleApplication"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.click()
        app.menuItems["邮件"].click()
        let group = app.popUpButtons["ruleGroup"]
        group.click()
        app.menuItems["常用"].click()
        let phrase = app.popUpButtons["rulePhrase"]
        phrase.click()
        app.menuItems["稍后回复"].click()
        let policy = app.popUpButtons["ruleReturn"]
        policy.click()
        app.menuItems["仅填入"].click()
        let shortcuts = app.switches["ruleShortcuts"]
        let history = app.switches["ruleHistory"]
        shortcuts.click()
        history.click()
        XCTAssertTrue(isOn(shortcuts))
        XCTAssertTrue(isOn(history))
        let done = app.buttons["ruleDone"]
        keepAppearance(of: app.sheets.firstMatch, name: "MailRules")
        done.click()
        XCTAssertTrue(done.waitForNonExistence(timeout: 3))
        relaunch()
        openSettings()
        open.click()
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.click()
        app.menuItems["邮件"].click()
        XCTAssertEqual(group.value as? String, "常用")
        XCTAssertEqual(phrase.value as? String, "稍后回复")
        XCTAssertEqual(policy.value as? String, "仅填入")
        XCTAssertTrue(isOn(shortcuts))
        XCTAssertTrue(isOn(history))
        policy.click()
        app.menuItems["确认焦点后回车"].click()
        XCTAssertEqual(policy.value as? String, "确认焦点后回车")
        app.buttons["ruleReset"].click()
        XCTAssertFalse(isOn(shortcuts))
        XCTAssertFalse(isOn(history))
        XCTAssertEqual(policy.value as? String, "跟随短语")
        XCTAssertEqual(group.value as? String, "无偏好")
        XCTAssertEqual(phrase.value as? String, "无偏好")
        done.click()
        XCTAssertTrue(done.waitForNonExistence(timeout: 3))
    }

    func testSettingsToggleSurvivesRelaunch() throws {
        assertToggleSurvivesRelaunch("pressEnterDefaultToggle")
    }

    /// UITestMode keeps the toggle local: SettingsView returns before touching
    /// SMAppService. The Runner cannot read another bundle's login-item state,
    /// so this covers the toggle path only; the guard itself is in SettingsView.
    func testLaunchAtLoginToggleFlipsInUITestMode() {
        openSettings()
        let window = app.windows["\(appDisplayName) 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let toggle = window.switches["launchAtLoginToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        let before = isOn(toggle)
        toggle.click()
        XCTAssertEqual(isOn(toggle), !before)
        XCTAssertFalse(window.staticTexts["设置失败"].exists)
    }

    func testClipboardPrivacyMenuInLightAppearance() { checkClipboardMenu(dark: false) }
    func testClipboardPrivacyMenuInDarkAppearance() { checkClipboardMenu(dark: true) }

    private func checkClipboardMenu(dark: Bool) {
        selectAnnotationAppearance(dark: dark)
        relaunch()
        _ = statusMenuItem("manageClicked", name: "manager")
        let menu = app.menus.containing(.menuItem, identifier: "quickPhrases").firstMatch
        keepAppearance(of: menu, name: "PrivacyMenu")
        XCTAssertTrue(menu.menuItems["clipboardPrivacy"].isHittable)
        menu.menuItems["clipboardPrivacy"].click()
        let pause = app.menuItems[dark ? "暂停 1 小时" : "暂停 5 分钟"]
        XCTAssertTrue(pause.wait(for: \.isHittable, toEqual: true, timeout: 3))
        keepAppearance(of: menu.menuItems["clipboardPrivacy"].menus.firstMatch, name: "PrivacyOptions")
        pause.click()
        relaunch()
        openSettings()
        let settings = app.windows["\(appDisplayName) 设置"]
        let toggle = settings.switches["clipboardHistoryPausedToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        XCTAssertTrue(isOn(toggle))
        let control = settings.menuButtons["clipboardPrivacyButton"]
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        control.click()
        app.menuItems["恢复记录"].click()
        XCTAssertFalse(isOn(toggle))
        control.click()
        app.menuItems["暂停 15 分钟"].click()
        XCTAssertTrue(isOn(toggle))
        toggle.click()
        XCTAssertFalse(isOn(toggle))
        control.click()
        app.menuItems["按应用排除…"].click()
        XCTAssertTrue(app.switches["ruleHistory"].waitForExistence(timeout: 4))
        app.buttons["ruleDone"].click()
    }

    func testPeekIgnoresOnlyOneExternalCopyAndOpensApplicationRules() throws {
        let board = try XCTUnwrap(testPasteboard)
        openPeek()
        app.buttons["剪贴板"].click()
        let control = app.menuButtons["clipboardPrivacyButton"]
        let armed = app.staticTexts["将忽略下一次复制"]
        XCTAssertTrue(control.wait(for: \.isHittable, toEqual: true, timeout: 5))
        control.click()
        app.menuItems["忽略下一次复制"].click()
        XCTAssertTrue(armed.waitForExistence(timeout: 3))
        control.click()
        app.menuItems["取消忽略下一次复制"].click()
        XCTAssertTrue(armed.waitForNonExistence(timeout: 3))
        control.click()
        app.menuItems["忽略下一次复制"].click()
        XCTAssertTrue(armed.waitForExistence(timeout: 3))
        board.clearContents()
        XCTAssertTrue(board.setString("跳过的副本", forType: .string))
        XCTAssertTrue(armed.waitForNonExistence(timeout: 5))
        board.clearContents()
        XCTAssertTrue(board.setString("保留的副本", forType: .string))
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "保留的副本")).firstMatch.waitForExistence(
                timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "跳过的副本")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["1 条"].exists)
        control.click()
        app.menuItems["按应用排除…"].click()
        XCTAssertTrue(app.switches["ruleHistory"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["搜索剪贴板历史"].exists)
        app.buttons["ruleDone"].click()
    }

    func testClipboardPrivacyFiltersPersistWithoutReadingRichCopies() throws {
        let board = try XCTUnwrap(testPasteboard)
        openSettings()
        let control = app.windows["\(appDisplayName) 设置"].menuButtons["clipboardPrivacyButton"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        control.click()
        app.menuItems["仅记录纯文本"].click()
        control.click()
        app.menuItems["忽略疑似敏感内容"].click()
        relaunch()
        let mixed = NSPasteboardItem()
        mixed.setString("格式文本副本", forType: .string)
        mixed.setData(Data(#"{\rtf1 rich}"#.utf8), forType: .rtf)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([mixed]))
        openPeek()
        app.buttons["剪贴板"].click()
        XCTAssertTrue(app.staticTexts["仅记录纯文本"].waitForExistence(timeout: 3))
        board.clearContents()
        XCTAssertTrue(board.setString("验证码：123456", forType: .string))
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "验证码：123456")).firstMatch.waitForExistence(
                timeout: 5))
        XCTAssertTrue(app.staticTexts["1 条"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "格式文本副本")).firstMatch.exists)
    }

    func testManagerRequiresConfirmationBeforeSavingMarkedClipboard() throws {
        let board = try XCTUnwrap(testPasteboard)
        let item = NSPasteboardItem()
        item.setString("私密测试副本", forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        let version = board.changeCount
        openManager()
        let control = app.windows["\(appDisplayName) · 短语管理"].menuButtons["importMenu"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        for action in ["取消", "仍然保存"] {
            control.click()
            let command = app.menuItems["从剪贴板新建（保留格式）…"]
            XCTAssertTrue(command.wait(for: \.isHittable, toEqual: true, timeout: 3))
            command.click()
            let alert = app.dialogs.containing(.staticText, identifier: "将带隐私标记的内容保存为短语？").firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertFalse(alert.staticTexts["私密测试副本"].exists)
            XCTAssertFalse(try storedPhrases().contains { $0["content"] as? String == "私密测试副本" })
            keepAppearance(of: alert, name: "SensitiveSave")
            alert.buttons[action].click()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
            XCTAssertEqual(testPasteboard.changeCount, version)
            let stored = try storedPhrases().filter { $0["content"] as? String == "私密测试副本" }
            XCTAssertEqual(stored.count, action == "取消" ? 0 : 1)
        }
    }

    func testSettingsClipboardPauseToggleSurvivesRelaunch() {
        assertToggleSurvivesRelaunch("clipboardHistoryPausedToggle")
    }

    func testPausedHistoryExplainsWhyCopiesAreMissing() {
        openSettings()
        let settings = app.windows["\(appDisplayName) 设置"]
        let pause = settings.switches["clipboardHistoryPausedToggle"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.click()
        XCTAssertTrue(isOn(pause))
        keepAppearance(of: settings, name: "Settings-Data")
        relaunch()
        openPeek()
        app.buttons["剪贴板"].click()
        XCTAssertTrue(app.staticTexts["0 条"].waitForExistence(timeout: 3))
        keepPeekAppearance(name: "Peek-Paused")
        XCTAssertTrue(app.staticTexts["已暂停记录剪贴板历史"].exists)
        XCTAssertTrue(app.textFields["搜索剪贴板历史"].isHittable)
        app.buttons["全部"].click()
        XCTAssertTrue(app.textFields["搜索短语"].waitForExistence(timeout: 3))
    }

    func testSettingsClearHistoryCanBeCancelled() {
        openSettings()
        let settings = app.windows["\(appDisplayName) 设置"]
        let clear = settings.buttons["清空剪贴板历史"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.click()
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        keepAppearance(of: alert, name: "Clear-History")
        XCTAssertTrue(alert.staticTexts["清空剪贴板历史？"].exists)
        alert.buttons["取消"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
    }

    func testAllowURLFillToggleSurvivesRelaunch() {
        assertToggleSurvivesRelaunch("allowURLFillToggle")
    }

    func testImportedGroupSuffixFiltersTheOriginalRows() throws {
        let groups = String(decoding: try JSONEncoder().encode(["收藏", "收藏（分组）\u{FFFC}"]), as: UTF8.self)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_GROUPS": groups])
        openPeek()
        let reserved = app.buttons["收藏（分组 2）"]
        XCTAssertTrue(reserved.waitForExistence(timeout: 3))
        guard reserved.exists else { return }
        reserved.click()
        XCTAssertTrue(peekEntry("导入样例0").waitForExistence(timeout: 3))
        XCTAssertFalse(peekEntry("导入样例1").exists)
        app.buttons["收藏（分组）"].click()
        XCTAssertTrue(peekEntry("导入样例1").waitForExistence(timeout: 3))
        XCTAssertFalse(peekEntry("导入样例0").exists)
    }

    func testAttachmentGroupHasReadableLabelAndFiltersOriginalName() throws {
        let groups = String(decoding: try JSONEncoder().encode(["\u{FFFC}\u{FFFC}"]), as: UTF8.self)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_GROUPS": groups])
        openPeek()
        let group = app.buttons["附件"]
        XCTAssertTrue(group.waitForExistence(timeout: 3))
        guard group.exists else { return }
        group.click()
        XCTAssertTrue(peekEntry("导入样例0").waitForExistence(timeout: 3))
        XCTAssertFalse(peekEntry("问候开场").exists)
    }

    func testManyGroupsLeavePeekResultsReachable() throws {
        let names = (0..<45).map { String(format: "测试分组%02d", $0) }
        let groups = String(decoding: try JSONEncoder().encode(names), as: UTF8.self)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_GROUPS": groups])
        openPeek()
        let first = peekEntry("问候开场")
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        XCTAssertTrue(first.isHittable)
        let filters = app.scrollViews["peekFilterScroll"]
        XCTAssertTrue(filters.waitForExistence(timeout: 3))
        let panel = keepPeekAppearance(name: "Peek-ManyGroups")
        XCTAssertEqual(panel.height, 440)
        let firstChip = app.buttons["全部"].frame
        let secondRow = app.buttons["测试分组04"].frame
        let threeRows = firstChip.height + 2 * (secondRow.minY - firstChip.minY)
        XCTAssertEqual(filters.frame.height, threeRows, accuracy: 1)
        XCTAssertGreaterThanOrEqual(first.frame.minY - filters.frame.maxY, 14)
        let group = app.buttons["测试分组00"]
        XCTAssertTrue(group.waitForExistence(timeout: 3))
        group.click()
        XCTAssertTrue(peekEntry("导入样例0").waitForExistence(timeout: 3))
        XCTAssertFalse(first.exists)
    }

    func testPeekTwoShortGroupsKeepClipboardOnTheFirstLine() {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_GROUPS": #"["工作"]"#])
        openPeek()
        let clipboard = app.buttons["剪贴板"]
        XCTAssertTrue(clipboard.waitForExistence(timeout: 3))
        keepPeekAppearance(name: "Peek-TwoGroups")
        for name in ["全部", "常用", "工作", "收藏", "最近", "剪贴板"] {
            let chip = app.buttons[name]
            XCTAssertTrue(chip.isHittable, name)
            XCTAssertEqual(chip.frame.midY, clipboard.frame.midY, accuracy: 1, name)
        }
        app.buttons["工作"].click()
        XCTAssertTrue(peekEntry("导入样例0").waitForExistence(timeout: 3))
    }

    /// Search/pinyin filtering is covered by PeekViewModelTests; synthesizing
    /// keystrokes locally trips the system IME permission dialog, which steals
    /// focus and closes the nonactivating panel, so the UI layer only covers
    /// the chip interaction.
    func testPeekFavoriteFilterShowsFavoritesOnly() {
        openPeek()
        let search = app.textFields["搜索短语"]
        let count = app.staticTexts["3 条"]
        XCTAssertTrue(count.waitForExistence(timeout: 3))
        XCTAssertLessThan(abs(count.frame.midY - search.frame.midY), 10)
        keepPeekAppearance(name: "Peek")
        let favoriteChip = app.buttons["收藏"]
        XCTAssertTrue(favoriteChip.waitForExistence(timeout: 5))
        favoriteChip.click()

        XCTAssertTrue(peekEntry("问候开场").waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["1 条"].waitForExistence(timeout: 3))
        XCTAssertTrue(
            peekEntry("稍后回复").waitForNonExistence(timeout: 1),
            "favorites filter should hide non-favorite phrases")

        statusItem().click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 3))
        openPeek()
        XCTAssertTrue(count.waitForExistence(timeout: 3), "reopening must restore the all-phrases count")
        XCTAssertTrue(peekEntry("稍后回复").waitForExistence(timeout: 3))
    }

    @discardableResult
    private func keepPeekAppearance(name: String) -> CGRect {
        // A nonactivating panel isn't a normal window. The manager also has a search field.
        let panels = app.descendants(matching: .any).containing(.button, identifier: "收藏").allElementsBoundByIndex
        guard let panel = panels.first(where: { $0.frame.width == 400 && (180...440).contains($0.frame.height) }) else {
            XCTFail("Expected a visible search panel no taller than 440 points")
            return .zero
        }
        keepAppearance(of: panel, name: name)
        return panel.frame
    }

    private func keepAppearance(of element: XCUIElement, name: String) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Chips default to groups-before-built-ins and both reorder paths (drag,
    /// right-click menu) rewrite the bar.
    func testPeekFilterChipsReorder() {
        openPeek()
        let allChip = app.buttons["全部"]
        let groupChip = app.buttons["常用"]
        let favoriteChip = app.buttons["收藏"]
        let clipboardChip = app.buttons["剪贴板"]
        XCTAssertTrue(allChip.waitForExistence(timeout: 5))
        XCTAssertTrue(groupChip.waitForExistence(timeout: 3))
        XCTAssertTrue(favoriteChip.waitForExistence(timeout: 3))
        XCTAssertTrue(clipboardChip.waitForExistence(timeout: 3))

        // Seeded groups come before the built-in filters.
        XCTAssertLessThan(groupChip.frame.minX, favoriteChip.frame.minX)

        // Dragging only starts in the active app.
        app.activate()
        clipboardChip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(
                forDuration: 0.1,
                thenDragTo: allChip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                withVelocity: .default,
                thenHoldForDuration: 0.2
            )
        XCTAssertTrue(
            waitForChip(clipboardChip, leftOf: allChip), "drag should move the chip to the front")

        // Right-click fallback moves it one slot back to the right.
        clipboardChip.rightClick()
        let moveRight = app.menuItems["向右移动"]
        XCTAssertTrue(moveRight.waitForExistence(timeout: 3))
        moveRight.click()
        XCTAssertTrue(
            waitForChip(allChip, leftOf: clipboardChip), "menu move should put 全部 back in front")
    }

    private func waitForChip(
        _ chip: XCUIElement, leftOf other: XCUIElement, timeout: TimeInterval = 3
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if chip.exists, other.exists, chip.frame.minX < other.frame.minX { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    func testManagerUnfavoritingClearsHiddenBatchSelection() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        let favorites = app.descendants(matching: .any)["sidebarFilter_favorites"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        favorites.click()
        app.buttons["batchModeButton"].click()
        window.buttons["selectPhraseCheckbox"].click()
        XCTAssertTrue(window.staticTexts["已选 1 条"].waitForExistence(timeout: 3))
        app.buttons["取消收藏"].click()
        XCTAssertTrue(window.staticTexts["已选 0 条"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["删除所选"].isEnabled)
        XCTAssertEqual(try storedPhrases().count, 3)
    }

    func testManagerStatusRemainsVisibleInEmptyEditor() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        let favorites = app.descendants(matching: .any)["sidebarFilter_favorites"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        favorites.click()
        app.buttons["batchModeButton"].click()
        window.buttons["selectPhraseCheckbox"].click()
        XCTAssertTrue(window.staticTexts["已选 1 条"].waitForExistence(timeout: 3))
        app.buttons["删除所选"].click()
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["删除"].click()
        XCTAssertTrue(window.staticTexts["未选择短语"].waitForExistence(timeout: 5))
        XCTAssertTrue(window.staticTexts["已删除 1 条短语"].waitForExistence(timeout: 3))
        XCTAssertFalse(window.buttons["保存"].exists)
    }

    func testManagerBatchFavoriteAndDelete() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let batch = app.buttons["batchModeButton"]
        XCTAssertTrue(batch.waitForExistence(timeout: 3))
        batch.click()

        let checkboxes = window.buttons.matching(identifier: "selectPhraseCheckbox")
        XCTAssertTrue(checkboxes.element(boundBy: 1).waitForExistence(timeout: 3))
        checkboxes.element(boundBy: 1).click()  // 稍后回复
        XCTAssertTrue(window.staticTexts["已选 1 条"].waitForExistence(timeout: 3))
        keepAppearance(of: window, name: "Manager-Batch")

        app.buttons["收藏所选"].click()
        let rows = try storedPhrases()
        let later = try XCTUnwrap(rows.first { ($0["title"] as? String) == "稍后回复" })
        XCTAssertEqual(later["isFavorite"] as? Bool, true)

        app.buttons["删除所选"].click()
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        keepAppearance(of: alert, name: "Delete-Batch")
        alert.buttons["删除"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))

        let titles = try storedPhrases().compactMap { $0["title"] as? String }
        XCTAssertFalse(titles.contains("稍后回复"))
        XCTAssertEqual(titles.count, 2)
    }

    func testPeekActionsInLightAppearance() throws { try checkPeekActions(dark: false) }
    func testPeekActionsInDarkAppearance() throws { try checkPeekActions(dark: true) }

    func testPeekContextPreviewAndFillUseTheWholeMatch() throws {
        relaunch(
            accessibility: "granted",
            additionalEnvironment: [
                "QUICKREPLY_UITEST_RECEIVER": "1", "QUICKREPLY_UITEST_SEARCH_CONTEXT": "1",
            ])
        let entry = peekEntry("售后进度")
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        let match = try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == "售后进度" })
        let content = try XCTUnwrap(match["content"] as? String)
        XCTAssertGreaterThan(content.count, 220)
        entry.rightClick()
        let action = app.menuItems["查看完整内容"]
        XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 4))
        action.click()
        let preview = app.descendants(matching: .any)["peekPreviewSurface"]
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        let fullText = preview.staticTexts.matching(NSPredicate(format: "value == %@", content)).firstMatch
        XCTAssertTrue(fullText.waitForExistence(timeout: 3))
        XCTAssertEqual(fullText.value as? String, content)
        keepAppearance(of: preview, name: "ActionMatch")
        app.buttons["peekBack"].click()
        app.buttons["peekAction-fill"].click()
        let receiver = app.textViews["isolatedPasteTarget"]
        let pasted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", content), object: receiver)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        XCTAssertEqual(testPasteboard.string(forType: .string), content)
        XCTAssertEqual(try storedUseCount(of: "售后进度"), 1)
    }

    private func checkPeekActions(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        relaunch()
        let version = try primePasteboardWithMissingFormat()
        let before = try storedUseCount(of: "问候开场")
        openPeek()
        XCTAssertTrue(peekEntry("问候开场").waitForExistence(timeout: 5))
        let frame = keepPeekAppearance(name: "ActionEntry")
        let actions = app.buttons["peekActions"]
        XCTAssertTrue(actions.wait(for: \.isHittable, toEqual: true, timeout: 3))
        actions.click()
        let search = app.textFields["搜索操作"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["peekAction-favorite"].isHittable)
        XCTAssertTrue(app.buttons["peekAction-edit"].isHittable)
        let palette = keepActionSurface("ActionList")
        // macOS omits XCUIElement.hasFocus. Inspect the field's own accessibility snapshot.
        XCTAssertTrue(search.debugDescription.contains("Keyboard Focused"), search.debugDescription)
        XCTAssertEqual(frame.minX, palette.minX, accuracy: 1)
        XCTAssertEqual(frame.minY, palette.minY, accuracy: 1)
        app.buttons["peekAction-preview"].click()
        XCTAssertTrue(app.staticTexts["您好，请问有什么可以帮您？"].waitForExistence(timeout: 3))
        let preview = app.descendants(matching: .any)["peekPreviewSurface"]
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        keepAppearance(of: preview, name: "ActionPreview")
        XCTAssertEqual(testPasteboard.changeCount, version)
        app.buttons["peekBack"].click()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 3))
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        app.buttons["peekBack"].click()
        XCTAssertTrue(actions.waitForExistence(timeout: 3))
        XCTAssertEqual(keepPeekAppearance(name: "ActionReturn"), frame)
        let originalSearch = app.textFields["搜索短语"]
        XCTAssertTrue(originalSearch.debugDescription.contains("Keyboard Focused"), originalSearch.debugDescription)
        actions.click()
        app.buttons["peekAction-copy"].click()
        XCTAssertTrue(search.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.dialogs.firstMatch.exists)
        XCTAssertEqual(testPasteboard.string(forType: .string), "您好，请问有什么可以帮您？")
        XCTAssertEqual(try storedUseCount(of: "问候开场"), before)
    }

    @discardableResult
    private func keepActionSurface(_ name: String, width: CGFloat = 400) -> CGRect {
        let surfaces = app.descendants(matching: .any).containing(.button, identifier: "peekBack")
        guard
            let surface = surfaces.allElementsBoundByIndex.first(where: {
                $0.frame.width == width && $0.frame.height == 392
            })
        else {
            XCTFail("Missing action surface")
            return .zero
        }
        keepAppearance(of: surface, name: name)
        return surface.frame
    }

    func testPeekFavoriteEditAndOnlyFillActions() throws {
        relaunch(accessibility: "granted", additionalEnvironment: ["QUICKREPLY_UITEST_RECEIVER": "1"])
        openPeek()
        app.buttons["peekActions"].click()
        app.buttons["peekAction-favorite"].click()
        let greeting = try storedPhrases().first { $0["title"] as? String == "问候开场" }
        XCTAssertEqual(greeting?["isFavorite"] as? Bool, false)
        XCTAssertTrue(app.buttons["peekActions"].waitForExistence(timeout: 4))
        app.buttons["peekActions"].click()
        app.buttons["peekAction-edit"].click()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let toggle = window.switches["pressEnterToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        XCTAssertFalse(isOn(toggle))
        toggle.click()
        XCTAssertTrue(window.images["填入后自动回车"].waitForExistence(timeout: 3))
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 3))
        openPeek()
        app.buttons["peekActions"].click()
        let only = app.buttons["peekAction-onlyFill"]
        XCTAssertTrue(only.wait(for: \.isHittable, toEqual: true, timeout: 3))
        only.click()
        let receiver = app.textViews["isolatedPasteTarget"]
        let content = try XCTUnwrap(greeting?["content"] as? String)
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", content), object: receiver)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        XCTAssertTrue(app.buttons["peekActions"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(receiver.value as? String, content)
    }

    func testPeekActionsDeleteOneRecordAndSaveTheOther() throws {
        let board = try XCTUnwrap(testPasteboard)
        board.clearContents()
        XCTAssertTrue(board.setString("要删除的记录", forType: .string))
        openPeek()
        app.buttons["剪贴板"].click()
        XCTAssertTrue(peekEntry("要删除的记录").waitForExistence(timeout: 5))
        app.buttons["peekActions"].click()
        XCTAssertTrue(app.buttons["peekAction-delete"].isHittable)
        XCTAssertFalse(app.buttons["peekAction-edit"].exists)
        board.clearContents()
        XCTAssertTrue(board.setString("保留的记录", forType: .string))
        app.buttons["peekAction-delete"].click()
        XCTAssertTrue(peekEntry("保留的记录").waitForExistence(timeout: 5))
        XCTAssertFalse(peekEntry("要删除的记录").exists)
        app.buttons["peekActions"].click()
        app.buttons["peekAction-save"].click()
        XCTAssertTrue(app.windows["\(appDisplayName) · 短语管理"].waitForExistence(timeout: 5))
        XCTAssertTrue(try storedPhrases().contains { $0["content"] as? String == "保留的记录" })
        XCTAssertEqual(board.string(forType: .string), "保留的记录")
    }

    func testPeekRichPreviewAndPlainTextFill() throws {
        relaunch(accessibility: "granted", additionalEnvironment: ["QUICKREPLY_UITEST_RECEIVER": "1"])
        let board = try XCTUnwrap(testPasteboard)
        let plain = "文字回退 {date}"
        let item = NSPasteboardItem()
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 200, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.45, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 64))
        context.setFillColor(red: 0.1, green: 0.72, blue: 0.52, alpha: 1)
        context.fill(CGRect(x: 120, y: 0, width: 80, height: 64))
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 40, y: 30)).blueComponent, 0.8)
        XCTAssertGreaterThan(try XCTUnwrap(bitmap.colorAt(x: 160, y: 30)).greenComponent, 0.6)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let rich = Data(#"{\rtf1\ansi {\fonttbl\f0\fswiss Helvetica;}\f0\fs32\b Bold sample}"#.utf8)
        XCTAssertTrue(item.setData(png, forType: .png))
        XCTAssertTrue(item.setData(rich, forType: .rtf))
        XCTAssertTrue(item.setString(plain, forType: .string))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        window.menuButtons["importMenu"].click()
        let create = app.menuItems["从剪贴板新建（保留格式）…"]
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 4))
        create.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(window.staticTexts["已从剪贴板新建图片短语"].waitForExistence(timeout: 5))
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 3))
        openPeek()
        app.buttons["未分组"].click()
        XCTAssertTrue(peekEntry("文字回退").waitForExistence(timeout: 3))
        app.buttons["peekActions"].click()
        app.buttons["peekAction-preview"].click()
        XCTAssertTrue(app.staticTexts["Bold sample"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["peekPreviewImage"].exists)
        let surface = app.descendants(matching: .any)["peekPreviewSurface"]
        keepAppearance(of: surface, name: "ActionRich")
        app.buttons["peekBack"].click()
        app.buttons["peekAction-plainText"].click()
        let receiver = app.textViews["isolatedPasteTarget"]
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", plain), object: receiver)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        XCTAssertEqual(board.string(forType: .string), plain)
        XCTAssertNil(board.data(forType: .rtf))
        XCTAssertNil(board.data(forType: .png))
    }

    func testPeekEditOpensManagerWithSelectedPhrase() {
        openPeek()
        let clipboardChip = app.buttons["剪贴板"]
        XCTAssertTrue(clipboardChip.waitForExistence(timeout: 3))
        let entry = peekEntry("带日期")
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.rightClick()
        let action = app.menuItems["在管理中编辑…"]
        XCTAssertTrue(action.waitForExistence(timeout: 3))
        action.click()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(clipboardChip.waitForNonExistence(timeout: 3))
        let title = window.textFields["给短语起个名字（可留空）"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertEqual(title.value as? String, "带日期")
    }

    func testClipboardURLWithoutPlainTextAppearsInHistory() throws {
        let board = try XCTUnwrap(testPasteboard)
        let address = "https://example.org/only-url"
        board.clearContents()
        XCTAssertTrue(board.setString(address, forType: .URL))
        XCTAssertFalse(board.types?.contains(.string) == true)
        openPeek()
        let clipboardChip = app.buttons["剪贴板"]
        XCTAssertTrue(clipboardChip.waitForExistence(timeout: 3))
        clipboardChip.click()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "only-url")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertEqual(board.string(forType: .URL), address)
    }

    func testClipboardEntrySavesAsPhrase() throws {
        let pasteboard = try XCTUnwrap(testPasteboard)
        pasteboard.clearContents()
        pasteboard.setString("剪贴板转短语测试", forType: .string)

        openPeek()
        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))

        let clipboardChip = app.buttons["剪贴板"]
        XCTAssertTrue(clipboardChip.waitForExistence(timeout: 3))
        clipboardChip.click()

        let entry = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "剪贴板转短语测试")
        ).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "clipboard history should pick up the text")
        XCTAssertTrue(app.textFields["搜索剪贴板历史"].exists)
        entry.rightClick()

        let saveItem = app.menuItems["保存为短语…"]
        XCTAssertTrue(saveItem.waitForExistence(timeout: 3))
        saveItem.click()

        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let titles = try storedPhrases().compactMap { $0["title"] as? String }
        let contents = try storedPhrases().compactMap { $0["content"] as? String }
        XCTAssertTrue(titles.contains("剪贴板转短语测试") || contents.contains("剪贴板转短语测试"))
    }

    func testPeekRejectsChangedTargetUntilReopened() throws {
        relaunch(
            accessibility: "granted",
            additionalEnvironment: [
                "QUICKREPLY_UITEST_RECEIVER": "1", "QUICKREPLY_UITEST_PEEK_TARGET_CHANGE": "1",
            ])
        let receiver = app.textViews["isolatedPasteTarget"]
        XCTAssertTrue(receiver.waitForExistence(timeout: 5))
        let before = try XCTUnwrap(try storedUseCount(of: "问候开场"))
        let version = try primePasteboardWithMissingFormat()
        openPeek()
        peekEntry("问候开场").click()
        XCTAssertTrue(app.textFields["搜索短语"].waitForNonExistence(timeout: 3))

        openPeek()
        XCTAssertEqual(testPasteboard.changeCount, version)
        XCTAssertEqual(receiver.value as? String, "")
        XCTAssertEqual(try storedUseCount(of: "问候开场"), before)
        let expected = try XCTUnwrap(
            try storedPhrases().first { $0["title"] as? String == "稍后回复" }?["content"] as? String)
        peekEntry("稍后回复").click()
        let pasted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expected), object: receiver)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        XCTAssertEqual(testPasteboard.string(forType: .string), expected)
        XCTAssertEqual(try storedUseCount(of: "问候开场"), before)
    }

    func testFillWithoutAccessibilityShowsPermissionGuide() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_RECEIVER": "1"])
        let before = try XCTUnwrap(try storedUseCount(of: "问候开场"))
        let board = try XCTUnwrap(testPasteboard)
        let version = try primePasteboardWithMissingFormat()
        let receiver = app.textViews["isolatedPasteTarget"]
        XCTAssertTrue(receiver.waitForExistence(timeout: 5))
        openPeek()
        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // Click a row to fill; no keystrokes, so no IME consent dialog.
        peekEntry("问候开场").click()

        // The test application simulates denial without invoking the system permission API.
        let alert = app.dialogs.containing(.staticText, identifier: "需要“辅助功能”权限").firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "permission guide should appear")
        XCTAssertTrue(alert.staticTexts["需要“辅助功能”权限"].exists)
        let later = alert.buttons["稍后"]
        XCTAssertTrue(later.wait(for: \.isHittable, toEqual: true, timeout: 5))
        later.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertEqual(board.changeCount, version)
        XCTAssertEqual(receiver.value as? String, "")
        XCTAssertEqual(try storedUseCount(of: "问候开场"), before)
    }

    /// The granted branch of the permission gate must also run on any machine:
    /// the fill pipeline completes and no guide appears.
    func testFillWithGrantedAccessibilitySkipsPermissionGuide() throws {
        relaunch(accessibility: "granted", additionalEnvironment: ["QUICKREPLY_UITEST_RECEIVER": "1"])
        let before = try XCTUnwrap(try storedUseCount(of: "问候开场"))
        let expected = try XCTUnwrap(
            try storedPhrases().first { $0["title"] as? String == "问候开场" }?["content"] as? String)
        let board = try XCTUnwrap(testPasteboard)
        let version = try primePasteboardWithMissingFormat()
        let receiver = app.textViews["isolatedPasteTarget"]
        XCTAssertTrue(receiver.waitForExistence(timeout: 5))
        XCTAssertEqual(receiver.value as? String, "")

        openPeek()
        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        peekEntry("问候开场").click()

        // Usage is recorded only after the gate lets the fill through.
        let deadline = Date().addingTimeInterval(5)
        var after = before
        while Date() < deadline {
            after = (try? storedUseCount(of: "问候开场")) ?? after
            if after == before + 1 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(after, before + 1, "a granted fill should record usage")
        XCTAssertTrue(search.waitForNonExistence(timeout: 3))
        XCTAssertNotEqual(board.changeCount, version)
        XCTAssertEqual(board.string(forType: .string), expected)
        XCTAssertNil(board.data(forType: .png))
        XCTAssertEqual(receiver.value as? String, expected, "the text view must receive exactly the selected content")
        // The receiver itself is an AX dialog. Only an actual permission guide should fail this check.
        XCTAssertFalse(app.staticTexts["需要“辅助功能”权限"].exists)
        XCTAssertFalse(app.staticTexts["填入失败"].exists)
    }

    func testVariableMemoryCanBeDisabledAndClearedWithoutChangingFill() throws {
        relaunch(
            accessibility: "granted",
            additionalEnvironment: [
                "QUICKREPLY_UITEST_RECEIVER": "1", "QUICKREPLY_UITEST_TEMPLATE": "{称呼=来宾} {订单=甲}",
            ])
        func form() -> XCUIElement {
            statusItem().rightClick()
            app.menuItems["quickPhrases"].click()
            app.menuItems["quickGroup_模板验证"].click()
            app.menuItems["多变量模板"].click()
            let dialog = app.dialogs.containing(.staticText, identifier: "填写短语变量").firstMatch
            XCTAssertTrue(dialog.waitForExistence(timeout: 5))
            return dialog
        }
        func submit(_ dialog: XCUIElement, count: Int) {
            dialog.buttons["填入"].click()
            XCTAssertTrue(dialog.waitForNonExistence(timeout: 3))
            let saved = XCTNSPredicateExpectation(
                predicate: NSPredicate { [weak self] _, _ in
                    (try? self?.storedUseCount(of: "多变量模板")) == count
                }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
        }
        let first = form()
        first.checkBoxes["记住此次填写"].click()
        submit(first, count: 1)
        XCTAssertEqual(app.textViews["isolatedPasteTarget"].value as? String, "来宾 甲")
        XCTAssertNil(try storedPhrases().first { $0["title"] as? String == "多变量模板" }?["lastVariables"])
        let second = form()
        second.checkBoxes["订单 不记忆"].click()
        submit(second, count: 2)
        let row = try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == "多变量模板" })
        XCTAssertEqual(row["lastVariables"] as? [String: String], ["称呼": "来宾"])
        XCTAssertEqual(row["neverRememberVariables"] as? [String], ["订单"])
        let third = form()
        XCTAssertTrue(isOn(third.checkBoxes["订单 不记忆"]))
        third.buttons["取消"].click()
        XCTAssertTrue(third.waitForNonExistence(timeout: 3))
        openManager()
        let menu = app.windows["\(appDisplayName) · 短语管理"].menuButtons["exportMenu"]
        for action in ["取消", "清除"] {
            menu.click()
            let clear = menu.menuItems["清除变量记忆…"]
            XCTAssertTrue(clear.wait(for: \.isHittable, toEqual: true, timeout: 3))
            clear.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            let dialog = app.dialogs.containing(.staticText, identifier: "清除所有短语的变量记忆？").firstMatch
            XCTAssertTrue(dialog.waitForExistence(timeout: 5))
            dialog.buttons[action].click()
            XCTAssertTrue(dialog.waitForNonExistence(timeout: 3))
            let saved = try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == "多变量模板" })
            XCTAssertEqual(saved["lastVariables"] == nil, action == "清除")
            XCTAssertEqual(saved["neverRememberVariables"] as? [String], ["订单"])
        }
    }

    func testOrderFormInLightAppearance() throws { try checkOrderForm(dark: false) }

    func testOrderFormInDarkAppearance() throws { try checkOrderForm(dark: true) }

    private func checkOrderForm(dark: Bool) throws {
        if dark { selectAnnotationAppearance(dark: true) }
        let template =
            "{#表单}状态：{#选择:状态|待处理|已发货}"
            + "{#如果:状态=已发货}，单号{单号=AX2}{#结束}{#可选:提醒}，请查收{#结束}"
        relaunch(
            accessibility: "granted",
            additionalEnvironment: [
                "QUICKREPLY_UITEST_RECEIVER": "1", "QUICKREPLY_UITEST_TEMPLATE": template,
            ])
        let target = app.textViews["isolatedPasteTarget"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        statusItem().rightClick()
        app.menuItems["quickPhrases"].click()
        app.menuItems["quickGroup_模板验证"].click()
        app.menuItems["多变量模板"].click()
        let dialog = app.dialogs.containing(.staticText, identifier: "填写回复表单").firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        keepAppearance(of: dialog, name: "OrderForm")
        XCTAssertEqual(target.value as? String, "")
        let picker = dialog.popUpButtons["formField_状态"]
        let tracking = dialog.textFields["formField_单号"]
        XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(tracking.exists)
        XCTAssertTrue(dialog.staticTexts["状态：待处理"].exists)
        picker.click()
        app.menuItems["已发货"].click()
        XCTAssertTrue(tracking.waitForExistence(timeout: 3))
        XCTAssertEqual(tracking.value as? String, "AX2")
        let privateField = dialog.checkBoxes["单号 不记忆"]
        XCTAssertTrue(privateField.isHittable)
        XCTAssertFalse(isOn(privateField))
        privateField.click()
        XCTAssertTrue(isOn(privateField))
        dialog.checkBoxes["formField_提醒"].click()
        let expected = "状态：已发货，单号AX2，请查收"
        XCTAssertTrue(dialog.staticTexts[expected].waitForExistence(timeout: 3))
        XCTAssertTrue(isOn(privateField))
        XCTAssertFalse(isOn(dialog.checkBoxes["提醒 不记忆"]))
        XCTAssertFalse(isOn(dialog.checkBoxes["状态 不记忆"]))
        keepAppearance(of: dialog, name: "OrderChoice")
        if dark {
            dialog.checkBoxes["记住此次填写"].click()
            XCTAssertFalse(isOn(dialog.checkBoxes["记住此次填写"]))
            dialog.buttons["取消"].click()
            XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
            XCTAssertEqual(try storedUseCount(of: "多变量模板"), 0)
            XCTAssertEqual(target.value as? String, "")
            return
        }
        XCTAssertTrue(isOn(privateField))
        dialog.buttons["填入"].click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        let row = try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == "多变量模板" })
        XCTAssertEqual(row["useCount"] as? Int, 1)
        XCTAssertEqual(row["lastVariables"] as? [String: String], ["状态": "已发货", "提醒": "是"])
        XCTAssertEqual(row["neverRememberVariables"] as? [String], ["单号"])
    }

    func testManagerAppendsFormExamplesAndKeepsBody() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        let menu = window.menuButtons["appendForm"]
        XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let title = try XCTUnwrap(window.textFields["给短语起个名字（可留空）"].value as? String)
        func stored() throws -> String {
            try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == title }?["content"] as? String)
        }
        let original = try stored()
        let items = [
            "订单进度示例", "单行文本", "多行文本", "下拉选项", "复选框", "日期", "时间", "数值", "可选段落",
            "条件段落（等于）", "条件段落（不等于）",
        ]
        for label in items {
            menu.click()
            let choice = menu.menuItems[label]
            XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 3), label)
            choice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            XCTAssertTrue(choice.waitForNonExistence(timeout: 3))
        }
        window.buttons["保存"].click()
        XCTAssertTrue(window.staticTexts["已保存"].waitForExistence(timeout: 5))
        let saved = try stored()
        XCTAssertTrue(saved.hasPrefix("{#表单}" + original))
        for code in ["#选择:", "#单行:", "#多行:", "#勾选:", "#日期:", "#时间:", "#数值:", "#可选:", "#如果:状态=", "#如果:状态!="] {
            XCTAssertTrue(saved.contains(code), code)
        }
        XCTAssertEqual(saved.components(separatedBy: "{#表单}").count, 2)
    }

    func testEmptyFormBlocksSubmissionUntilOptionalSectionIsEnabled() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_TEMPLATE": "{#表单}{#可选:备注}{#多行:说明=收到}{#结束}"])
        statusItem().rightClick()
        app.menuItems["quickPhrases"].click()
        app.menuItems["quickGroup_模板验证"].click()
        app.menuItems["多变量模板"].click()
        let dialog = app.dialogs.containing(.staticText, identifier: "填写回复表单").firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        let submit = dialog.buttons["填入"]
        XCTAssertFalse(submit.isEnabled)
        let optionalPrivacy = dialog.checkBoxes["备注 不记忆"]
        XCTAssertFalse(isOn(optionalPrivacy))
        optionalPrivacy.click()
        XCTAssertTrue(isOn(optionalPrivacy))
        dialog.checkBoxes["formField_备注"].click()
        XCTAssertTrue(submit.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        XCTAssertTrue(isOn(optionalPrivacy))
        let notePrivacy = dialog.checkBoxes["说明 不记忆"]
        XCTAssertFalse(isOn(notePrivacy))
        notePrivacy.click()
        XCTAssertTrue(isOn(notePrivacy))
        optionalPrivacy.click()
        XCTAssertFalse(isOn(optionalPrivacy))
        XCTAssertTrue(isOn(notePrivacy))
        XCTAssertTrue(dialog.textViews.firstMatch.isHittable)
        dialog.textViews.firstMatch.click()
        dialog.buttons["取消"].click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try storedUseCount(of: "多变量模板"), 0)
    }

    func testTemplateDefaultsReachIsolatedNativeReceiver() throws {
        let template = (1...8).map { "{field\($0)=值\($0)}" }.joined(separator: " ")
        let expected = (1...8).map { "值\($0)" }.joined(separator: " ")
        relaunch(
            accessibility: "granted",
            additionalEnvironment: [
                "QUICKREPLY_UITEST_RECEIVER": "1", "QUICKREPLY_UITEST_TEMPLATE": template,
            ])
        let target = app.textViews["isolatedPasteTarget"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        statusItem().rightClick()
        app.menuItems["quickPhrases"].click()
        app.menuItems["quickGroup_模板验证"].click()
        app.menuItems["多变量模板"].click()
        let dialog = app.dialogs.containing(.staticText, identifier: "填写短语变量").firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        XCTAssertEqual(target.value as? String, "")
        let fill = dialog.buttons["填入"]
        XCTAssertTrue(fill.wait(for: \.isHittable, toEqual: true, timeout: 5))
        fill.click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        XCTAssertEqual(testPasteboard.string(forType: .string), expected)
        XCTAssertEqual(try storedUseCount(of: "多变量模板"), 1)
    }

    func testCustomGlobalHotkeyOpensPanel() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_GROUPS": #"["工作"]"#])
        openSettings()
        let settings = app.windows["\(appDisplayName) 设置"]
        let position = settings.popUpButtons.matching(NSPredicate(format: "value == %@", "菜单栏图标下方")).firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 3))
        position.click()
        app.menuItems["鼠标指针附近"].click()
        let anchor = settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        anchor.click()
        // Seeded through launch arguments, so it cannot clash with production.
        pressVirtualShortcut(.peek)

        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "global hotkey should open the peek panel")
        XCTAssertTrue(peekEntry("导入样例0").waitForExistence(timeout: 3))
        let panel = keepPeekAppearance(name: "Peek-Pointer")
        XCTAssertTrue(panel.contains(search.frame), "the initial hotkey layout must not clip the search field")
        XCTAssertTrue(panel.contains(app.buttons["peekActions"].frame), "the complete action button must fit")
        let last = peekEntry("导入样例0").frame
        let firstFilter = app.buttons["全部"].frame
        let lastFilter = app.buttons["剪贴板"].frame
        app.buttons["收藏"].click()
        XCTAssertTrue(app.staticTexts["1 条"].waitForExistence(timeout: 3))
        search.click()
        let filtered = keepPeekAppearance(name: "Peek-Pointer-Favorite")
        XCTAssertEqual(panel.midX, anchor.screenPoint.x, accuracy: 2)
        XCTAssertEqual(panel.minY, anchor.screenPoint.y + 10, accuracy: 2)
        XCTAssertEqual(firstFilter.midY, lastFilter.midY, accuracy: 1)
        XCTAssertTrue(panel.contains(last))
        XCTAssertLessThanOrEqual(panel.maxY - last.maxY, 64, "avoid an empty space before the footer")
        XCTAssertEqual(filtered.minY, panel.minY, accuracy: 1)
        XCTAssertLessThan(filtered.height, panel.height)
        XCTAssertTrue(peekEntry("问候开场").isHittable)
        app.buttons["peekActions"].click()
        XCTAssertTrue(app.textFields["搜索操作"].waitForExistence(timeout: 3))
        let palette = keepActionSurface("ActionPointerList")
        XCTAssertEqual(palette.minX, panel.minX, accuracy: 1)
        XCTAssertEqual(palette.minY, panel.minY, accuracy: 1)
        app.buttons["peekAction-preview"].click()
        let preview = app.descendants(matching: .any)["peekPreviewSurface"]
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        let expanded = keepActionSurface("ActionPointer", width: 800)
        let actions = app.descendants(matching: .any)["peekActionSurface"]
        XCTAssertEqual(expanded.minX, panel.minX, accuracy: 1)
        XCTAssertEqual(expanded.minY, panel.minY, accuracy: 1)
        XCTAssertEqual(actions.frame.midX, palette.midX, accuracy: 1)
        XCTAssertEqual(app.buttons["peekBack"].frame.minX, panel.minX + 16, accuracy: 1)
        XCTAssertEqual(preview.frame.midX - actions.frame.midX, 400, accuracy: 1)
        XCTAssertGreaterThanOrEqual(preview.frame.minX, 8)
        XCTAssertLessThanOrEqual(preview.frame.maxX, try XCTUnwrap(NSScreen.main).frame.width - 8)
        app.buttons["peekBack"].click()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 3))
        XCTAssertEqual(keepActionSurface("ActionPointerCollapse"), palette)
        app.buttons["peekBack"].click()
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        XCTAssertEqual(keepPeekAppearance(name: "ActionPointerReturn"), filtered)
        XCTAssertTrue(app.staticTexts["1 条"].exists)
    }

    // MARK: - Helpers

    /// Opens the capture overlay from the status menu; UI-test mode stubs the
    /// capture and permission gate, so no TCC dialog can block this.
    private func openCaptureOverlay() -> XCUIElement {
        let item = statusMenuItem("captureAreaClicked", name: "screenshot")
        // A menu-item click can stop at hover while the new agent settles.
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5))
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5), "the screenshot menu must close")
        let overlay = app.descendants(matching: .any)["captureOverlay"]
        XCTAssertTrue(overlay.waitForExistence(timeout: 10), "screenshot overlay should open")
        return overlay
    }

    /// Drags out a region in the middle of the overlay so the quick bar shows.
    /// `press(forDuration:thenDragTo:)` posts no events here (macOS 27); the
    /// click-and-drag variant is the one that reaches the borderless overlay.
    private func dragSelection(in overlay: XCUIElement) {
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).click(
            forDuration: 0.1,
            thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    }

    /// A peek list row carrying `title` in its accessibility label.
    private func peekEntry(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", title)
        ).firstMatch
    }

    // The host matches this activity to the active test and uses only the guest's virtual keyboard.
    private enum Shortcut: String { case peek, capture }

    private func pressVirtualShortcut(_ shortcut: Shortcut) {
        XCTContext.runActivity(named: "QuickReply virtual keyboard \(shortcut.rawValue)") { _ in }
    }

    /// Closes an open status menu by clicking the status item, avoiding the
    /// typeKey IME consent dialog. A click that opens the peek is toggled shut.
    private func dismissStatusMenu() {
        statusItem().click()
        if app.textFields["搜索短语"].waitForExistence(timeout: 1) { statusItem().click() }
    }

    private func assertToggleSurvivesRelaunch(_ identifier: String) {
        func settingsToggle() -> XCUIElement {
            openSettings()
            let window = app.windows["\(appDisplayName) 设置"]
            XCTAssertTrue(window.waitForExistence(timeout: 5))
            let toggle = window.switches[identifier]
            XCTAssertTrue(toggle.waitForExistence(timeout: 3), identifier)
            return toggle
        }

        let toggle = settingsToggle()
        let before = isOn(toggle)
        toggle.click()
        relaunch()
        XCTAssertEqual(isOn(settingsToggle()), !before, "\(identifier) should persist across relaunch")
    }

    private func isOn(_ toggle: XCUIElement) -> Bool {
        if let number = toggle.value as? NSNumber { return number.boolValue }
        return (toggle.value as? String) == "1"
    }

    /// Relaunches the app with pinned test-mode behavior, so both permission
    /// branches and the scrolling HUD run deterministically on every machine.
    private func relaunch(
        accessibility: String = "denied",
        additionalEnvironment: [String: String] = [:]
    ) {
        app.terminate()
        app.launchEnvironment["QUICKREPLY_UITEST_ACCESSIBILITY"] = accessibility
        for (key, value) in additionalEnvironment {
            app.launchEnvironment[key] = value
        }
        app.launch()
        _ = statusItem()
    }

    /// Opens the overlay from the status menu's scrolling-capture entry.
    private func openScrollingCaptureOverlay() -> XCUIElement {
        statusMenuItem("captureScrollingClicked", name: "scrolling screenshot").click()
        let overlay = app.descendants(matching: .any)["captureOverlay"]
        XCTAssertTrue(overlay.waitForExistence(timeout: 10), "scrolling capture overlay should open")
        return overlay
    }

    private func openPeek() {
        for _ in 0..<3 {
            statusItem().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            if app.textFields["搜索短语"].waitForExistence(timeout: 3) { return }
            // A late panel opened on the second click; toggle it closed. Clicking
            // the status item avoids typeKey, which trips the IME consent dialog.
            statusItem().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            let dismissed = Date().addingTimeInterval(2)
            while app.textFields["搜索短语"].exists && Date() < dismissed {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
        }
        XCTFail("peek panel should show its search field")
    }

    private func openSettings() {
        // The status-menu click occasionally lands while the freshly launched
        // agent is still settling, so retry before letting the caller assert.
        let window = app.windows["\(appDisplayName) 设置"]
        for _ in 0..<3 {
            statusMenuItem("settingsClicked", name: "settings").click()
            if window.waitForExistence(timeout: 3) { return }
        }
    }

    /// The status menu occasionally fails to open from an inactive agent's
    /// right click; close and retry before failing.
    private func statusMenuItem(_ identifier: String, name: String) -> XCUIElement {
        let item = app.menuItems[identifier]
        for _ in 0..<3 {
            statusItem().rightClick()
            if item.waitForExistence(timeout: 3) { return item }
            // Clicking the status item dismisses a stray menu without typeKey.
            statusItem().click()
            let dismissed = Date().addingTimeInterval(2)
            while app.menuItems.firstMatch.exists && Date() < dismissed {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
        }
        XCTFail("context menu should list \(name) entry")
        return item
    }

    private func storedPhrases() throws -> [[String: Any]] {
        let file = supportDir.appendingPathComponent("phrases.json")
        let data = try Data(contentsOf: file)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func storedUseCount(of title: String) throws -> Int? {
        try storedPhrases().first { ($0["title"] as? String) == title }?["useCount"] as? Int
    }

    /// Draft saves are debounced, so poll the file until the row shows the value.
    private func waitForStoredGroup(
        of title: String, toEqual expected: String?, timeout: TimeInterval = 3
    ) throws -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let row = try storedPhrases().first { ($0["title"] as? String) == title }
            if let row, expected == nil ? row["group"] == nil : row["group"] as? String == expected {
                return row
            }
            guard Date() < deadline else {
                let actual = row.map { String(describing: $0["group"]) } ?? "missing row"
                print("Stored group for \(title) expected \(String(describing: expected)), found \(actual)")
                return nil
            }
            RunLoop.current.run(until: min(deadline, Date().addingTimeInterval(0.1)))
        }
    }

    private func statusItem() -> XCUIElement {
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "menu bar item should exist")
        // Right after a relaunch the item can report a stale frame; clicking it
        // then lands at the menu bar's far left and opens the Apple menu.
        if !item.isHittable {
            XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 3), "menu bar item should be hittable")
        }
        return item
    }

    private func openManager() {
        // The same title exists in the app's main menu; the status item's item
        // is identified by its action selector.
        statusMenuItem("manageClicked", name: "manager").click()
    }

    func testScreenshotDenialKeepsClipboard() throws {
        try verifyScreenRecordingDenial(entry: "captureAreaClicked", dark: false)
    }

    func testScrollCaptureDenialKeepsClipboard() throws {
        try verifyScreenRecordingDenial(entry: "captureScrollingClicked", dark: true)
    }

    private func verifyScreenRecordingDenial(entry: String, dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCREEN_RECORDING": "denied"])
        let version = try primePasteboardWithMissingFormat()
        let item = statusMenuItem(entry, name: "capture")
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5))
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        let overlay = app.descendants(matching: .any)["captureOverlay"]
        let alert = app.dialogs.containing(.staticText, identifier: "需要“屏幕录制”权限").firstMatch
        let presented = alert.waitForExistence(timeout: 5)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = dark ? "RecordingDenied-Dark" : "RecordingDenied-Light"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertTrue(presented, "the application should explain the simulated denial")
        XCTAssertFalse(overlay.exists)
        let message = alert.staticTexts.matching(
            NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", appDisplayName, "重新启动应用"))
        XCTAssertTrue(message.firstMatch.exists)
        XCTAssertTrue(alert.buttons["打开系统设置"].exists)
        app.activate()
        let later = alert.buttons["稍后"]
        XCTAssertTrue(later.wait(for: \.isHittable, toEqual: true, timeout: 5))
        later.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        // AppKit retains the disabled status menu in the AX tree until the modal action returns.
        XCTAssertTrue(item.waitForNonExistence(timeout: 5))
        XCTAssertFalse(overlay.exists)
        XCTAssertEqual(testPasteboard.changeCount, version)
        XCTAssertEqual(testPasteboard.data(forType: .png), Data("previous-png".utf8))
    }

    /// Both screenshot entries must be listed in the status menu.
    func testStatusMenuListsScreenshotEntries() {
        XCTAssertTrue(
            statusMenuItem("captureAreaClicked", name: "screenshot").exists,
            "status menu should expose the screenshot entry")
        dismissStatusMenu()

        XCTAssertTrue(
            statusMenuItem("captureScrollingClicked", name: "scrolling screenshot").exists,
            "status menu should expose the scrolling-screenshot entry")
        dismissStatusMenu()
    }

    /// The entry must open the overlay (UI-test mode stubs TCC and capture),
    /// and right-click must cancel it (Esc is not the only way out).
    func testScreenshotEntryOpensOverlayAndRightClickCancels() throws {
        let version = try primePasteboardWithMissingFormat()
        let overlay = openCaptureOverlay()
        XCTAssertNotEqual(testPasteboard.changeCount, version)
        XCTAssertTrue(testPasteboard.types?.isEmpty ?? true)

        overlay.rightClick()
        XCTAssertTrue(
            overlay.waitForNonExistence(timeout: 3), "right click should cancel the capture overlay")
        XCTAssertTrue(testPasteboard.types?.isEmpty ?? true)
    }

    private func hasNewPNG(since version: Int) -> Bool {
        testPasteboard.changeCount != version && testPasteboard.data(forType: .png) != nil
    }

    private func primePasteboardWithMissingFormat() throws -> Int {
        let board = try XCTUnwrap(testPasteboard)
        let missing = NSPasteboard.PasteboardType("com.cacr92.test.unavailable")
        board.declareTypes([.png, missing], owner: nil)
        XCTAssertTrue(board.setData(Data("previous-png".utf8), forType: .png))
        let previous = try XCTUnwrap(board.pasteboardItems?.first)
        XCTAssertTrue(previous.types.contains(missing))
        XCTAssertNil(previous.data(forType: missing))
        let version = board.changeCount
        XCTAssertFalse(hasNewPNG(since: version), "a prior pasteboard item must not count as this copy")
        return version
    }

    private func assertScreenshotCopy(since version: Int, screenSize: CGSize, hasBlueRectangle: Bool = false) throws {
        let updated = XCTNSPredicateExpectation(
            predicate: NSPredicate { [weak self] _, _ in self?.hasNewPNG(since: version) == true }, object: nil)
        let result = XCTWaiter.wait(for: [updated], timeout: 10)
        let outcome = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        outcome.name = "ScreenshotCopyResult"
        outcome.lifetime = .keepAlways
        add(outcome)
        XCTAssertEqual(result, .completed)
        let data = try XCTUnwrap(testPasteboard.data(forType: .png))
        let png = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        png.name = "CopiedSelection"
        png.lifetime = .keepAlways
        add(png)
        let rep = try XCTUnwrap(decodePNG(data))
        assertSelectionSize(rep, screenSize: screenSize)
        if hasBlueRectangle {
            // The synthetic background is gray. A horizontal scan crosses both blue vertical edges.
            let blue = (0..<rep.pixelsWide).contains { x in
                guard let color = rep.colorAt(x: x, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { return false }
                return color.blueComponent - color.redComponent > 0.4
            }
            XCTAssertTrue(blue, "copied pixels must contain the chosen blue stroke")
        }
    }

    /// Dragging out a region must reveal the quick bar, and its copy button
    /// must put the PNG on the clipboard without a key press.
    func testScreenshotSelectionShowsQuickBarAndCopies() throws {

        let overlay = openCaptureOverlay()
        let screenSize = overlay.frame.size
        dragSelection(in: overlay)

        let copy = app.buttons["copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "quick bar should appear under the selection")
        XCTAssertTrue(app.buttons["text"].exists, "quick bar should offer a text tool")
        let version = try primePasteboardWithMissingFormat()
        copy.click()

        try assertScreenshotCopy(since: version, screenSize: screenSize)
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3), "copying should dismiss the overlay")
    }

    func testClippedWindowHoverMatchesTheSmallestSelectableWidth() throws {
        relaunch(additionalEnvironment: [
            "QUICKREPLY_UITEST_SCALED_FREEZE": "1", "QUICKREPLY_UITEST_EDGE_WINDOWS": "1",
        ])
        let overlay = openCaptureOverlay()
        let origin = overlay.coordinate(withNormalizedOffset: .zero)
        let thin = origin.withOffset(CGVector(dx: 2, dy: 200))
        let usable = origin.withOffset(CGVector(dx: 4, dy: 450))
        func rimContrast(at y: CGFloat) throws -> CGFloat {
            let image = try XCTUnwrap(decodePNG(overlay.screenshot().pngRepresentation))
            let scale = CGFloat(image.pixelsWide) / overlay.frame.width
            func red(_ x: CGFloat) throws -> CGFloat {
                try XCTUnwrap(image.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)).redComponent
            }
            return try abs(red(1) - red(32))
        }
        usable.hover()
        // Discovery and the first hover repaint can finish after XCTest reports the app idle.
        let highlighted = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                guard let contrast = try? rimContrast(at: 440) else { return false }
                return contrast > 0.1
            }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [highlighted], timeout: 5), .completed)
        thin.hover()
        XCTAssertLessThan(try rimContrast(at: 190), 0.03)
        thin.click()
        XCTAssertFalse(app.buttons["copy"].exists)
        let vanished = origin.withOffset(CGVector(dx: 4, dy: 280))
        vanished.hover()
        XCTAssertLessThan(try rimContrast(at: 280), 0.03)
        vanished.click()
        XCTAssertFalse(app.buttons["copy"].exists)
        keepAppearance(of: overlay, name: "VanishedWindow")
        usable.hover()
        usable.click()
        XCTAssertTrue(app.buttons["copy"].waitForExistence(timeout: 3))
        app.buttons["copy"].click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 5))
        let image = try XCTUnwrap(decodePNG(try XCTUnwrap(testPasteboard.data(forType: .png))))
        XCTAssertEqual(image.pixelsWide, 8)
        XCTAssertEqual(image.pixelsHigh, 250)
    }

    func testScreenshotUsesBothFrozenPixelScales() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCALED_FREEZE": "1"])
        let overlay = openCaptureOverlay()
        let size = overlay.frame.size
        dragSelection(in: overlay)
        XCTAssertTrue(app.buttons["rectangle"].waitForExistence(timeout: 5))
        app.buttons["rectangle"].click()
        app.buttons["color:blue"].click()
        app.buttons["lineWidth:12"].click()
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.33)).click(
            forDuration: 0.1,
            thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.43)))
        let version = try primePasteboardWithMissingFormat()
        app.buttons["copy"].click()
        try assertScreenshotCopy(
            since: version,
            screenSize: CGSize(width: size.width, height: size.height * 1.25), hasBlueRectangle: true)
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
    }

    func testFailedFreezePreservesClipboardAndClosesSelection() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_MISSING_FREEZE": "1"])
        for command in ["copy", "edit"] {
            let overlay = openCaptureOverlay()
            dragSelection(in: overlay)
            let version = try primePasteboardWithMissingFormat()
            app.buttons[command].click()
            XCTAssertTrue(overlay.waitForNonExistence(timeout: 5))
            let alert = app.dialogs.containing(.staticText, identifier: "截图失败").firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertTrue(alert.staticTexts["未能获得框选时的画面，请重新截图。"].exists)
            XCTAssertEqual(testPasteboard.changeCount, version)
            XCTAssertFalse(app.windows["\(appDisplayName) · 截图标注"].exists)
            app.activate()
            let ok = alert.buttons["好"]
            XCTAssertTrue(ok.wait(for: \.isHittable, toEqual: true, timeout: 5))
            ok.click()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        }
    }

    private func openScreenshotReply(dark: Bool) throws -> (XCUIElement, Int, String) {
        selectAnnotationAppearance(dark: dark)
        relaunch(
            accessibility: "granted",
            additionalEnvironment: [
                "QUICKREPLY_UITEST_OCR": "sample", "QUICKREPLY_UITEST_RECEIVER": "1",
                "QUICKREPLY_UITEST_TEMPLATE": "核对订单 {单号}",
            ])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let reply = app.buttons["replyWithText"]
        XCTAssertTrue(reply.wait(for: \.isHittable, toEqual: true, timeout: 4))
        let version = testPasteboard.changeCount
        reply.click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 50))
        let dialog = app.dialogs.containing(.staticText, identifier: "取字并回复").firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        XCTAssertEqual(testPasteboard.changeCount, version)
        let field = dialog.textViews["replySource"]
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 4))
        let sample = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(sample.contains("5827"), sample)
        XCTAssertTrue(dialog.staticTexts[sample].exists)
        XCTAssertFalse(dialog.checkBoxes["记住此次填写"].exists)
        keepAppearance(of: dialog, name: "OCRDirect")
        return (dialog, version, sample)
    }

    private func selectScreenshotNumber(in dialog: XCUIElement) {
        let source = dialog.textViews["replySource"]
        source.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 70, dy: 9)).doubleClick()
        let copy = dialog.buttons["replyCopy"]
        XCTAssertTrue(copy.wait(for: \.label, toEqual: "复制所选", timeout: 3))
    }

    func testScreenshotReplyUsesEditedFieldsWithoutSavingOrSending() throws {
        try checkScreenshotReply(dark: false)
    }

    func testScreenshotReplyCancelKeepsClipboardAndDraft() throws {
        try checkScreenshotReply(dark: true)
    }

    private func checkScreenshotReply(dark: Bool) throws {
        let (dialog, version, _) = try openScreenshotReply(dark: dark)
        let target = app.textViews["isolatedPasteTarget"]
        XCTAssertTrue(target.exists)
        let picker = dialog.popUpButtons["replyPhrase"]
        XCTAssertTrue(picker.isHittable)
        picker.click()
        app.menuItems["多变量模板"].click()
        let use = dialog.buttons["assign_单号"]
        XCTAssertTrue(use.wait(for: \.isHittable, toEqual: true, timeout: 4))
        selectScreenshotNumber(in: dialog)
        XCTAssertTrue(use.wait(for: \.label, toEqual: "填入所选", timeout: 3))
        use.click()
        let expected = "核对订单 5827"
        XCTAssertTrue(dialog.staticTexts[expected].waitForExistence(timeout: 4))
        XCTAssertEqual(dialog.textFields["formField_单号"].value as? String, "5827")
        keepAppearance(of: dialog, name: "OCRReply")
        XCTAssertEqual(target.value as? String, "")
        XCTAssertEqual(testPasteboard.changeCount, version)
        if dark {
            dialog.buttons["取消"].click()
            XCTAssertTrue(dialog.waitForNonExistence(timeout: 4))
            XCTAssertEqual(testPasteboard.changeCount, version)
            XCTAssertEqual(try storedUseCount(of: "多变量模板"), 0)
            XCTAssertEqual(target.value as? String, "")
            return
        }
        dialog.buttons["填入"].click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 4))
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        XCTAssertEqual(testPasteboard.string(forType: .string), expected)
        let row = try XCTUnwrap(try storedPhrases().first { $0["title"] as? String == "多变量模板" })
        XCTAssertEqual(row["useCount"] as? Int, 1)
        XCTAssertTrue((row["lastVariables"] as? [String: String] ?? [:]).isEmpty)
        XCTAssertEqual(target.value as? String, expected)
    }

    func testScreenshotReplyCopiesOnlySelectedText() throws {
        let (dialog, version, _) = try openScreenshotReply(dark: false)
        selectScreenshotNumber(in: dialog)
        dialog.buttons["replyCopy"].click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        XCTAssertNotEqual(testPasteboard.changeCount, version)
        XCTAssertEqual(testPasteboard.string(forType: .string), "5827")
        XCTAssertEqual(app.textViews["isolatedPasteTarget"].value as? String, "")
    }

    func testScreenshotReplyCreatesPhraseFromSource() throws {
        let (dialog, version, sample) = try openScreenshotReply(dark: true)
        dialog.buttons["replyCreate"].click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.windows["\(appDisplayName) · 短语管理"].waitForExistence(timeout: 5))
        let saved = try storedPhrases().filter { $0["content"] as? String == sample }
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(testPasteboard.changeCount, version)
        XCTAssertEqual(app.textViews["isolatedPasteTarget"].value as? String, "")
    }

    func testScreenshotReplyKeepsANewerCopy() throws {
        let (dialog, _, _) = try openScreenshotReply(dark: false)
        let version = try primePasteboardWithMissingFormat()
        dialog.buttons["填入"].click()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["填入失败"].waitForExistence(timeout: 5))
        XCTAssertEqual(testPasteboard.changeCount, version)
        XCTAssertEqual(app.textViews["isolatedPasteTarget"].value as? String, "")
        app.buttons["好"].click()
    }

    func testScreenshotRecognitionModeInLightAppearance() throws {
        try checkRecognitionMode(dark: false)
    }

    func testScreenshotRecognitionModeInDarkAppearance() throws {
        try checkRecognitionMode(dark: true)
    }

    private func checkRecognitionMode(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let settings = app.windows["\(appDisplayName) 设置"]
        let picker = settings.popUpButtons["screenshotTextMode"]
        keepAppearance(of: settings, name: "RecognitionOptions")
        XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertEqual(picker.value as? String, "自动")
        let choice = dark ? "快速识别" : "精细识别"
        picker.click()
        XCTAssertTrue(app.menuItems["自动"].exists)
        XCTAssertTrue(app.menuItems["精细识别"].exists)
        XCTAssertTrue(app.menuItems["快速识别"].exists)
        app.menuItems[choice].click()
        XCTAssertEqual(picker.value as? String, choice)
        keepAppearance(of: settings, name: "RecognitionChoice")
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_OCR": "sample"])
        openSettings()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, choice)
        settings.buttons[XCUIIdentifierCloseWindow].click()
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let board = try XCTUnwrap(testPasteboard)
        app.buttons["extractText"].click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 50))
        XCTAssertTrue(try XCTUnwrap(board.string(forType: .string)).contains("5827"))
    }

    func testScreenshotExtractsTextIntoPrivateClipboard() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_OCR": "sample"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let extract = app.buttons["extractText"]
        guard extract.waitForExistence(timeout: 4) else {
            XCTFail("Missing text extraction button")
            return
        }
        let board = try XCTUnwrap(testPasteboard)
        let version = try primePasteboardWithMissingFormat()
        extract.click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 50))
        let copied = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                board.changeCount != version && board.string(forType: .string)?.contains("5827") == true
            }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 5), .completed)
        XCTAssertNil(board.data(forType: .png))
        XCTAssertFalse(app.windows["\(appDisplayName) · 截图标注"].exists)
    }

    func testScreenshotRecognitionCanBeCancelledWithoutWriting() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_OCR": "cancel"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let version = try primePasteboardWithMissingFormat()
        let extract = app.buttons["extractText"]
        XCTAssertTrue(extract.waitForExistence(timeout: 5))
        extract.click()
        XCTAssertTrue(extract.waitForNonExistence(timeout: 3))
        XCTAssertTrue(overlay.exists)
        keepAppearance(of: overlay, name: "Hint-OCR")
        XCTAssertEqual(overlay.title, "正在提取文字 · Esc 取消")
        overlay.rightClick()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
        XCTAssertEqual(testPasteboard.changeCount, version)
        let next = openCaptureOverlay()
        XCTAssertTrue(testPasteboard.types?.isEmpty ?? true)
        XCTAssertFalse(app.staticTexts["未能复制文字"].exists)
        next.rightClick()
        XCTAssertTrue(next.waitForNonExistence(timeout: 3))
    }

    func testScreenshotEmptyRecognitionKeepsClipboard() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_OCR": "blank"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let version = try primePasteboardWithMissingFormat()
        app.buttons["extractText"].click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 50))
        let alert = app.dialogs.containing(.staticText, identifier: "未能复制文字").firstMatch
        guard alert.waitForExistence(timeout: 5) else {
            XCTFail("Expected recognition feedback for a blank selection")
            return
        }
        XCTAssertTrue(alert.staticTexts["选区内没有识别到清晰的文字，请重新框选。"].exists)
        XCTAssertEqual(testPasteboard.changeCount, version)
        app.activate()
        let confirm = alert.buttons["好"]
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
        confirm.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
    }

    func testChangedDisplayCancelsSelectionBeforeEditing() {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_DISPLAY_DISCONNECTED": "1"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let edit = app.buttons["edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
        let editor = app.windows["\(appDisplayName) · 截图标注"]
        guard !editor.waitForExistence(timeout: 3) else {
            XCTFail("A stale display selection opened the editor")
            return
        }
        let next = openCaptureOverlay()
        next.rightClick()
        XCTAssertTrue(next.waitForNonExistence(timeout: 3))
    }

    func testQuickBarAvoidsCutoutInLightAppearance() { checkCutoutPlacement(dark: false) }
    func testQuickBarAvoidsCutoutInDarkAppearance() { checkCutoutPlacement(dark: true) }

    private func checkCutoutPlacement(dark: Bool) {
        selectAnnotationAppearance(dark: dark)
        relaunch(additionalEnvironment: [
            "QUICKREPLY_UITEST_DISPLAY_CUTOUT": "1", "QUICKREPLY_UITEST_SCALED_FREEZE": "1",
        ])
        let overlay = openCaptureOverlay()
        let origin = overlay.coordinate(withNormalizedOffset: .zero)
        let width = overlay.frame.width
        origin.withOffset(CGVector(dx: width * 0.36, dy: 210)).click(
            forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: width * 0.1, dy: 5)))
        let handle = app.descendants(matching: .any)["quickBarDragHandle"]
        guard handle.waitForExistence(timeout: 5) else {
            XCTFail("Missing drag handle for the top-edge selection")
            return
        }
        let start = origin.withOffset(
            CGVector(
                dx: handle.frame.midX - overlay.frame.minX, dy: handle.frame.midY - overlay.frame.minY))
        start.click(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: width * 0.5, dy: 5)))
        keepAppearance(of: overlay, name: dark ? "NotchDark" : "NotchLight")
        XCTAssertGreaterThanOrEqual(handle.frame.minY - overlay.frame.minY, 32)
        XCTAssertLessThan(handle.frame.minY - overlay.frame.minY, 65)
        XCTAssertTrue(app.buttons["copy"].isHittable)
        overlay.rightClick()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
    }

    func testPrivacySelectionInLightAppearance() throws {
        try checkPrivacy(dark: false, editor: false)
    }

    func testPrivacySelectionInDarkAppearance() throws {
        try checkPrivacy(dark: true, editor: false)
    }

    func testPrivacyEditorInLightAppearance() throws {
        try checkPrivacy(dark: false, editor: true)
    }

    func testPrivacyEditorInDarkAppearance() throws {
        try checkPrivacy(dark: true, editor: true)
    }

    func testPrivacyExtractionReadsOnlyUncoveredRows() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_PRIVACY": "1"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["redact"].click()
        XCTAssertTrue(app.checkBoxes["privacyHit-1"].waitForExistence(timeout: 15))
        app.buttons["privacyApply"].click()
        XCTAssertTrue(app.buttons["extractText"].waitForExistence(timeout: 5))
        let board = try XCTUnwrap(testPasteboard)
        let version = board.changeCount
        app.buttons["extractText"].click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 50))
        let copied = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                board.changeCount != version && board.string(forType: .string) == "Reply"
            }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 5), .completed)
        XCTAssertNil(board.data(forType: .png))
    }

    func testPrivacyManualSelectionWithoutFrozenFrame() throws {
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["redact"].click()
        XCTAssertTrue(app.buttons["privacyManual"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["privacyApply"].isEnabled)
        app.buttons["privacyCancel"].click()
        XCTAssertFalse(app.buttons["undo"].isEnabled)
        app.buttons["redact"].click()
        app.buttons["privacyColor-blue"].click()
        app.buttons["privacyManual"].click()
        XCTAssertEqual(app.buttons["redact"].value as? String, "已选择")
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.34)).click(
            forDuration: 0.1,
            thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.46, dy: 0.46)))
        XCTAssertTrue(app.buttons["undo"].isEnabled)
        app.buttons["redact"].click()
        XCTAssertFalse(app.buttons["privacyManual"].exists)
        app.buttons["edit"].click()
        let editor = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let image = try copyDrawing(in: editor)
        let pixel = try XCTUnwrap(
            image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertEqual(pixel.alphaComponent, 1)
        XCTAssertGreaterThan(pixel.blueComponent - pixel.redComponent, 0.7)
    }

    func testPrivacyManualEditorWithNoText() throws {
        let editor = openDrawingEditor(tool: .select)
        editor.buttons["redact"].click()
        XCTAssertTrue(editor.buttons["privacyCancel"].waitForExistence(timeout: 5))
        XCTAssertFalse(editor.buttons["复制"].isEnabled)
        XCTAssertFalse(editor.buttons["保存"].isEnabled)
        editor.buttons["privacyCancel"].click()
        XCTAssertFalse(editor.buttons["撤销"].isEnabled)
        editor.buttons["redact"].click()
        XCTAssertTrue(editor.staticTexts["没有识别出文字，可手动框选。"].waitForExistence(timeout: 10))
        editor.buttons["privacyManual"].click()
        drawCenteredShape(in: editor)
        editor.buttons["redact"].click()
        XCTAssertFalse(editor.buttons["privacyManual"].exists)
        let image = try copyDrawing(in: editor)
        let pixel = try XCTUnwrap(
            image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertEqual(pixel.alphaComponent, 1)
        XCTAssertLessThan(max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent), 0.01)
    }

    private func checkPrivacy(dark: Bool, editor: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_PRIVACY": "1"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let surface = editor ? app.windows["\(appDisplayName) · 截图标注"] : overlay
        if editor {
            app.buttons["edit"].click()
            XCTAssertTrue(surface.waitForExistence(timeout: 10))
        }
        let name = editor ? "PrivacyEditor" : "PrivacySelection"
        keepAppearance(of: surface, name: name)
        let entry = app.buttons["redact"]
        XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 3))
        entry.click()
        let apply = app.buttons["privacyApply"]
        XCTAssertTrue(app.textFields["privacyKeyword"].waitForExistence(timeout: 3))
        let first = app.checkBoxes["privacyHit-0"]
        let second = app.checkBoxes["privacyHit-1"]
        XCTAssertTrue(second.waitForExistence(timeout: 15))
        keepAppearance(of: surface, name: name + "Options")
        XCTAssertTrue(isOn(first) && isOn(second))
        first.click()
        second.click()
        XCTAssertFalse(apply.isEnabled)
        app.buttons["privacyAll"].click()
        XCTAssertTrue(isOn(first) && isOn(second))
        if dark { app.buttons["privacyColor-white"].click() }
        if editor { first.click() }
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 3))
        let undo = app.buttons[editor ? "撤销" : "undo"]
        let redo = app.buttons[editor ? "重做" : "redo"]
        XCTAssertTrue(undo.isEnabled)
        undo.click()
        XCTAssertFalse(undo.isEnabled)
        XCTAssertTrue(redo.isEnabled)
        redo.click()
        keepAppearance(of: surface, name: name + "Applied")
        let version = try primePasteboardWithMissingFormat()
        app.buttons[editor ? "复制" : "copy"].click()
        XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
        let updated = XCTNSPredicateExpectation(
            predicate: NSPredicate { [weak self] _, _ in self?.hasNewPNG(since: version) == true }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed)
        let image = try XCTUnwrap(decodePNG(try XCTUnwrap(testPasteboard.data(forType: .png))))
        XCTAssertEqual(image.pixelsWide, 400, accuracy: 5)
        XCTAssertEqual(image.pixelsHigh, 280, accuracy: 5)
        for row in 0...2 {
            let shouldHide = row == 1 || (row == 0 && !editor)
            let value = dark ? 255 : 0
            let hidden = (50...96).allSatisfy { x in
                var components = [Int](repeating: 0, count: image.samplesPerPixel)
                image.getPixel(&components, atX: x, y: 44 + row * 84)
                return components == [value, value, value, 255]
            }
            XCTAssertEqual(hidden, shouldHide, "row \(row)")
        }
        XCTAssertNil(testPasteboard.string(forType: .string))
    }

    func testScreenshotNarrowQuickBarLight() {
        checkNarrowQuickBar(dark: false, width: 510)
    }

    func testScreenshotNarrowQuickBarDark() {
        checkNarrowQuickBar(dark: true, width: 600)
    }

    private func checkNarrowQuickBar(dark: Bool, width: Int) {
        selectAnnotationAppearance(dark: dark)
        relaunch(additionalEnvironment: [
            "QUICKREPLY_UITEST_OVERLAY_WIDTH": String(width), "QUICKREPLY_UITEST_SCALED_FREEZE": "1",
        ])
        let overlay = openCaptureOverlay()
        XCTAssertEqual(overlay.frame.width, CGFloat(width), accuracy: 1)
        dragSelection(in: overlay)
        let handle = app.descendants(matching: .any)["quickBarDragHandle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        keepAppearance(of: overlay, name: dark ? "Narrow-Dark" : "Narrow-Light")
        for id in ["extractText", "replyWithText", "copy", "edit", "close"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.exists && button.isHittable && overlay.frame.contains(button.frame), id)
        }
        let before = handle.frame
        let start = overlay.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: before.midX - overlay.frame.minX, dy: before.midY - overlay.frame.minY))
        start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -before.minX, dy: 60)))
        XCTAssertGreaterThan(handle.frame.minY, before.minY)
        let close = app.buttons["close"]
        guard close.isHittable && overlay.frame.contains(close.frame) else {
            overlay.rightClick()
            return XCTFail("the close button must remain accessible after dragging")
        }
        close.click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
    }

    /// The floating quick bar must be movable so it cannot block the region
    /// behind it while the selection is being adjusted.
    func testScreenshotQuickBarCanBeDragged() {
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)

        let handle = app.descendants(matching: .any)["quickBarDragHandle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5), "quick bar should offer a drag handle")
        let before = handle.frame
        // Drag through the overlay's coordinate space: XCUITest's element-level
        // press-drag misreads the borderless overlay as a scroll container.
        let overlayFrame = overlay.frame
        // The selection ends halfway down the display, leaving room for the bar below.
        XCTAssertGreaterThanOrEqual(before.minY, overlayFrame.midY + 7)
        XCTAssertLessThan(before.minY, overlayFrame.midY + 32)
        let origin = CGVector(
            dx: (handle.frame.midX - overlayFrame.minX) / overlayFrame.width,
            dy: (handle.frame.midY - overlayFrame.minY) / overlayFrame.height)
        let start = overlay.coordinate(withNormalizedOffset: origin)
        start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 50)))
        XCTAssertNotEqual(
            handle.frame.origin, before.origin, "dragging the handle should move the quick bar")
        XCTAssertEqual(handle.frame.minY - before.minY, 50, accuracy: 2)
        XCTAssertTrue(overlayFrame.contains(handle.frame))
        XCTAssertTrue(app.buttons["copy"].isHittable)

        overlay.rightClick()
    }

    /// The quick bar's close button must dismiss the overlay, and UI-test mode
    /// must never raise a screen-recording permission dialog.
    func testScreenshotQuickBarCloseButtonCancels() {
        let overlay = openCaptureOverlay()
        // `dialogs` also matches the overlay's own AX Dialog, so check the guide.
        XCTAssertFalse(app.staticTexts["需要“屏幕录制”权限"].exists, "UI tests must not raise a TCC dialog")

        dragSelection(in: overlay)
        let close = app.buttons["close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "quick bar should appear")
        close.click()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3), "close must dismiss the overlay")
    }

    /// The text tool types directly on the image at the click point; the old
    /// modal alert could not be clicked above the screen-level overlay.
    func testScreenshotTextToolShowsInlineEditor() throws {
        // The transparent field must not count wallpaper pixels as annotation ink.
        relaunch(additionalEnvironment: [
            "QUICKREPLY_UITEST_EDITOR_TEXT": "文字", "QUICKREPLY_UITEST_SCALED_FREEZE": "1",
        ])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)

        let text = app.buttons["text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click()
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).click()

        // NSTextView is exposed as a text view on current macOS; older systems
        // reported it as a text field, so accept either.
        let inlineEditor = app.textFields["annotationTextEditor"]
        let inlineTextView = app.textViews["annotationTextEditor"]
        XCTAssertTrue(
            inlineEditor.waitForExistence(timeout: 5) || inlineTextView.waitForExistence(timeout: 2),
            "the text tool should place an inline editor at the click point")
        XCTAssertFalse(
            app.staticTexts["需要“屏幕录制”权限"].exists, "text input must not open a modal dialog")
        let field = inlineTextView.exists ? inlineTextView : inlineEditor
        let before = try XCTUnwrap(NSBitmapImageRep(data: field.screenshot().pngRepresentation))
        XCTAssertGreaterThan(annotationInk(in: before).width, 10)
        app.buttons["color:blue"].click()
        XCTAssertTrue(field.exists)
        // The insertion point animates to the new color after the glyphs have changed.
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate { [weak self] _, _ in
                guard let self, field.exists,
                    let image = NSBitmapImageRep(data: field.screenshot().pngRepresentation)
                else { return false }
                return self.annotationInk(in: image, blue: true).width > 10 && self.annotationInk(in: image).isNull
            }, object: nil)
        let result = XCTWaiter.wait(for: [changed], timeout: 5)
        if result != .completed, field.exists { add(XCTAttachment(screenshot: field.screenshot())) }
        XCTAssertEqual(result, .completed)

        overlay.rightClick()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
    }

    /// A drawn annotation must be undoable and redoable straight from the
    /// quick bar, without opening the editor.
    func testScreenshotQuickBarUndoRedo() {
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)

        let rectangle = app.buttons["rectangle"]
        XCTAssertTrue(rectangle.waitForExistence(timeout: 5))
        rectangle.click()
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.33)).click(
            forDuration: 0.1,
            thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.43)))

        let undo = app.buttons["undo"]
        let redo = app.buttons["redo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "quick bar should offer undo")
        XCTAssertTrue(undo.isEnabled, "drawing a rectangle should enable undo")
        XCTAssertFalse(redo.isEnabled, "redo stays disabled until something is undone")
        XCTAssertTrue(overlay.title.contains("撤销全部标注后可长截图"), overlay.debugDescription)

        undo.click()
        XCTAssertTrue(redo.isEnabled, "undo should enable redo")
        XCTAssertTrue(overlay.title.contains("L 长截图"))
        rectangle.click()
        let center = overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.38))
        center.click()
        XCTAssertTrue(redo.isEnabled)
        redo.click()
        XCTAssertTrue(undo.isEnabled, "a click without a drag must leave the annotation redoable")
        XCTAssertFalse(redo.isEnabled, "redo should be consumed")
        XCTAssertTrue(overlay.title.contains("撤销全部标注后可长截图"))

        overlay.rightClick()
    }

    /// Every drawing tool and colour swatch must really activate: a click
    /// selects it (checked through its accessibility value) and each tool can
    /// draw an undoable annotation; only rectangle/text were covered before.
    func testScreenshotQuickBarExercisesEveryToolAndColor() throws {

        let overlay = openCaptureOverlay()
        let screenSize = overlay.frame.size
        dragSelection(in: overlay)

        let undo = app.buttons["undo"]
        for tool in ["arrow", "pixelate", "highlighter"] {
            let button = app.buttons[tool]
            XCTAssertTrue(
                button.waitForExistence(timeout: 5), "quick bar should offer the \(tool) tool")
            button.click()
            XCTAssertEqual(
                button.value as? String, "已选择", "\(tool) should become the active tool")
            overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.33)).click(
                forDuration: 0.1,
                thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.43)))
            XCTAssertTrue(undo.isEnabled, "\(tool) should create an undoable annotation")
            undo.click()
            XCTAssertFalse(undo.isEnabled, "undo should clear the \(tool) annotation")
        }
        app.buttons["highlighter"].click()
        for (color, label) in [
            ("red", "红色"), ("orange", "橙色"), ("yellow", "黄色"), ("green", "绿色"),
            ("blue", "蓝色"), ("purple", "紫色"), ("white", "白色"), ("black", "黑色"),
        ] {
            let swatch = app.buttons["color:\(color)"]
            XCTAssertTrue(
                swatch.waitForExistence(timeout: 3),
                "quick bar should offer the \(color) swatch")
            XCTAssertEqual(swatch.label, label)
            swatch.click()
            XCTAssertEqual(
                swatch.value as? String, "已选择", "the \(color) swatch should become selected")
        }
        for width in ["1", "3", "6", "12"] {
            let button = app.buttons["lineWidth:\(width)"]
            XCTAssertTrue(
                button.waitForExistence(timeout: 3),
                "quick bar should offer the \(width)px width option")
            button.click()
            XCTAssertEqual(
                button.value as? String, "已选择", "the \(width)px width should become selected")
        }

        app.buttons["color:blue"].click()
        app.buttons["rectangle"].click()
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.33)).click(
            forDuration: 0.1,
            thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.43)))
        XCTAssertTrue(app.buttons["undo"].isEnabled, "a drawing should be undoable")

        let version = try primePasteboardWithMissingFormat()
        app.buttons["copy"].click()
        try assertScreenshotCopy(since: version, screenSize: screenSize, hasBlueRectangle: true)
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3), "copying should dismiss the overlay")
    }

    /// The editor toolbar exposes the tool picker plus the colour/line-width
    /// controls; the previous test only opened and closed the window.
    func testSmallAnnotationMovesWhenDraggedFromCenter() throws {
        let overlay = openCaptureOverlay()
        let screenSize = overlay.frame.size
        dragSelection(in: overlay)
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(.rectangle, in: window)
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let corner = center.withOffset(CGVector(dx: -5, dy: -5))
        corner.click(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 5, dy: 5)))
        XCTAssertTrue(window.buttons["撤销"].isEnabled)
        selectTool(.select, in: window)
        center.click(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: -40, dy: 0)))
        let version = try primePasteboardWithMissingFormat()
        window.buttons["复制"].click()
        try assertScreenshotCopy(since: version, screenSize: screenSize)
        let data = try XCTUnwrap(testPasteboard.data(forType: .png))
        let image = try XCTUnwrap(NSBitmapImageRep(data: data))
        // The gray test image contains no red. Resizing leaves the right edge at the center.
        var rightmost: Int?
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                    color.redComponent - color.blueComponent > 0.3
                {
                    rightmost = max(rightmost ?? 0, x)
                }
            }
        }
        XCTAssertLessThan(try XCTUnwrap(rightmost), image.pixelsWide / 2 - 8)
    }

    func testFreehandFastStrokeKeepsTheOriginalLeftMargin() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCALED_FREEZE": "1"])
        let overlay = openCaptureOverlay()
        let width = (overlay.frame.width * 0.2).rounded()
        dragSelection(in: overlay)
        app.buttons["lineWidth:3"].click()
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(.freehand, in: window)
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let start = center.withOffset(CGVector(dx: 6 - width / 2, dy: 0))
        start.click(
            forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 100, dy: 0)),
            withVelocity: XCUIGestureVelocity(rawValue: 12_000), thenHoldForDuration: 0)
        XCTAssertTrue(window.buttons["撤销"].isEnabled)
        window.buttons["复制"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(testPasteboard.data(forType: .png))))
        let ink = annotationInk(in: image)
        XCTAssertEqual(CGFloat(image.pixelsWide), width, accuracy: 1)
        XCTAssertEqual(ink.minX, 4, accuracy: 1)
        XCTAssertEqual(ink.maxX, 108, accuracy: 2)
        XCTAssertLessThanOrEqual(ink.height, 5)
    }

    func testThickArrowMovesFromThePaintedWing() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCALED_FREEZE": "1"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["lineWidth:12"].click()
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(.arrow, in: window)
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let tip = center.withOffset(CGVector(dx: 60, dy: 0))
        center.withOffset(CGVector(dx: -90, dy: 0)).click(forDuration: 0.1, thenDragTo: tip)
        XCTAssertTrue(window.buttons["撤销"].isEnabled)
        selectTool(.select, in: window)
        center.withOffset(CGVector(dx: -90, dy: 65)).click()
        // At 1:1 this point is on the 12 px arrowhead, outside the shaft's selection radius.
        let wing = tip.withOffset(CGVector(dx: -31, dy: 18))
        wing.click(forDuration: 0.1, thenDragTo: wing.withOffset(CGVector(dx: -65, dy: 0)))
        window.buttons["复制"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(testPasteboard.data(forType: .png))))
        let ink = annotationInk(in: image)
        XCTAssertGreaterThan(ink.width, 140)
        XCTAssertGreaterThan(ink.height, 38)
        XCTAssertLessThan(ink.maxX, CGFloat(image.pixelsWide) / 2 + 30)
    }

    private func annotationInk(in image: NSBitmapImageRep, blue: Bool = false) -> CGRect {
        var ink = CGRect.null
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                    (color.redComponent - color.blueComponent) * (blue ? -1 : 1) > 0.3
                {
                    ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        return ink
    }

    func testEditorResizesTextWhileTyping() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_EDITOR_TEXT": "文字"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(.text, in: window)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: -110, dy: -55)).click()
        let field = window.descendants(matching: .any)["annotationTextEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let before = try XCTUnwrap(NSBitmapImageRep(data: field.screenshot().pngRepresentation))
        let initialHeight = annotationInk(in: before).height
        XCTAssertGreaterThan(initialHeight, 10)
        window.buttons["annotationProperties"].click()
        let size = app.sliders["annotationTextSize"]
        XCTAssertTrue(size.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let original = String(describing: try XCTUnwrap(size.value))
        size.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).click()
        XCTAssertNotEqual(String(describing: try XCTUnwrap(size.value)), original)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).click()
        XCTAssertTrue(size.waitForNonExistence(timeout: 3))
        XCTAssertTrue(field.exists)
        let after = try XCTUnwrap(NSBitmapImageRep(data: field.screenshot().pngRepresentation))
        XCTAssertGreaterThan(annotationInk(in: after).height, initialHeight * 1.3)
        XCTAssertFalse(window.buttons["撤销"].isEnabled)
    }

    func testInlineTextStaysInPlaceInLightAppearance() throws {
        try checkInlinePlacement(dark: false)
    }

    func testInlineTextStaysInPlaceInDarkAppearance() throws {
        try checkInlinePlacement(dark: true)
    }

    private func checkInlinePlacement(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let theme = dark ? "Dark" : "Light"
        relaunch(additionalEnvironment: [
            "QUICKREPLY_UITEST_EDITOR_TEXT": "位置验证", "QUICKREPLY_UITEST_SCALED_FREEZE": "1",
        ])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["text"].click()
        let point = overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35))
        point.click()
        try checkLabel(in: overlay, at: point, name: "InlineCapture-\(theme)") {
            overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.46)).click()
        }
        overlay.rightClick()
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
    }

    func testEditorTextStaysInPlaceInLightAppearance() throws {
        try checkEditorPlacement(dark: false)
    }

    func testEditorTextStaysInPlaceInDarkAppearance() throws {
        try checkEditorPlacement(dark: true)
    }

    private func checkEditorPlacement(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let theme = dark ? "Dark" : "Light"
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_EDITOR_TEXT": "位置验证"])
        let capture = openCaptureOverlay()
        dragSelection(in: capture)
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(.text, in: window)
        let origin = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: -95, dy: -40))
        origin.click()
        try checkLabel(in: window, at: origin, name: "InlineEditor-\(theme)") {
            selectTool(.select, in: window)
        }
    }

    private func checkLabel(
        in container: XCUIElement, at origin: XCUICoordinate, name: String, commit: () -> Void
    ) throws {
        let field = app.descendants(matching: .any)["annotationTextEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let frame = container.frame
        let point = origin.screenPoint
        func glyphs(_ phase: String) throws -> CGRect {
            let shot = container.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "\(name)-\(phase)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let image = try XCTUnwrap(NSBitmapImageRep(data: shot.pngRepresentation)?.cgImage)
            let scale = CGFloat(image.width) / frame.width
            // Sample the first glyphs only. The blinking caret after the fourth has the same color.
            let area = CGRect(
                x: point.x - frame.minX - 4, y: point.y - frame.minY - 4, width: 83, height: 54)
            let crop = try XCTUnwrap(image.cropping(to: area.applying(.init(scaleX: scale, y: scale))))
            let ink = annotationInk(in: NSBitmapImageRep(cgImage: crop))
            XCTAssertGreaterThan(ink.width, 65 * scale)
            XCTAssertGreaterThan(ink.height, 20 * scale)
            return ink.applying(.init(scaleX: 1 / scale, y: 1 / scale))
        }
        let editing = try glyphs("Typing")
        commit()
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        let saved = try glyphs("Committed")
        XCTAssertEqual(saved.minX, editing.minX, accuracy: 1)
        XCTAssertEqual(saved.minY, editing.minY, accuracy: 1)
    }

    func testTextResizeRoundTripInLightAppearance() throws {
        try checkTextResizeRoundTrip(dark: false)
    }

    func testTextResizeRoundTripInDarkAppearance() throws {
        try checkTextResizeRoundTrip(dark: true)
    }

    private func selectAnnotationAppearance(dark: Bool) {
        openSettings()
        let picker = app.windows["\(appDisplayName) 设置"].popUpButtons["appThemePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems[dark ? "深色" : "浅色"].click()
    }

    private func checkTextResizeRoundTrip(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_EDITOR_TEXT": "缩放验证"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(.text, in: window)
        let origin = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: -95, dy: -40))
        origin.click()
        let field = window.descendants(matching: .any)["annotationTextEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        selectTool(.select, in: window)
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        // The lower grip is at 39.5 pt in the VM's minimum editor window. Stay inside its edge.
        let edge = origin.withOffset(CGVector(dx: 57, dy: 39))
        let tiny = origin.withOffset(CGVector(dx: 57, dy: 2))
        let name = dark ? "Dark" : "Light"
        keepAppearance(of: window, name: "ResizeStart-\(name)")
        edge.click(forDuration: 0.1, thenDragTo: tiny)
        keepAppearance(of: window, name: "ResizeMinimum-\(name)")
        tiny.click(forDuration: 0.1, thenDragTo: edge)
        keepAppearance(of: window, name: "ResizeResult-\(name)")
        window.buttons["复制"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(testPasteboard.data(forType: .png))))
        let ink = annotationInk(in: image)
        XCTAssertFalse(ink.isNull)
        XCTAssertGreaterThan(ink.width, 3.6 * ink.height, "all four characters must remain visible on one line")
    }

    private func openTextForResize() -> (XCUIElement, XCUICoordinate) {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_EDITOR_TEXT": "安全检查验收编号"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(.text, in: window)
        let origin = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: -130, dy: -40))
        origin.click()
        let field = window.descendants(matching: .any)["annotationTextEditor"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        selectTool(.select, in: window)
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.descendants(matching: .any)["annotationColorWell"].isEnabled)
        XCTAssertFalse(window.descendants(matching: .any)["annotationLineWidth"].isEnabled)
        return (window, origin)
    }

    func testTallerAnnotationTextExportsAllLinesInLightAppearance() throws {
        try checkTallerText(dark: false)
    }

    func testTallerAnnotationTextExportsAllLinesInDarkAppearance() throws {
        try checkTallerText(dark: true)
    }

    private func checkTallerText(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let (window, origin) = openTextForResize()
        let bottom = origin.withOffset(CGVector(dx: 111, dy: 39))
        bottom.click(forDuration: 0.1, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: 43)))
        keepAppearance(of: window, name: dark ? "Taller-Dark" : "Taller-Light")
        let image = try copyDrawing(in: window)
        let ink = annotationInk(in: image)
        XCTAssertFalse(ink.isNull)
        XCTAssertGreaterThan(ink.height, ink.width * 0.4, "the enlarged label must wrap in the PNG")
    }

    func testNarrowingAnnotationTextWrapsTheExportedLabel() throws {
        let (window, origin) = openTextForResize()
        let left = origin.withOffset(CGVector(dx: 0, dy: 19))
        left.click(forDuration: 0.1, thenDragTo: left.withOffset(CGVector(dx: 120, dy: 0)))
        window.buttons["复制"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(testPasteboard.data(forType: .png))))
        let ink = annotationInk(in: image)
        XCTAssertFalse(ink.isNull)
        XCTAssertGreaterThan(ink.height, ink.width * 0.8, "narrow text must span three rows in the PNG")
    }

    // The UI runner sees the editor's equal-width segments in toolbar order.
    private enum EditorTool: Int, CaseIterable {
        case select, rectangle, ellipse, arrow, line, freehand, text, pixelate, spotlight, highlighter
    }

    private func selectTool(_ tool: EditorTool, in window: XCUIElement) {
        let picker = window.descendants(matching: .any)["annotationToolPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let center = (CGFloat(tool.rawValue) + 0.5) / CGFloat(EditorTool.allCases.count)
        picker.coordinate(withNormalizedOffset: CGVector(dx: center, dy: 0.5)).click()
    }

    private func openDrawingEditor(tool: EditorTool) -> XCUIElement {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCALED_FREEZE": "1"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectTool(tool, in: window)
        return window
    }

    private func drawCenteredShape(in window: XCUIElement) {
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.withOffset(CGVector(dx: -60, dy: -40)).click(
            forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 60, dy: 40)))
        XCTAssertTrue(window.buttons["撤销"].isEnabled)
    }

    private func copyDrawing(in window: XCUIElement) throws -> NSBitmapImageRep {
        let version = try primePasteboardWithMissingFormat()
        window.buttons["复制"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        XCTAssertTrue(hasNewPNG(since: version))
        return try XCTUnwrap(decodePNG(try XCTUnwrap(testPasteboard.data(forType: .png))))
    }

    @discardableResult
    private func changeSlider(_ slider: XCUIElement) throws -> String {
        XCTAssertTrue(slider.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(slider.isEnabled)
        let before = String(describing: try XCTUnwrap(slider.value))
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).click()
        let after = String(describing: try XCTUnwrap(slider.value))
        XCTAssertNotEqual(after, before)
        return after
    }

    private func dismissProperties(in window: XCUIElement) {
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).click()
        XCTAssertTrue(app.sliders["annotationCorner"].waitForNonExistence(timeout: 3))
    }

    private func redStrokeInset(in image: NSBitmapImageRep) throws -> CGFloat {
        let ink = annotationInk(in: image)
        XCTAssertEqual(ink.width, 123, accuracy: 3)
        XCTAssertEqual(ink.height, 83, accuracy: 3)
        let y = Int(ink.minY) + 2
        let first = try XCTUnwrap(
            (0..<image.pixelsWide).first { x in
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.redComponent - color.blueComponent > 0.3
            })
        return CGFloat(first) - ink.minX
    }

    func testEdgeResizeKeepsRedoInLightAppearance() throws {
        try checkEdgeResizeKeepsRedo(dark: false)
    }

    func testEdgeResizeKeepsRedoInDarkAppearance() throws {
        try checkEdgeResizeKeepsRedo(dark: true)
    }

    private func checkEdgeResizeKeepsRedo(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let window = openDrawingEditor(tool: .rectangle)
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // The right edge of the 384-pixel image is 192 points from the center.
        center.withOffset(CGVector(dx: 100, dy: -24)).click(
            forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 220, dy: 24)))
        drawCenteredShape(in: window)
        window.buttons["撤销"].click()
        selectTool(.select, in: window)
        center.withOffset(CGVector(dx: 100, dy: 0)).click()
        let redo = window.buttons["重做"]
        XCTAssertTrue(redo.isEnabled)
        let edge = center.withOffset(CGVector(dx: 192, dy: 0))
        edge.click(forDuration: 0.1, thenDragTo: edge.withOffset(CGVector(dx: 36, dy: 0)))
        keepAppearance(of: window, name: dark ? "Edge-Dark" : "Edge-Light")
        guard redo.isEnabled else { return XCTFail("Dragging past the image edge must keep redo") }
        redo.click()
        let ink = annotationInk(in: try copyDrawing(in: window))
        XCTAssertGreaterThan(ink.width, 245, "both rectangles must be in the export")
    }

    func testRecoverAnnotationFromMarginInLightAppearance() throws {
        try recoverAnnotationFromMargin(dark: false)
    }

    func testRecoverAnnotationFromMarginInDarkAppearance() throws {
        try recoverAnnotationFromMargin(dark: true)
    }

    private func recoverAnnotationFromMargin(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let window = openDrawingEditor(tool: .rectangle)
        drawCenteredShape(in: window)
        selectTool(.select, in: window)
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let background = center.withOffset(CGVector(dx: 130, dy: 20))
        let theme = dark ? "Dark" : "Light"
        background.click()
        // The 384-pixel frozen selection is centered at its native scale in the minimum window.
        center.withOffset(CGVector(dx: 28, dy: -40)).click(
            forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: -192, dy: -40)))
        background.click()
        keepAppearance(of: window, name: "MarginOutside-\(theme)")
        let stroke = center.withOffset(CGVector(dx: -248, dy: -40))
        stroke.click()
        keepAppearance(of: window, name: "MarginSelect-\(theme)")
        stroke.click(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: -28, dy: -40)))
        keepAppearance(of: window, name: "MarginRecovered-\(theme)")
        let image = try copyDrawing(in: window)
        let ink = annotationInk(in: image)
        XCTAssertEqual(image.pixelsWide, 384, "an annotation left outside expands the PNG")
        XCTAssertEqual(ink.midX, CGFloat(image.pixelsWide) / 2, accuracy: 2)
        XCTAssertEqual(ink.width, 123, accuracy: 3)
    }

    func testEditorMovesCompletedFreehandStroke() throws {
        let window = openDrawingEditor(tool: .freehand)
        drawCenteredShape(in: window)
        selectTool(.select, in: window)
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.click(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 48, dy: 0)))
        keepAppearance(of: window, name: "MovedStroke")
        let image = try copyDrawing(in: window)
        let ink = annotationInk(in: image)
        XCTAssertFalse(ink.isNull)
        XCTAssertEqual(ink.midX, CGFloat(image.pixelsWide) / 2 + 48, accuracy: 4)
        XCTAssertEqual(ink.width, 123, accuracy: 5)
        XCTAssertEqual(ink.height, 83, accuracy: 5)
    }

    func testEditorExportsEllipse() throws {
        let window = openDrawingEditor(tool: .ellipse)
        drawCenteredShape(in: window)
        let image = try copyDrawing(in: window)
        XCTAssertGreaterThan(try redStrokeInset(in: image), 30)
    }

    func testEditorRoundsRectangleCorners() throws {
        let window = openDrawingEditor(tool: .rectangle)
        drawCenteredShape(in: window)
        window.buttons["annotationProperties"].click()
        try changeSlider(app.sliders["annotationCorner"])
        dismissProperties(in: window)
        let inset = try redStrokeInset(in: copyDrawing(in: window))
        XCTAssertGreaterThan(inset, 10)
        XCTAssertLessThan(inset, 30)
    }

    func testEditorChangesSpotlightStrengthAndRadius() throws {
        let window = openDrawingEditor(tool: .spotlight)
        drawCenteredShape(in: window)
        window.buttons["annotationProperties"].click()
        try changeSlider(app.sliders["annotationDim"])
        try changeSlider(app.sliders["annotationRadius"])
        dismissProperties(in: window)
        let image = try copyDrawing(in: window)
        func brightness(x: Int, y: Int) throws -> CGFloat {
            try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).redComponent
        }
        let middle = image.pixelsWide / 2
        let outside = try brightness(x: 5, y: 5)
        let top = try XCTUnwrap((0..<image.pixelsHigh).first { try brightness(x: middle, y: $0) > 0.65 })
        XCTAssertLessThan(outside, 0.35)
        XCTAssertGreaterThan(try brightness(x: middle, y: top + 40), 0.7)
        // A 4 px inset is inside the original 8 px corner, but outside the larger round cutout.
        XCTAssertEqual(try brightness(x: middle - 56, y: top + 4), outside, accuracy: 0.03)
    }

    func testEditorExportsStyledLine() throws {
        try checkStyledLine(dark: false)
    }

    func testEditorDragsColorInDarkAppearance() throws {
        try checkStyledLine(dark: true)
    }

    private func checkStyledLine(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let window = openDrawingEditor(tool: .line)
        let center = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.withOffset(CGVector(dx: -100, dy: 0)).click(
            forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 100, dy: 0)))
        try changeSlider(window.sliders["annotationLineWidth"])
        window.buttons["annotationProperties"].click()
        let pattern = app.descendants(matching: .any)["annotationPattern"]
        XCTAssertTrue(pattern.waitForExistence(timeout: 5))
        pattern.click()
        app.menuItems["虚线"].firstMatch.click()
        dismissProperties(in: window)
        let well = window.descendants(matching: .any)["annotationColorWell"]
        XCTAssertTrue(well.isHittable)
        well.click()
        let palette = app.windows.matching(NSPredicate(format: "title IN %@", ["颜色", "Colors"])).firstMatch
        XCTAssertTrue(palette.waitForExistence(timeout: 5))
        // Select blue in the native color wheel, then close the color panel.
        palette.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.08)).click()
        let blue = palette.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.49))
        if dark {
            palette.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.26)).click(
                forDuration: 0.1, thenDragTo: blue)
        } else {
            blue.click()
        }
        palette.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.027)).click()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 3))
        keepAppearance(of: window, name: dark ? "ColorDark" : "ColorLight")
        window.buttons["撤销"].click()
        let restored = try XCTUnwrap(decodePNG(window.screenshot().pngRepresentation))
        let sample = try XCTUnwrap(
            restored.colorAt(
                x: restored.pixelsWide / 2 - Int(CGFloat(restored.pixelsWide) * 90 / window.frame.width),
                y: restored.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(sample.redComponent - sample.blueComponent, 0.3)
        window.buttons["重做"].click()

        let image = try copyDrawing(in: window)
        let ink = annotationInk(in: image, blue: true)
        XCTAssertTrue(annotationInk(in: image).isNull)
        XCTAssertGreaterThan(ink.width, 150)
        XCTAssertGreaterThan(ink.height, 7)
        XCTAssertLessThan(ink.height, 15)
        var segments = 0
        var inside = false
        for x in 0..<image.pixelsWide {
            let color = try XCTUnwrap(image.colorAt(x: x, y: Int(ink.midY))?.usingColorSpace(.sRGB))
            let blue = color.blueComponent - color.redComponent > 0.3
            if blue && !inside { segments += 1 }
            inside = blue
        }
        XCTAssertGreaterThanOrEqual(segments, 3)
    }

    func testDrawingPresetsInLightAppearance() throws {
        try checkDrawingPresets(dark: false)
    }

    func testDrawingPresetsInDarkAppearance() throws {
        try checkDrawingPresets(dark: true)
    }

    private func checkDrawingPresets(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        let theme = dark ? "Dark" : "Light"
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCALED_FREEZE": "1"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        let swatch = app.buttons["color:blue"]
        let thick = app.buttons["lineWidth:6"]
        XCTAssertTrue(swatch.waitForExistence(timeout: 5))
        var mismatches: [String] = []
        func check(_ name: String, color: Bool, width: Bool, usesColor: Bool, usesWidth: Bool) {
            if color != usesColor { mismatches.append("\(name) color") }
            if width != usesWidth { mismatches.append("\(name) width") }
        }
        for tool in ["pixelate", "text", "highlighter", "rectangle"] {
            app.buttons[tool].click()
            check(
                tool, color: swatch.isEnabled, width: thick.isEnabled,
                usesColor: tool == "text" || tool == "rectangle", usesWidth: tool == "rectangle")
            if tool == "highlighter" {
                keepAppearance(of: overlay, name: "PresetsBar-\(theme)")
            }
        }
        swatch.click()
        thick.click()
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let color = window.descendants(matching: .any)["annotationColorWell"]
        let width = window.descendants(matching: .any)["annotationLineWidth"]
        for tool in [EditorTool.pixelate, .spotlight, .text, .highlighter, .rectangle] {
            selectTool(tool, in: window)
            check(
                "editor \(tool)", color: color.isEnabled, width: width.isEnabled,
                usesColor: tool == .text || tool == .rectangle, usesWidth: tool == .rectangle)
            if tool == .highlighter {
                keepAppearance(of: window, name: "PresetsEditor-\(theme)")
                window.buttons["annotationProperties"].click()
                let pattern = app.descendants(matching: .any)["annotationPattern"]
                XCTAssertTrue(pattern.waitForExistence(timeout: 3))
                if pattern.isEnabled { mismatches.append("highlighter pattern") }
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).click()
                XCTAssertTrue(pattern.waitForNonExistence(timeout: 3))
            }
        }
        XCTAssertEqual(mismatches, [])
    }

    func testEditorDisablesPropertiesUnusedByTheSelection() throws {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCALED_FREEZE": "1"])
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let color = window.descendants(matching: .any)["annotationColorWell"]
        let width = window.descendants(matching: .any)["annotationLineWidth"]
        let pattern = app.descendants(matching: .any)["annotationPattern"]
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
        for tool in [EditorTool.pixelate, .spotlight, .highlighter] {
            selectTool(tool, in: window)
            start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 60, dy: 40)))
            XCTAssertTrue(window.buttons["撤销"].isEnabled)
            XCTAssertEqual(color.isEnabled, tool == .highlighter)
            XCTAssertFalse(width.isEnabled)
            window.buttons["annotationProperties"].click()
            XCTAssertTrue(pattern.waitForExistence(timeout: 5))
            XCTAssertFalse(pattern.isEnabled)
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).click()
            XCTAssertTrue(pattern.waitForNonExistence(timeout: 3))
            window.buttons["撤销"].click()
            XCTAssertFalse(window.buttons["撤销"].isEnabled)
            window.buttons["重做"].click()
            // Restoring a snapshot clears the selection. Select the restored object explicitly.
            selectTool(.select, in: window)
            start.withOffset(CGVector(dx: 30, dy: 20)).click()
            XCTAssertEqual(color.isEnabled, tool == .highlighter)
            XCTAssertFalse(width.isEnabled)
            window.buttons["撤销"].click()
        }
        selectTool(.rectangle, in: window)
        XCTAssertTrue(color.isEnabled && width.isEnabled)
        window.buttons["关闭"].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 3))
    }

    func testScreenshotEditorExposesToolStyleControls() throws {
        let overlay = openCaptureOverlay()
        let displayLeft = overlay.frame.minX
        dragSelection(in: overlay)

        app.buttons["edit"].click()
        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the annotation editor should open")

        let tools = window.descendants(matching: .any)["annotationToolPicker"]
        XCTAssertTrue(tools.waitForExistence(timeout: 5), "editor should expose its tool picker")
        XCTAssertTrue(
            window.descendants(matching: .any)["annotationColorWell"].exists,
            "editor should expose the annotation colour control")
        XCTAssertTrue(
            window.descendants(matching: .any)["annotationLineWidth"].exists,
            "editor should expose the line-width control")

        // Keep the toolbar away from unrelated system dialogs in the middle of the display.
        let shift = window.frame.minX - displayLeft - 8
        if shift > 8 {
            let title = window.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.025))
            title.click(forDuration: 0.1, thenDragTo: title.withOffset(CGVector(dx: -shift, dy: 0)))
        }
        let properties = window.buttons["annotationProperties"]
        XCTAssertTrue(properties.waitForExistence(timeout: 5), "editor should offer style properties")
        properties.click()
        let pattern = app.descendants(matching: .any)["annotationPattern"]
        XCTAssertTrue(
            pattern.waitForExistence(timeout: 5),
            "the properties popover should expose the pattern control")
        keepAppearance(of: window, name: "Editor")
        XCTAssertEqual(app.sliders["annotationTextSize"].label, "字号")
        // Click the title bar instead of typeKey: synthesized keys make macOS
        // ask to enable the user's input method, which blocks unattended runs.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).click()
        XCTAssertTrue(
            pattern.waitForNonExistence(timeout: 3),
            "clicking outside should dismiss the properties popover")
        XCTAssertTrue(window.exists, "dismissing the popover must not close the editor")

        let width = window.descendants(matching: .any)["annotationLineWidth"]
        let originalWidth = String(describing: try XCTUnwrap(width.value))
        selectTool(.highlighter, in: window)
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
        start.click(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 60, dy: 40)))
        XCTAssertTrue(window.buttons["撤销"].isEnabled)
        XCTAssertNotEqual(String(describing: try XCTUnwrap(width.value)), originalWidth)
        selectTool(.rectangle, in: window)
        XCTAssertEqual(String(describing: try XCTUnwrap(width.value)), originalWidth)

        selectTool(.arrow, in: window)
        properties.click()
        let arrow = app.descendants(matching: .any)["annotationArrowHead"]
        XCTAssertTrue(arrow.waitForExistence(timeout: 5))
        XCTAssertTrue(arrow.isEnabled)
        XCTAssertTrue(pattern.isEnabled)
        arrow.click()
        app.menuItems["锥形"].firstMatch.click()
        XCTAssertTrue(pattern.wait(for: \.isEnabled, toEqual: false, timeout: 3))
        arrow.click()
        app.menuItems["标准"].firstMatch.click()
        XCTAssertTrue(pattern.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).click()
        XCTAssertTrue(pattern.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.exists)

        window.buttons["关闭"].click()
        let discard = app.buttons["放弃修改"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3))
        discard.click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 3))
    }

    func testEditorConfirmsDiscardInLightAppearance() {
        checkDiscardingEdits(dark: false)
    }

    func testEditorConfirmsDiscardInDarkAppearance() {
        checkDiscardingEdits(dark: true)
    }

    private func checkDiscardingEdits(dark: Bool) {
        selectAnnotationAppearance(dark: dark)
        let window = openDrawingEditor(tool: .rectangle)
        drawCenteredShape(in: window)
        let resume = app.buttons["继续编辑"]
        window.buttons["关闭"].click()
        let presented = resume.waitForExistence(timeout: 3)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = dark ? "DiscardDark" : "DiscardLight"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(presented)
        resume.click()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 3))
        XCTAssertTrue(window.buttons["撤销"].isEnabled)
        window.buttons[XCUIIdentifierCloseWindow].click()
        let discard = app.buttons["放弃修改"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3))
        discard.click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 3))
    }

    func testStatusFillCannotInterruptScreenshotEditing() throws {
        try checkStatusFillDuringEditing(access: "denied")
    }

    func testGrantedStatusFillPreservesScreenshotClipboard() throws {
        try checkStatusFillDuringEditing(access: "granted")
    }

    private func checkStatusFillDuringEditing(access: String) throws {
        relaunch(accessibility: access)
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)
        app.buttons["edit"].click()
        let editor = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let before = try XCTUnwrap(try storedUseCount(of: "稍后回复"))
        let version = try primePasteboardWithMissingFormat()
        statusItem().rightClick()
        for item in ["quickPhrases", "quickGroup_常用", "稍后回复"] {
            let entry = app.menuItems[item]
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.click()
        }
        XCTAssertTrue(app.menuItems["稍后回复"].waitForNonExistence(timeout: 3))
        let interrupted = app.dialogs.firstMatch.waitForExistence(timeout: 2)
        let snapshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        snapshot.name = "CaptureFill-\(access)"
        snapshot.lifetime = .keepAlways
        add(snapshot)
        XCTAssertFalse(interrupted)
        XCTAssertEqual(testPasteboard.changeCount, version)
        XCTAssertEqual(try storedUseCount(of: "稍后回复"), before)
        XCTAssertTrue(editor.exists)
        editor.buttons["关闭"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 3))
    }

    /// The annotation editor must be usable right after capture: its toolbar
    /// and close button must respond (a background app used to open it non-key).
    func testScreenshotEditorOpensAndClosesFromItsToolbar() {
        let overlay = openCaptureOverlay()
        dragSelection(in: overlay)

        let edit = app.buttons["edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "quick bar should offer the editor")
        edit.click()

        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the annotation editor should open")
        let close = window.buttons["关闭"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "editor toolbar should offer close")
        close.click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 3), "close must dismiss the editor")
    }

    /// Copying from the editor must render the annotated capture and leave PNG
    /// data on the pasteboard, then close the editor.
    func testScreenshotEditorCopiesPNGToPasteboard() throws {

        let overlay = openCaptureOverlay()
        let screenSize = overlay.frame.size
        dragSelection(in: overlay)
        let edit = app.buttons["edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()

        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the annotation editor should open")
        let copy = window.buttons["复制"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "editor toolbar should offer copy")
        let version = try primePasteboardWithMissingFormat()
        copy.click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5), "copy should close the editor")

        try assertScreenshotCopy(since: version, screenSize: screenSize)
    }

    private func decodePNG(_ data: Data) -> NSBitmapImageRep? {
        guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        return NSBitmapImageRep(data: data)
    }

    private func assertSelectionSize(_ rep: NSBitmapImageRep, screenSize: CGSize) {
        // dragSelection spans 20% of each axis. Endpoint rounding can move either edge by a point.
        XCTAssertEqual(rep.size.width, screenSize.width * 0.2, accuracy: 2)
        XCTAssertEqual(rep.size.height, screenSize.height * 0.2, accuracy: 2)
        XCTAssertGreaterThanOrEqual(rep.pixelsWide, Int(screenSize.width * 0.2) - 2)
        XCTAssertGreaterThanOrEqual(rep.pixelsHigh, Int(screenSize.height * 0.2) - 2)
    }

    private func pngFiles(in directory: URL) throws -> Set<URL> {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return Set(files.filter { $0.pathExtension.lowercased() == "png" })
    }

    private func savedPNG(in directory: URL, excluding previous: Set<URL> = []) throws -> NSBitmapImageRep? {
        let added = try pngFiles(in: directory).subtracting(previous)
        guard added.count == 1, let file = added.first else { return nil }
        return decodePNG(try Data(contentsOf: file))
    }

    /// Saving must accept the default file name and write a real PNG; the panel
    /// is pinned to the per-run support dir so no user folder is touched.
    func testScreenshotEditorSavesPNGIntoIsolatedFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("invalid.png"))
        XCTAssertNil(try savedPNG(in: folder), "an empty file is not an exported screenshot")

        let previous = try pngFiles(in: supportDir)
        _ = try primePasteboardWithMissingFormat()
        let overlay = openCaptureOverlay()
        let screenSize = overlay.frame.size
        dragSelection(in: overlay)
        let edit = app.buttons["edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.click()

        let window = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the annotation editor should open")
        // Commit a real pixelation drag before exporting through the toolbar.
        selectTool(.pixelate, in: window)
        // The VM's 800 × 400 pt editor has a 44 pt toolbar. Fit the Retina image to the
        // canvas and span the gray boundary with two default rows or one enlarged mosaic row.
        let scale = try XCTUnwrap(NSScreen.main).backingScaleFactor
        let height = screenSize.height * 0.2 * scale
        let visibleHeight = min(height, 356, 800 * screenSize.height / screenSize.width)
        let radius = 15 * visibleHeight / height
        let boundary = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
            .withOffset(CGVector(dx: 0, dy: -178 + visibleHeight / 6))
        boundary.withOffset(CGVector(dx: -30, dy: -radius)).click(
            forDuration: 0.1, thenDragTo: boundary.withOffset(CGVector(dx: 30, dy: radius)))
        XCTAssertTrue(window.buttons["撤销"].isEnabled)
        let block = app.descendants(matching: .any)["annotationBlock"]
        for (tool, active) in [(EditorTool.rectangle, false), (.select, true)] {
            selectTool(tool, in: window)
            window.buttons["annotationProperties"].click()
            XCTAssertTrue(block.waitForExistence(timeout: 5))
            XCTAssertEqual(block.isEnabled, active)
            if active {
                let size = try changeSlider(block)
                dismissProperties(in: window)
                window.buttons["annotationProperties"].click()
                XCTAssertTrue(block.waitForExistence(timeout: 5))
                XCTAssertEqual(String(describing: try XCTUnwrap(block.value)), size)
            }
            dismissProperties(in: window)
            XCTAssertTrue(block.waitForNonExistence(timeout: 3))
        }
        let save = window.buttons["保存"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "editor toolbar should offer save")
        save.click()

        // The editor runs the panel as a sheet on its own window.
        let panel = window.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "保存 must open a save panel")
        let confirm = panel.buttons.matching(
            NSPredicate(format: "title == %@ OR title == %@", "保存", "Save")
        ).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5), "a successful save should close the editor")

        let image = try XCTUnwrap(try savedPNG(in: supportDir, excluding: previous))
        assertSelectionSize(image, screenSize: screenSize)
        XCTAssertEqual(CGFloat(image.pixelsHigh), height, accuracy: 2)
        XCTAssertEqual(CGFloat(image.pixelsWide), screenSize.width * 0.2 * scale, accuracy: 2)
        XCTAssertNil(try savedPNG(in: supportDir, excluding: pngFiles(in: supportDir)))
        let y = image.pixelsHigh - image.pixelsHigh / 3
        func contrast(at x: Int) throws -> CGFloat {
            let above = try XCTUnwrap(image.colorAt(x: x, y: y - 5)?.usingColorSpace(.sRGB))
            let below = try XCTUnwrap(image.colorAt(x: x, y: y + 5)?.usingColorSpace(.sRGB))
            return above.redComponent - below.redComponent
        }
        XCTAssertGreaterThan(try contrast(at: image.pixelsWide / 4), 0.15)
        XCTAssertGreaterThan(try contrast(at: image.pixelsWide * 3 / 4), 0.15)
        XCTAssertEqual(try contrast(at: image.pixelsWide / 2), 0, accuracy: 0.02)
        XCTAssertTrue(testPasteboard.types?.isEmpty ?? true)
    }

    func testScrollCaptureKeepsRegionOverLightPage() throws {
        try checkScrollingRegion(theme: "浅色")
    }

    func testScrollCaptureKeepsRegionOverDarkPage() throws {
        try checkScrollingRegion(theme: "深色")
    }

    private func checkScrollingRegion(theme: String) throws {
        let groups = (1...36).map { "示例分组\($0)" }
        relaunch(additionalEnvironment: [
            "QUICKREPLY_UITEST_GROUPS": String(decoding: try JSONEncoder().encode(groups), as: UTF8.self),
            "QUICKREPLY_UITEST_SCROLL_CAPTURE": "reverse",
        ])
        openSettings()
        let settings = app.windows["\(appDisplayName) 设置"]
        let picker = settings.popUpButtons["appThemePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.click()
        app.menuItems[theme].click()
        XCTAssertEqual(picker.value as? String, theme)
        settings.buttons[XCUIIdentifierCloseWindow].click()
        openManager()
        let manager = app.windows["\(appDisplayName) · 短语管理"]
        let page = manager.outlines.element(boundBy: 1)
        let row = page.outlineRows.element(boundBy: 2)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let sample = page.staticTexts["导入样例2"]
        XCTAssertTrue(sample.waitForExistence(timeout: 3))
        let startY = sample.frame.midY
        let rect = CGRect(x: row.frame.minX, y: manager.frame.midY - 132, width: row.frame.width, height: 300)
        let overlay = openScrollingCaptureOverlay()
        let origin = overlay.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: rect.minX, dy: rect.minY)).click(
            forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: rect.maxX, dy: rect.maxY)))
        origin.withOffset(CGVector(dx: rect.midX, dy: rect.midY)).doubleClick()
        let done = app.buttons["完成"]
        XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        XCTAssertTrue(overlay.waitForNonExistence(timeout: 3))
        page.scroll(byDeltaX: 0, deltaY: -180)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Scrolling-Region-\(theme)"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertLessThan(sample.frame.midY, startY - 50, "The underlying list must receive the scroll")
        let region = app.descendants(matching: .any)["scrollCaptureRegion"]
        XCTAssertTrue(region.waitForExistence(timeout: 3), "Scrolling should leave the capture bounds visible")
        XCTAssertEqual(region.frame.midX, rect.midX, accuracy: 2)
        XCTAssertEqual(region.frame.midY, rect.midY, accuracy: 2)
        XCTAssertEqual(region.frame.width, rect.width, accuracy: 8)
        XCTAssertEqual(region.frame.height, rect.height, accuracy: 8)
        XCTAssertFalse(done.frame.intersects(rect))
        let progress = app.staticTexts["scrollCaptureProgress"]
        func showsHeight(_ height: Int) -> Bool {
            let text = "\(height) px"
            let update = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text), object: progress)
            return XCTWaiter.wait(for: [update], timeout: 5) == .completed
        }
        XCTAssertTrue(showsHeight(432), "The downward scroll should reveal the ninth line")
        page.scroll(byDeltaX: 0, deltaY: 90)
        let shortened = showsHeight(384)
        let hud = app.descendants(matching: .any).containing(.staticText, identifier: "scrollCaptureProgress")
            .firstMatch
        keepAppearance(of: hud, name: "Reverse-\(theme)")
        done.click()
        XCTAssertTrue(region.waitForNonExistence(timeout: 3))
        let editor = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["复制"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        let data = try XCTUnwrap(testPasteboard.data(forType: .png))
        let png = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        png.name = "ScrollResult-\(theme)"
        png.lifetime = .keepAlways
        add(png)
        let image = try XCTUnwrap(decodePNG(data))
        XCTAssertEqual(image.pixelsHigh, 384, "The copied image must end at line eight")
        let endsInBlue = (0..<image.pixelsWide).contains { x in
            guard let color = image.colorAt(x: x, y: image.pixelsHigh - 24)?.usingColorSpace(.sRGB) else {
                return false
            }
            return color.blueComponent - color.redComponent > 0.4
        }
        XCTAssertTrue(endsInBlue, "The last line should be the blue eighth line, not the red ninth line")
        XCTAssertTrue(shortened, "The HUD should show the same height as the final image")
    }

    /// The scrolling HUD must work end to end in UI-test mode: the injected
    /// still frame keeps ScreenCaptureKit and TCC out of the run, and 完成 must
    /// hand the merged image to the annotation editor.
    func testScrollCaptureDoneOpensEditor() {
        let overlay = openScrollingCaptureOverlay()
        dragSelection(in: overlay)
        keepAppearance(of: overlay, name: "Hint-Scroll")
        XCTAssertTrue(overlay.title.hasSuffix("↵ 或 L 开始长截图 · Esc 取消"), overlay.title)
        // Double-click inside the selection confirms it without key events.
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).doubleClick()

        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "scrolling capture should show its HUD")
        let progress = app.staticTexts["scrollCaptureProgress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5), "the HUD should expose its progress")
        let firstFrame = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "240 px", "240 px"),
            object: progress
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [firstFrame], timeout: 10), .completed,
            "the HUD should report the first captured frame")
        // The nonactivating panel is exposed by its controls, not as a titled XCUI window.
        let hud = app.descendants(matching: .any).containing(.staticText, identifier: "scrollCaptureProgress")
            .firstMatch
        XCTAssertTrue(hud.staticTexts["在目标窗口中缓慢向下滚动"].exists)
        keepAppearance(of: hud, name: "Scrolling")
        done.click()

        let editor = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "完成 should open the editor with the merged image")
        XCTAssertFalse(app.descendants(matching: .any)["scrollCaptureRegion"].exists)
        editor.buttons["关闭"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 3))
    }

    func testScrollCaptureKeepsSeamWarningAfterRecovery() {
        checkSeamReview(dark: false)
    }

    func testScrollCaptureChecksSeamInDarkAppearance() {
        checkSeamReview(dark: true)
    }

    private func checkSeamReview(dark: Bool) {
        selectAnnotationAppearance(dark: dark)
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCROLL_CAPTURE": "seam"])
        let overlay = openScrollingCaptureOverlay()
        dragSelection(in: overlay)
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).doubleClick()

        let progress = app.staticTexts["scrollCaptureProgress"]
        let warning = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "接缝", "接缝"), object: progress)
        guard XCTWaiter.wait(for: [warning], timeout: 10) == .completed else {
            XCTFail("No warning for an unverified seam")
            return
        }
        XCTAssertTrue(app.descendants(matching: .any)["scrollCaptureRegion"].exists)
        let hud = app.descendants(matching: .any).containing(.staticText, identifier: "scrollCaptureProgress")
            .firstMatch
        keepAppearance(of: hud, name: "SeamHUD")
        let location = progress.label + (progress.value as? String ?? "")
        app.buttons["完成"].click()
        let alert = app.dialogs.containing(.staticText, identifier: "请检查长图接缝").firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        app.activate()
        let confirm = alert.buttons["好"]
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
        keepAppearance(of: alert, name: "SeamWarning")
        let alertShowsLocation = alert.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '240 px' OR value CONTAINS '240 px'")
        ).firstMatch.exists
        confirm.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        let editor = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        keepAppearance(of: editor, name: "SeamEditor")
        XCTAssertTrue(location.contains("240 px"), location)
        XCTAssertTrue(alertShowsLocation)
        let review = editor.buttons["reviewScrollSeam"]
        XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 4))
        review.click()
        let detail = app.popovers.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 4))
        XCTAssertTrue(detail.staticTexts["接缝位置 · 240 px"].exists)
        keepAppearance(of: detail, name: "SeamDetail")
        detail.buttons["返回长图"].click()
        XCTAssertTrue(detail.waitForNonExistence(timeout: 3))
        editor.buttons["关闭"].click()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 3))
    }

    func testScrollCaptureStopsWhenDisplayChanges() {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCROLL_CAPTURE": "displayChanged"])
        let overlay = openScrollingCaptureOverlay()
        dragSelection(in: overlay)
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).doubleClick()
        let alert = app.dialogs.containing(.staticText, identifier: "长截图未完整").firstMatch
        guard alert.waitForExistence(timeout: 10) else {
            XCTFail("Changing displays should stop capture and warn about partial output")
            return
        }
        XCTAssertFalse(app.descendants(matching: .any)["scrollCaptureRegion"].exists)
        app.activate()
        let confirm = alert.buttons["好"]
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
        confirm.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        let editor = app.windows["\(appDisplayName) · 截图标注"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.buttons["关闭"].click()
    }

    /// Cancelling must close the HUD and never open the editor.
    func testScrollCaptureCancelDismissesHUDWithoutEditor() throws {
        _ = try primePasteboardWithMissingFormat()
        let overlay = openScrollingCaptureOverlay()
        XCTAssertTrue(testPasteboard.types?.isEmpty ?? true)
        dragSelection(in: overlay)
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).doubleClick()

        let cancel = app.buttons["取消"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "scrolling capture should show its HUD")
        cancel.click()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 3), "cancel should close the HUD")
        XCTAssertTrue(testPasteboard.types?.isEmpty ?? true)
        XCTAssertTrue(
            app.windows["\(appDisplayName) · 截图标注"].waitForNonExistence(timeout: 3),
            "cancel must not open the editor")
    }

    /// A capture that yields no frame must explain the failure instead of
    /// leaving the HUD spinning; `fail` pins that branch in UI-test mode.
    func testScrollCaptureFailureShowsAlert() {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_SCROLL_CAPTURE": "fail"])
        let overlay = openScrollingCaptureOverlay()
        dragSelection(in: overlay)
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).doubleClick()

        // `dialogs` also matches the overlay's own AX Dialog; match the alert
        // by its message so a different popup cannot satisfy the wait.
        let alert = app.dialogs.containing(.staticText, identifier: "长截图失败").firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "a failed scrolling capture should explain itself")
        XCTAssertFalse(app.descendants(matching: .any)["scrollCaptureRegion"].exists)
        app.activate()
        let confirm = alert.buttons["好"]
        guard confirm.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            XCTFail("the scrolling failure dialog must be accessible")
            return
        }
        confirm.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
    }

    /// A capture started by the global hotkey runs while the app is in the
    /// background; its quick bar must still take clicks, and its close button
    /// and right click must dismiss the overlay.
    func testScreenshotHotkeyOverlayCancelsFromQuickBarAndRightClick() throws {
        _ = try primePasteboardWithMissingFormat()
        pressVirtualShortcut(.capture)

        let overlay = app.descendants(matching: .any)["captureOverlay"]
        XCTAssertTrue(overlay.waitForExistence(timeout: 10), "the screenshot hotkey should open the overlay")
        XCTAssertTrue(testPasteboard.types?.isEmpty ?? true)
        dragSelection(in: overlay)
        let close = app.buttons["close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), "quick bar should appear")
        close.click()
        XCTAssertTrue(
            overlay.waitForNonExistence(timeout: 3),
            "the quick bar's close button must dismiss a hotkey-started capture")

        // Escape is covered by the overlay key handler tests without sending a system key.
        pressVirtualShortcut(.capture)
        XCTAssertTrue(overlay.waitForExistence(timeout: 10))
        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
        XCTAssertTrue(
            overlay.waitForNonExistence(timeout: 3),
            "Right click must dismiss a hotkey-started capture")
    }

    /// The UI-test build declares no feed URL, so Sparkle never starts and the
    /// update entry must stay hidden; the feed-present path is unit-tested.
    func testStatusMenuOmitsCheckForUpdatesWithoutFeed() {
        statusItem().rightClick()
        let settings = app.menuItems["settingsClicked"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "status menu should open")
        XCTAssertFalse(
            app.menuItems["checkForUpdatesClicked"].exists,
            "a build without a feed URL must not offer the update entry")
        dismissStatusMenu()
    }

    func testAutomaticUpdatePromptOffersRestartOrInstallOnQuit() {
        relaunch(additionalEnvironment: ["QUICKREPLY_UITEST_UPDATE_PROMPT": "1"])
        let alert = app.dialogs.containing(.staticText, identifier: "更新已下载完成").firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "a ready automatic update should prompt the user")
        XCTAssertTrue(
            alert.staticTexts[
                "新版本 1.0.3 已下载并准备好安装。立即重新启动可马上完成更新；选择“退出时安装”后，将在下次退出 \(appDisplayName) 时自动安装。"
            ].exists)

        let restart = alert.buttons["立即重新启动"]
        let installOnQuit = alert.buttons["退出时安装"]
        XCTAssertTrue(restart.waitForExistence(timeout: 3))
        XCTAssertTrue(installOnQuit.waitForExistence(timeout: 3))
        XCTAssertTrue(restart.isHittable)
        XCTAssertTrue(installOnQuit.isHittable)

        installOnQuit.click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertNotEqual(app.state, .notRunning, "declining an immediate restart should keep the app running")
    }

    func testPermissionDiagnosticsInLightAppearance() throws { try checkPermissionDetails(dark: false) }
    func testPermissionDiagnosticsInDarkAppearance() throws { try checkPermissionDetails(dark: true) }

    private func checkPermissionDetails(dark: Bool) throws {
        selectAnnotationAppearance(dark: dark)
        relaunch(
            accessibility: dark ? "denied" : "granted",
            additionalEnvironment: [
                "QUICKREPLY_UITEST_RECEIVER": "1",
                "QUICKREPLY_UITEST_TARGET_ACCESS": dark ? "granted" : "denied",
                "QUICKREPLY_UITEST_SCREEN_RECORDING": dark ? "granted" : "denied",
            ])
        let board = try XCTUnwrap(testPasteboard)
        let receiver = app.textViews["isolatedPasteTarget"]
        XCTAssertTrue(receiver.waitForExistence(timeout: 5))
        let version = board.changeCount
        openPeek()
        peekEntry("问候开场").click()
        if dark {
            let guide = app.dialogs.containing(.staticText, identifier: "需要“辅助功能”权限").firstMatch
            XCTAssertTrue(guide.waitForExistence(timeout: 5))
            keepAppearance(of: guide, name: "FillPermission")
            guide.buttons["稍后"].click()
            XCTAssertTrue(guide.waitForNonExistence(timeout: 3))
            XCTAssertEqual(board.changeCount, version)
            XCTAssertEqual(receiver.value as? String, "")
        } else {
            let expected = try XCTUnwrap(
                try storedPhrases().first { $0["title"] as? String == "问候开场" }?["content"] as? String)
            let match = app.textViews.matching(
                NSPredicate(format: "identifier == %@ AND value == %@", "isolatedPasteTarget", expected)
            ).firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 5))
            XCTAssertEqual(receiver.value as? String, expected)
            XCTAssertEqual(board.string(forType: .string), expected)
        }
        openSettings()
        let window = app.windows["\(appDisplayName) 设置"]
        let check = window.buttons["accessibilityPermissionButton"]
        XCTAssertTrue(check.waitForExistence(timeout: 4))
        keepAppearance(of: window, name: "AccessSettings")
        let disclosure = window.buttons["permissionDetailsButton"]
        XCTAssertTrue(disclosure.isHittable)
        disclosure.click()
        let title = window.staticTexts["按键投递"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertTrue(window.staticTexts[dark ? "尚未确认" : "已允许"].exists)
        XCTAssertTrue(window.staticTexts["目标应用"].exists)
        XCTAssertTrue(window.staticTexts[dark ? "测试输入框 · 允许访问" : "测试输入框 · 未获授权"].exists)
        XCTAssertTrue(window.staticTexts["原输入框"].exists)
        XCTAssertTrue(window.staticTexts["无法确认"].exists)
        XCTAssertTrue(window.staticTexts["屏幕录制"].exists)
        XCTAssertTrue(window.staticTexts[dark ? "预检通过" : "预检未通过"].exists)
        XCTAssertTrue(window.staticTexts["双击修饰键"].exists)
        XCTAssertTrue(window.staticTexts["未启用"].exists)
        XCTAssertTrue(window.staticTexts[dark ? "按键未获授权，未填入" : "已发送粘贴指令"].exists)
        check.click()
        XCTAssertTrue(title.isHittable)
        keepAppearance(of: window, name: "AccessDetails")
        disclosure.click()
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
    }

    /// Permission state is environment-dependent, but the settings page must
    /// expose one unambiguous check/request action instead of two identical ones.
    func testSettingsShowsSinglePermissionAction() {
        openSettings()
        let window = app.windows["\(appDisplayName) 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(
            window.buttons["accessibilityPermissionButton"].waitForExistence(timeout: 3),
            "settings should expose one accessibility permission action")
        XCTAssertTrue(window.buttons["accessibilityPermissionButton"].isHittable)
        XCTAssertTrue(window.buttons["打开系统设置"].isHittable)
        XCTAssertFalse(window.buttons["请求权限"].exists)
        XCTAssertFalse(window.buttons["重新检测"].exists)
    }

    /// The screenshot hotkey must stay user-configurable from Settings.
    func testSettingsShowsScreenshotShortcutRecorder() {
        openSettings()
        let window = app.windows["\(appDisplayName) 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        XCTAssertTrue(
            window.descendants(matching: .any)["screenshotShortcutRecorder"]
                .waitForExistence(timeout: 3),
            "settings should expose the screenshot shortcut recorder")
        let defaultReturn = window.descendants(matching: .any)["pressEnterDefaultToggle"]
        XCTAssertTrue(defaultReturn.isHittable, "the default fill behavior should be reachable without scrolling")
    }

    /// A shortcut that is currently registered as a global hotkey must still
    /// reach a focused recorder. Before KeyboardShortcuts 3.1 the Carbon hotkey
    /// stayed registered while recording and swallowed the keystroke, so it
    /// could never be re-recorded.
    func testShortcutRecorderCapturesACurrentlyRegisteredShortcut() throws {
        openSettings()
        let window = app.windows["\(appDisplayName) 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let recorder = window.descendants(matching: .any)["screenshotShortcutRecorder"]
        XCTAssertTrue(recorder.waitForExistence(timeout: 3))
        startRecording(in: recorder)

        // The test build registers ⌃⌥⌘K for the peek hotkey (launch arguments).
        // Recording it as the screenshot shortcut must trigger the conflict
        // warning — proof the recorder received an event the hotkey would have
        // consumed before 3.1.
        pressVirtualShortcut(.peek)

        let conflictSheet = app.sheets.firstMatch
        XCTAssertTrue(
            conflictSheet.waitForExistence(timeout: 3),
            "recording a registered hotkey should present the conflict sheet")
        XCTAssertTrue(
            conflictSheet.staticTexts["此快捷键已用于“打开搜索浮层”，请选择其他组合键。"].waitForExistence(
                timeout: 3),
            "recording a registered hotkey should reach the recorder and report the conflict")
        XCTAssertTrue(
            app.textFields["搜索短语"].waitForNonExistence(timeout: 2),
            "the peek hotkey must stay paused while a recorder is recording")
    }

    /// The app theme picker must persist the chosen appearance.
    func testSettingsAppThemeSurvivesRelaunch() {
        openSettings()
        let window = app.windows["\(appDisplayName) 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let picker = window.popUpButtons["appThemePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3), "settings should expose the app theme picker")
        keepAppearance(of: window, name: "Settings")
        picker.click()
        let dark = app.menuItems["深色"]
        XCTAssertTrue(dark.waitForExistence(timeout: 3))
        dark.click()
        XCTAssertEqual(picker.value as? String, "深色")

        relaunch()
        openSettings()
        let reopened = app.windows["\(appDisplayName) 设置"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        let reopenedPicker = reopened.popUpButtons["appThemePicker"]
        XCTAssertTrue(reopenedPicker.waitForExistence(timeout: 3))
        XCTAssertEqual(
            reopenedPicker.value as? String, "深色", "app theme should persist across relaunch")
        keepAppearance(of: reopened, name: "Settings-Dark")
        openPeek()
        XCTAssertTrue(app.buttons["收藏"].waitForExistence(timeout: 3))
        keepPeekAppearance(name: "Peek-Dark")
        // As in openPeek, avoid XCTest activating Settings and resigning the panel before mouse-up.
        statusItem().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(app.textFields["搜索短语"].waitForNonExistence(timeout: 3))
        let manage = statusMenuItem("manageClicked", name: "manager")
        let menu = app.menus.containing(.menuItem, identifier: "quickPhrases").firstMatch
        keepAppearance(of: menu, name: "Menu-Dark")
        manage.click()
        let manager = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(manager.buttons["保存"].waitForExistence(timeout: 3))
        keepAppearance(of: manager, name: "Manager-Dark")
    }

    /// Import entry: the picker must open; parsing is covered by unit tests.
    func testManagerImportMenuShowsFilePicker() {
        openAndCancelFilePanel(menuID: "importMenu", itemTitle: "从文件导入…")
    }

    /// Export entry: the save panel must open; encoding is covered by unit tests.
    func testManagerExportMenuShowsSavePanel() {
        openAndCancelFilePanel(menuID: "exportMenu", itemTitle: "分享全部短语…")
    }

    func testManagerShareFilterShowsSavePanel() {
        openAndCancelFilePanel(menuID: "exportMenu", itemTitle: "分享当前筛选（1 条）…", favoritesOnly: true)
    }

    func testManagerBackupShowsSavePanel() {
        openAndCancelFilePanel(menuID: "exportMenu", itemTitle: "完整备份…")
    }

    private func openAndCancelFilePanel(menuID: String, itemTitle: String, favoritesOnly: Bool = false) {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        if favoritesOnly {
            let favorites = app.descendants(matching: .any)["sidebarFilter_favorites"]
            XCTAssertTrue(favorites.wait(for: \.isHittable, toEqual: true, timeout: 3))
            favorites.click()
            XCTAssertTrue(window.staticTexts["稍后回复"].waitForNonExistence(timeout: 3))
            XCTAssertTrue(window.staticTexts["问候开场"].exists)
        }

        let menu = window.menuButtons[menuID]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.click()

        // XCUITest's automatic menu hover can leave the item highlighted without dismissing the menu.
        let item = menu.menuItems.matching(NSPredicate(format: "title == %@", itemTitle)).firstMatch
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 3), "\(itemTitle) must be hittable")
        if menuID == "exportMenu" { keepAppearance(of: menu.menus.firstMatch, name: "ExportOptions") }
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(item.waitForNonExistence(timeout: 3), "\(itemTitle) must dismiss the menu")

        let panel = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "\(itemTitle) must open its file panel")
        XCTAssertTrue(panel.buttons[menuID == "importMenu" ? "导入" : "导出"].exists)
        if favoritesOnly {
            let summary = panel.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "1 条短语，"))
            XCTAssertTrue(summary.firstMatch.waitForExistence(timeout: 3))
        }
        if menuID == "exportMenu" { keepAppearance(of: panel, name: "ExportPanel") }
        let cancel = panel.buttons.matching(
            NSPredicate(format: "title == %@ OR title == %@", "取消", "Cancel")
        ).firstMatch
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 3))
        cancel.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
    }

    /// The per-phrase "press Return after fill" switch must reach the stored phrase.
    func testManagerPressEnterTogglePersists() throws {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let rows = window.outlines.element(boundBy: 1).outlineRows
        XCTAssertTrue(rows.element(boundBy: 2).waitForExistence(timeout: 3))
        rows.element(boundBy: 2).coordinate(
            withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)
        ).click()

        let toggle = window.switches["pressEnterToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        let before = isOn(toggle)
        toggle.click()
        XCTAssertEqual(isOn(toggle), !before)
        XCTAssertTrue(
            window.images["填入后自动回车"].waitForExistence(timeout: 3),
            "press-enter badge must expose a label for VoiceOver")

        var stored: Bool?
        let deadline = Date().addingTimeInterval(3)
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            stored =
                try storedPhrases().first {
                    ($0["title"] as? String) == "带日期"
                }?["pressEnterAfter"] as? Bool
        } while stored != !before && Date() < deadline
        XCTAssertEqual(stored, !before, "press-enter toggle should persist to phrases.json")
    }

    /// The manager's "new phrase from clipboard" entry must keep the RTF payload.
    func testManagerClipboardRichTextCreatesPhrase() throws {
        let pasteboard = try XCTUnwrap(testPasteboard)
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString("格式文本片段", forType: .string)
        pasteboardItem.setData(
            Data(#"{\rtf1\ansi\ansicpg1252 {\fonttbl\f0\fswiss Helvetica;}\f0\fs24 Rich text}"#.utf8),
            forType: .rtf)
        pasteboard.clearContents()
        pasteboard.writeObjects([pasteboardItem])

        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let importMenu = window.menuButtons["importMenu"]
        XCTAssertTrue(importMenu.waitForExistence(timeout: 3))
        // A pasteboard change can dismiss the menu between the query and the
        // click; reopen and retry instead of failing on a closed popover.
        var clicked = false
        for _ in 0..<3 {
            importMenu.click()
            let clipboardItem = app.menuItems.matching(
                NSPredicate(format: "title == %@", "从剪贴板新建（保留格式）…")
            ).firstMatch
            if clipboardItem.waitForExistence(timeout: 3) {
                clipboardItem.click()
                clicked = true
                break
            }
        }
        XCTAssertTrue(clicked, "the clipboard entry should be selectable")

        var created = try storedPhrases().first { ($0["content"] as? String) == "格式文本片段" }
        let deadline = Date().addingTimeInterval(3)
        while created == nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            created = try storedPhrases().first { ($0["content"] as? String) == "格式文本片段" }
        }
        let row = try XCTUnwrap(created, "the clipboard phrase should be stored")
        XCTAssertNotNil(row["rtfData"], "the RTF payload should be kept")
        XCTAssertTrue(
            window.images["保留格式"].waitForExistence(timeout: 3),
            "rich-text badge must expose a label for VoiceOver")
    }

    /// Recording a live global hotkey on a phrase must report the conflict.
    func testManagerPhraseShortcutRecorderReportsConflict() throws {
        focusPhraseRecorder()
        // The test build registers ⌃⌥⌘K for the peek hotkey.
        pressVirtualShortcut(.peek)
        let conflictSheet = app.sheets.firstMatch
        XCTAssertTrue(conflictSheet.waitForExistence(timeout: 3))
        XCTAssertTrue(
            conflictSheet.staticTexts["此快捷键已用于“打开搜索浮层”，请选择其他组合键。"].waitForExistence(timeout: 3))
    }

    func testManagerPhraseRecorderTakesFocusWithoutTyping() {
        focusPhraseRecorder()
    }

    private func focusPhraseRecorder() {
        openManager()
        let window = app.windows["\(appDisplayName) · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let rows = window.outlines.element(boundBy: 1).outlineRows
        XCTAssertTrue(rows.element(boundBy: 2).waitForExistence(timeout: 3))
        rows.element(boundBy: 2).coordinate(
            withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)
        ).click()

        let recorder = window.searchFields["phraseShortcutRecorder"]
        XCTAssertTrue(recorder.waitForExistence(timeout: 3))
        startRecording(in: recorder)
    }

    private func startRecording(in recorder: XCUIElement) {
        let idle = recorder.placeholderValue
        recorder.click()
        let recording = NSPredicate { _, _ in recorder.placeholderValue != idle }
        let active = expectation(for: recording, evaluatedWith: recorder)
        wait(for: [active], timeout: 4)
    }
}
