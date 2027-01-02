import AppKit
import Combine
import CombineSchedulers
import CoreGraphics
import Foundation
import QuickReplyCore
import SwiftUI
import Testing

@testable import QuickReply

/// End-to-end flows through the real coordinator wiring, peek view model,
/// paste service and store: temp files, a private pasteboard, recorded key
/// events and virtual time only (no real ⌘V, clipboard or global hotkeys).
@MainActor
struct EndToEndTests {
    private let pasteboards = TestPasteboards()

    @MainActor
    private final class Harness {
        let spy = KeyEventSpy()
        let scheduler = DispatchQueue.test
        let store: PhraseStore
        let settings: SettingsStore
        let history: ClipboardHistory
        let pasteboard: NSPasteboard
        let paste: PasteService
        let coordinator: Coordinator
        let presented = NSHashTable<NSWindow>.weakObjects()

        init(
            access: Bool = true,
            wire: Bool = true
        ) throws {
            _ = NSApplication.shared
            store = try TestSupport.makeStore()
            settings = TestSupport.makeSettings()
            pasteboard = NSPasteboard.withUniqueName()
            history = ClipboardHistory(pasteboard: pasteboard)
            let spy = self.spy
            paste = PasteService(
                pasteboard: pasteboard,
                checkAccess: { access },
                requestAccess: { false },
                postKey: { key, flags in spy.record(key, flags) },
                scheduler: scheduler.eraseToAnyScheduler()
            )
            coordinator = Coordinator(
                store: store, settings: settings, history: history, paste: paste,
                presentation: TestSupport.offscreenPresentation(presented))
            TestSupport.isolateShortcuts(coordinator.managerVM)
            coordinator.scheduler = scheduler.eraseToAnyScheduler()
            coordinator.registerShortcut = { _, _ in Issue.record("Unexpected global shortcut registration") }
            coordinator.frontmostPID = { 101 }
            coordinator.variablePrompt = { _ in
                Issue.record("Unexpected variable prompt")
                return nil
            }
            if wire { coordinator.wireFlows() }
        }

        deinit { pasteboard.releaseGlobally() }

        func route(_ code: UInt16, flags: NSEvent.ModifierFlags = [], text: String = "") -> Bool {
            let event = TestSupport.keyEvent(
                code, characters: text, modifiers: flags, window: coordinator.panel.panel)
            return coordinator.panel.handleKeyDown(event) == nil
        }

        func confirmPeekSelection() {
            coordinator.handleReopen()
            #expect(coordinator.panel.isVisible)
            coordinator.peekVM.confirmSelection()
        }

        func setClipboard(_ text: String) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }

    @Test(arguments: [false, true])
    func screenshotReplyUsesEditedTextWithoutRememberingOrSending(structured: Bool) throws {
        let h = try Harness()
        var attachment = h.store.addNew(content: "富文本")
        attachment.rtfData = Data([1])
        h.store.update(attachment)
        let phrase = h.store.addNew(
            content: (structured ? "{#表单}" : "") + "核对 {单号}，{clipboard}", pressEnterAfter: true)
        h.store.setLastVariables(id: phrase.id, values: ["单号": "不应带入"])
        let other = h.store.addNew(content: "别的短语")
        h.store.toggleFavorite(id: other.id)
        var rule = ApplicationRule()
        rule.preferredPhraseID = phrase.id
        h.settings.setRule(rule, for: "com.example.mail")
        h.coordinator.bundleIDForPID = { _ in "com.example.mail" }
        h.setClipboard("不应读取")
        let version = h.pasteboard.changeCount
        let receive = h.coordinator.prepareScreenshotReply()
        var prompts = 0
        let edited = "单号 🏷️5827\n{date}"
        let expected = "核对 🏷️5827，" + edited
        h.coordinator.screenshotReplyPrompt = { [weak h] model in
            prompts += 1
            #expect(model.phrases.map(\.id) == [phrase.id, other.id])
            #expect(model.reply == "初稿 {clipboard}")
            model.choose(phrase.id)
            #expect(model.editor?.state.values["单号"] == "")
            model.source = edited
            if let range = model.source.range(of: "🏷️5827") { model.selection = TextSelection(range: range) }
            #expect(model.selectedText == "🏷️5827")
            model.editor?.update(model.excerpt, for: "单号")
            #expect(model.reply == expected)
            #expect(model.editor?.activeInput == nil)
            #expect(h?.pasteboard.changeCount == version)
            h?.coordinator.handleReopen()
            #expect(h?.coordinator.panel.isVisible == false)
            return .fill
        }
        receive("初稿 {clipboard}", version)
        receive("重复识别", version)
        h.scheduler.advance(by: .milliseconds(369))
        #expect(h.spy.keys.isEmpty && prompts == 1)
        #expect(h.pasteboard.changeCount == version)
        h.scheduler.advance(by: .milliseconds(1))
        #expect(h.pasteboard.string(forType: .string) == expected)
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        h.history.refresh()
        #expect(h.history.items.isEmpty)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 1)
        #expect(h.store.phrase(id: phrase.id)?.lastVariables == ["单号": "不应带入"])
    }

    @Test(arguments: [
        "before", "during", "after", "field", "cancel", "blank", "empty", "denied", "newCopy",
        "selectionCopy", "copyRace", "busy", "oversize", "broken", "superseded",
    ])
    func screenshotReplyProtectsTargetsAndNewCopies(_ scenario: String) throws {
        let h = try Harness(access: scenario != "denied")
        let phrase = h.store.addNew(content: "{#表单}{#结束}", pressEnterAfter: true)
        var field = NSObject()
        h.paste.focusedElement = { _ in field }
        var failures: [PasteService.Failure] = []
        h.paste.onPasteFailed = { failures.append($0) }
        var denied = 0
        h.paste.onPasteBlocked = { denied += 1 }
        h.setClipboard("保留")
        let version = h.pasteboard.changeCount
        let receive = h.coordinator.prepareScreenshotReply()
        var prompts = 0
        h.coordinator.screenshotReplyPrompt = { [weak h] model in
            prompts += 1
            switch scenario {
            case "during": h?.coordinator.frontmostPID = { 202 }
            case "empty": model.source = " \n"
            case "oversize": model.source = String(repeating: "A", count: 1_048_577)
            case "broken": model.choose(phrase.id)
            case "cancel": return .cancel
            case "copyRace":
                h?.setClipboard("新内容")
                return .copy
            default: break
            }
            return .fill
        }
        if scenario == "before" { h.coordinator.frontmostPID = { 202 } }
        if scenario == "busy" { h.coordinator.captureUIActive = { true } }
        if scenario == "selectionCopy" { h.setClipboard("新内容") }
        receive(scenario == "blank" ? " \n" : "初稿", version)
        h.scheduler.advance(by: .milliseconds(300))
        if scenario == "after" { h.coordinator.frontmostPID = { 202 } }
        if scenario == "field" { field = NSObject() }
        if scenario == "newCopy" { h.setClipboard("新内容") }
        if scenario == "superseded" {
            h.coordinator.screenshotReplyPrompt = { _ in .cancel }
            h.coordinator.handleReopen()
            h.coordinator.peekVM.confirmSelection()
        }
        h.scheduler.advance(by: .seconds(1))
        #expect(prompts == (["blank", "busy", "before"].contains(scenario) ? 0 : 1))
        #expect(h.spy.keys.isEmpty)
        #expect(denied == (scenario == "denied" ? 1 : 0))
        if ["newCopy", "selectionCopy", "copyRace"].contains(scenario) {
            #expect(failures == [.changedTemplateInput])
            #expect(h.pasteboard.string(forType: .string) == "新内容")
        } else {
            #expect(h.pasteboard.changeCount == version)
            #expect(failures == (scenario == "superseded" ? [.invalidForm] : []))
        }
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
    }

    @Test(arguments: ["copy", "create", "direct"])
    func screenshotReplyActsOnlyOnTheChosenContent(_ scenario: String) throws {
        let h = try Harness()
        h.setClipboard("保留")
        let version = h.pasteboard.changeCount
        h.coordinator.screenshotReplyPrompt = { model in
            model.selection = TextSelection(range: model.source.startIndex..<model.source.endIndex)
            model.source = "新编号 5827"
            #expect(model.selectedText == nil && model.reply == model.source)
            if let range = model.source.range(of: "5827") { model.selection = TextSelection(range: range) }
            #expect(model.excerpt == "5827")
            if scenario == "create" { return .create }
            return scenario == "copy" ? .copy : .fill
        }
        h.coordinator.prepareScreenshotReply()("未校对的原文", version)
        h.scheduler.advance(by: .seconds(1))
        if scenario == "create" {
            #expect(h.store.phrases.map(\.content) == ["5827"])
            #expect(h.pasteboard.changeCount == version)
            #expect(h.coordinator.managerWindow?.isVisible == false)
        } else {
            #expect(h.pasteboard.string(forType: .string) == (scenario == "direct" ? "新编号 5827" : "5827"))
            #expect(h.store.phrases.isEmpty)
            h.history.refresh()
            #expect(h.history.items.isEmpty)
        }
        #expect(h.spy.keys == (scenario == "direct" ? [PasteService.commandVKeyCode] : []))
    }

