import AppKit
import Combine
import CombineSchedulers
import Foundation
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct PeekViewModelTests {
    private let pasteboards = TestPasteboards()

    @Test func actionAvailabilityFollowsPayloadAndReturnPolicy() throws {
        let store = try TestSupport.makeStore()
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        vm.toggleActions()
        #expect(vm.actionEntry == nil)
        let template = store.addNew(content: "{clipboard}", pressEnterAfter: true)
        let normal = vm.actions(for: .phrase(template))
        #expect(normal == [.fill, .onlyFill, .copy, .preview, .favorite, .edit])
        var rule = ApplicationRule()
        rule.returnPolicy = .never
        vm.reset(rule: rule)
        #expect(!vm.actions(for: .phrase(template)).contains(.onlyFill))
        let image = Phrase(content: "", imageData: Data([1]))
        #expect(!vm.actions(for: .phrase(image)).contains(.plainText))
        let rich = Phrase(content: "原文", rtfData: Data([1]))
        #expect(vm.actions(for: .phrase(rich)).contains(.plainText))
        #expect(vm.actions(for: .clipboard("记录")) == [.fill, .copy, .preview, .save, .delete])
        vm.toggleActions()
        #expect(vm.availableActions == [.fill, .copy, .preview, .favorite, .edit])
        vm.moveSelection(500)
        #expect(vm.selectedAction == .edit)
        vm.actionQuery = " 复制 "
        #expect(vm.availableActions == [.copy] && vm.selectedAction == .copy)
        vm.actionQuery = "删除"
        #expect(vm.selectedAction == nil)
        vm.moveSelection(-1)
        vm.confirmSelection()
        #expect(vm.actionEntry != nil)
        vm.toggleActions()
        #expect(vm.actionEntry == nil && vm.actionQuery.isEmpty)
    }

    @Test func actionsNeverTransferToADifferentRowOnRefreshOrDeletion() throws {
        let store = try TestSupport.makeStore()
        let scheduler = DispatchQueue.test
        let vm = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings(),
            scheduler: scheduler.eraseToAnyScheduler())
        let first = store.addNew(content: "甲")
        let second = store.addNew(content: "乙")
        var fills: [UUID] = []
        vm.onFill = { entry, _ in if let id = entry.phraseValue?.id { fills.append(id) } }
        vm.toggleActions()
        store.toggleFavorite(id: second.id)
        vm.confirmSelection()
        #expect(fills == [first.id])
        scheduler.advance()
        #expect(vm.selectionIndex == 1)
        vm.toggleActions()
        vm.perform(.preview, for: .phrase(first))
        #expect(vm.preview == .inline)
        store.delete(id: first.id)
        vm.confirmSelection()
        vm.perform(.fill, for: .phrase(first))
        scheduler.advance()
        #expect(vm.preview == nil && vm.actionEntry == nil)
        #expect(fills == [first.id])
        vm.perform(.favorite, for: .phrase(second))
        #expect(store.phrase(id: second.id)?.isFavorite == true)
        let live = try #require(vm.entries.first)
        vm.perform(.favorite, for: live)
        #expect(store.phrase(id: second.id)?.isFavorite == false)
    }

    @Test func aChangedTemplateCannotFillDifferentContentFromThePreview() throws {
        let store = try TestSupport.makeStore()
        var phrase = store.addNew(content: "原来的内容")
        let scheduler = DispatchQueue.test
        let vm = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings(),
            scheduler: scheduler.eraseToAnyScheduler())
        let snapshot = try #require(vm.entries.first)
        vm.perform(.preview, for: snapshot)
        var fills = 0
        vm.onFill = { _, _ in fills += 1 }
        phrase.content = "另一份内容"
        phrase.pressEnterAfter = true
        store.update(phrase)
        vm.perform(.fill, for: snapshot)
        scheduler.advance()
        #expect(fills == 0 && vm.actionEntry == nil)
        vm.perform(.fill, for: snapshot)
        #expect(fills == 0)
    }

    @Test func failedCopyKeepsActionsAvailableAndDoesNotFallThroughToFill() throws {
        let store = try TestSupport.makeStore()
        store.addNew(content: "需要保留")
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        var copies = 0
        vm.onCopy = { _ in
            copies += 1
            return copies > 1
        }
        vm.onFill = { _, _ in Issue.record("Copy posted paste") }
        vm.toggleActions()
        vm.moveSelection(1)
        #expect(vm.selectedAction == .copy)
        vm.confirmSelection()
        #expect(vm.copyFailed && vm.actionEntry != nil && copies == 1)
        vm.confirmSelection()
        #expect(!vm.copyFailed && vm.actionEntry == nil && copies == 2)
    }

    @Test func historyActionsKeepTheExactRecordAndIgnoreStaleMenus() throws {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        let scheduler = DispatchQueue.test
        let vm = PeekViewModel(
            store: try TestSupport.makeStore(), history: history, settings: TestSupport.makeSettings(),
            scheduler: scheduler.eraseToAnyScheduler())
        func add(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
            history.refresh()
        }
        add("前一条")
        vm.filter = .clipboard
        vm.toggleActions()
        vm.actionQuery = "删除"
        add("新复制")
        vm.confirmSelection()
        scheduler.advance()
        #expect(history.items == ["新复制"])
        #expect(vm.actionEntry == nil)
        var saved: String?
        vm.onCreatePhrase = { saved = $0 }
        vm.perform(.save, for: .clipboard("前一条"))
        #expect(saved == nil)
        vm.perform(.save, for: .clipboard("新复制"))
        #expect(saved == "新复制")
        vm.toggleActions()
        vm.filter = .all
        #expect(vm.actionEntry == nil)
    }

    @Test func returnHintReflectsOnlyTheSelectedPhrase() throws {
        let store = try TestSupport.makeStore()
        let peek = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        #expect(!peek.selectionPressesReturn)
        store.addNew(content: "确认发送", pressEnterAfter: true)
        store.addNew(content: "仅填入")
        #expect(peek.selectionPressesReturn)
        peek.moveSelection(1)
        #expect(!peek.selectionPressesReturn)
        peek.filter = .clipboard
        #expect(!peek.selectionPressesReturn)
    }

    @Test func importedGroupSuffixesMatchAcrossChipsMenuAndManager() throws {
        let source = try TestSupport.makeStore()
        let names = ["收藏", "收藏（分组）\u{FFFC}"]
        let rows = names.enumerated().map { Phrase(content: "样例\($0.offset)", group: $0.element) }
        #expect(source.importUnique(rows).added == 2)
        let store = PhraseStore(fileURL: source.fileURL)
        let settings = TestSupport.makeSettings()
        let peek = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: settings)
        let manager = ManagerViewModel(store: store, settings: settings)
        TestSupport.isolateShortcuts(manager)
        let menu = Coordinator.quickGroups(for: store.phrases)
        for (index, title) in ["收藏（分组 2）", "收藏（分组）"].enumerated() {
            let name = names[index]
            #expect(peek.filterChips.first { $0.key == "group:\(name)" }?.title == title)
            #expect(menu.first { $0.title == title }?.phrases.map(\.id) == [rows[index].id])
            manager.switchFilter(.group(name))
            #expect(manager.emptyListTitle == "「\(title)」为空")
            #expect(manager.visiblePhrases.map(\.id) == [rows[index].id])
            #expect(store.phrase(id: rows[index].id)?.group == name)
        }
    }

    @Test func importedReservedGroupsStayDistinctAndKeepTheirIdentities() throws {
        let store = try TestSupport.makeStore()
        let imported = Phrase(content: "导入内容", group: "未分组")
        #expect(store.importParsed([imported]) == 1)
        let rows = [
            Phrase(content: "无分组"), Phrase(content: "真名", group: "未分组（分组）"),
            Phrase(content: "同名", group: "收藏"),
        ]
        #expect(store.importUnique(rows).added == 3)
        let loaded = PhraseStore(fileURL: store.fileURL)
        let peek = PeekViewModel(
            store: loaded, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let chips = peek.filterChips
        #expect(Set(chips.map(\.title)).count == chips.count)
        #expect(chips.first { $0.key == "group:未分组" }?.title == "未分组（分组 2）")
        #expect(chips.first { $0.key == "group:收藏" }?.title == "收藏（分组）")
        let groups = Coordinator.quickGroups(for: loaded.phrases)
        #expect(Set(groups.map(\.title)).count == groups.count)
        #expect(groups.first { $0.title == "未分组（分组 2）" }?.phrases.first?.id == imported.id)
        #expect(loaded.phrase(id: imported.id)?.group == "未分组")
        #expect(loaded.importUnique(rows).skipped == rows.count)
        peek.filter = .group("未分组")
        #expect(peek.entries.count == 1)

        let manager = ManagerViewModel(store: loaded, settings: TestSupport.makeSettings())
        manager.selectionChanged(to: rows[0].id)
        manager.groupBinding.wrappedValue = "未分组"
        #expect(loaded.phrase(id: rows[0].id)?.group == "未分组")
    }

    @Test func sameSecondUsagePreservesBothRecentListsAfterReloadAndImport() throws {
        let store = try TestSupport.makeStore()
        let first = Phrase(content: "甲", lastUsedAt: Date(timeIntervalSince1970: 1_700_000_000.1), useCount: 1)
        let second = Phrase(content: "乙", lastUsedAt: Date(timeIntervalSince1970: 1_700_000_000.8), useCount: 1)
        store.add(first)
        store.add(second)
        let imported = try TestSupport.makeStore()
        #expect(try imported.importJSON(store.exportJSON()) == 2)
        for library in [store, PhraseStore(fileURL: store.fileURL), imported] {
            let settings = TestSupport.makeSettings()
            let manager = ManagerViewModel(store: library, settings: settings)
            manager.sort = .recent
            let peek = PeekViewModel(store: library, history: pasteboards.makeHistory(), settings: settings)
            peek.filter = .recent
            #expect(manager.visiblePhrases.map(\.id) == [second.id, first.id])
            #expect(peek.entries.compactMap { $0.phraseValue?.id } == [second.id, first.id])
        }
    }

    @Test func favoritesSortFirst() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "普通", content: "one")
        let favorite = store.addNew(title: "收藏", content: "two")
        store.toggleFavorite(id: favorite.id)

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        #expect(viewModel.entries.count == 2)
        guard case .phrase(let first) = viewModel.entries.first else {
            Issue.record("first entry should be a phrase")
            return
        }
        #expect(first.id == favorite.id)
    }

    @Test func filterByFavoritesGroupAndRecent() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "A", content: "aaa")
        let b = store.addNew(title: "B", content: "bbb", group: "工作")
        store.toggleFavorite(id: a.id)
        store.touch(id: b.id)

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())

        viewModel.filter = .favorites
        #expect(viewModel.entries.count == 1)

        viewModel.filter = .group("工作")
        #expect(viewModel.entries.count == 1)

        viewModel.filter = .recent
        #expect(viewModel.entries.count == 1)

        viewModel.filter = .all
        #expect(viewModel.entries.count == 2)
    }

    @Test func escapeActionClearsSearchThenFilterThenCloses() throws {
        let store = try TestSupport.makeStore()
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        #expect(viewModel.escapeAction == .close)

        viewModel.filter = .favorites
        #expect(viewModel.escapeAction == .clearFilter)

        viewModel.searchText = "x"
        #expect(viewModel.escapeAction == .clearSearch)

        // Whitespace does not filter the list, so Esc must not spend a press on it.
        viewModel.filter = .favorites
        viewModel.searchText = "   "
        #expect(viewModel.escapeAction == .clearFilter)

        viewModel.filter = .all
        #expect(viewModel.escapeAction == .close)
    }

    @Test func searchAndFilterClearTheHoveredRow() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", content: "aaa")
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())

        viewModel.hoveredIndex = 0
        viewModel.searchText = "a"
        #expect(viewModel.hoveredIndex == nil)

        viewModel.hoveredIndex = 0
        viewModel.filter = .favorites
        #expect(viewModel.hoveredIndex == nil)
    }

    @Test func searchesChinesePinyinAndLatin() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "问候", content: "您好，请问有什么可以帮您？")
        store.addNew(title: "邮箱", content: "hello@example.com")

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())

        viewModel.searchText = "您好"
        #expect(viewModel.entries.count == 1)

        viewModel.searchText = "nihao"
        #expect(viewModel.entries.count == 1)

        viewModel.searchText = "hello"
        #expect(viewModel.entries.count == 1)

        viewModel.searchText = "zzzz"
        #expect(viewModel.entries.isEmpty)
    }

    @Test func selectionMovesAndClamps() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", content: "a")
        store.addNew(title: "B", content: "b")

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        #expect(viewModel.selectionIndex == 0)
        viewModel.moveSelection(1)
        #expect(viewModel.selectionIndex == 1)
        viewModel.moveSelection(1)  // clamps at the last entry
        #expect(viewModel.selectionIndex == 1)
        viewModel.moveSelection(-5)
        #expect(viewModel.selectionIndex == 0)
    }

    @Test func confirmSelectionEmitsEntry() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", content: "a")

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        var received: PeekEntry?
        var override: Bool?
        viewModel.onFill = { entry, pressEnterOverride in
            received = entry
            override = pressEnterOverride
        }
        viewModel.confirmSelection()

        guard case .phrase(let phrase)? = received else {
            Issue.record("expected a phrase entry")
            return
        }
        #expect(phrase.title == "A")
        #expect(override == nil)
    }

    @Test func quickFillActivatesIndexAndEmits() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", content: "a")
        store.addNew(title: "B", content: "b")

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        var received: PeekEntry?
        viewModel.onFill = { entry, _ in received = entry }

        viewModel.activate(1)

        #expect(viewModel.selectionIndex == 1)
        guard case .phrase(let phrase)? = received else {
            Issue.record("expected the second phrase")
            return
        }
        #expect(phrase.title == "B")
    }

    @Test func commandEnterOverridesPressEnter() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", content: "a")

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        var override: Bool?
        viewModel.onFill = { _, value in override = value }

        viewModel.confirmSelection(pressEnterOverride: false)

        #expect(override == false)
    }

    @Test func toggleFavoriteFromPeek() throws {
        let store = try TestSupport.makeStore()
        let phrase = store.addNew(title: "A", content: "a")

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        guard case .phrase(let entry) = try #require(viewModel.entries.first) else {
            Issue.record("expected a phrase entry")
            return
        }
        viewModel.toggleFavorite(.phrase(entry))

        #expect(store.phrase(id: phrase.id)?.isFavorite == true)
    }

    @Test func deferredReorderKeepsANewerSelectionAndFilter() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "A", content: "aaa")
        let b = store.addNew(title: "B", content: "bbb")
        let scheduler = DispatchQueue.test
        let vm = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings(),
            scheduler: scheduler.eraseToAnyScheduler())
        #expect(vm.entries.first?.phraseValue?.id == a.id)
        vm.toggleFavorite(.phrase(b))
        vm.moveSelection(-1)
        scheduler.advance()
        var filled: UUID?
        vm.onFill = { entry, _ in filled = entry.phraseValue?.id }
        vm.confirmSelection()
        #expect(filled == b.id)
        vm.toggleFavorite(.phrase(b))
        vm.filter = .all
        scheduler.advance()
        vm.confirmSelection()
        #expect(filled == a.id)
    }

    @Test func staleRowClickFollowsTheRenderedEntryOrDoesNothing() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "A", content: "aaa")
        let b = store.addNew(title: "B", content: "bbb")
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let row = try #require(vm.entries.first)
        var filled: [UUID] = []
        vm.onFill = { entry, _ in
            if let id = entry.phraseValue?.id { filled.append(id) }
        }
        store.toggleFavorite(id: b.id)
        vm.activate(row)
        vm.filter = .favorites
        vm.activate(row)
        #expect(filled == [a.id])
    }

    @Test func immediateReturnTracksEntryAcrossExternalReorder() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "A", content: "aaa")
        let b = store.addNew(title: "B", content: "bbb")
        let scheduler = DispatchQueue.test
        let vm = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings(),
            scheduler: scheduler.eraseToAnyScheduler())
        #expect(vm.entries.first?.phraseValue?.id == a.id)
        var filled: UUID?
        vm.onFill = { entry, _ in filled = entry.phraseValue?.id }
        store.toggleFavorite(id: b.id)
        vm.confirmSelection()
        #expect(filled == a.id)
        scheduler.advance()
        #expect(vm.selectionIndex == 1)
    }

    @Test func favoritingAnotherEntryKeepsTheSelectedPhrase() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "A", content: "aaa")
        let b = store.addNew(title: "B", content: "bbb")
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        viewModel.selectionIndex = 0
        guard case .phrase(let selected)? = viewModel.entries.first else {
            Issue.record("first entry should be a phrase")
            return
        }
        #expect(selected.id == a.id)

        // Favoriting B from its context menu reorders the list and moves B to
        // the front; the selection must stay on A instead of following index 0.
        viewModel.toggleFavorite(.phrase(b))

        #expect(viewModel.selectionIndex == 1)
        guard case .phrase(let stillSelected) = viewModel.entries[viewModel.selectionIndex] else {
            Issue.record("selected entry should still be a phrase")
            return
        }
        #expect(stillSelected.id == a.id)
    }

    @Test func unfavoritingInFavoritesFilterClampsSelection() throws {
        let store = try TestSupport.makeStore()
        let first = store.addNew(title: "A", content: "a")
        let second = store.addNew(title: "B", content: "b")
        store.toggleFavorite(id: first.id)
        store.toggleFavorite(id: second.id)

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        viewModel.filter = .favorites
        #expect(viewModel.entries.count == 2)
        viewModel.selectionIndex = 1
        let selected = try #require(viewModel.entries.last?.phraseValue)
        viewModel.toggleFavorite(.phrase(selected))

        #expect(viewModel.entries.count == 1, "the unfavorited phrase leaves the filter")
        #expect(viewModel.selectionIndex == 0, "selection must stay inside the remaining entries")
        viewModel.confirmSelection()
    }

    @Test func refreshingHistorySkipsPhraseSearchAndStillTracksClipboardSelection() throws {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        let store = try TestSupport.makeStore()
        store.addNew(content: "退款")
        let scheduler = DispatchQueue.test
        let vm = PeekViewModel(
            store: store, history: history, settings: TestSupport.makeSettings(),
            scheduler: scheduler.eraseToAnyScheduler())
        vm.searchText = "tuikuan"
        vm.hoveredIndex = 0
        #expect(vm.entries.count == 1)
        for value in ["A", "B"] {
            board.clearContents()
            board.setString(value, forType: .string)
            history.refresh()
            scheduler.advance()
            #expect(vm.hoveredIndex == 0)
        }
        vm.filter = .clipboard
        vm.searchText = ""
        let key = try #require(vm.entries.first?.selectionKey)
        board.clearContents()
        board.setString("C", forType: .string)
        history.refresh()
        scheduler.advance()
        #expect(vm.selectionIndex == 1)
        #expect(vm.entries[vm.selectionIndex].selectionKey == key)
    }

    @Test func clipboardItemsCanBeRemovedAndCleared() throws {
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)
        for text in ["A", "B"] {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            history.refresh()
        }

        let store = try TestSupport.makeStore()
        let viewModel = PeekViewModel(store: store, history: history, settings: TestSupport.makeSettings())
        viewModel.filter = .clipboard
        #expect(viewModel.entries.count == 2)

        viewModel.removeClipboardItem("A")
        #expect(viewModel.entries.count == 1)

        viewModel.clearClipboardHistory()
        #expect(viewModel.entries.isEmpty)
    }

    @Test func clipboardFilterListsHistory() throws {
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("复制来的文字", forType: .string)
        history.refresh()

        let store = try TestSupport.makeStore()
        let viewModel = PeekViewModel(store: store, history: history, settings: TestSupport.makeSettings())
        viewModel.filter = .clipboard

        #expect(viewModel.entries.count == 1)
        guard case .clipboard(let text) = viewModel.entries.first else {
            Issue.record("expected a clipboard entry")
            return
        }
        #expect(text == "复制来的文字")
    }

    @Test func clipboardPreviewIsBoundedAndSingleLine() {
        // The newline must fall inside the 220-character prefix, otherwise the
        // single-line assertion would pass without exercising the replacement.
        let text = "第一行\n第二行 " + String(repeating: "a", count: 300)
        let preview = PeekViewModel.clipboardPreview(text)
        #expect(preview.count == 221)
        #expect(preview.hasPrefix("第一行 第二行 "))
        #expect(!preview.contains("\n"))
        #expect(preview.hasSuffix("…"))

        let crlf = PeekViewModel.clipboardPreview("第一行\r\n第二行\r第三行")
        #expect(crlf == "第一行 第二行 第三行")
        #expect(!crlf.contains("\r"))
    }

    @Test func clipboardSearchUsesFullTextBeyondThePreview() throws {
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)
        let text = String(repeating: "a", count: 400) + "needle"
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        history.refresh()

        let viewModel = PeekViewModel(
            store: try TestSupport.makeStore(), history: history, settings: TestSupport.makeSettings())
        viewModel.filter = .clipboard
        viewModel.searchText = "NEEDLE"

        #expect(viewModel.entries.count == 1)
        #expect(!PeekViewModel.clipboardPreview(text).contains("needle"))
    }

    @Test func clipboardSearchIsBoundedToTheScanLimit() throws {
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)
        let limit = FuzzySearch.maximumSearchLength
        let within = String(repeating: "a", count: limit - 10) + "needle"
        let beyond = String(repeating: "b", count: limit) + "needle"
        for text in [within, beyond] {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            history.refresh()
        }

        let viewModel = PeekViewModel(
            store: try TestSupport.makeStore(), history: history, settings: TestSupport.makeSettings())
        viewModel.filter = .clipboard
        viewModel.searchText = "NEEDLE"

        #expect(viewModel.entries.count == 1)
        guard case .clipboard(let text) = viewModel.entries.first else {
            Issue.record("expected a clipboard entry")
            return
        }
        #expect(text == within)
    }

    @Test func resetPublishesOnlyChangedFields() throws {
        let vm = PeekViewModel(
            store: try TestSupport.makeStore(), history: pasteboards.makeHistory(), settings: TestSupport.makeSettings()
        )
        var changes = 0
        var selections = [Int]()
        var hovered = [Int?]()
        var subscriptions = Set<AnyCancellable>()
        vm.objectWillChange.sink { changes += 1 }.store(in: &subscriptions)
        vm.$selectionIndex.dropFirst().sink { selections.append($0) }.store(in: &subscriptions)
        vm.$hoveredIndex.dropFirst().sink { hovered.append($0) }.store(in: &subscriptions)

        withExtendedLifetime(subscriptions) {
            vm.reset()
            #expect(changes == 0)
            vm.searchText = "x"
            vm.filter = .favorites
            vm.selectionIndex = 1
            vm.hoveredIndex = 1
            changes = 0
            selections.removeAll()
            hovered.removeAll()
            vm.reset()
            #expect(changes == 4)
            #expect(selections == [0])
            #expect(hovered == [nil])
            changes = 0
            vm.reset()
            #expect(changes == 0)
        }
    }

    @Test func resetAtFirstRowCancelsScheduledSelectionRestore() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(content: "A")
        let b = store.addNew(content: "B")
        let scheduler = DispatchQueue.test
        let vm = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings(),
            scheduler: scheduler.eraseToAnyScheduler())
        #expect(vm.entries.first?.phraseValue?.id == a.id)
        store.toggleFavorite(id: b.id)
        var changes = 0
        let subscription = vm.objectWillChange.sink { changes += 1 }
        withExtendedLifetime(subscription) {
            vm.reset()
            scheduler.advance()
            #expect(changes == 1)
        }
        #expect(vm.selectionIndex == 0)
        #expect(vm.entries.first?.phraseValue?.id == b.id)
    }

    @Test func resetRefreshesHiddenChangesOnceEvenWithDefaultFields() throws {
        let store = try TestSupport.makeStore()
        let vm = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        vm.isPresented = { false }
        var changes = 0
        let subscription = vm.objectWillChange.sink { changes += 1 }
        withExtendedLifetime(subscription) {
            #expect(vm.entries.isEmpty)
            store.addNew(content: "A")
            store.addNew(content: "B")
            #expect(changes == 0)
            vm.reset()
            #expect(changes == 1)
            #expect(vm.entries.count == 2)
            vm.settings.panelPosition = .mouse
            #expect(changes == 1)
            vm.reset()
            #expect(changes == 2)
            vm.reset()
            #expect(changes == 2)
        }
    }

    @Test func resetClearsSearchFilterAndSelection() throws {
        let store = try TestSupport.makeStore()
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        viewModel.searchText = "x"
        viewModel.filter = .favorites
        viewModel.selectionIndex = 1

        viewModel.reset()

        #expect(viewModel.searchText.isEmpty)
        #expect(viewModel.filter == .all)
        #expect(viewModel.selectionIndex == 0)
    }

    @Test func cachedEntriesRefreshWhenStoreChanges() throws {
        let store = try TestSupport.makeStore()
        let first = store.addNew(title: "A", content: "a")
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        #expect(viewModel.entries.count == 1)  // fills the cache

        store.addNew(title: "B", content: "b")
        #expect(viewModel.entries.count == 2)

        store.delete(id: first.id)
        #expect(viewModel.entries.count == 1)

        let remaining = try #require(viewModel.entries.first?.phraseValue)
        store.toggleFavorite(id: remaining.id)
        #expect(viewModel.entries.first?.phraseValue?.isFavorite == true)
    }

    @Test func cachedEntriesRefreshWhenSearchOrFilterChanges() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "问候", content: "您好")
        let favorite = store.addNew(title: "邮箱", content: "hello@example.com")
        store.toggleFavorite(id: favorite.id)

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        #expect(viewModel.entries.count == 2)  // fills the cache

        viewModel.searchText = "hello"
        #expect(viewModel.entries.count == 1)

        viewModel.searchText = ""
        viewModel.filter = .favorites
        #expect(viewModel.entries.count == 1)
    }

    @Test func cachedEntriesRefreshWhenHistoryChanges() throws {
        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)
        let viewModel = PeekViewModel(
            store: try TestSupport.makeStore(), history: history, settings: TestSupport.makeSettings())
        viewModel.filter = .clipboard
        #expect(viewModel.entries.isEmpty)  // fills the cache

        pasteboard.clearContents()
        pasteboard.setString("新复制的内容", forType: .string)
        history.refresh()

        #expect(viewModel.entries.count == 1)
    }

    @Test func confirmingEmptyListDoesNothing() throws {
        let viewModel = PeekViewModel(
            store: try TestSupport.makeStore(), history: pasteboards.makeHistory(), settings: TestSupport.makeSettings()
        )
        var filled = false
        viewModel.onFill = { _, _ in filled = true }

        viewModel.moveSelection(1)
        viewModel.confirmSelection()
        viewModel.activate(3)

        #expect(filled == false)
        #expect(viewModel.selectionIndex == 0)
    }

    @Test func groupFilterMatchesWhitespacePaddedGroups() throws {
        let store = try TestSupport.makeStore()
        let phrase = store.addNew(title: "A", content: "aaa", group: "  工作  ")
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())

        viewModel.filter = .group("工作")

        #expect(
            viewModel.entries.contains {
                if case .phrase(let entry) = $0 { return entry.id == phrase.id }
                return false
            })
    }

    @Test func ungroupedFilterAndCount() throws {
        let store = try TestSupport.makeStore()
        let grouped = store.addNew(title: "分组", group: "工作")
        let loose = store.addNew(title: "未分组", group: "  ")
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())

        #expect(viewModel.ungroupedCount == 1)
        viewModel.filter = .ungrouped
        guard case .phrase(let entry)? = viewModel.entries.first else {
            Issue.record("expected an ungrouped phrase")
            return
        }
        #expect(entry.id == loose.id)
        #expect(entry.id != grouped.id)
    }

    @Test func useCountBreaksTiesWhenNothingWasUsedRecently() throws {
        let store = try TestSupport.makeStore()
        let low = store.addNew(title: "少用")
        let high = store.addNew(title: "常用")
        var updated = try #require(store.phrase(id: high.id))
        updated.useCount = 5
        store.update(updated)

        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        guard case .phrase(let first)? = viewModel.entries.first else {
            Issue.record("expected a phrase")
            return
        }
        #expect(first.id == high.id)
        #expect(first.id != low.id)
    }

    @Test func createPhraseCallbacksCarryClipboardAndSearchText() throws {
        let viewModel = PeekViewModel(
            store: try TestSupport.makeStore(), history: pasteboards.makeHistory(), settings: TestSupport.makeSettings()
        )
        var created: [String] = []
        viewModel.onCreatePhrase = { created.append($0) }

        viewModel.saveClipboardAsPhrase("剪贴板内容")
        viewModel.searchText = "  新短语  "
        viewModel.createPhraseFromSearch()
        viewModel.searchText = "   "
        viewModel.createPhraseFromSearch()

        #expect(created == ["剪贴板内容", "新短语"])
    }

    @Test func filterChipsPutGroupsBeforeBuiltInFilters() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", group: "工作")
        store.addNew(title: "B", group: "问候")
        store.addNew(title: "C")
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())

        let chips = viewModel.filterChips
        try #require(
            chips.map(\.title)
                == ["全部", "工作", "问候", "未分组", "收藏", "最近", "剪贴板"])
        #expect(chips[1].filter == .group("工作"))
    }

    @Test func filterChipsFollowSavedOrderAndAppendNewGroups() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", group: "工作")
        let settings = TestSupport.makeSettings()
        settings.peekFilterOrder = ["clipboard", "all", "group:工作"]
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: settings)

        // Saved keys come first; chips missing from the saved order keep the
        // default order and are appended after them.
        #expect(
            viewModel.filterChips.map(\.key)
                == ["clipboard", "all", "group:工作", "favorites", "recent"])
    }

    @Test func movingChipPersistsFullOrder() throws {
        let suite = "com.cacr92.quickreply.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try TestSupport.makeStore()
        store.addNew(title: "A", group: "工作")
        let settings = SettingsStore(defaults: defaults)
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: settings)

        // Dropping the last built-in chip onto the first one lands before it.
        #expect(viewModel.moveFilterChip("clipboard", to: "all"))
        #expect(
            settings.peekFilterOrder == ["clipboard", "all", "group:工作", "favorites", "recent"])
        #expect(viewModel.canMoveFilterChip("clipboard", by: -1) == false)
        #expect(viewModel.moveFilterChip("clipboard", by: -1) == false)

        #expect(viewModel.moveFilterChip("clipboard", by: 1))
        #expect(viewModel.filterChips.first?.key == "all")
        #expect(settings.peekFilterOrder == viewModel.filterChips.map(\.key))

        // A fresh store over the same defaults sees the saved order.
        #expect(SettingsStore(defaults: defaults).peekFilterOrder == viewModel.filterChips.map(\.key))
    }
}
