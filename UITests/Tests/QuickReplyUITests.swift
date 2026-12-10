import AppKit
import CoreGraphics
import XCTest

/// Real-UI end-to-end tests: launches the UI-test build (separate bundle id,
/// temp data dir) and drives its actual windows, menus and controls.
final class QuickReplyUITests: XCTestCase {
    private var app: XCUIApplication!
    private var supportDir: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        // The runner is sandboxed: its own temporaryDirectory is inside its
        // container (the app under test cannot write there) and it cannot write
        // /tmp at all. Point both at /tmp and let the unsandboxed app create it;
        // the runner only reads it, which its read-only "/" exception allows.
        supportDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("QuickReplyUITest-\(UUID().uuidString)", isDirectory: true)

        app = XCUIApplication()
        app.launchEnvironment["QUICKREPLY_SUPPORT_DIR"] = supportDir.path
        // A non-default shortcut keeps this build from competing with the
        // production app's global hotkey while both are running.
        app.launchArguments += [
            "-KeyboardShortcuts_togglePeek",
            // The argument domain parses values as old-style plists; the outer
            // quotes keep the JSON a string instead of being dropped.
            #""{"carbonKeyCode":40,"carbonModifiers":6400}""#,
            // Keep the test build off the production screenshot shortcut too.
            "-KeyboardShortcuts_screenshot",
            #""{"carbonKeyCode":7,"carbonModifiers":6400}""#,
        ]
        app.launch()
        // Let the status item settle into the menu bar before interacting;
        // clicking while it is still being laid out is unreliable.
        XCTAssertTrue(app.statusItems.firstMatch.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }

    override func tearDownWithError() throws {
        app.terminate()
        // The app under test creates this dir; the sandboxed runner can't.
        try? FileManager.default.removeItem(atPath: supportDir.path)
    }

    func testStatusItemOpensPanelAndEscapeClosesIt() {
        openPeek()

        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "peek panel should show its search field")