    @Test func aliasesAndDeepMatchesCarryOriginalContentThroughBothListsAndFill() throws {
        let h = try Harness()
        let manager = h.coordinator.managerVM
        let peek = h.coordinator.peekVM
        let body = String(repeating: "收到。", count: 100) + "预计三天内到账。"
        let order = h.store.addNew(title: "退款进度", content: body, group: "客服")
        h.store.addNew(title: "tk", content: "另一个结果")
        manager.select(id: order.id)
        manager.aliasesBinding.wrappedValue = "/tk，退款查询，"
        #expect(manager.aliasesBinding.wrappedValue == "/tk，退款查询，")
        manager.save()
        let reloaded = PhraseStore(fileURL: h.store.fileURL)
        #expect(reloaded.phrase(id: order.id)?.searchAliases == "/tk，退款查询，")
        let query = "tk 三天 客服"
        manager.searchText = query
        #expect(manager.visiblePhrases.map(\.id) == [order.id])
        #expect(manager.searchMatch(for: order.id)?.hits.map(\.field) == [.alias, .content, .group])
        h.coordinator.handleReopen()
        peek.searchText = query
        #expect(peek.entries.compactMap { $0.phraseValue?.id } == [order.id])
        let match = try #require(peek.searchMatch(for: order.id))
        let labels = PhraseRowLabels(phrase: order, query: query, layout: .peek, match: match)
        #expect(labels.preview.contains("三天"))
        #expect(labels.preview.hasPrefix("…"))
        peek.confirmSelection()
        h.scheduler.advance(by: .milliseconds(120))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        #expect(h.pasteboard.string(forType: .string) == body)
        h.coordinator.handleReopen()
        #expect(peek.searchMatch(for: order.id) == nil)
        manager.searchText = "/tk 三天 客服"
        #expect(manager.searchMatch(for: order.id)?.hits.first?.field == .alias)
        manager.aliasesBinding.wrappedValue = ""
        #expect(manager.searchMatch(for: order.id) == nil)
        manager.searchText = query
        #expect(manager.searchMatch(for: order.id)?.hits.map(\.field) == [.pinyin, .content, .group])
        #expect(h.store.phrase(id: order.id)?.searchAliases == nil)
        #expect(h.store.phrase(id: order.id)?.useCount == 1)
    }

