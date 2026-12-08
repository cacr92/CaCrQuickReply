import CoreGraphics
import XCTest

/// Real-UI end-to-end tests: launches the UI-test build (separate bundle id,
/// temp data dir) and drives its actual windows, menus and controls.
final class QuickReplyUITests: XCTestCase {
    private var app: XCUIApplication!
    private var supportDir: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        supportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyUITest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

        app = XCUIApplication()
        app.launchEnvironment["QUICKREPLY_SUPPORT_DIR"] = supportDir.path
        // A non-default shortcut keeps this build from competing with the
        // production app's global hotkey while both are running.
        app.launchArguments += [
            "-KeyboardShortcuts_togglePeek",
            // The argument domain parses values as old-style plists; the outer
            // quotes keep the JSON a string instead of being dropped.
            #""{"carbonKeyCode":40,"carbonModifiers":6400}""#,
        ]
        app.launch()
    }

    override func tearDownWithError() throws {
        app.terminate()
        try? FileManager.default.removeItem(at: supportDir)
    }

    func testStatusItemOpensPanelAndEscapeClosesIt() {
        let statusItem = statusItem()
        statusItem.click()

        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "peek panel should show its search field")

        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertFalse(search.waitForExistence(timeout: 2), "Esc should close the panel")
    }

    func testManagerCreatesAndSavesPhraseToIsolatedStore() throws {
        openManager()

        let window = app.windows["QuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5), "manager window should open")

        let add = app.buttons["新增短语"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.click()

        let title = app.textFields["给短语起个名字（可留空）"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.click()
        title.typeText("UI 测试短语")

        let content = app.textViews.firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 3))
        content.click()
        content.typeText("from XCUITest")

        let save = app.buttons["保存"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.click()

        // The phrase must land in the temporary store this build was pointed at.
        let file = supportDir.appendingPathComponent("phrases.json")
        let json = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        XCTAssertTrue(json.contains("UI 测试短语"))
        XCTAssertTrue(json.contains("from XCUITest"))
    }

    func testManagerRowClickSelectsPhrase() throws {
        openManager()
        let window = app.windows["QuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let rows = window.outlines.element(boundBy: 1).outlineRows
        XCTAssertTrue(rows.element(boundBy: 2).waitForExistence(timeout: 3))
        rows.element(boundBy: 2).coordinate(
            withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)
        ).click()

        let title = window.textFields["给短语起个名字（可留空）"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertEqual(title.value as? String, "带日期", "row click should select that phrase")
    }

    func testManagerDragReorderPersistsInGlobalOrder() throws {
        openManager()
        let window = app.windows["QuickReply · 短语管理"]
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
        let window = app.windows["QuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        // The seeded first phrase is a favorite, so the header offers "取消收藏".
        let favorite = app.buttons["取消收藏"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 3))
        favorite.click()

        let rows = try storedPhrases()
        let greeting = try XCTUnwrap(rows.first { ($0["title"] as? String) == "问候开场" })
        XCTAssertEqual(greeting["isFavorite"] as? Bool, false)
    }

    func testManagerDeleteUsesConfirmationAlert() throws {
        openManager()
        let window = app.windows["QuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        window.staticTexts["稍后回复"].click()
        let delete = app.buttons["删除短语"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.click()

        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "delete must ask for confirmation")
        XCTAssertTrue(alert.staticTexts["删除这条短语？"].exists)
        alert.buttons["删除"].click()

        let titles = try storedPhrases().compactMap { $0["title"] as? String }
        XCTAssertFalse(titles.contains("稍后回复"))
        XCTAssertEqual(titles.count, 2)
    }

    func testSettingsToggleSurvivesWindowReopen() throws {
        openSettings()
        let window = app.windows["QuickReply 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let restoreToggle = window.switches["restoreClipboardToggle"]
        XCTAssertTrue(restoreToggle.waitForExistence(timeout: 3))
        let before = isOn(restoreToggle)
        restoreToggle.click()

        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertFalse(window.waitForExistence(timeout: 2))

        openSettings()
        let reopened = app.windows["QuickReply 设置"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        let reopenedToggle = reopened.switches["restoreClipboardToggle"]
        XCTAssertTrue(reopenedToggle.waitForExistence(timeout: 3))
        XCTAssertEqual(isOn(reopenedToggle), !before, "toggle should persist across reopen")
    }

    func testFillWithoutAccessibilityShowsPermissionGuide() {
        statusItem().click()
        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])

        // Without the one-time Accessibility grant the app must guide the user,
        // never fail silently. (After granting, this branch becomes the real
        // paste path and needs a paste-target app.)
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "permission guide should appear")
        XCTAssertTrue(alert.staticTexts["需要“辅助功能”权限"].exists)
        alert.buttons["稍后"].click()
    }

    func testCustomGlobalHotkeyOpensPanel() throws {
        // XCUITest's typeKey never reaches system-wide hotkeys, so this posts a
        // real HID keystroke; it needs a one-time Accessibility grant for the
        // runner. Not a silent skip: the grant is documented in AGENTS.md.
        try XCTSkipUnless(
            CGPreflightPostEventAccess(),
            "授予 QuickReplyUITests-Runner 辅助功能权限后可全自动运行此用例")
        // Seeded through launch arguments, so it cannot clash with production.
        postGlobalKeystroke(keyCode: 40, flags: [.maskControl, .maskAlternate, .maskCommand])

        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "global hotkey should open the peek panel")
    }

    // MARK: - Helpers

    /// XCUITest's typeKey injects into the target app's queue and never reaches
    /// system-wide Carbon hotkeys; only a HID-level event does. Never skips.
    private func postGlobalKeystroke(keyCode: CGKeyCode, flags: CGEventFlags) {
        XCTAssertTrue(
            CGPreflightPostEventAccess(),
            "UI-test runner needs Accessibility permission to post a global hotkey")
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private func isOn(_ toggle: XCUIElement) -> Bool {
        if let number = toggle.value as? NSNumber { return number.boolValue }
        return (toggle.value as? String) == "1"
    }

    private func openSettings() {
        statusItem().rightClick()
        let item = app.menuItems["settingsClicked"]
        XCTAssertTrue(item.waitForExistence(timeout: 3), "context menu should list settings entry")
        item.click()
    }

    private func storedPhrases() throws -> [[String: Any]] {
        let file = supportDir.appendingPathComponent("phrases.json")
        let data = try Data(contentsOf: file)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func statusItem() -> XCUIElement {
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "menu bar item should exist")
        return item
    }

    private func openManager() {
        statusItem().rightClick()
        // The same title exists in the app's main menu; the status item's item
        // is identified by its action selector.
        let item = app.menuItems["manageClicked"]
        XCTAssertTrue(item.waitForExistence(timeout: 3), "context menu should list manager entry")
        item.click()
    }
}