        // Click the status item to toggle; typeKey would trip the system IME
        // consent dialog for the machine's input source.
        statusItem().click()
        XCTAssertFalse(search.waitForExistence(timeout: 2), "clicking the status item again should close the panel")
    }

    /// Typing into fields is covered by ManagerViewModelTests: synthesized
    /// keystrokes trip the system IME permission dialog (see the filter test
    /// below), so this only exercises the button → store wiring.
    func testManagerCreatesAndSavesPhraseToIsolatedStore() throws {
        openManager()

        let window = app.windows["CaCrQuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5), "manager window should open")

        let before = try storedPhrases().count
        let add = app.buttons["新增短语"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.click()

        let save = app.buttons["保存"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        save.click()

        // The new draft must land in the temporary store this build was pointed at.
        XCTAssertEqual(try storedPhrases().count, before + 1)
    }

    func testManagerRowClickSelectsPhrase() throws {
        openManager()
        let window = app.windows["CaCrQuickReply · 短语管理"]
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
        let window = app.windows["CaCrQuickReply · 短语管理"]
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
        let window = app.windows["CaCrQuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        // The seeded first phrase is a favorite, so the header offers "取消收藏".
        let favorite = app.buttons["取消收藏"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 3))
        favorite.click()

        let rows = try storedPhrases()
        let greeting = try XCTUnwrap(rows.first { ($0["title"] as? String) == "问候开场" })
        XCTAssertEqual(greeting["isFavorite"] as? Bool, false)
    }

    /// Group naming itself is covered by ManagerViewModelTests; synthesized text
    /// input would trip the system IME permission dialog, so this covers the
    /// dropdown wiring and the new-group prompt path only.
    func testManagerGroupDropdownAddsNewGroup() throws {
        openManager()
        let window = app.windows["CaCrQuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let groupMenu = app.descendants(matching: .any)["groupMenuButton"]
        XCTAssertTrue(groupMenu.waitForExistence(timeout: 3))
        groupMenu.click()

        // Preset groups are offered even though no seeded phrase uses them.
        let work = app.menuItems["工作"]
        XCTAssertTrue(work.waitForExistence(timeout: 3))
        work.click()

        let first = try XCTUnwrap(try storedPhrases().first)
        XCTAssertEqual(first["group"] as? String, "工作")

        groupMenu.click()
        let add = app.menuItems["新增分组…"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.click()

        XCTAssertTrue(
            app.textFields["例如：售后"].waitForExistence(timeout: 3),
            "new-group prompt should offer a name field")
        let cancel = app.buttons["取消"]
        if cancel.waitForExistence(timeout: 2) { cancel.click() }
    }

    func testManagerDeleteUsesConfirmationAlert() throws {
        openManager()
        let window = app.windows["CaCrQuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        window.staticTexts["稍后回复"].click()
        let delete = app.buttons["删除短语"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.click()

        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "delete must ask for confirmation")
        XCTAssertTrue(alert.staticTexts["删除这条短语？"].exists)
        // Click the default button; typeKey would trip the IME consent dialog.
        alert.buttons["删除"].click()
        XCTAssertFalse(alert.waitForExistence(timeout: 3))

        let titles = try storedPhrases().compactMap { $0["title"] as? String }
        XCTAssertFalse(titles.contains("稍后回复"))
        XCTAssertEqual(titles.count, 2)
    }

    func testSettingsToggleSurvivesWindowReopen() throws {
        openSettings()
        let window = app.windows["CaCrQuickReply 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let restoreToggle = window.switches["restoreClipboardToggle"]
        XCTAssertTrue(restoreToggle.waitForExistence(timeout: 3))
        let before = isOn(restoreToggle)
        restoreToggle.click()

        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertFalse(window.waitForExistence(timeout: 2))

        openSettings()
        let reopened = app.windows["CaCrQuickReply 设置"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        let reopenedToggle = reopened.switches["restoreClipboardToggle"]
        XCTAssertTrue(reopenedToggle.waitForExistence(timeout: 3))
        XCTAssertEqual(isOn(reopenedToggle), !before, "toggle should persist across reopen")
    }

    func testSettingsClipboardPauseTogglePersists() {
        openSettings()
        let window = app.windows["CaCrQuickReply 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let pauseToggle = window.switches["clipboardHistoryPausedToggle"]
        XCTAssertTrue(pauseToggle.waitForExistence(timeout: 3))
        let before = isOn(pauseToggle)
        pauseToggle.click()

        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertFalse(window.waitForExistence(timeout: 2))

        openSettings()
        let reopened = app.windows["CaCrQuickReply 设置"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        let reopenedToggle = reopened.switches["clipboardHistoryPausedToggle"]
        XCTAssertTrue(reopenedToggle.waitForExistence(timeout: 3))
        XCTAssertEqual(isOn(reopenedToggle), !before, "pause toggle should persist across reopen")
    }

    /// Search/pinyin filtering is covered by PeekViewModelTests; synthesizing
    /// keystrokes locally trips the system IME permission dialog, which steals
    /// focus and closes the nonactivating panel, so the UI layer only covers
    /// the chip interaction.
    func testPeekFavoriteFilterShowsFavoritesOnly() {
        openPeek()
        let favoriteChip = app.buttons["收藏"]
        XCTAssertTrue(favoriteChip.waitForExistence(timeout: 5))
        favoriteChip.click()

        XCTAssertTrue(peekEntry("问候开场").waitForExistence(timeout: 3))
        XCTAssertFalse(
            peekEntry("稍后回复").waitForExistence(timeout: 1),
            "favorites filter should hide non-favorite phrases")
    }

    func testManagerBatchFavoriteAndDelete() throws {
        openManager()
        let window = app.windows["CaCrQuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let batch = app.buttons["batchModeButton"]
        XCTAssertTrue(batch.waitForExistence(timeout: 3))
        batch.click()

        let checkboxes = window.buttons.matching(identifier: "selectPhraseCheckbox")
        XCTAssertTrue(checkboxes.element(boundBy: 1).waitForExistence(timeout: 3))
        checkboxes.element(boundBy: 1).click()  // 稍后回复
        XCTAssertTrue(window.staticTexts["已选 1 条"].waitForExistence(timeout: 3))

        app.buttons["收藏所选"].click()
        let rows = try storedPhrases()
        let later = try XCTUnwrap(rows.first { ($0["title"] as? String) == "稍后回复" })
        XCTAssertEqual(later["isFavorite"] as? Bool, true)

        app.buttons["删除所选"].click()
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["删除"].click()
        XCTAssertFalse(alert.waitForExistence(timeout: 3))

        let titles = try storedPhrases().compactMap { $0["title"] as? String }
        XCTAssertFalse(titles.contains("稍后回复"))
        XCTAssertEqual(titles.count, 2)
    }

    func testClipboardEntrySavesAsPhrase() throws {
        let pasteboard = NSPasteboard.general
        let saved = snapshotPasteboard()
        pasteboard.clearContents()
        pasteboard.setString("剪贴板转短语测试", forType: .string)
        defer { restorePasteboard(saved) }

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
        entry.rightClick()

        let saveItem = app.menuItems["保存为短语…"]
        XCTAssertTrue(saveItem.waitForExistence(timeout: 3))
        saveItem.click()

        let window = app.windows["CaCrQuickReply · 短语管理"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let titles = try storedPhrases().compactMap { $0["title"] as? String }
        let contents = try storedPhrases().compactMap { $0["content"] as? String }
        XCTAssertTrue(titles.contains("剪贴板转短语测试") || contents.contains("剪贴板转短语测试"))
    }

    func testFillWithoutAccessibilityShowsPermissionGuide() {
        openPeek()
        let search = app.textFields["搜索短语"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // Click a row to fill; no keystrokes, so no IME consent dialog.
        peekEntry("问候开场").click()

        // Without the one-time Accessibility grant the app must guide the user,
        // never fail silently. (After granting, this branch becomes the real
        // paste path and needs a paste-target app.)
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "permission guide should appear")
        XCTAssertTrue(alert.staticTexts["需要“辅助功能”权限"].exists)
        alert.buttons["稍后"].click()
        XCTAssertFalse(alert.waitForExistence(timeout: 3))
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

    /// A peek list row carrying `title` in its accessibility label.
    private func peekEntry(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", title)
        ).firstMatch
    }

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

    /// Closes an open status menu by clicking the status item, avoiding the
    /// typeKey IME consent dialog. A click that opens the peek is toggled shut.
    private func dismissStatusMenu() {
        statusItem().click()
        if app.textFields["搜索短语"].waitForExistence(timeout: 1) { statusItem().click() }
    }

    private func isOn(_ toggle: XCUIElement) -> Bool {
        if let number = toggle.value as? NSNumber { return number.boolValue }
        return (toggle.value as? String) == "1"
    }

    /// Snapshot every pasteboard type so the test never destroys the user's clipboard.
    private func snapshotPasteboard() -> [[NSPasteboard.PasteboardType: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            Dictionary(
                uniqueKeysWithValues: item.types.compactMap { type in
                    item.data(forType: type).map { (type, $0) }
                })
        }
    }

    private func restorePasteboard(_ snapshot: [[NSPasteboard.PasteboardType: Data]]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let items = snapshot.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    /// XCUITest occasionally delivers the click twice (open then close) or the
    /// inactive agent loses key right after opening; retry before failing.
    private func openPeek() {
        for _ in 0..<3 {
            statusItem().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            if app.textFields["搜索短语"].waitForExistence(timeout: 3) { return }
            // A late panel opened on the second click; toggle it closed. Clicking
            // the status item avoids typeKey, which trips the IME consent dialog.
            statusItem().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTFail("peek panel should show its search field")
    }

    private func openSettings() {
        statusMenuItem("settingsClicked", name: "settings").click()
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
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        XCTFail("context menu should list \(name) entry")
        return item
    }

    private func storedPhrases() throws -> [[String: Any]] {
        let file = supportDir.appendingPathComponent("phrases.json")
        let data = try Data(contentsOf: file)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func statusItem() -> XCUIElement {
        let item = app.statusItems.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "menu bar item should exist")
        // Right after a relaunch the item can report a stale frame; clicking it
        // then lands at the menu bar's far left and opens the Apple menu.
        let deadline = Date().addingTimeInterval(3)
        while !item.isHittable && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return item
    }

    private func openManager() {
        // The same title exists in the app's main menu; the status item's item
        // is identified by its action selector.
        statusMenuItem("manageClicked", name: "manager").click()
    }

    /// Screenshot capture itself needs Screen Recording TCC, which the UI-test
    /// build cannot grant itself; the menu entry is the automatable boundary.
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

    /// Screen Recording is a TCC boundary the test build cannot grant itself:
    /// without it the entry must guide the user; with it the overlay must open
    /// and right-click must cancel (Esc is no longer the only way out).
    func testScreenshotEntryOpensOverlayOrGuidesForPermission() {
        statusMenuItem("captureAreaClicked", name: "screenshot").click()

        let overlay = app.descendants(matching: .any)["captureOverlay"]
        let guide = app.dialogs.firstMatch
        // Asking TCC can block the app's main thread for a while before either
        // the overlay or our guide shows, so poll instead of a single wait.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !overlay.exists, !guide.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTAssertTrue(
            overlay.exists || guide.exists,
            "screenshot entry should open the overlay or the permission guide")

        if guide.exists {
            XCTAssertTrue(guide.staticTexts["需要“屏幕录制”权限"].exists)
            guide.buttons["稍后"].click()
            return
        }

        // Right-click anywhere on the overlay cancels the capture.
        overlay.rightClick()
        XCTAssertFalse(
            overlay.waitForExistence(timeout: 3), "right click should cancel the capture overlay")
    }

    /// Dragging out a region must reveal the quick bar, and its copy button
    /// must put the PNG on the clipboard without a key press.
    func testScreenshotSelectionShowsQuickBarAndCopies() throws {
        let saved = snapshotPasteboard()
        defer { restorePasteboard(saved) }

        statusMenuItem("captureAreaClicked", name: "screenshot").click()
        let overlay = app.descendants(matching: .any)["captureOverlay"]
        let guide = app.dialogs.firstMatch
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !overlay.exists, !guide.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        if guide.exists {
            // Same TCC boundary as the entry test: assert the guide, not silence.
            XCTAssertTrue(guide.staticTexts["需要“屏幕录制”权限"].exists)
            guide.buttons["稍后"].click()
            return
        }
        XCTAssertTrue(overlay.exists, "screenshot overlay should open with permission granted")

        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
            .press(forDuration: 0.2, thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))

        let copy = app.buttons["copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "quick bar should appear under the selection")
        XCTAssertTrue(app.buttons["text"].exists, "quick bar should offer a text tool")
        copy.click()

        let pngType = NSPasteboard.PasteboardType.png
        let pasteboardDeadline = Date().addingTimeInterval(10)
        while Date() < pasteboardDeadline, NSPasteboard.general.data(forType: pngType) == nil {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertNotNil(NSPasteboard.general.data(forType: pngType), "copy button should put a PNG on the pasteboard")
        XCTAssertFalse(overlay.exists, "copying should dismiss the overlay")
    }

    /// The floating quick bar must be movable so it cannot block the region
    /// behind it while the selection is being adjusted.
    func testScreenshotQuickBarCanBeDragged() {
        statusMenuItem("captureAreaClicked", name: "screenshot").click()
        let overlay = app.descendants(matching: .any)["captureOverlay"]
        let guide = app.dialogs.firstMatch
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !overlay.exists, !guide.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        if guide.exists {
            // Same TCC boundary as the entry test: assert the guide, not silence.
            XCTAssertTrue(guide.staticTexts["需要“屏幕录制”权限"].exists)
            guide.buttons["稍后"].click()
            return
        }
        XCTAssertTrue(overlay.exists, "screenshot overlay should open with permission granted")

        overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
            .press(forDuration: 0.2, thenDragTo: overlay.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))

        let handle = app.descendants(matching: .any)["quickBarDragHandle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 5), "quick bar should offer a drag handle")
        let before = handle.frame
        // Drag through the overlay's coordinate space: XCUITest's element-level
        // press-drag misreads the borderless overlay as a scroll container.
        let overlayFrame = overlay.frame
        let origin = CGVector(
            dx: (handle.frame.midX - overlayFrame.minX) / overlayFrame.width,
            dy: (handle.frame.midY - overlayFrame.minY) / overlayFrame.height)
        let start = overlay.coordinate(withNormalizedOffset: origin)
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 50)))
        XCTAssertNotEqual(
            handle.frame.origin, before.origin, "dragging the handle should move the quick bar")

        overlay.rightClick()
    }

    /// Sparkle's update window is a system boundary; the entry is the automatable part.
    func testStatusMenuListsCheckForUpdatesEntry() {
        XCTAssertTrue(
            statusMenuItem("checkForUpdatesClicked", name: "check for updates").exists,
            "status menu should expose the update entry")
        dismissStatusMenu()
    }

    /// The screenshot hotkey must stay user-configurable from Settings.
    func testSettingsShowsScreenshotShortcutRecorder() {
        openSettings()
        let window = app.windows["CaCrQuickReply 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        XCTAssertTrue(
            window.descendants(matching: .any)["screenshotShortcutRecorder"]
                .waitForExistence(timeout: 3),
            "settings should expose the screenshot shortcut recorder")
    }

    /// The app theme picker must persist the chosen appearance.
    func testSettingsAppThemePersists() {
        openSettings()
        let window = app.windows["CaCrQuickReply 设置"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        let picker = window.popUpButtons["appThemePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3), "settings should expose the app theme picker")
        picker.click()
        let dark = app.menuItems["深色"]
        XCTAssertTrue(dark.waitForExistence(timeout: 3))
        dark.click()
        XCTAssertEqual(picker.value as? String, "深色")

        window.buttons["_XCUI:CloseWindow"].click()
        XCTAssertFalse(window.waitForExistence(timeout: 2))

        openSettings()
        let reopened = app.windows["CaCrQuickReply 设置"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        let reopenedPicker = reopened.popUpButtons["appThemePicker"]
        XCTAssertTrue(reopenedPicker.waitForExistence(timeout: 3))
        XCTAssertEqual(
            reopenedPicker.value as? String, "深色", "app theme should persist across reopen")
    }
}