    @Test func hiddenPeekIgnoresQueuedAndNewSelectionRestoresUntilReopened() throws {
        let h = try Harness()
        let peek = h.coordinator.peekVM
        h.store.addNew(content: "退款订单一")
        h.coordinator.handleReopen()
        peek.searchText = "tuikuan"
        peek.hoveredIndex = 0
        #expect(peek.entries.count == 1)
        h.store.addNew(content: "退款订单二")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: h.coordinator.panel.panel)
        try #require(!h.coordinator.panel.isVisible)
        peek.onFill = nil
        peek.confirmSelection()
        #expect(peek.hoveredIndex == 0)
        h.store.addNew(content: "退款订单三")
        peek.confirmSelection()
        #expect(peek.hoveredIndex == 0)
        h.coordinator.handleReopen()
        #expect(peek.searchText.isEmpty)
        #expect(peek.hoveredIndex == nil)
        #expect(peek.entries.count == 3)
        #expect(!h.coordinator.panel.panel.isVisible)
    }

    @Test func wiringFlowsDoesNotInstallSystemIntegrations() throws {
        let harness = try Harness(wire: false)
        var registrations = 0
        harness.coordinator.enablePhraseShortcut = { _ in registrations += 1 }
        harness.coordinator.wireFlows()
        harness.store.addNew(title: "隔离", content: "独立运行")
        harness.scheduler.advance(by: .milliseconds(300))
        #expect(registrations == 0)
        #expect(harness.coordinator.statusBar.button == nil)
        #expect(!harness.coordinator.panel.panel.isVisible)
        #expect(harness.coordinator.managerWindow == nil)
    }

    @Test func reopeningDuringLaunchWaitsForWiringAndPreservesQueuedSearch() throws {
        let h = try Harness(wire: false)
        h.coordinator.handleReopen()
        h.coordinator.handleReopen()
        #expect(!h.coordinator.panel.isVisible)
        #expect(h.coordinator.statusBar.button == nil)
        h.coordinator.wireFlows()
        #expect(h.coordinator.panel.isVisible)
        #expect(h.coordinator.panel.onEnter != nil)

        let search = try Harness(wire: false)
        search.coordinator.handle(url: try #require(URL(string: "quickreply://search?q=hello")))
        search.coordinator.handleReopen()
        #expect(!search.coordinator.panel.isVisible)
        search.coordinator.wireFlows()
        #expect(search.coordinator.panel.isVisible)
        #expect(search.coordinator.peekVM.searchText == "hello")
    }

    @Test func timedPauseAndIgnoreOnceStayInSyncAcrossAllEntrypoints() throws {
        let scheduler = DispatchQueue.test
        let settings = SettingsStore(defaults: TestSupport.makeDefaults(), scheduler: scheduler.eraseToAnyScheduler())
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(), settings: settings, history: history,
            paste: pasteboards.makePasteService(),
            presentation: TestSupport.offscreenPresentation())
        coordinator.wireFlows()
        #expect(coordinator.statusBar.clipboardSettings === settings)
        #expect(coordinator.peekVM.settings === settings)
        settings.performClipboardCommand(.fiveMinutes)
        #expect(history.isPaused)
        board.clearContents()
        board.setString("暂停期间", forType: .string)
        scheduler.advance(by: .seconds(300))
        #expect(!history.isPaused)
        history.refresh { _ in
            Issue.record("Replayed a paused copy")
            return nil
        }
        #expect(history.items.isEmpty)
        settings.performClipboardCommand(.plainText)
        settings.performClipboardCommand(.sensitive)
        #expect(history.plainTextOnly && !history.skipSensitive)
        settings.performClipboardCommand(.ignore)
        #expect(history.ignoreNext)
        board.clearContents()
        board.setString("一次", forType: .string)
        history.refresh { _ in
            Issue.record("Read ignored text")
            return nil
        }
        #expect(!settings.ignoreNextCopy && history.items.isEmpty)
        board.clearContents()
        board.setString("验证码：1652", forType: .string)
        history.refresh()
        #expect(history.items == ["验证码：1652"])
    }

    @Test func ownFillDoesNotConsumeOneShotPrivacySetting() throws {
        let h = try Harness()
        h.store.addNew(content: "短语")
        h.settings.performClipboardCommand(.ignore)
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(120))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        h.history.refresh()
        #expect(h.settings.ignoreNextCopy)
        h.setClipboard("外部复制")
        h.history.refresh { _ in
            Issue.record("Read ignored text")
            return nil
        }
        #expect(h.history.items.isEmpty && !h.settings.ignoreNextCopy)
        h.settings.performClipboardCommand(.ignore)
        h.settings.performClipboardCommand(.cancelIgnore)
        h.setClipboard("可见")
        h.history.refresh()
        #expect(h.history.items == ["可见"])
    }

    @Test func resumingHistorySkipsCopiesMadeBetweenPolls() throws {
        let harness = try Harness()
        harness.settings.clipboardHistoryPaused = true
        harness.setClipboard("暂停期间")
        harness.settings.clipboardHistoryPaused = false
        harness.history.refresh()
        #expect(harness.history.items.isEmpty)
        harness.setClipboard("恢复之后")
        harness.history.refresh()
        #expect(harness.history.items == ["恢复之后"])
    }

    @Test func urlFillRequiresExplicitOptIn() throws {
        let harness = try Harness()
        let phrase = harness.store.addNew(title: "URL", content: "URL 填入")
        let url = URL(string: "quickreply://fill?id=\(phrase.id.uuidString)")!

        harness.coordinator.handle(url: url)
        harness.scheduler.advance(by: .milliseconds(200))
        #expect(harness.spy.keys.isEmpty)
        #expect(harness.pasteboard.string(forType: .string) == nil)

        harness.settings.allowURLFill = true
        harness.coordinator.handle(url: url)
        harness.scheduler.advance(by: .milliseconds(120))
        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
        #expect(harness.pasteboard.string(forType: .string) == "URL 填入")
    }

    /// A quickreply:// URL can launch the app cold; the command arrives before
    /// the flows are wired and the store snapshot lands. It must run afterwards,
    /// not vanish.
    @Test func urlReceivedBeforeWiringRunsAfterWiring() throws {
        let harness = try Harness(wire: false)
        harness.settings.allowURLFill = true
        let phrase = harness.store.addNew(title: "URL", content: "URL 填入")
        let url = URL(string: "quickreply://fill?id=\(phrase.id.uuidString)")!

        harness.coordinator.handle(url: url)
        harness.scheduler.advance(by: .milliseconds(200))
        #expect(harness.spy.keys.isEmpty, "nothing may run before the flows exist")

        harness.coordinator.wireFlows()
        harness.scheduler.advance(by: .milliseconds(120))

        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
        #expect(harness.pasteboard.string(forType: .string) == "URL 填入")
    }

    @Test(arguments: [true, false])
    func coldURLFillRequiresOriginalTarget(hadTarget: Bool) throws {
        let harness = try Harness(wire: false)
        harness.settings.allowURLFill = true
        harness.coordinator.frontmostPID = { hadTarget ? 101 : nil }
        let phrase = harness.store.addNew(content: "排队内容", pressEnterAfter: true)
        let url = try #require(URL(string: "quickreply://fill?id=\(phrase.id.uuidString)"))
        harness.setClipboard("保留")
        harness.coordinator.handle(url: url)
        harness.coordinator.frontmostPID = { 202 }
        harness.coordinator.wireFlows()
        harness.scheduler.advance(by: .seconds(1))
        #expect(harness.spy.keys.isEmpty)
        #expect(harness.pasteboard.string(forType: .string) == "保留")
        #expect(harness.store.phrase(id: phrase.id)?.useCount == 0)
    }

    @Test(arguments: [true, false])
    func permissionDetailsDoNotAuthorizeKeysOrReplayTheLastFill(_ postAccess: Bool) throws {
        let h = try Harness(access: postAccess)
        var checked: [String] = []
        var access: TargetAccess = postAccess ? .notGranted : .granted
        h.paste.describeTarget = { pid in
            #expect(pid == 101)
            return FillReport.Target(name: "邮件", bundleID: "test.mail")
        }
        h.paste.onPasteBlocked = {}
        h.coordinator.targetAccess = { bundle in
            checked.append(bundle ?? "unknown")
            return access
        }
        h.coordinator.screenAccess = { !postAccess }
        let before = h.coordinator.permissionDetails()
        #expect(before.report == nil && before.access == .unknown)
        #expect(before.targetDescription == "尚未尝试填入")
        #expect(before.monitorDescription == "未启用")
        let phrase = h.store.addNew(content: "不要出现在权限诊断中")
        h.setClipboard("原剪贴板")
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(120))
        #expect(checked.isEmpty)
        let version = h.pasteboard.changeCount
        let first = h.coordinator.permissionDetails()
        #expect(first.targetDescription == (postAccess ? "邮件 · 未获授权" : "邮件 · 允许访问"))
        #expect(first.report?.outcome == (postAccess ? .sent : .blocked))
        #expect(first.report?.focus == .unknown)
        #expect(first.screenRecording != postAccess)
        access = .unknown
        let refreshed = h.coordinator.permissionDetails()
        #expect(refreshed.targetDescription == "邮件 · 无法判断")
        #expect(checked == ["test.mail", "test.mail"])
        #expect(!String(describing: refreshed).contains(phrase.content))
        #expect(h.pasteboard.changeCount == version)
        #expect(h.pasteboard.string(forType: .string) == (postAccess ? phrase.content : "原剪贴板"))
        #expect(h.spy.keys == (postAccess ? [PasteService.commandVKeyCode] : []))
        #expect(h.store.phrase(id: phrase.id)?.useCount == (postAccess ? 1 : 0))
    }

    @Test func blockedPasteDoesNotCountUsage() throws {
        let harness = try Harness(access: false)
        let phrase = harness.store.addNew(title: "A", content: "内容")
        harness.paste.onPasteBlocked = {}

        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))

        #expect(harness.spy.keys.isEmpty)
        #expect(harness.store.phrase(id: phrase.id)?.useCount == 0)
        #expect(harness.store.phrase(id: phrase.id)?.lastUsedAt == nil)
    }

    // MARK: - Peek → fill pipeline

    @Test func targetRulesFollowEachPresentationWithoutOverridingFilters() throws {
        let h = try Harness()
        let first = h.store.addNew(title: "默认", content: "问候", pressEnterAfter: true)
        h.store.toggleFavorite(id: first.id)
        let second = h.store.addNew(title: "工作", content: "问候", group: "工作")
        let third = h.store.addNew(title: "签名", content: "问候", pressEnterAfter: true)
        var rule = ApplicationRule()
        rule.preferredPhraseID = third.id
        rule.preferredGroup = "工作"
        rule.returnPolicy = .never
        h.settings.setRule(rule, for: "com.example.mail")
        h.coordinator.bundleIDForPID = { $0 == 101 ? "com.example.mail" : nil }
        let peek = h.coordinator.peekVM
        h.coordinator.handleReopen()
        #expect(peek.entries.compactMap { $0.phraseValue?.id } == [third.id, second.id, first.id])
        #expect(!peek.selectionPressesReturn)
        peek.searchText = "问候"
        #expect(peek.entries.first?.phraseValue?.id == third.id)
        peek.searchText = "默认"
        #expect(peek.entries.first?.phraseValue?.id == first.id)
        peek.searchText = ""
        peek.filter = .favorites
        #expect(peek.entries.compactMap { $0.phraseValue?.id } == [first.id])
        peek.filter = .all
        h.confirmPeekSelection()
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        h.coordinator.frontmostPID = { 202 }
        h.coordinator.handleReopen()
        #expect(peek.entries.first?.phraseValue?.id == first.id)
        #expect(peek.selectionPressesReturn)
    }

    @Test(arguments: ["stable", "missing", "paste", "return"])
    func verifiedFocusOnlyRestrictsReturn(_ scenario: String) throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: "正文", pressEnterAfter: true)
        h.coordinator.bundleIDForPID = { _ in "com.example.mail" }
        var rule = ApplicationRule()
        rule.returnPolicy = .verifiedFocus
        h.settings.setRule(rule, for: "com.example.mail")
        let field = NSObject()
        var available = scenario != "missing"
        h.paste.focusedElement = { _ in available ? field : nil }
        h.confirmPeekSelection()
        available = scenario != "paste"
        h.scheduler.advance(by: .milliseconds(120))
        available = scenario != "return"
        h.scheduler.advance(by: .milliseconds(60))
        let keys: [CGKeyCode] =
            scenario == "stable" ? [PasteService.commandVKeyCode, 36] : [PasteService.commandVKeyCode]
        #expect(h.spy.keys == keys)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 1)
    }

    @Test(arguments: [0, 120, 179])
    func applicationMayTightenReturnUntilSubmission(_ delay: Int) throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: "正文", pressEnterAfter: true)
        h.coordinator.bundleIDForPID = { _ in "com.example.mail" }
        h.settings.allowURLFill = true
        let url = try #require(URL(string: "quickreply://fill?id=\(phrase.id.uuidString)"))
        h.coordinator.handle(url: url)
        h.scheduler.advance(by: .milliseconds(delay))
        var rule = ApplicationRule()
        rule.returnPolicy = .never
        h.settings.setRule(rule, for: "com.example.mail")
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        #expect(h.store.phrase(id: phrase.id)?.useCount == 1)
    }

    @Test func applicationCanBlockIndividualShortcutsWithoutBlockingManualFill() throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: "内容", pressEnterAfter: true)
        var shortcut: (() -> Void)?
        h.coordinator.registerShortcut = { _, action in shortcut = action }
        h.coordinator.reconcilePhraseShortcuts([phrase])
        let invoke = try #require(shortcut)
        var rule = ApplicationRule()
        rule.blockShortcuts = true
        rule.returnPolicy = .never
        h.settings.setRule(rule, for: "com.example.mail")
        h.coordinator.bundleIDForPID = { $0 == 101 ? "com.example.mail" : "com.example.other" }
        let version = h.pasteboard.changeCount
        invoke()
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys.isEmpty)
        #expect(h.pasteboard.changeCount == version)
        h.coordinator.statusBar.onQuickFill?(phrase.id)
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        h.coordinator.frontmostPID = { 202 }
        invoke()
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode, PasteService.commandVKeyCode, 36])
    }

    @Test func excludedApplicationCannotLeakAnUnpolledCopy() throws {
        let h = try Harness()
        var rule = ApplicationRule()
        rule.excludeFromHistory = true
        h.settings.setRule(rule, for: "com.example.private")
        h.history.frontmostBundleID = { "com.example.private" }
        h.history.applicationActivated("com.example.private")
        h.setClipboard("私密")
        h.history.refresh { _ in
            Issue.record("Read an excluded clipboard")
            return nil
        }
        h.setClipboard("切换前复制")
        h.history.frontmostBundleID = { "com.example.public" }
        h.history.applicationActivated("com.example.public")
        h.history.refresh()
        #expect(h.history.items.isEmpty)
        h.setClipboard("公开")
        h.history.refresh()
        #expect(h.history.items == ["公开"])
        h.setClipboard("切换中")
        h.history.refresh { _ in
            h.history.frontmostBundleID = { "com.example.private" }
            return "切换中"
        }
        #expect(h.history.items == ["公开"])
    }

    @Test(arguments: ["phrase", "clipboard", "template", "missing"])
    func peekCannotRetargetWhileChoosing(_ scenario: String) throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: scenario == "template" ? "{name}" : "正文", pressEnterAfter: true)
        h.setClipboard("历史内容")
        h.history.refresh()
        h.setClipboard("切换前的剪贴板")
        let version = h.pasteboard.changeCount
        if scenario == "missing" { h.coordinator.frontmostPID = { nil } }
        h.coordinator.handleReopen()
        try #require(h.coordinator.panel.isVisible)
        h.coordinator.frontmostPID = { 202 }
        if scenario == "clipboard" {
            h.coordinator.peekVM.filter = .clipboard
            h.coordinator.peekVM.activate(try #require(h.coordinator.peekVM.entries.first))
        } else {
            #expect(h.route(36))
        }
        h.scheduler.advance(by: .seconds(1))
        #expect(!h.coordinator.panel.isVisible)
        #expect(h.pasteboard.changeCount == version)
        #expect(h.spy.keys.isEmpty)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
        #expect(h.paste.lastAttempt?.outcome == (scenario == "missing" ? .cancelled : .targetChanged))

        h.coordinator.handleReopen()
        h.coordinator.variablePrompt = { _ in ["name": "示例"] }
        #expect(h.route(36, flags: .command))
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        #expect(h.store.phrase(id: phrase.id)?.useCount == 1)
    }

    @Test func dismissedPeekRejectsLateRowClicks() throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: "正文", pressEnterAfter: true)
        h.coordinator.handleReopen()
        let row = try #require(h.coordinator.peekVM.entries.first)
        h.coordinator.panel.hide()
        let version = h.pasteboard.changeCount
        h.coordinator.peekVM.activate(row)
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys.isEmpty)
        #expect(h.pasteboard.changeCount == version)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
    }

    @Test func enterFillsSelectedPhraseAndClearsOldClipboard() throws {
        let harness = try Harness()
        let first = harness.store.addNew(title: "A", content: "内容 A")
        let second = harness.store.addNew(title: "B", content: "内容 B")
        harness.setClipboard("用户剪贴板")

        harness.coordinator.handleReopen()
        #expect(harness.route(125))
        #expect(harness.coordinator.peekVM.selectionIndex == 1)
        #expect(harness.route(36))
        #expect(!harness.coordinator.panel.isVisible)

        // Nothing is pasted while the panel frees focus (120 ms).
        #expect(harness.spy.keys.isEmpty)
        harness.scheduler.advance(by: .milliseconds(119))
        #expect(harness.spy.keys.isEmpty)

        harness.scheduler.advance(by: .milliseconds(1))
        #expect(harness.spy.keys == [PasteService.commandVKeyCode])  // ⌘V
        #expect(harness.spy.events.first?.flags == .maskCommand)
        #expect(harness.store.phrase(id: second.id)?.useCount == 1)
        #expect(harness.store.phrase(id: second.id)?.lastUsedAt != nil)
        #expect(harness.store.phrase(id: first.id)?.useCount == 0)
        #expect(harness.pasteboard.string(forType: .string) == "内容 B")

        // The old clipboard is discarded, not restored later.
        harness.scheduler.advance(by: .seconds(1))
        #expect(harness.pasteboard.string(forType: .string) == "内容 B")
    }

    @Test(arguments: ["", "{clipboard}", "{name}"])
    func emptyPayloadNeverPostsReturnOrTouchesUsage(template: String) throws {
        let harness = try Harness()
        let phrase = harness.store.addNew(content: template, pressEnterAfter: true)
        harness.coordinator.variablePrompt = { _ in ["name": ""] }
        harness.pasteboard.clearContents()
        harness.pasteboard.setData(Data([42]), forType: .png)
        let version = harness.pasteboard.changeCount
        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .seconds(1))
        #expect(harness.spy.keys.isEmpty)
        #expect(harness.pasteboard.changeCount == version)
        #expect(harness.store.phrase(id: phrase.id)?.useCount == 0)
    }

    @Test(arguments: ["文本", "{name}"])
    func changedTargetCancelsPaste(template: String) throws {
        let harness = try Harness()
        let phrase = harness.store.addNew(content: template, pressEnterAfter: true)
        harness.coordinator.variablePrompt = { _ in ["name": "示例"] }
        harness.setClipboard("保留原文")
        harness.confirmPeekSelection()
        harness.coordinator.frontmostPID = { 202 }
        harness.scheduler.advance(by: .seconds(1))
        #expect(harness.paste.lastAttempt?.outcome == .targetChanged)
        #expect(harness.spy.keys.isEmpty)
        #expect(harness.pasteboard.string(forType: .string) == "保留原文")
        #expect(harness.store.phrase(id: phrase.id)?.useCount == 0)
    }

    @Test func failedPasteEventDoesNotCountUsageOrSendReturn() throws {
        let harness = try Harness()
        let phrase = harness.store.addNew(content: "正文", pressEnterAfter: true)
        harness.spy.failingKey = PasteService.commandVKeyCode
        var failed = false
        harness.paste.onPasteFailed = { failed = $0 == .pasteKey }
        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .seconds(1))
        #expect(harness.spy.keys.isEmpty)
        #expect(harness.store.phrase(id: phrase.id)?.useCount == 0)
        #expect(failed)
        #expect(harness.paste.lastAttempt?.outcome == .copied)
    }

    @Test(arguments: [
        "waiting", "variables", "writing", "unavailable", "ordinary", "denied", "plainWait", "plainWrite",
        "plainVariables", "plainAttachment", "history",
    ])
    func focusChangeBeforePastingProtectsTheOriginalField(_ stage: String) throws {
        let h = try Harness(access: stage != "denied")
        let plain = stage == "ordinary" || stage.hasPrefix("plain") || stage == "history"
        var phrase = h.store.addNew(
            content: ["variables", "plainVariables"].contains(stage) ? "{name}" : "正文", pressEnterAfter: !plain)
        if stage == "plainAttachment" {
            phrase.rtfData = Data("rtf-payload".utf8)
            h.store.update(phrase)
        }
        if stage == "history" {
            h.coordinator.handleReopen()
            h.setClipboard("历史内容")
            h.history.refresh()
            h.coordinator.peekVM.filter = .clipboard
        }
        h.setClipboard("旧内容")
        let version = h.pasteboard.changeCount
        var field = NSObject()
        var reads = 0
        h.paste.focusedElement = { pid in
            #expect(pid == 101)
            reads += 1
            return stage == "unavailable" ? nil : field
        }
        h.paste.onPasteBlocked = {}
        h.coordinator.variablePrompt = { _ in
            field = NSObject()
            return ["name": "正文"]
        }
        let changedDuringWrite = stage == "writing" || stage == "plainWrite"
        if changedDuringWrite { h.paste.onPasteboardWrite = { _ in field = NSObject() } }
        h.confirmPeekSelection()
        if ["waiting", "plainWait", "plainAttachment", "history"].contains(stage) { field = NSObject() }
        h.scheduler.advance(by: .seconds(1))
        let pastes = stage == "ordinary" || stage == "unavailable"
        if stage == "denied" { #expect(reads == 0) }
        let report = try #require(h.paste.lastAttempt)
        if pastes {
            #expect(report.outcome == .sent)
            #expect(report.focus == (stage == "ordinary" ? .same : .unknown))
        } else if stage == "denied" {
            #expect(report.outcome == .blocked && report.focus == .unknown)
        } else {
            #expect(report.outcome == (changedDuringWrite ? .copied : .focusChanged))
            #expect(report.focus == .changed)
        }
        let keys = stage == "ordinary" ? [PasteService.commandVKeyCode] : [PasteService.commandVKeyCode, 36]
        #expect(h.spy.keys == (pastes ? keys : []))
        #expect(h.store.phrase(id: phrase.id)?.useCount == (pastes ? 1 : 0))
        if changedDuringWrite || pastes {
            #expect(h.pasteboard.string(forType: .string) == "正文")
        } else {
            #expect(h.pasteboard.changeCount == version)
            #expect(h.pasteboard.string(forType: .string) == "旧内容")
        }
    }

    @Test func changedFieldInTheSameAppCancelsOnlyTheReturn() throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: "正文", pressEnterAfter: true)
        var field = NSObject()
        var observations: [pid_t] = []
        h.paste.focusedElement = { pid in
            observations.append(pid)
            return field
        }
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(119))
        #expect(observations == [101] && h.spy.keys.isEmpty)
        h.scheduler.advance(by: .milliseconds(1))
        #expect(observations == [101, 101, 101])
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        field = NSObject()
        h.scheduler.advance(by: .milliseconds(60))
        #expect(observations == [101, 101, 101, 101])
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        #expect(h.store.phrase(id: phrase.id)?.useCount == 1)
        #expect(h.pasteboard.string(forType: .string) == "正文")
    }

    @Test func changedTargetCancelsReturnAfterPaste() throws {
        let harness = try Harness()
        harness.store.addNew(content: "正文", pressEnterAfter: true)
        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))
        harness.coordinator.frontmostPID = { nil }
        harness.scheduler.advance(by: .milliseconds(60))
        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
    }

    @Test(arguments: [249, 250, 251, 369, 370], ["plain", "history", "variables"])
    func variableFillRemainsCancellableUntilPaste(delay: Int, replacement: String) throws {
        let h = try Harness()
        let first = h.store.addNew(content: "{old}", pressEnterAfter: true)
        let second = h.store.addNew(content: replacement == "variables" ? "{new}" : "新值")
        h.coordinator.variablePrompt = { _ in ["old": "旧值", "new": "新值"] }
        h.setClipboard("原值")
        let version = h.pasteboard.changeCount
        h.coordinator.statusBar.onQuickFill?(first.id)
        h.scheduler.advance(by: .milliseconds(delay))
        if replacement == "history" {
            h.coordinator.handleReopen()
            h.coordinator.peekVM.onFill?(.clipboard("新值"), nil)
        } else {
            h.coordinator.statusBar.onQuickFill?(second.id)
        }
        let alreadyPasted = delay == 370
        if delay > 250 && !alreadyPasted {
            h.scheduler.advance(by: .milliseconds(370 - delay))
            #expect(h.pasteboard.changeCount == version)
        }
        h.scheduler.advance(by: .seconds(1))
        let paste = PasteService.commandVKeyCode
        #expect(h.spy.keys == (alreadyPasted ? [paste, paste] : [paste]))
        #expect(h.pasteboard.string(forType: .string) == "新值")
        #expect(h.store.phrase(id: first.id)?.useCount == (alreadyPasted ? 1 : 0))
        #expect(h.store.phrase(id: second.id)?.useCount == (replacement == "history" ? 0 : 1))
    }

    @Test func supersededReturnNeverSubmitsALaterPhrase() throws {
        let h = try Harness()
        h.settings.allowURLFill = true
        let first = h.store.addNew(content: "第一条", pressEnterAfter: true)
        let second = h.store.addNew(content: "第二条", pressEnterAfter: false)
        let urls = try [first, second].map { phrase in
            try #require(URL(string: "quickreply://fill?id=\(phrase.id.uuidString)"))
        }
        h.coordinator.handle(urls: urls)
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode, PasteService.commandVKeyCode])
        #expect(h.pasteboard.string(forType: .string) == "第二条")
    }

    @Test func supersededReturnStopsWhenNewFillIsRequested() throws {
        let h = try Harness()
        let first = h.store.addNew(content: "第一条", pressEnterAfter: true)
        let second = h.store.addNew(content: "第二条")
        h.coordinator.statusBar.onQuickFill?(first.id)
        h.scheduler.advance(by: .milliseconds(120))
        h.coordinator.statusBar.onQuickFill?(second.id)
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode, PasteService.commandVKeyCode])
    }

    @Test func phraseWithAutoReturnPostsReturnKey() throws {
        let harness = try Harness()
        harness.store.addNew(title: "发送", content: "发送内容", pressEnterAfter: true)

        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))
        #expect(harness.spy.keys == [PasteService.commandVKeyCode])

        harness.scheduler.advance(by: .milliseconds(50))
        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
        harness.scheduler.advance(by: .milliseconds(20))  // 0.06 after ⌘V
        #expect(harness.spy.keys == [PasteService.commandVKeyCode, 36])
        #expect(harness.spy.events.last?.flags == [])
    }

    @Test func formattedPhrasePastesStoredPayload() throws {
        let harness = try Harness()
        var phrase = harness.store.addNew(title: "格式", content: "格式文本")
        phrase.rtfData = Data("rtf-payload".utf8)
        harness.store.update(phrase)

        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))

        #expect(harness.pasteboard.string(forType: .string) == "格式文本")
        #expect(harness.pasteboard.data(forType: .rtf) == Data("rtf-payload".utf8))
        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
    }

    @Test func commandEnterSkipsAutoReturn() throws {
        let harness = try Harness()
        harness.store.addNew(title: "发送", content: "发送内容", pressEnterAfter: true)

        harness.coordinator.handleReopen()
        #expect(harness.route(36, flags: .command))
        harness.scheduler.advance(by: .seconds(5))

        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
    }

    @Test func commandNumberFillsNthEntry() throws {
        let harness = try Harness()
        harness.store.addNew(title: "A", content: "内容 A")
        harness.store.addNew(title: "B", content: "内容 B")
        harness.store.addNew(title: "C", content: "内容 C")

        harness.coordinator.handleReopen()
        #expect(harness.route(20, flags: .command, text: "3"))
        harness.scheduler.advance(by: .milliseconds(120))

        #expect(harness.coordinator.peekVM.selectionIndex == 2)
        #expect(harness.pasteboard.string(forType: .string) == "内容 C")
    }

    @Test(arguments: [
        PasteboardMarkers.concealedType, PasteboardMarkers.transientType, PasteboardMarkers.autoGeneratedType,
    ])
    func clipboardTemplateKeepsPrivacyMarkers(marker: NSPasteboard.PasteboardType) throws {
        let harness = try Harness()
        harness.store.addNew(content: "前缀 {clipboard}")
        let item = NSPasteboardItem()
        item.setString("隐藏内容", forType: .string)
        item.setData(Data(), forType: marker)
        harness.pasteboard.clearContents()
        #expect(harness.pasteboard.writeObjects([item]))
        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))
        #expect(harness.pasteboard.string(forType: .string) == "前缀 隐藏内容")
        #expect(harness.pasteboard.types?.contains(marker) == true)
    }

    @Test(arguments: ["com.agilebits.onepassword", "net.antelle.keeweb"])
    func templateNormalizesLegacyPasswordMarkers(_ raw: String) throws {
        let h = try Harness()
        h.store.addNew(content: "前缀 {clipboard}")
        let marker = NSPasteboard.PasteboardType(raw)
        let first = NSPasteboardItem()
        first.setString("第一行", forType: .string)
        first.setData(Data(), forType: PasteboardMarkers.transientType)
        let second = NSPasteboardItem()
        second.setString("第二行", forType: .string)
        second.setData(Data([42]), forType: marker)
        #expect(h.pasteboard.writeObjects([first, second]))
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(120))
        #expect(h.pasteboard.string(forType: .string) == "前缀 第一行\n第二行")
        let types = try #require(h.pasteboard.types)
        #expect(types.contains(PasteboardMarkers.concealedType))
        #expect(types.contains(PasteboardMarkers.transientType))
        #expect(!types.contains(marker))
        #expect(h.pasteboard.data(forType: PasteboardMarkers.concealedType)?.isEmpty == true)
    }

    @Test(arguments: ["", "私密内容"])
    func unusedLegacyMarkersStayOffTheOutput(_ text: String) throws {
        let h = try Harness()
        h.store.addNew(content: text.isEmpty ? "前缀{clipboard}" : "{{clipboard}}")
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: .init("net.antelle.keeweb"))
        #expect(h.pasteboard.writeObjects([item]))
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(120))
        #expect(h.pasteboard.string(forType: .string) == (text.isEmpty ? "前缀" : "{clipboard}"))
        #expect(h.pasteboard.types?.contains(PasteboardMarkers.concealedType) == false)
    }

    @Test(arguments: [
        ("com.agilebits.onepassword", PasteboardMarkers.concealedType),
        ("net.antelle.keeweb", PasteboardMarkers.concealedType),
        ("de.petermaurer.TransientPasteboardType", PasteboardMarkers.transientType),
        ("com.typeit4me.clipping", PasteboardMarkers.autoGeneratedType),
        ("Pasteboard generator type", PasteboardMarkers.autoGeneratedType),
    ])
    func legacyClipboardPrivacySurvivesTemplateAndFailedCopy(raw: String, standard: NSPasteboard.PasteboardType) throws
    {
        let harness = try Harness()
        harness.store.addNew(content: "前缀 {clipboard}")
        let board = harness.pasteboard
        let marker = NSPasteboard.PasteboardType(raw)
        board.declareTypes([.string, marker], owner: nil)
        try #require(board.setString("演示", forType: .string))
        try #require(board.setData(Data(), forType: marker))
        let reader = ClipboardHistory(pasteboard: board)
        harness.history.refresh()
        #expect(harness.history.items.isEmpty)
        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))
        #expect(board.string(forType: .string) == "前缀 演示")
        #expect(board.types?.contains(standard) == true)
        reader.refresh()
        #expect(reader.items.isEmpty)
        let copy = ScreenshotService.preparePNGCopy(to: board) { _, _ in false }
        let png = try #require(ScreenshotService.pngData(from: TestSupport.makeImage()))
        #expect(throws: ScreenshotError.clipboardWriteFailed) { try copy(png).get() }
        #expect(board.types?.isEmpty ?? true)
        harness.history.refresh()
        #expect(harness.history.items.isEmpty)
    }

    @Test func literalClipboardTemplateDoesNotInheritUnrelatedPrivacyMarkers() throws {
        let harness = try Harness()
        harness.store.addNew(content: "{{clipboard}}")
        let item = NSPasteboardItem()
        item.setString("无关内容", forType: .string)
        item.setData(Data(), forType: PasteboardMarkers.concealedType)
        #expect(harness.pasteboard.writeObjects([item]))
        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))
        #expect(harness.pasteboard.string(forType: .string) == "{clipboard}")
        #expect(harness.pasteboard.types?.contains(PasteboardMarkers.concealedType) == false)
    }

    @Test func clipboardVariableExpandsAndPasteStaysOutOfHistory() throws {
        let harness = try Harness()
        harness.store.addNew(content: "前缀 {clipboard} 后缀")
        harness.setClipboard("用户复制的内容")
        harness.history.refresh()
        #expect(harness.history.items == ["用户复制的内容"])

        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))

        #expect(harness.pasteboard.string(forType: .string) == "前缀 用户复制的内容 后缀")
        harness.history.refresh()  // our own paste is suppressed
        #expect(harness.history.items == ["用户复制的内容"])

        harness.scheduler.advance(by: .seconds(1))
        #expect(harness.pasteboard.string(forType: .string) == "前缀 用户复制的内容 后缀")
    }

    @Test func clipboardVariableJoinsMultipleItems() throws {
        let harness = try Harness()
        harness.store.addNew(content: "剪贴板：{clipboard}")
        let first = NSPasteboardItem()
        first.setString("第一行", forType: .string)
        let second = NSPasteboardItem()
        second.setString("第二行", forType: .string)
        harness.pasteboard.clearContents()
        harness.pasteboard.writeObjects([first, second])

        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .milliseconds(120))
        #expect(harness.pasteboard.string(forType: .string) == "剪贴板：第一行\n第二行")
    }

    @Test func fillLeavesPhraseOnClipboard() throws {
        let harness = try Harness()
        harness.store.addNew(content: "保留在剪贴板")
        harness.setClipboard("原内容")

        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .seconds(5))

        #expect(harness.pasteboard.string(forType: .string) == "保留在剪贴板")
    }

    @Test func terminationWaitsForFinalWriteFailureAndPermitsRetry() async throws {
        let harness = try Harness()
        let store = harness.store
        var draft = store.addNew(content: "旧")
        await store.waitForPendingWrites()
        let url = store.fileURL
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        store.savesInBackground = true
        var alerts: [String] = []
        harness.coordinator.showSaveError = { alerts.append($0) }
        draft.content = "新"
        store.update(draft, persist: false)
        let failedAttempt = await harness.coordinator.prepareForTermination()
        #expect(!failedAttempt)
        #expect(store.saveError != nil)
        #expect(alerts.count == 1)
        await store.waitForPendingWrites()
        try FileManager.default.removeItem(at: url)
        let saved = await harness.coordinator.prepareForTermination()
        #expect(saved)
        #expect(store.saveError == nil)
        #expect(try PhraseStore.decodeJSON(Data(contentsOf: url)).first?.content == "新")
    }

    @Test func quittingAfterFillLeavesPhraseOnClipboard() async throws {
        let harness = try Harness()
        harness.store.addNew(content: "短语内容")
        harness.setClipboard("用户复制的内容")

        harness.confirmPeekSelection()
        await harness.scheduler.advance(by: .milliseconds(120))
        #expect(harness.pasteboard.string(forType: .string) == "短语内容")

        let saved = await harness.coordinator.prepareForTermination()
        #expect(saved)
        #expect(harness.pasteboard.string(forType: .string) == "短语内容")
    }

    @Test(arguments: ["{clipboard}{clipboard}", "{name}{name}", "{clipboard}{name}", "{clipboard}{clipboard}{name}"])
    func oversizedTemplatesNeverPasteOrRememberValues(_ template: String) throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: template, pressEnterAfter: true)
        h.store.setLastVariables(id: phrase.id, values: ["name": "旧值"])
        let large = String(repeating: "大", count: 175_000)
        h.setClipboard(large)
        let version = h.pasteboard.changeCount
        var failures: [PasteService.Failure] = []
        var prompts = 0
        h.paste.onPasteFailed = { failures.append($0) }
        h.coordinator.variablePrompt = { _ in
            prompts += 1
            return ["name": large]
        }
        h.confirmPeekSelection()
        h.scheduler.advance(by: .seconds(1))
        #expect(failures == [.templateTooLarge])
        #expect(prompts == (template.hasPrefix("{clipboard}{clipboard}") ? 0 : 1))
        #expect(h.spy.events.isEmpty)
        #expect(h.pasteboard.changeCount == version)
        #expect(h.store.phrase(id: phrase.id)?.lastVariables?["name"] == "旧值")
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
    }

    @Test(arguments: [false, true])
    func formUsesOnlyTheVisibleClipboardMarkers(visible: Bool) throws {
        let h = try Harness()
        h.store.addNew(content: "{#表单}回复{#可选:引用}{clipboard}{#结束}")
        let secret = NSPasteboardItem()
        secret.setString("密文", forType: .string)
        secret.setData(Data(), forType: PasteboardMarkers.concealedType)
        h.pasteboard.clearContents()
        #expect(h.pasteboard.writeObjects([secret]))
        h.coordinator.formPrompt = { model in
            model.update("是", for: "引用")
            #expect(model.state.text == "回复密文")
            if !visible { model.update("否", for: "引用") }
            return true
        }
        h.confirmPeekSelection()
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        #expect(h.pasteboard.string(forType: .string) == (visible ? "回复密文" : "回复"))
        #expect((h.pasteboard.types?.contains(PasteboardMarkers.concealedType) == true) == visible)
    }

    @Test func formClearedDefaultsSurviveStorageWithoutHiddenAnswers() throws {
        let h = try Harness()
        let source = "{#表单}您好{#单行:称呼=老师}。{#可选:备注}{#多行:补充=明天}{#结束}"
        let phrase = h.store.addNew(content: source)
        h.coordinator.formPrompt = { model in
            #expect(model.state.values["称呼"] == "老师")
            model.update("", for: "称呼")
            #expect(model.state.text == "您好。")
            return true
        }
        h.confirmPeekSelection()
        h.scheduler.advance(by: .seconds(1))
        let saved = try #require(PhraseStore(fileURL: h.store.fileURL).phrase(id: phrase.id)?.lastVariables)
        #expect(saved == ["称呼": "", "备注": "否"])
        let form = try TemplateEngine.Form(source)
        #expect(form.evaluate(form.restoredValues(saved)).text == "您好。")
    }

    @Test func formUsesOnePreviewAndOnlyRemembersVisibleValues() throws {
        let h = try Harness()
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        var dates = 0
        h.coordinator.templateDate = {
            dates += 1
            return stamp.addingTimeInterval(Double(dates - 1) * 86400)
        }
        let phrase = h.store.addNew(
            content: "{#表单}{datetime} {#选择:处理|寄出|退款}{#如果:处理=寄出}{单号}{#结束}"
                + "{#如果:处理!=寄出}{#数值:金额=12.00}{#结束}{#可选:附言}{clipboard}{#结束}")
        h.store.setLastVariables(id: phrase.id, values: ["单号": "旧单号"])
        h.setClipboard("不应包含")
        let expected = TemplateEngine.expand("{datetime}", date: stamp).text + " 退款12.00"
        h.coordinator.formPrompt = { model in
            #expect(model.state.values["单号"] == "旧单号")
            model.update("退款", for: "处理")
            model.excluded.insert("金额")
            #expect(model.state.values["单号"] == nil)
            #expect(model.activeInput == nil)
            #expect(model.state.text == expected)
            return true
        }
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(369))
        #expect(h.spy.keys.isEmpty)
        h.scheduler.advance(by: .milliseconds(1))
        #expect(h.pasteboard.string(forType: .string) == expected)
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        #expect(dates == 1)
        let saved = try #require(h.store.phrase(id: phrase.id))
        #expect(saved.lastVariables == ["处理": "退款", "附言": "否"])
        #expect(saved.neverRememberVariables == ["金额"])
        #expect(saved.useCount == 1)
    }

    @Test(arguments: ["cancel", "empty", "invalid", "amount", "size", "switch", "during", "after"])
    func formFailuresProtectDraftAndNewCopies(_ scenario: String) throws {
        let h = try Harness()
        let source =
            switch scenario {
            case "invalid": "{#表单}{#可选:提示}"
            case "empty": "{#表单}{#可选:提示}说明{#结束}"
            case "amount": "{#表单}{#数值:金额}"
            default: "{#表单}{内容=模板}{clipboard}"
            }
        let phrase = h.store.addNew(content: source, pressEnterAfter: true)
        h.setClipboard("原文")
        var failures: [PasteService.Failure] = []
        h.paste.onPasteFailed = { failures.append($0) }
        h.coordinator.formPrompt = { [weak h] model in
            if scenario == "amount" { model.update("不合法", for: "金额") }
            if scenario == "size" { model.update(String(repeating: "大", count: 360_000), for: "内容") }
            if scenario == "during" { h?.setClipboard("新复制") }
            return scenario != "cancel"
        }
        h.confirmPeekSelection()
        if scenario == "after" { h.setClipboard("新复制") }
        if scenario == "switch" { h.coordinator.frontmostPID = { 202 } }
        h.scheduler.advance(by: .seconds(1))
        let copied = scenario == "after" || scenario == "during"
        #expect(h.pasteboard.string(forType: .string) == (copied ? "新复制" : "原文"))
        #expect(h.spy.keys.isEmpty)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
        if copied { #expect(failures == [.changedTemplateInput]) }
        if scenario == "invalid" { #expect(failures == [.invalidForm]) }
        if scenario != "switch" && scenario != "after" { #expect(h.store.phrase(id: phrase.id)?.lastVariables == nil) }
    }

    @Test func customVariablesPromptThenPasteExpandedText() throws {
        let harness = try Harness()
        harness.store.addNew(content: "您好 {name}，今天是 {day}")
        harness.coordinator.variablePrompt = { names in
            #expect(Set(names) == ["name", "day"])
            return ["name": "小明", "day": "周一"]
        }

        harness.confirmPeekSelection()

        // The dialog gets 250 ms to close before the paste is scheduled.
        harness.scheduler.advance(by: .milliseconds(240))
        #expect(harness.spy.keys.isEmpty)
        harness.scheduler.advance(by: .milliseconds(20))  // 0.25
        #expect(harness.spy.keys.isEmpty)

        harness.scheduler.advance(by: .milliseconds(120))
        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
        #expect(harness.pasteboard.string(forType: .string) == "您好 小明，今天是 周一")
    }

    @Test func clearingATemplateDefaultSurvivesTheNextFill() throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: "您好{称呼=老师}，我是{姓名}")
        let template = try #require(TemplateEngine.expandForFill(phrase.content))
        func formValues(_ previous: [String: String]) -> [String: String] {
            let form = Coordinator.variableAccessory(
                template.customVariables, defaults: template.defaults, previous: previous, maxHeight: 300)
            return Dictionary(uniqueKeysWithValues: form.fields.map { ($0.0, $0.1.stringValue) })
        }
        #expect(formValues([:])["称呼"] == "老师")
        h.coordinator.variablePrompt = { _ in ["称呼": "", "姓名": "小李"] }
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(400))
        #expect(h.pasteboard.string(forType: .string) == "您好，我是小李")
        let restored = PhraseStore(fileURL: h.store.fileURL)
        let values = formValues(try #require(restored.phrase(id: phrase.id)?.lastVariables))
        #expect(values == ["称呼": "", "姓名": "小李"])
        h.coordinator.variablePrompt = { _ in values }
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(400))
        #expect(h.spy.keys == [PasteService.commandVKeyCode, PasteService.commandVKeyCode])
        #expect(h.pasteboard.string(forType: .string) == "您好，我是小李")
    }

    @Test func cancelledVariablePromptFillsNothing() throws {
        let harness = try Harness()
        harness.store.addNew(content: "您好 {name}")
        harness.coordinator.variablePrompt = { _ in nil }

        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .seconds(10))

        #expect(harness.spy.events.isEmpty)
        #expect(harness.pasteboard.string(forType: .string) == nil)
    }

    @Test(arguments: ["rtfData", "imageData"])
    func importedEmptyPayloadKeepsClipboardTemplates(field: String) throws {
        let h = try Harness()
        let phrase = Phrase(content: "前缀 {clipboard}")
        let data = try PhraseStore.encodeJSON([phrase])
        var rows = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        rows[0][field] = ""
        let imported = try h.store.importJSON(JSONSerialization.data(withJSONObject: rows))
        #expect(imported == 1)
        let loaded = PhraseStore(fileURL: h.store.fileURL)
        #expect(loaded.phrase(id: phrase.id)?.hasAttachments == false)
        h.setClipboard("测试")
        h.confirmPeekSelection()
        h.scheduler.advance(by: .milliseconds(120))
        #expect(h.pasteboard.string(forType: .string) == "前缀 测试")
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
    }

    @Test func clipboardEntryPastesWithoutTouchingPhraseUsage() throws {
        let harness = try Harness()
        let phrase = harness.store.addNew(title: "短语", content: "短语内容")
        harness.setClipboard("历史内容")
        harness.history.refresh()

        harness.coordinator.handleReopen()
        harness.coordinator.peekVM.filter = .clipboard
        #expect(harness.coordinator.peekVM.entries.count == 1)
        harness.confirmPeekSelection()
        harness.scheduler.advance(by: .seconds(1))

        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
        #expect(harness.store.phrase(id: phrase.id)?.useCount == 0)
        #expect(harness.pasteboard.string(forType: .string) == "历史内容")
    }

    @Test func offscreenKeyboardRoutingRespectsVisibilityAndEditing() throws {
        let h = try Harness()
        h.store.addNew(title: "甲", content: "甲")
        h.store.addNew(title: "乙", content: "乙")
        #expect(!h.route(125))
        h.coordinator.handleReopen()
        #expect(!h.route(125, flags: .shift))
        #expect(!h.route(0, text: "a"))
        #expect(h.coordinator.peekVM.selectionIndex == 0)
        #expect(h.route(125))
        #expect(h.coordinator.peekVM.selectionIndex == 1)
        #expect(h.route(126))
        #expect(h.coordinator.peekVM.selectionIndex == 0)
        #expect(h.route(53))
        #expect(!h.route(36))
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.events.isEmpty)
        #expect(!h.coordinator.panel.panel.isVisible)
    }

    @Test func previewAndCopyDoNotExpandTemplatesOrRequestAccess() throws {
        let h = try Harness(access: false)
        let phrase = h.store.addNew(content: "{用户} {clipboard}", pressEnterAfter: true)
        h.store.setLastVariables(id: phrase.id, values: ["用户": "隐藏"])
        h.setClipboard("旧内容")
        let version = h.pasteboard.changeCount
        h.coordinator.handleReopen()
        let vm = h.coordinator.peekVM
        #expect(h.route(40, flags: .command, text: "k"))
        vm.actionQuery = "完整"
        #expect(h.route(36))
        #expect(vm.preview != nil)
        #expect(vm.actionEntry?.phraseValue?.content == phrase.content)
        #expect(h.route(18, flags: .command, text: "1"))
        #expect(h.route(53))
        #expect(vm.preview == nil && vm.actionQuery == "完整")
        #expect(h.pasteboard.changeCount == version)
        #expect(h.coordinator.panel.isVisible)
        vm.actionQuery = "复制"
        #expect(h.route(36))
        h.scheduler.advance(by: .seconds(1))
        #expect(h.pasteboard.string(forType: .string) == phrase.content)
        #expect(h.spy.keys.isEmpty && h.paste.lastAttempt == nil)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
        #expect(!h.coordinator.panel.isVisible && vm.actionEntry == nil)
        h.history.refresh()
        #expect(h.history.items.isEmpty)
    }

    @Test(arguments: ["plainText", "copy", "onlyFill", "fill", "otherApp", "capture", "late"])
    func actionPanelKeepsRichTextLiteralAndRechecksTargets(_ action: String) throws {
        let h = try Harness()
        let rich = Phrase(content: "{clipboard}", pressEnterAfter: true, rtfData: Data([4, 5]), imageData: Data([6]))
        h.store.add(rich)
        h.setClipboard("未替换")
        h.coordinator.handleReopen()
        let vm = h.coordinator.peekVM
        vm.toggleActions()
        let original = try #require(vm.actionEntry)
        if action == "otherApp" { h.coordinator.frontmostPID = { 99 } }
        if action == "capture" { h.coordinator.captureUIActive = { true } }
        if action == "late" { h.coordinator.panel.hide() }
        vm.perform(PeekAction(rawValue: action) ?? .plainText, for: original)
        h.scheduler.advance(by: .milliseconds(119))
        if action != "copy" {
            #expect(h.spy.keys.isEmpty && h.pasteboard.string(forType: .string) == "未替换")
        }
        h.scheduler.advance(by: .seconds(1))
        if ["capture", "otherApp", "late"].contains(action) {
            #expect(h.pasteboard.string(forType: .string) == "未替换")
            #expect(h.spy.keys.isEmpty && h.store.phrase(id: rich.id)?.useCount == 0)
            return
        }
        #expect(h.pasteboard.string(forType: .string) == "{clipboard}")
        #expect(h.pasteboard.data(forType: .rtf) == (action == "plainText" ? nil : rich.rtfData))
        #expect(h.pasteboard.data(forType: .tiff) == (action == "plainText" ? nil : rich.imageData))
        let expected = action == "copy" ? [] : [PasteService.commandVKeyCode] + (action == "fill" ? [36] : [])
        #expect(h.spy.keys == expected)
        #expect(h.store.phrase(id: rich.id)?.useCount == (action == "copy" ? 0 : 1))
        #expect(!h.coordinator.panel.isVisible && vm.actionEntry == nil)
    }

    @Test(arguments: ["changed", "missing", "capture", "hidden"])
    func explicitCopyRequiresAVisibleIdlePanelButNoFillTarget(_ scenario: String) throws {
        let h = try Harness(access: false)
        let phrase = Phrase(content: "原文{日期}", pressEnterAfter: true)
        h.store.add(phrase)
        h.setClipboard("已有内容")
        h.coordinator.handleReopen()
        let vm = h.coordinator.peekVM
        vm.toggleActions()
        vm.actionQuery = "仅复制"
        let entry = try #require(vm.actionEntry)
        if scenario == "capture" { h.coordinator.captureUIActive = { true } }
        if scenario == "hidden" { h.coordinator.panel.hide() }
        if scenario == "missing" { h.coordinator.frontmostPID = { nil } }
        if scenario == "changed" { h.coordinator.frontmostPID = { 202 } }
        if scenario == "hidden" {
            vm.perform(.copy, for: entry)
        } else {
            vm.confirmSelection()
        }
        h.scheduler.run()
        let copied = scenario == "changed" || scenario == "missing"
        #expect(h.pasteboard.string(forType: .string) == (copied ? phrase.content : "已有内容"))
        #expect(h.coordinator.panel.isVisible == (scenario == "capture"))
        #expect(h.spy.events.isEmpty)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
    }

    @Test func actionPanelEscapeLeavesTheOriginalSearchIntact() throws {
        let h = try Harness()
        h.store.add(Phrase(title: "模板", content: "{日期}", isFavorite: true, pressEnterAfter: true))
        h.coordinator.handleReopen()
        let vm = h.coordinator.peekVM
        vm.filter = .favorites
        vm.searchText = "模板"
        #expect(h.route(40, flags: .command, text: "k"))
        #expect(h.route(53))
        #expect(vm.searchText == "模板")
        #expect(vm.filter == .favorites)
        #expect(h.coordinator.panel.isVisible)
        #expect(h.route(53))
        #expect(vm.searchText.isEmpty && vm.filter == .favorites)
        #expect(h.route(53))
        #expect(vm.filter == .all && h.coordinator.panel.isVisible)
        #expect(h.route(53))
        #expect(!h.coordinator.panel.isVisible)
        h.scheduler.run()
        #expect(h.spy.events.isEmpty)
    }

    @Test func escapeClearsSearchThenFilterThenCloses() throws {
        let harness = try Harness()
        harness.coordinator.handleReopen()
        #expect(harness.coordinator.panel.isVisible == true)
        let viewModel = harness.coordinator.peekVM
        viewModel.searchText = "abc"
        viewModel.filter = .favorites

        #expect(harness.route(53))
        #expect(viewModel.searchText.isEmpty)
        #expect(viewModel.filter == .favorites)
        #expect(harness.coordinator.panel.isVisible == true)

        #expect(harness.route(53))
        #expect(viewModel.filter == .all)
        #expect(harness.coordinator.panel.isVisible == true)

        #expect(harness.route(53))
        #expect(harness.coordinator.panel.isVisible == false)
    }

    @Test func reopeningTheAppShowsThePeekPanel() throws {
        let harness = try Harness()
        #expect(harness.coordinator.panel.isVisible == false)

        harness.coordinator.handleReopen()

        #expect(harness.coordinator.panel.isVisible == true)
        let panel = harness.coordinator.panel.panel
        #expect(harness.presented.contains(panel))
        #expect(!panel.isVisible && !panel.isKeyWindow)
        #expect(harness.coordinator.statusBar.button == nil)
    }

    // MARK: - Manager journey

    @Test func managerJourneyPersistsEditsOrderAndDeletion() throws {
        let store = try TestSupport.makeStore()
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        TestSupport.isolateShortcuts(viewModel)

        viewModel.newPhrase()
        viewModel.titleBinding.wrappedValue = "第一条"
        viewModel.contentBinding.wrappedValue = "内容一"
        viewModel.groupBinding.wrappedValue = "工作"
        viewModel.pressEnterBinding.wrappedValue = true
        viewModel.save()
        #expect(viewModel.statusMessage == "已保存")

        viewModel.newPhrase()
        viewModel.titleBinding.wrappedValue = "第二条"
        viewModel.contentBinding.wrappedValue = "内容二"

        viewModel.newPhrase()
        viewModel.titleBinding.wrappedValue = "第三条"
        viewModel.contentBinding.wrappedValue = "内容三"

        // Drag the last row to the top.
        viewModel.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(viewModel.visiblePhrases.map(\.title) == ["第三条", "第一条", "第二条"])

        let firstId = try #require(store.phrases.first { $0.title == "第一条" }?.id)
        viewModel.toggleFavorite(firstId)
        let copyId = try #require(viewModel.duplicate(id: firstId))
        viewModel.delete(id: copyId)
        viewModel.commitDraft()

        // Everything above must be on disk, in order, with metadata intact.
        let reloaded = PhraseStore(fileURL: store.fileURL)
        #expect(reloaded.sortedPhrases().map(\.title) == ["第三条", "第一条", "第二条"])
        #expect(reloaded.phrases.count == 3)
        let first = try #require(reloaded.phrases.first { $0.title == "第一条" })
        #expect(first.content == "内容一")
        #expect(first.group == "工作")
        #expect(first.pressEnterAfter)
        #expect(first.isFavorite)
    }

    @Test func managerSearchFilterAndFavoriteFlow() throws {
        let store = try TestSupport.makeStore()
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        TestSupport.isolateShortcuts(viewModel)
        let work = store.addNew(title: "工作汇报", content: "本周进展", group: "工作")
        let life = store.addNew(title: "问候", content: "您好", group: "生活")
        store.toggleFavorite(id: life.id)

        viewModel.filter = .favorites
        #expect(viewModel.visiblePhrases.map(\.id) == [life.id])

        viewModel.filter = .group("工作")
        #expect(viewModel.visiblePhrases.map(\.id) == [work.id])

        viewModel.filter = .all
        viewModel.searchText = "gongzuo"  // pinyin
        #expect(viewModel.visiblePhrases.map(\.id) == [work.id])

        viewModel.searchText = ""
        viewModel.toggleFavorite(work.id)
        #expect(store.phrase(id: work.id)?.isFavorite == true)
        #expect(viewModel.count(for: .favorites) == 2)
    }

    /// Use-count updates and other saves happen without the manager page open;
    /// a failed write must still reach the user.
    @Test func saveFailureOutsideTheManagerIsSurfaced() throws {
        let store = try TestSupport.makeStore()
        let coordinator = Coordinator(
            store: store,
            settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation()
        )
        var notices: [String] = []
        coordinator.showSaveError = { notices.append($0) }

        let directory = store.fileURL.deletingLastPathComponent()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        #expect(store.save() == false)
        #expect(notices.count == 1)
        #expect(notices.first?.contains("保存失败") == true)
    }

    /// A corrupt file whose backup also fails is one incident: the user must
    /// get the recovery explanation once, not a save-error alert on top of it.
    @Test func corruptBackupFailureSurfacesOneNoticeOnly() async throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("not json".utf8).write(to: url)
        // Read-only directory: moving the corrupt file to .corrupt fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
        }
        let store = PhraseStore(fileURL: url, loadsAsynchronously: true)
        let coordinator = Coordinator(
            store: store,
            settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation()
        )
        var saveNotices: [String] = []
        var recoveryNotices: [String] = []
        coordinator.showSaveError = { saveNotices.append($0) }
        coordinator.showRecoveryNotice = { recoveryNotices.append($0) }

        await store.waitForLoad()

        #expect(saveNotices.isEmpty)
        #expect(recoveryNotices.count == 1)
        #expect(recoveryNotices.first?.contains("已停止写入") == true)
    }

    /// A corrupt library is rebuilt during async startup; the user must hear
    /// about it even if they never open the manager page.
    @Test func corruptRecoveryOutsideTheManagerIsSurfaced() async throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("not json".utf8).write(to: url)
        let store = PhraseStore(fileURL: url, loadsAsynchronously: true)
        let coordinator = Coordinator(
            store: store,
            settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation()
        )
        var notices: [String] = []
        coordinator.showRecoveryNotice = { notices.append($0) }
        #expect(notices.isEmpty)

        await store.waitForLoad()

        #expect(notices.count == 1)
        #expect(notices.first?.contains("无法读取") == true)
    }

    /// A read failure stops writes but does not recover anything; it must not
    /// also raise a "保存失败" alert or claim the file was restored.
    @Test func readFailureSurfacesOneRecoveryNoticeOnly() async throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = PhraseStore(fileURL: url, loadsAsynchronously: true)
        let coordinator = Coordinator(
            store: store,
            settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation()
        )
        var saveNotices: [String] = []
        var recoveryNotices: [String] = []
        coordinator.showSaveError = { saveNotices.append($0) }
        coordinator.showRecoveryNotice = { recoveryNotices.append($0) }

        await store.waitForLoad()

        #expect(saveNotices.isEmpty)
        #expect(recoveryNotices.count == 1)
        #expect(recoveryNotices.first?.contains("无法读取") == true)
        #expect(Coordinator.recoveryNoticeTitle == "数据文件异常")
    }

    // MARK: - Peek and status-bar entries

    /// The peek panel's "open manager" entry must hide the panel and present
    /// the real manager view to the injected window presenter.
    @Test func peekOpenManagerEntryHidesPanelAndPresentsManager() throws {
        let harness = try Harness()
        harness.coordinator.handleReopen()
        #expect(harness.coordinator.panel.isVisible)

        harness.coordinator.peekVM.onOpenManager?()

        #expect(harness.coordinator.panel.isVisible == false)
        let window = try #require(harness.coordinator.managerWindow)
        #expect(harness.presented.contains(window))
        #expect(window.frameAutosaveName.isEmpty)
        #expect(!window.isVisible && !window.isKeyWindow)
        #expect(window.contentView != nil)
        window.close()
    }

    @Test func peekEditEntryOpensManagerOnPhrase() throws {
        let harness = try Harness()
        let phrase = harness.store.addNew(title: "问候", content: "您好")
        harness.coordinator.handleReopen()

        harness.coordinator.peekVM.onEditPhrase?(phrase.id)

        #expect(harness.coordinator.panel.isVisible == false)
        #expect(harness.coordinator.managerVM.selectedId == phrase.id)
        #expect(harness.coordinator.managerVM.editing?.id == phrase.id)
        let window = try #require(harness.coordinator.managerWindow)
        let minimumContent = window.contentRect(forFrameRect: NSRect(origin: .zero, size: window.minSize))
        #expect(minimumContent.width >= 900 && minimumContent.height >= 580)
        #expect(harness.presented.contains(window))
        #expect(window.frameAutosaveName.isEmpty)
        #expect(!window.isVisible && !window.isKeyWindow)
        #expect(window.contentView != nil)
        window.close()
    }

    @Test(arguments: ["manager", "search", "history", "service"])
    func plainTextCreationSelectsAndEditsTheNewRowOnce(entry: String) throws {
        let h = try Harness()
        defer { h.coordinator.managerWindow?.close() }
        let manager = h.coordinator.managerVM
        let peek = h.coordinator.peekVM
        h.settings.pressEnterByDefault = true
        manager.switchFilter(.favorites)
        manager.searchText = "不匹配"
        var selections: [UUID?] = []
        var edits: [UUID?] = []
        let selection = manager.$selectedId.dropFirst().sink { selections.append($0) }
        let edit = manager.$editing.dropFirst().sink { edits.append($0?.id) }
        defer {
            selection.cancel()
            edit.cancel()
        }

        switch entry {
        case "manager":
            manager.newPhrase()
        case "search":
            peek.searchText = " 新回复 "
            peek.createPhraseFromSearch()
        case "history":
            h.setClipboard("新回复")
            h.history.refresh()
            peek.saveClipboardAsPhrase(try #require(h.history.items.first))
        case "service":
            h.setClipboard("新回复")
            var error: NSString = ""
            h.coordinator.saveToQuickReply(h.pasteboard, userData: "", error: &error)
            #expect(error.length == 0)
        default:
            Issue.record("Unexpected entry")
        }

        #expect(h.store.phrases.count == 1)
        let created = try #require(h.store.phrases.first)
        #expect(created.content == (entry == "manager" ? "" : "新回复"))
        #expect(created.pressEnterAfter)
        #expect(manager.visiblePhrases.map(\.id) == [created.id])
        #expect(selections == [created.id])
        #expect(edits == [created.id])
        if entry != "manager" {
            let window = try #require(h.coordinator.managerWindow)
            #expect(h.presented.contains(window))
            #expect(!window.isVisible && !window.isKeyWindow)
        }
    }

    @Test func peekCreateEntryAddsPhraseAndOpensManager() throws {
        let harness = try Harness()
        harness.coordinator.handleReopen()

        harness.coordinator.peekVM.onCreatePhrase?("新的回复")

        #expect(harness.coordinator.panel.isVisible == false)
        let created = try #require(harness.store.phrases.first { $0.content == "新的回复" })
        #expect(harness.coordinator.managerVM.selectedId == created.id)
        let window = try #require(harness.coordinator.managerWindow)
        #expect(harness.presented.contains(window))
        #expect(window.frameAutosaveName.isEmpty)
        #expect(!window.isVisible && !window.isKeyWindow)
        #expect(window.contentView != nil)
        window.close()
    }

    /// The status bar's quick-phrase submenu fills the phrase directly,
    /// without opening the peek panel.
    @Test func statusBarQuickFillPastesPhraseDirectly() throws {
        let harness = try Harness()
        let phrase = harness.store.addNew(title: "问候", content: "您好，请问有什么可以帮您？")
        // The quick menu snapshot is debounced; advance the virtual clock.
        harness.scheduler.advance(by: .milliseconds(300))
        #expect(
            harness.coordinator.statusBar.quickGroups.contains { group in
                group.phrases.contains { $0.id == phrase.id }
            })

        let board = harness.pasteboard
        let missing = NSPasteboard.PasteboardType("com.cacr92.test.unavailable")
        board.declareTypes([.string, missing], owner: nil)
        try #require(board.setString("a", forType: .string))
        let previous = board.changeCount
        harness.coordinator.statusBar.onQuickFill?(phrase.id)
        harness.scheduler.advance(by: .milliseconds(119))
        #expect(board.changeCount == previous)
        harness.scheduler.advance(by: .milliseconds(1))

        #expect(harness.spy.keys == [PasteService.commandVKeyCode])
        #expect(board.types?.contains(missing) == false)
        #expect(harness.pasteboard.string(forType: .string) == "您好，请问有什么可以帮您？")
        #expect(harness.store.phrase(id: phrase.id)?.useCount == 1)
        #expect(harness.coordinator.panel.isVisible == false)
    }

    @Test(arguments: ["status", "shortcut", "url", "history", "variables"], [-1, 60, 119])
    func screenshotBlocksNewAndPendingFills(source: String, delay: Int) throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: source == "variables" ? "{name}" : "普通", pressEnterAfter: true)
        h.settings.allowURLFill = true
        var handler: (() -> Void)?
        h.coordinator.registerShortcut = { _, action in handler = action }
        h.coordinator.reconcilePhraseShortcuts([phrase])
        h.coordinator.variablePrompt = { _ in
            #expect(delay >= 0)
            return ["name": "临时值"]
        }
        h.setClipboard("截图开始")
        let version = h.pasteboard.changeCount
        if source == "history" { h.coordinator.handleReopen() }
        h.coordinator.captureUIActive = { delay < 0 }
        switch source {
        case "shortcut":
            let shortcut = try #require(handler)
            shortcut()
        case "url": h.coordinator.handle(url: try #require(URL(string: "quickreply://fill?id=\(phrase.id)")))
        case "history": h.coordinator.peekVM.onFill?(.clipboard("历史记录"), nil)
        default: h.coordinator.statusBar.onQuickFill?(phrase.id)
        }
        if delay >= 0 {
            h.scheduler.advance(by: .milliseconds(delay))
            h.coordinator.captureUIActive = { true }
        }
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys.isEmpty)
        #expect(h.pasteboard.changeCount == version)
        #expect(h.store.phrase(id: phrase.id)?.useCount == 0)
        h.coordinator.captureUIActive = { false }
        h.coordinator.variablePrompt = { _ in ["name": "临时值"] }
        h.coordinator.statusBar.onQuickFill?(phrase.id)
        h.scheduler.advance(by: .seconds(1))
        #expect(h.spy.keys == [PasteService.commandVKeyCode, 36])
        #expect(h.store.phrase(id: phrase.id)?.useCount == 1)
    }

    @Test func screenshotBetweenPasteAndReturnStopsSubmission() throws {
        let h = try Harness()
        let phrase = h.store.addNew(content: "正文", pressEnterAfter: true)
        h.coordinator.statusBar.onQuickFill?(phrase.id)
        h.scheduler.advance(by: .milliseconds(120))
        h.coordinator.captureUIActive = { true }
        h.scheduler.advance(by: .milliseconds(60))
        #expect(h.spy.keys == [PasteService.commandVKeyCode])
        #expect(h.store.phrase(id: phrase.id)?.useCount == 1)
    }

    @Test func searchURLDoesNotOpenPeekWhileCaptureUIIsActive() throws {
        let harness = try Harness()
        harness.coordinator.captureUIActive = { true }

        harness.coordinator.handle(url: URL(string: "quickreply://search?q=nihao")!)

        #expect(!harness.coordinator.panel.isVisible)
    }

    @Test func searchURLOpensPeekWhenCaptureUIIsIdle() throws {
        let harness = try Harness()
        harness.coordinator.captureUIActive = { false }

        harness.coordinator.handle(url: URL(string: "quickreply://search?q=nihao")!)

        #expect(harness.coordinator.panel.isVisible)
        #expect(harness.coordinator.peekVM.searchText == "nihao")
        harness.coordinator.panel.hide()
    }
}
