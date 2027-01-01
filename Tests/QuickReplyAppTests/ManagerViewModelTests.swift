import AppKit
import Combine
import CombineSchedulers
import Foundation
import KeyboardShortcuts
import Testing

@testable import QuickReply
@testable import QuickReplyCore

@MainActor
struct ManagerViewModelTests {
    private let pasteboards = TestPasteboards()

    private func makeViewModel() throws -> (ManagerViewModel, PhraseStore) {
        let store = try TestSupport.makeStore()
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        // Never touch the process-wide KeyboardShortcuts store from tests: the
        // real setter registers global hotkeys in the test host.
        TestSupport.isolateShortcuts(viewModel)
        return (viewModel, store)
    }

    @Test(arguments: FormInsertion.allCases)
    func insertingFormControlsKeepsTheOriginalBodyAndProducesValidFields(_ item: FormInsertion) throws {
        let (vm, store) = try makeViewModel()
        let phrase = store.addNew(title: "原文", content: "你好。")
        vm.select(id: phrase.id)
        vm.appendField(item)
        let content = try #require(store.phrase(id: phrase.id)?.content)
        #expect(content.hasPrefix("{#表单}你好。"))
        let form = try TemplateEngine.Form(content)
        let state = form.evaluate([:])
        #expect(!state.fields.isEmpty && state.problem == nil)
        if item == .order {
            #expect(state.fields.map(\.name) == ["状态", "发货日期", "延迟原因"])
            #expect(form.evaluate(["状态": "已发货"]).fields.map(\.name) == ["状态", "快递公司", "单号"])
            #expect(form.evaluate(["状态": "已退款"]).fields.map(\.name) == ["状态", "金额", "到账时间"])
        }
        vm.appendField(.optional)
        #expect(vm.contentBinding.wrappedValue.components(separatedBy: TemplateEngine.Form.prefix).count == 2)
        let rich = Phrase(content: "原附件", rtfData: Data([1]))
        store.add(rich)
        vm.select(id: rich.id)
        vm.appendField(item)
        #expect(store.phrase(id: rich.id)?.rtfData == rich.rtfData)
        #expect(store.phrase(id: rich.id)?.content == rich.content)
    }

    @Test(arguments: [FormInsertion.equal, .different])
    func insertingFormControlsReusesEditedChoice(_ condition: FormInsertion) throws {
        let (vm, store) = try makeViewModel()
        let original = "{#表单}{#选择:状态|处理中|已发货|已关闭}"
        let phrase = store.addNew(content: original)
        vm.select(id: phrase.id)
        vm.appendField(condition)
        let edited = try #require(store.phrase(id: phrase.id)?.content)
        #expect(edited == original + condition.source)
        let form = try TemplateEngine.Form(edited)
        #expect(form.evaluate(["状态": "已发货"]).fields.map(\.name) == (condition == .equal ? ["状态", "单号"] : ["状态"]))
    }

    @Test func newPhraseCreatesSelectedDraft() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        #expect(store.phrases.count == 1)
        #expect(viewModel.editing != nil)
        #expect(viewModel.selectedId == viewModel.editing?.id)
    }

    /// The Peek panel's star and status-bar fills change the stored phrase
    /// while the manager is open; the editor must not keep showing the stale
    /// favorite/usage state, and must not overwrite an in-progress edit.
    @Test func editingDraftRefreshesWhenStoreChangesElsewhere() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "A", content: "aaa")
        let scheduler = DispatchQueue.test
        viewModel.scheduler = scheduler.eraseToAnyScheduler()
        viewModel.select(id: phrase.id)
        #expect(viewModel.editing?.isFavorite == false)

        store.toggleFavorite(id: phrase.id)
        store.touch(id: phrase.id)
        scheduler.advance()

        #expect(viewModel.editing?.isFavorite == true)
        #expect(viewModel.editing?.useCount == 1)

        viewModel.editing?.title = "草稿标题"
        store.toggleFavorite(id: phrase.id)
        scheduler.advance()
        #expect(viewModel.editing?.title == "草稿标题")
        #expect(viewModel.editing?.isFavorite == false)
        #expect(store.phrase(id: phrase.id)?.title == "草稿标题")
    }

    @Test func newPhraseClearsFilterThatWouldHideIt() throws {
        let (viewModel, _) = try makeViewModel()
        viewModel.filter = .favorites
        viewModel.searchText = "不匹配"

        viewModel.newPhrase()

        #expect(viewModel.filter == .all)
        #expect(viewModel.searchText.isEmpty)
        #expect(viewModel.visiblePhrases.contains { $0.id == viewModel.selectedId })
    }

    /// Deleting the last phrase of the active group leaves a filter pointing
    /// at a group that no longer exists: the sidebar has no selected row and
    /// the next new phrase would silently recreate the group.
    @Test func deletingTheLastPhraseInAGroupResetsTheGroupFilter() throws {
        let (viewModel, store) = try makeViewModel()
        let scheduler = DispatchQueue.test
        viewModel.scheduler = scheduler.eraseToAnyScheduler()
        let phrase = store.addNew(title: "唯一", content: "内容", group: "临时")
        viewModel.switchFilter(.group("临时"))

        viewModel.delete(id: phrase.id)
        scheduler.advance()

        #expect(viewModel.groups.isEmpty)
        #expect(viewModel.filter == .all)
    }

    @Test func movingLastUngroupedPhraseRestoresAllWithoutLosingTheDraft() throws {
        let (vm, store) = try makeViewModel()
        let clock = DispatchQueue.test
        vm.scheduler = clock.eraseToAnyScheduler()
        store.addNew(title: "原分组", group: "工作")
        let first = store.addNew(title: "先移动")
        let last = store.addNew(title: "最后移动")
        vm.switchFilter(.ungrouped)
        vm.move(ids: [first.id], toGroup: "工作")
        clock.advance()
        #expect(vm.filter == .ungrouped)
        vm.selectedId = last.id
        vm.selectionChanged(to: last.id)
        vm.groupBinding.wrappedValue = "工作"
        clock.advance()
        #expect(vm.filter == .all)
        #expect(vm.visiblePhrases.count == 3)
        #expect(vm.editing?.id == last.id)
        #expect(vm.editing?.group == "工作")
    }

    @Test func movingTheLastPhraseOutOfAGroupResetsTheGroupFilter() throws {
        let (viewModel, store) = try makeViewModel()
        let scheduler = DispatchQueue.test
        viewModel.scheduler = scheduler.eraseToAnyScheduler()
        let phrase = store.addNew(title: "唯一", content: "内容", group: "临时")
        viewModel.switchFilter(.group("临时"))

        viewModel.move(ids: [phrase.id], toGroup: nil)
        scheduler.advance()

        #expect(viewModel.groups.isEmpty)
        #expect(viewModel.filter == .all)
    }

    /// The async refresh may not have run yet when the user creates the next
    /// phrase; the vanished group must not be written back through the draft.
    @Test func newPhraseDoesNotResurrectADisappearedGroup() throws {
        let (viewModel, store) = try makeViewModel()
        let scheduler = DispatchQueue.test
        viewModel.scheduler = scheduler.eraseToAnyScheduler()
        let phrase = store.addNew(title: "唯一", content: "内容", group: "临时")
        viewModel.switchFilter(.group("临时"))
        viewModel.delete(id: phrase.id)

        viewModel.newPhrase()

        #expect(store.phrases.last?.group == nil)
        #expect(viewModel.groups.isEmpty)
    }

    @Test(arguments: ["confirm", "deny", "cancel", "changed", "encode", "revoked"])
    func privateClipboardConfirmationIsBoundToOneVersion(_ phase: String) async throws {
        let (model, store) = try makeViewModel()
        let board = pasteboards.make()
        let marker = NSPasteboard.PasteboardType("com.agilebits.onepassword")
        board.declareTypes([.string, marker, .png], owner: nil)
        try #require(board.setString("仅此一次", forType: .string))
        let png = try #require(ScreenshotService.pngData(from: TestSupport.makeImage()))
        try #require(board.setData(png, forType: .png))
        var reads = 0
        var confirms = 0
        var encoded = 0
        let created = await model.createPhraseFromPasteboard(
            board,
            readString: { board in
                reads += 1
                #expect(confirms == 1)
                return board.string(forType: .string)
            },
            encodeImage: { data in
                encoded += 1
                // AppKit can synthesize the preferred TIFF representation even if only PNG was declared.
                #expect(data == (board.data(forType: .tiff) ?? png))
                #expect(NSBitmapImageRep(data: data)?.pixelsWide == 64)
                #expect(NSBitmapImageRep(data: data)?.pixelsHigh == 48)
                if phase == "encode" { board.clearContents() }
                return png
            },
            confirmPrivate: {
                confirms += 1
                #expect(reads == 0)
                if phase == "changed" { board.clearContents() }
                return phase != "cancel"
            },
            permitsRead: { _ in phase != "deny" && (phase != "revoked" || confirms == 0) })
        #expect(confirms == (phase == "deny" ? 0 : 1))
        #expect(reads == (["confirm", "encode"].contains(phase) ? 1 : 0))
        #expect(encoded == reads)
        #expect((created != nil) == (phase == "confirm"))
        #expect(!model.isCreatingFromClipboard)
        if phase == "confirm" {
            #expect(store.phrases.map(\.content) == ["仅此一次"])
            #expect(store.phrases.first?.imageData == png)
        } else {
            #expect(store.phrases.isEmpty)
            #expect(!model.statusMessage.contains("仅此一次"))
        }
    }

    @Test func privateClipboardCannotBecomeAPhraseWithoutPermission() async throws {
        let (model, store) = try makeViewModel()
        let board = pasteboards.make()
        let item = NSPasteboardItem()
        item.setString("私密内容", forType: .string)
        item.setData(Data(), forType: PasteboardMarkers.concealedType)
        board.clearContents()
        try #require(board.writeObjects([item]))
        var reads = 0
        let created = await model.createPhraseFromPasteboard(board) { board in
            reads += 1
            return board.string(forType: .string)
        }
        #expect(reads == 0)
        #expect(created == nil && store.phrases.isEmpty)
    }

    @Test func clipboardPhraseClearsFilterThatWouldHideIt() async throws {
        let (viewModel, store) = try makeViewModel()
        let pasteboard = pasteboards.make()
        pasteboard.clearContents()
        pasteboard.setString("来自剪贴板", forType: .string)
        viewModel.filter = .favorites
        viewModel.searchText = "不匹配"

        let id = try #require(await viewModel.createPhraseFromPasteboard(pasteboard))

        #expect(viewModel.filter == .all)
        #expect(viewModel.searchText.isEmpty)
        #expect(viewModel.visiblePhrases.contains { $0.id == id })
        #expect(store.phrase(id: id)?.content == "来自剪贴板")
    }

    @Test func commitDraftPersistsEdits() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        viewModel.editing?.title = "标题"
        viewModel.editing?.content = "内容"
        viewModel.commitDraft()

        let id = try #require(viewModel.editing?.id)
        #expect(store.phrase(id: id)?.title == "标题")
        #expect(store.phrase(id: id)?.content == "内容")
    }

    @Test func creatingAnotherPhraseCommitsPreviousDraft() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let first = try #require(viewModel.editing?.id)
        viewModel.editing?.title = "第一条"

        viewModel.newPhrase()

        #expect(store.phrase(id: first)?.title == "第一条")
        #expect(store.phrases.count == 2)
    }

    @Test func editingPhraseWithLegacyPaddedGroupDoesNotRecurse() throws {
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("phrases.json")
        let legacy = Phrase(title: "旧数据", content: "原文", group: " 工作 ")
        try PhraseStore.encodeJSON([legacy]).write(to: url)
        let store = PhraseStore(fileURL: url)
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        let phrase = try #require(store.phrases.first)

        viewModel.select(id: phrase.id)
        viewModel.editing?.content = "新内容"

        #expect(store.phrase(id: phrase.id)?.content == "新内容")
        #expect(store.phrase(id: phrase.id)?.group == "工作")
        #expect(viewModel.editing?.group == "工作")
    }

    @Test func fileOperationGatesRejectConcurrentRuns() throws {
        let (viewModel, _) = try makeViewModel()

        #expect(viewModel.beginImport())
        #expect(!viewModel.beginImport())
        viewModel.endImport()
        #expect(viewModel.beginImport())
        viewModel.endImport()

        #expect(viewModel.beginExport())
        #expect(!viewModel.beginExport())
        viewModel.endExport()
    }

    @Test func deleteRemovesPhraseAndClearsSelection() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let id = try #require(viewModel.selectedId)

        viewModel.delete(id: id)

        #expect(store.phrases.isEmpty)
        #expect(viewModel.selectedId == nil)
        #expect(viewModel.editing == nil)
    }

    @Test func filteringAndSearch() throws {
        let (viewModel, store) = try makeViewModel()
        let work = store.addNew(title: "工作 A", content: "aaaa", group: "工作")
        let life = store.addNew(title: "生活 B", content: "bbbb", group: "生活")
        store.toggleFavorite(id: life.id)

        #expect(viewModel.visiblePhrases.count == 2)

        viewModel.filter = .favorites
        #expect(viewModel.visiblePhrases.map(\.id) == [life.id])

        viewModel.filter = .group("工作")
        #expect(viewModel.visiblePhrases.map(\.id) == [work.id])

        viewModel.filter = .all
        viewModel.searchText = "bbbb"
        #expect(viewModel.visiblePhrases.map(\.id) == [life.id])
    }

    @Test func moveUpdatesOrder() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")

        viewModel.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)

        #expect(store.sortedPhrases().map(\.id) == [b.id, c.id, a.id])
    }

    @Test(arguments: [false, true])
    func undoDeleteKeepsManualNeighborsAfterReorder(moveToFront: Bool) throws {
        let (viewModel, store) = try makeViewModel()
        let rows = ["A", "B", "C", "D", "E"].map { store.addNew(title: $0, content: $0) }
        viewModel.delete(id: rows[1].id)
        viewModel.move(fromOffsets: IndexSet(integer: 3), toOffset: moveToFront ? 0 : 2)
        let expected = moveToFront ? ["E", "A", "B", "C", "D"] : ["A", "B", "C", "E", "D"]
        #expect(viewModel.visiblePhrases.map(\.title) == expected.filter { $0 != "B" })
        viewModel.undoDelete()
        #expect(viewModel.selectedId == rows[1].id)
        #expect(viewModel.visiblePhrases.map(\.title) == expected)
        for snapshot in [store, PhraseStore(fileURL: store.fileURL)] {
            #expect(snapshot.sortedPhrases().map(\.title) == expected)
            #expect(Set(snapshot.phrases.map(\.sortOrder)).count == rows.count)
            #expect(snapshot.phrases.map(\.id) == rows.map(\.id))
        }
    }

    @Test func editingAfterReorderKeepsOrder() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")
        // The editor holds a draft copied before the move, with the old sortOrder.
        viewModel.select(id: a.id)

        viewModel.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        viewModel.titleBinding.wrappedValue = "a2"

        #expect(store.phrase(id: a.id)?.title == "a2")
        #expect(store.sortedPhrases().map(\.id) == [b.id, c.id, a.id])
    }

    @Test func selectingAnotherPhraseAfterReorderKeepsOrder() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")
        viewModel.select(id: a.id)

        viewModel.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        viewModel.select(id: b.id)

        #expect(store.sortedPhrases().map(\.id) == [b.id, c.id, a.id])
    }

    @Test(arguments: [true, false])
    func sharingRemovesOnlyPrivateFields(_ filtered: Bool) async throws {
        let (vm, store) = try makeViewModel()
        var phrase = store.addNew(title: "回复", content: "客户甲 {姓名}", group: "工作", pressEnterAfter: true)
        phrase.isFavorite = true
        phrase.neverRememberVariables = ["地址"]
        phrase.lastVariables = ["姓名": "客户甲", "订单": "单独的机密"]
        phrase.useCount = 43
        phrase.lastUsedAt = Date(timeIntervalSince1970: 100.125)
        phrase.rtfData = Data("客户甲".utf8)
        phrase.imageData = Data([3, 4, 5])
        store.update(phrase)
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("分享.json")
        #expect(await vm.exportFile(to: url, phrases: filtered ? [phrase] : nil))
        let data = try Data(contentsOf: url)
        let result = try #require(PhraseStore.decodeJSON(data).first)
        #expect(result.lastVariables == nil)
        #expect(result.neverRememberVariables == nil)
        #expect(result.lastUsedAt == nil)
        #expect(result.useCount == 0)
        #expect(!result.pressEnterAfter && !result.isFavorite)
        #expect(result.rtfData == phrase.rtfData && result.imageData == phrase.imageData)
        #expect(result.id == phrase.id && result.group == phrase.group && result.content == phrase.content)
        let raw = String(decoding: data, as: UTF8.self)
        #expect(!raw.contains("lastUsedAtFraction") && !raw.contains("单独的机密"))
        #expect(store.phrase(id: phrase.id) == phrase)
        let summary = ManagerViewModel.exportSummary([phrase], mode: .share)
        #expect(summary.contains("2 个附件") && summary.contains("原始大小"))
        #expect(!summary.contains("客户甲"))
        #expect(ManagerViewModel.exportSummary([], mode: .backup).contains("包含历史填写内容"))
    }

    @Test func backupRestoresPrivateValuesAndProtectsLibrary() async throws {
        let (vm, store) = try makeViewModel()
        var phrase = Phrase(
            title: "完整", content: "{客户}", isFavorite: true, pressEnterAfter: true, sortOrder: 3,
            createdAt: Date(timeIntervalSince1970: 1), lastUsedAt: Date(timeIntervalSince1970: 100.125),
            useCount: 8, lastVariables: ["客户": "甲"], neverRememberVariables: ["电话"])
        phrase.rtfData = Data([42])
        store.add(phrase)
        let original = try #require(store.phrases.first)
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("完整.json")
        #expect(await vm.exportFile(to: store.fileURL, mode: .backup) == false)
        #expect(await vm.exportFile(to: url, phrases: store.sortedPhrases(), mode: .backup))
        let data = try Data(contentsOf: url)
        #expect(try PhraseStore.decodeJSON(data) == [original])
        let (restored, other) = try makeViewModel()
        #expect(await restored.importFile(at: url))
        #expect(other.phrases.first?.lastVariables == ["客户": "甲"])
        #expect(other.phrases.first?.neverRememberVariables == ["电话"])
        #expect(other.phrases.first?.pressEnterAfter == true)
    }

    @Test func clearingMemoryCannotBeUndoneByRestoringADeletedPhraseOrEditing() throws {
        let (vm, store) = try makeViewModel()
        let first = store.addNew(content: "{name}")
        let second = store.addNew(content: "{name}")
        for id in [first.id, second.id] {
            store.setLastVariables(id: id, values: ["name": "旧值"], excluding: ["地址"])
        }
        vm.delete(id: first.id)
        vm.select(id: second.id)
        #expect(vm.hasVariableHistory)
        vm.clearVariableHistory()
        #expect(!vm.hasVariableHistory)
        vm.editing?.title = "修改标题"
        vm.undoDelete()
        let reloaded = PhraseStore(fileURL: store.fileURL)
        #expect(reloaded.phrases.count == 2)
        #expect(reloaded.phrases.allSatisfy { $0.lastVariables == nil && $0.neverRememberVariables == ["地址"] })
        #expect(reloaded.phrase(id: second.id)?.title == "修改标题")
    }

    @Test func importAndExportFiles() async throws {
        let (viewModel, store) = try makeViewModel()
        store.addNew(title: "一", content: "1")
        store.addNew(title: "二", content: "2")

        let directory = try TestSupport.makeTempDirectory()
        let jsonFile = directory.appendingPathComponent("export.json")
        #expect(await viewModel.exportFile(to: jsonFile))
        #expect(FileManager.default.fileExists(atPath: jsonFile.path))

        let (secondViewModel, secondStore) = try makeViewModel()
        #expect(await secondViewModel.importFile(at: jsonFile))
        #expect(secondStore.phrases.count == 2)

        let textFile = directory.appendingPathComponent("lines.txt")
        try "第一行\n第二行\n".write(to: textFile, atomically: true, encoding: .utf8)
        #expect(await secondViewModel.importFile(at: textFile))
        #expect(secondStore.phrases.count == 4)
    }

    @Test func textFileImportCombinesRepeatedAndExistingLineCounts() async throws {
        let (model, store) = try makeViewModel()
        store.addNew(content: "已存")
        let file = try TestSupport.makeTempDirectory().appendingPathComponent("lines.txt")
        try " 已存 \r\n新行\n新行\n已存".write(to: file, atomically: true, encoding: .utf8)
        #expect(await model.importFile(at: file))
        #expect(store.phrases.map(\.content) == ["已存", "新行"])
        #expect(model.statusMessage == "已导入 1 条短语，跳过 3 条重复")
    }

    @Test func importsJSONBackupLargerThanTheExcelLimit() async throws {
        let (viewModel, store) = try makeViewModel()
        store.addNew(title: "带图", content: "备份")
        var phrase = try #require(store.phrases.first)
        // Base64 makes this JSON comfortably larger than the 20 MB Excel cap.
        phrase.imageData = Data(repeating: 0, count: 16 * 1024 * 1024)
        store.update(phrase)

        let file = try TestSupport.makeTempDirectory().appendingPathComponent("backup.json")
        #expect(await viewModel.exportFile(to: file))
        let size = try #require(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size > ExcelImporter.maxFileSize)

        let (restoredViewModel, restoredStore) = try makeViewModel()
        #expect(await restoredViewModel.importFile(at: file))
        #expect(restoredStore.phrases.count == 1)
        #expect(restoredStore.phrases.first?.imageData?.count == 16 * 1024 * 1024)
    }

    /// The "新增分组…" prompt writes the typed name through `groupBinding`; this
    /// covers creation, which XCUITest cannot type (IME consent dialog).
    @Test func newGroupPromptNameBecomesARealGroup() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let id = try #require(viewModel.editing?.id)
        viewModel.editing?.content = "内容"

        viewModel.groupBinding.wrappedValue = "售后"

        #expect(viewModel.editing?.group == "售后")
        #expect(store.phrase(id: id)?.group == "售后")
        #expect(store.groups == ["售后"])
    }

    /// A real group named like a built-in filter would appear twice in the
    /// sidebar, peek chips and status menu, with no way to tell them apart.
    @Test func reservedBuiltInFilterNamesCannotBecomeGroups() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let id = try #require(viewModel.editing?.id)
        viewModel.editing?.content = "内容"

        for name in PhraseStore.reservedGroupNames {
            viewModel.groupBinding.wrappedValue = "  \(name)  "
            #expect(viewModel.editing?.group == nil)
            #expect(store.phrase(id: id)?.group == nil)
            #expect(viewModel.statusMessage.contains("内置筛选"))
        }
        #expect(store.groups.isEmpty)
    }

    @Test func groupBindingTrimsWhitespaceWithoutRecursing() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let id = try #require(viewModel.editing?.id)

        viewModel.groupBinding.wrappedValue = "  售后  "

        #expect(viewModel.editing?.group == "售后")
        #expect(store.phrase(id: id)?.group == "售后")

        // A direct draft write bypasses the binding; the persist pass must
        // settle on the normalized value instead of re-entering forever.
        viewModel.editing?.group = "  客服  "
        #expect(viewModel.editing?.group == "客服")
        #expect(store.phrase(id: id)?.group == "客服")
    }

    @Test func newPhraseInheritsGroupAndEnterSetting() throws {
        let store = try TestSupport.makeStore()
        let settings = TestSupport.makeSettings()
        settings.pressEnterByDefault = true
        let viewModel = ManagerViewModel(store: store, settings: settings)
        // The sidebar can only select a group that exists.
        store.addNew(title: "已有", content: "内容", group: "工作")

        viewModel.filter = .group("工作")
        viewModel.newPhrase()

        #expect(viewModel.editing?.group == "工作")
        #expect(viewModel.editing?.pressEnterAfter == true)
    }

    @Test func editsPersistImmediately() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let id = try #require(viewModel.editing?.id)

        viewModel.editing?.title = "自动保存"
        viewModel.editing?.content = "内容"

        #expect(store.phrase(id: id)?.title == "自动保存")
        #expect(store.phrase(id: id)?.content == "内容")
    }

    @Test func duplicateCreatesSelectedCopy() throws {
        let (viewModel, store) = try makeViewModel()
        let original = store.addNew(title: "原标题", content: "内容", group: "工作", pressEnterAfter: true)

        let copyId = try #require(viewModel.duplicate(id: original.id))

        #expect(store.phrases.count == 2)
        let copy = try #require(store.phrase(id: copyId))
        #expect(copy.title == "原标题 副本")
        #expect(copy.content == "内容")
        #expect(copy.group == "工作")
        #expect(copy.pressEnterAfter)
        #expect(viewModel.selectedId == copyId)
        #expect(viewModel.editing?.id == copyId)
    }

    /// A favorite/search filter hides the new copy, so selecting it would leave
    /// the editor and the list disagreeing about the current row.
    @Test func duplicateUnderAFilterRevealsTheCopy() throws {
        let (viewModel, store) = try makeViewModel()
        let original = store.addNew(title: "原标题", content: "内容", group: "工作")
        viewModel.switchFilter(.favorites)
        viewModel.searchText = "无匹配"

        let copyId = try #require(viewModel.duplicate(id: original.id))

        #expect(viewModel.filter == .all)
        #expect(viewModel.searchText.isEmpty)
        #expect(viewModel.visiblePhrases.contains { $0.id == copyId })
        #expect(viewModel.selectedId == copyId)
        #expect(viewModel.editing?.id == copyId)
    }

    @Test func draftEditsAreCoalescedUntilCommit() async throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "a", content: "old")
        viewModel.selectionChanged(to: phrase.id)

        viewModel.contentBinding.wrappedValue = "new"
        #expect(PhraseStore(fileURL: store.fileURL).phrases.first?.content == "old")

        viewModel.commitDraft()
        // The interactive commit queues the write instead of blocking; wait for
        // it here to observe the persisted result.
        await store.waitForPendingWrites()
        #expect(PhraseStore(fileURL: store.fileURL).phrases.first?.content == "new")
    }

    @Test(arguments: ["save", "new", "create", "duplicate", "delete", "batchDelete", "clipboard"])
    func pendingEditsAreIncludedInOneImmediateWrite(action: String) async throws {
        let (model, store) = try makeViewModel()
        let other = store.addNew(title: "另一条")
        let draft = store.addNew(title: "待修改")
        model.select(id: draft.id)
        model.contentBinding.wrappedValue = "保留草稿"
        let generation = store.writeGeneration
        switch action {
        case "save": model.save()
        case "new": model.newPhrase()
        case "create": model.createPhrase(content: "来自搜索")
        case "duplicate": model.duplicate(id: draft.id)
        case "delete": model.delete(id: other.id)
        case "batchDelete": model.delete(ids: [other.id])
        case "clipboard":
            let board = pasteboards.make()

            board.setString("粘贴内容", forType: .string)
            _ = await model.createPhraseFromPasteboard(board)
        default: Issue.record("Unexpected action")
        }
        store.flushPendingSave()
        #expect(store.writeGeneration == generation + 1)
        let reloaded = PhraseStore(fileURL: store.fileURL)
        #expect(reloaded.phrase(id: draft.id)?.content == "保留草稿")
        #expect(reloaded.phrases.count == store.phrases.count)
    }

    @Test func earlierSaveCannotReplaceGroupFeedbackOrNewerDraft() async throws {
        let (vm, store) = try makeViewModel()
        let phrase = store.addNew(content: "原文", group: "工作")
        vm.select(id: phrase.id)
        store.savesInBackground = true
        vm.save()
        vm.renameGroup("工作", to: "收藏")
        await store.waitForPendingWrites()
        #expect(vm.statusIsError)
        #expect(vm.statusMessage.contains("内置筛选"))
        #expect(store.phrase(id: phrase.id)?.group == "工作")
        vm.save()
        vm.contentBinding.wrappedValue = "新草稿"
        #expect(vm.statusMessage.isEmpty)
        await store.waitForPendingWrites()
        #expect(vm.statusMessage.isEmpty)
        vm.commitDraft()
        await store.waitForPendingWrites()
        #expect(PhraseStore(fileURL: store.fileURL).phrase(id: phrase.id)?.content == "新草稿")
    }

    @Test func failedDraftFlushReplacesSavedFooterAndRecovers() async throws {
        let (vm, store) = try makeViewModel()
        let phrase = store.addNew(content: "原文")
        vm.select(id: phrase.id)
        vm.save()
        try #require(vm.statusMessage == "已保存")
        let directory = store.fileURL.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        vm.contentBinding.wrappedValue = "修订"
        #expect(vm.statusMessage.isEmpty)
        vm.commitDraft()
        await store.waitForPendingWrites()
        let error = try #require(store.saveError)
        #expect(vm.dataWarning == error)
        #expect(vm.statusMessage == error && vm.statusIsError)
        #expect(PhraseStore(fileURL: store.fileURL).phrase(id: phrase.id)?.content == "原文")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        vm.contentBinding.wrappedValue = "修订完成"
        vm.commitDraft()
        await store.waitForPendingWrites()
        #expect(vm.dataWarning == nil)
        #expect(vm.statusMessage.isEmpty && !vm.statusIsError)
        #expect(PhraseStore(fileURL: store.fileURL).phrase(id: phrase.id)?.content == "修订完成")
        vm.save()
        #expect(vm.statusMessage == "已保存" && !vm.statusIsError)
    }

    @Test func saveWritesTheDraftToDisk() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        viewModel.titleBinding.wrappedValue = "保存的标题"
        viewModel.contentBinding.wrappedValue = "保存的内容"

        viewModel.save()

        #expect(viewModel.statusMessage == "已保存")
        let reloaded = PhraseStore(fileURL: store.fileURL)
        #expect(reloaded.phrases.count == 1)
        #expect(reloaded.phrases.first?.title == "保存的标题")
        #expect(reloaded.phrases.first?.content == "保存的内容")
    }

    @MainActor
    @Test func backgroundSaveFailureIsNotReportedAsSaved() async throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: url)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
        }
        let store = PhraseStore(fileURL: url)
        store.savesInBackground = true
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        viewModel.newPhrase()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        viewModel.save()
        #expect(viewModel.statusMessage == "正在保存…")
        await store.waitForPendingWrites()
        #expect(viewModel.statusIsError)
        #expect(viewModel.statusMessage.contains("保存失败"))
        #expect(store.saveError != nil)
    }

    @Test func selectionChangeKeepsSaveFailureVisible() throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: url)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
        }
        let store = PhraseStore(fileURL: url)
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        let first = store.addNew(title: "a")
        viewModel.selectionChanged(to: first.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        viewModel.save()
        #expect(viewModel.statusMessage.contains("保存失败"))

        let second = store.addNew(title: "b")
        viewModel.selectionChanged(to: second.id)

        #expect(viewModel.statusMessage.contains("保存失败"))
    }

    @Test func protectedLibraryRejectsCreationAndImportButAllowsExport() async throws {
        let root = try TestSupport.makeTempDirectory()
        let file = root.appendingPathComponent("phrases.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let store = PhraseStore(fileURL: file)
        try #require(store.isReadOnly)
        let vm = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        vm.newPhrase()
        #expect(vm.statusIsError)
        let external: UUID? = vm.createPhrase(content: "外部")
        #expect(external == nil)
        var read = false
        let board = pasteboards.make()

        let id = await vm.createPhraseFromPasteboard(board) { _ in
            read = true
            return "剪贴板"
        }
        #expect(id == nil)
        #expect(!read)
        let source = root.appendingPathComponent("导入.txt")
        try Data("一行".utf8).write(to: source)
        #expect(await vm.importFile(at: source) == false)
        #expect(vm.statusIsError && vm.statusMessage.contains("只读"))
        #expect(vm.selectedId == nil)
        #expect(vm.editing == nil)
        #expect(store.phrases.isEmpty)
        #expect(await vm.exportFile(to: root.appendingPathComponent("备份.json")))
    }

    @Test func readOnlySaveErrorIsMarkedAndSurvivesSelection() throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("definitely not json {".utf8).write(to: url)
        // A read-only directory makes the corrupt-file move fail, so the store
        // refuses to write and reports the read-only error.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
        }
        let store = PhraseStore(fileURL: url)
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())

        viewModel.save()

        #expect(viewModel.statusMessage.contains("只读"))
        #expect(viewModel.statusIsError)

        let phrase = store.addNew(title: "a")
        viewModel.selectionChanged(to: phrase.id)

        #expect(viewModel.statusIsError)
        #expect(viewModel.statusMessage.contains("只读"))
    }

    @Test func successMessageSurvivesProgrammaticSelectionAndClearsOnUserSelection() throws {
        let (viewModel, store) = try makeViewModel()
        let first = store.addNew(title: "a")
        viewModel.selectionChanged(to: first.id)
        viewModel.save()
        #expect(viewModel.statusMessage == "已保存")
        #expect(!viewModel.statusIsError)

        // Delete/undo/copy change selectedId programmatically; their feedback
        // must not be wiped by the selection update those actions cause.
        let second = store.addNew(title: "b")
        viewModel.selectedId = second.id
        viewModel.selectionChanged(to: second.id)
        #expect(viewModel.statusMessage == "已保存")

        viewModel.userSelectionChanged(to: first.id)
        #expect(viewModel.statusMessage.isEmpty)
    }

    @Test func toggleFavoriteUpdatesTheEditingDraft() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let id = try #require(viewModel.editing?.id)

        viewModel.toggleFavorite(id)

        #expect(viewModel.editing?.isFavorite == true)
        #expect(store.phrase(id: id)?.isFavorite == true)
    }

    @Test func deletingNonSelectedPhraseKeepsSelection() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        let firstId = try #require(viewModel.editing?.id)
        viewModel.newPhrase()
        let secondId = try #require(viewModel.editing?.id)

        viewModel.delete(id: firstId)

        #expect(viewModel.selectedId == secondId)
        #expect(viewModel.editing?.id == secondId)
        #expect(store.phrase(id: firstId) == nil)
    }

    @Test func undoDeleteRestoresPhraseAndSelection() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "要撤销", content: "内容")
        viewModel.select(id: phrase.id)

        viewModel.delete(id: phrase.id)
        #expect(store.phrase(id: phrase.id) == nil)
        #expect(viewModel.canUndoDelete)

        viewModel.undoDelete()

        #expect(store.phrase(id: phrase.id)?.title == "要撤销")
        #expect(viewModel.selectedId == phrase.id)
        #expect(viewModel.editing?.id == phrase.id)
        #expect(!viewModel.canUndoDelete)
    }

    /// Undo restores the phrase but the active filter/search may hide it; the
    /// restored row must be visible wherever the editor points.
    @Test func undoDeleteUnderAFilterRevealsTheRestoredPhrase() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "要撤销", content: "内容")
        viewModel.select(id: phrase.id)
        viewModel.delete(id: phrase.id)
        viewModel.switchFilter(.favorites)
        viewModel.searchText = "无匹配"

        viewModel.undoDelete()

        #expect(viewModel.filter == .all)
        #expect(viewModel.searchText.isEmpty)
        #expect(viewModel.visiblePhrases.contains { $0.id == phrase.id })
        #expect(viewModel.selectedId == phrase.id)
        #expect(viewModel.editing?.id == phrase.id)
    }

    /// A combo reassigned while the phrase was deleted must not come back with
    /// the restore, or a restart would register two phrases on one key press.
    @Test func undoDeleteClearsShortcutAlreadyReassigned() throws {
        let (viewModel, store) = try makeViewModel()
        let deleted = store.addNew(title: "删除", content: "a")
        let other = store.addNew(title: "占用", content: "b")
        try checkShortcutConflictOnUndo(viewModel, deleted: deleted, newOwner: .phrase(other.id))
    }

    @Test(arguments: [KeyboardShortcuts.Name.togglePeek, .screenshot])
    func undoDeleteClearsShortcutThatConflictsWithBuiltInHotKey(_ builtIn: KeyboardShortcuts.Name) throws {
        let (viewModel, store) = try makeViewModel()
        let deleted = store.addNew(title: "删除", content: "a")
        try checkShortcutConflictOnUndo(viewModel, deleted: deleted, newOwner: builtIn)
    }

    private func checkShortcutConflictOnUndo(
        _ viewModel: ManagerViewModel, deleted: Phrase, newOwner: KeyboardShortcuts.Name
    ) throws {
        let name = KeyboardShortcuts.Name.phrase(deleted.id)
        let combo = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option])
        viewModel.setShortcut(combo, name)
        try #require(viewModel.getShortcut(name) == combo)
        viewModel.delete(id: deleted.id)
        try #require(viewModel.store.phrase(id: deleted.id) == nil)
        try #require(viewModel.getShortcut(name) == nil)
        try #require(viewModel.shortcutConflict(for: combo, excluding: newOwner) != nil)

        // The recorder reserves the pending key. Simulate an external change to the backing store.
        viewModel.setShortcut(combo, newOwner)
        try #require(viewModel.getShortcut(name) == nil)
        try #require(viewModel.getShortcut(newOwner) == combo)
        viewModel.undoDelete()

        #expect(viewModel.getShortcut(name) == nil)
        #expect(viewModel.getShortcut(newOwner) == combo)
        #expect(viewModel.store.phrase(id: deleted.id) != nil)
        #expect(viewModel.statusMessage.contains("已清除"))
    }

    @Test(arguments: [false, true])
    func reimportedPhraseDoesNotLoseShortcutOnLaterDelete(batch: Bool) async throws {
        let (vm, store) = try makeViewModel()
        let a = store.addNew(content: "A")
        let b = store.addNew(content: "B")
        let key = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option])
        vm.setShortcut(key, .phrase(a.id))
        let file = try TestSupport.makeTempDirectory().appendingPathComponent("saved.json")
        try PhraseStore.encodeJSON([a]).write(to: file)
        vm.delete(id: a.id)
        #expect(await vm.importFile(at: file))
        #expect(!vm.canUndoDelete)
        if batch { vm.delete(ids: [b.id]) } else { vm.delete(id: b.id) }
        #expect(vm.getShortcut(.phrase(a.id)) == key)
        #expect(store.phrase(id: a.id) != nil)
    }

    @Test func reimportedPhraseCannotReclaimAnOccupiedKey() async throws {
        let (vm, store) = try makeViewModel()
        let a = Phrase(content: "重新导入")
        let b = store.addNew(content: "在用")
        let key = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option])
        vm.setShortcut(key, .phrase(a.id))
        vm.setShortcut(key, .phrase(b.id))
        let file = try TestSupport.makeTempDirectory().appendingPathComponent("saved.json")
        try PhraseStore.encodeJSON([a]).write(to: file)
        #expect(await vm.importFile(at: file))
        #expect(vm.getShortcut(.phrase(a.id)) == nil)
        #expect(vm.getShortcut(.phrase(b.id)) == key)
    }

    @Test func deletedShortcutIsOnlyHeldByUndoAndNotPersisted() throws {
        let (vm, store) = try makeViewModel()
        let phrase = store.addNew(content: "一")
        let combo = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option])
        vm.setShortcut(combo, .phrase(phrase.id))
        vm.delete(id: phrase.id)
        #expect(vm.getShortcut(.phrase(phrase.id)) == nil)
        #expect(vm.shortcutConflict(for: combo, excluding: .screenshot) != nil)
        vm.undoDelete()
        #expect(vm.getShortcut(.phrase(phrase.id)) == combo)
    }

    @Test func sameIDWithChangedContentCannotInheritDeletedShortcut() async throws {
        let (vm, store) = try makeViewModel()
        let phrase = store.addNew(content: "一")
        let combo = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option])
        vm.setShortcut(combo, .phrase(phrase.id))
        vm.delete(id: phrase.id)
        var changed = phrase
        changed.content = "二"
        let file = try TestSupport.makeTempDirectory().appendingPathComponent("changed.json")
        try PhraseStore.encodeJSON([changed]).write(to: file)
        #expect(await vm.importFile(at: file))
        #expect(!vm.canUndoDelete)
        #expect(vm.getShortcut(.phrase(phrase.id)) == nil)
    }

    @Test func deletedPhraseShortcutSurvivesForUndoAndClearsWhenSuperseded() throws {
        let (viewModel, store) = try makeViewModel()
        let first = store.addNew(title: "一", content: "a")
        let second = store.addNew(title: "二", content: "b")
        var cleared: [KeyboardShortcuts.Name] = []
        viewModel.setShortcut = { shortcut, name in
            if shortcut == nil { cleared.append(name) }
        }

        viewModel.delete(id: first.id)
        #expect(viewModel.deletedPhraseID == first.id)
        #expect(cleared == [.phrase(first.id)])

        viewModel.delete(id: second.id)
        #expect(viewModel.deletedPhraseID == second.id)
        #expect(cleared == [.phrase(first.id), .phrase(second.id)])
    }

    @Test func batchDeleteClearsAllStoredShortcuts() throws {
        let (viewModel, store) = try makeViewModel()
        let first = store.addNew(title: "一", content: "a")
        let second = store.addNew(title: "二", content: "b")
        var cleared: Set<KeyboardShortcuts.Name> = []
        viewModel.setShortcut = { shortcut, name in
            if shortcut == nil { cleared.insert(name) }
        }

        viewModel.delete(ids: [first.id, second.id])

        #expect(cleared == [.phrase(first.id), .phrase(second.id)])
        #expect(viewModel.deletedPhraseID == nil)
    }

    @Test func batchDeleteClearsPreviousUndoTargetShortcut() throws {
        let (viewModel, store) = try makeViewModel()
        let single = store.addNew(title: "单删", content: "a")
        let first = store.addNew(title: "一", content: "b")
        let second = store.addNew(title: "二", content: "c")
        var cleared: Set<KeyboardShortcuts.Name> = []
        viewModel.setShortcut = { shortcut, name in
            if shortcut == nil { cleared.insert(name) }
        }

        viewModel.delete(id: single.id)
        viewModel.delete(ids: [first.id, second.id])

        #expect(cleared == [.phrase(single.id), .phrase(first.id), .phrase(second.id)])
        #expect(viewModel.deletedPhraseID == nil)
        #expect(!viewModel.canUndoDelete)
    }

    @Test func sortingByRecentUsageAndTitle() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "B 短语")
        let b = store.addNew(title: "A 短语")
        store.touch(id: a.id)
        store.touch(id: a.id)
        store.touch(id: b.id)

        viewModel.sort = .recent
        #expect(viewModel.visiblePhrases.first?.id == b.id)

        viewModel.sort = .mostUsed
        #expect(viewModel.visiblePhrases.first?.id == a.id)

        viewModel.sort = .title
        #expect(viewModel.visiblePhrases.first?.id == b.id)
        #expect(!viewModel.canReorder)
    }

    @Test func searchChangeClearsBatchSelection() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a")
        store.addNew(title: "b")
        viewModel.isBatchMode = true
        viewModel.toggleBatchSelection(a.id)
        #expect(viewModel.batchSelection == [a.id])

        viewModel.searchText = "b"

        #expect(viewModel.batchSelection.isEmpty)
    }

    @Test func confirmingAnEmptyRenameMovesPhrasesToUngrouped() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "a", group: "工作")
        viewModel.filter = .group("工作")
        viewModel.renameGroup("工作", to: "  \n")
        let saved = try #require(PhraseStore(fileURL: store.fileURL).phrase(id: phrase.id))
        #expect(saved.group == nil)
        #expect(viewModel.filter == .ungrouped)
    }

    @Test func groupRenameAndDeleteUpdateTheCurrentFilter() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "a", group: "工作")
        viewModel.filter = .group("工作")

        viewModel.renameGroup("工作", to: "项目")
        #expect(store.phrase(id: phrase.id)?.group == "项目")
        #expect(viewModel.filter == .group("项目"))

        viewModel.deleteGroup("项目")
        #expect(store.phrase(id: phrase.id)?.group == nil)
        #expect(viewModel.filter == .ungrouped)
    }

    @Test func renamingGroupRejectsBuiltInFilterName() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "a", group: "工作")
        viewModel.filter = .group("工作")

        viewModel.renameGroup("工作", to: " 收藏 ")

        #expect(store.phrase(id: phrase.id)?.group == "工作")
        #expect(viewModel.filter == .group("工作"))
        #expect(viewModel.statusMessage.contains("内置筛选"))
    }

    @Test func mergingIntoBuiltInFilterNameIsRejected() throws {
        let (viewModel, store) = try makeViewModel()
        store.addNew(title: "a", group: "工作")
        store.addNew(title: "b", group: "客服")

        viewModel.mergeGroups(["客服"], into: "剪贴板")

        #expect(Set(store.groups) == ["工作", "客服"])
        #expect(viewModel.statusMessage.contains("内置筛选"))
    }

    @Test func deletingGroupRefreshesDraftBeforeNextKeystroke() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "a", group: "工作")
        viewModel.selectionChanged(to: phrase.id)

        viewModel.deleteGroup("工作")
        #expect(viewModel.editing?.group == nil)

        // A stale draft would write the old group back on the next edit.
        viewModel.contentBinding.wrappedValue = "changed"
        #expect(store.phrase(id: phrase.id)?.group == nil)
    }

    @Test func mergingGroupsRefreshesDraftBeforeNextKeystroke() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "a", content: "old", group: "客服")
        viewModel.selectionChanged(to: phrase.id)

        viewModel.mergeGroups(["客服"], into: "工作")
        #expect(viewModel.editing?.group == "工作")

        viewModel.contentBinding.wrappedValue = "changed"
        #expect(store.phrase(id: phrase.id)?.group == "工作")
    }

    @Test func groupListMatchesPhrasesAndPersistsNewGroup() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        #expect(viewModel.groups.isEmpty)

        viewModel.groupBinding.wrappedValue = "售后"
        let id = try #require(viewModel.editing?.id)
        #expect(store.phrase(id: id)?.group == "售后")
        #expect(viewModel.groups == ["售后"])
    }

    @Test func mergeGroupsMovesPhrasesAndFilter() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a", group: "工作")
        store.addNew(title: "b", group: "客服")
        viewModel.filter = .group("客服")

        viewModel.mergeGroups(["客服"], into: "工作")

        #expect(store.phrase(id: a.id)?.group == "工作")
        #expect(store.groups == ["工作"])
        #expect(viewModel.filter == .group("工作"))
    }

    @Test func batchSelectAllFavoriteAndMove() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        store.addNew(title: "c", group: "其他")
        viewModel.filter = .ungrouped
        viewModel.isBatchMode = true

        viewModel.selectAllVisible()
        #expect(viewModel.batchSelection == [a.id, b.id])

        viewModel.batchSetFavorite(true)
        #expect(store.phrase(id: a.id)?.isFavorite == true)
        #expect(store.phrase(id: b.id)?.isFavorite == true)

        viewModel.batchMove(toGroup: "工作")
        #expect(store.phrase(id: a.id)?.group == "工作")
        #expect(viewModel.batchSelection.isEmpty)
    }

    @Test func batchActionsNeverReachHiddenFavorites() throws {
        let (model, store) = try makeViewModel()
        let hidden = store.addNew(title: "A")
        let visible = store.addNew(title: "B")
        store.setFavorite(ids: [hidden.id, visible.id], isFavorite: true)
        model.switchFilter(.favorites)
        model.isBatchMode = true
        model.selectAllVisible()
        model.toggleFavorite(hidden.id)
        model.batchDelete()
        #expect(store.phrases.map(\.id) == [hidden.id])
    }

    @Test func batchConfirmationRejectsChangedSelection() throws {
        let (model, store) = try makeViewModel()
        let a = store.addNew(title: "A")
        let b = store.addNew(title: "B")
        model.isBatchMode = true
        model.toggleBatchSelection(a.id)
        let confirmed = model.visibleBatchSelection
        model.selectAllVisible()
        model.batchDelete(confirmedIDs: confirmed)
        #expect(store.phrases.map(\.id) == [a.id, b.id])
        #expect(model.statusIsError)
    }

    @Test func batchDeleteRemovesSelectionAndExitsMode() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")
        viewModel.isBatchMode = true
        viewModel.toggleBatchSelection(a.id)
        viewModel.toggleBatchSelection(b.id)

        viewModel.batchDelete()

        #expect(store.phrases.map(\.id) == [c.id])
        #expect(viewModel.batchSelection.isEmpty)
        #expect(!viewModel.isBatchMode)
    }

    @Test func singleDeleteDropsTheRowFromBatchSelection() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        viewModel.isBatchMode = true
        viewModel.toggleBatchSelection(a.id)
        viewModel.toggleBatchSelection(b.id)

        viewModel.delete(id: a.id)

        #expect(viewModel.batchSelection == [b.id])

        viewModel.batchSetFavorite(true)
        #expect(store.phrase(id: b.id)?.isFavorite == true)
        #expect(viewModel.statusMessage == "已收藏 1 条")
    }

    @Test func emptyStateCopyNamesTheActiveFilter() throws {
        let (viewModel, _) = try makeViewModel()
        #expect(viewModel.emptyListTitle == "还没有短语")
        #expect(viewModel.emptyListIcon == "tray")

        viewModel.filter = .favorites
        #expect(viewModel.emptyListTitle == "还没有收藏")
        #expect(viewModel.emptyListIcon == "star")

        viewModel.filter = .group("工作")
        #expect(viewModel.emptyListTitle == "「工作」为空")
        #expect(viewModel.emptyListIcon == "folder")

        viewModel.filter = .group("未分组")
        #expect(viewModel.emptyListTitle == "「未分组（分组）」为空")
        viewModel.filter = .group("\u{FFFC}")
        #expect(viewModel.emptyListTitle == "「附件」为空")
        #expect(!viewModel.emptyListHint.contains("\u{FFFC}"))

        viewModel.searchText = "x"
        #expect(viewModel.emptyListTitle == "没有匹配结果")
        #expect(viewModel.emptyListIcon == "magnifyingglass")
    }

    @Test func deletionFeedbackBoundsImportedTitlesWithoutChangingTheRestoredPhrase() throws {
        let (model, store) = try makeViewModel()
        let title = "订单\n编号\u{FFFC}" + String(repeating: "零", count: 500)
        let phrase = store.addNew(title: title, content: "已收到")
        model.delete(id: phrase.id)
        #expect(model.undoDeleteTitle.hasPrefix("订单 编号零"))
        #expect(model.undoDeleteTitle.count <= 41)
        #expect(model.statusMessage == "已删除「\(model.undoDeleteTitle)」")
        model.undoDelete()
        #expect(store.phrase(id: phrase.id)?.title == title)
    }

    @Test func whitespaceOnlySearchKeepsTheEmptyStateUntouched() throws {
        let (viewModel, _) = try makeViewModel()
        viewModel.searchText = "  \n "
        #expect(!viewModel.isSearching)
        #expect(viewModel.emptyListTitle == "还没有短语")
        #expect(viewModel.emptyListIcon == "tray")
        #expect(viewModel.emptyListHint == "新建一条常用回复，之后可在这里管理")
        #expect(viewModel.canCreateFromEmptyState)
        #expect(viewModel.canReorder)

        viewModel.searchText = " 找不到 "
        #expect(viewModel.isSearching)
        #expect(viewModel.emptyListTitle == "没有匹配结果")
        #expect(!viewModel.canCreateFromEmptyState)
        #expect(!viewModel.canReorder)
    }

    @Test func leavingBatchModeClearsSelection() throws {
        let (viewModel, store) = try makeViewModel()
        let phrase = store.addNew(title: "a")
        viewModel.isBatchMode = true
        viewModel.toggleBatchSelection(phrase.id)

        viewModel.isBatchMode = false

        #expect(viewModel.batchSelection.isEmpty)
    }

    @Test func createPhraseFromOutsideSelectsAndEditsIt() throws {
        let (viewModel, store) = try makeViewModel()
        let id = try #require(viewModel.createPhrase(content: "来自剪贴板"))

        #expect(store.phrase(id: id)?.content == "来自剪贴板")
        #expect(viewModel.selectedId == id)
        #expect(viewModel.editing?.id == id)
    }

    @Test func readRejectsChangedClipboard() async throws {
        let (model, store) = try makeViewModel()
        let board = pasteboards.make()

        board.setString("旧正文", forType: .string)
        let result = await model.createPhraseFromPasteboard(board) { board in
            let original = board.string(forType: .string)
            board.clearContents()
            board.setString("新正文", forType: .string)
            return original
        }
        #expect(result == nil)
        #expect(model.statusIsError)
        #expect(store.phrases.isEmpty)
        #expect(board.string(forType: .string) == "新正文")
    }

    @Test func clipboardCreationRejectsReentryUntilEncodingFinishes() async throws {
        let (model, store) = try makeViewModel()
        let board = pasteboards.make()

        let png = try #require(ScreenshotService.pngData(from: TestSupport.makeImage()))
        #expect(board.setData(png, forType: .png))
        let first = await model.createPhraseFromPasteboard(
            board,
            encodeImage: { data in
                let duplicate = await model.createPhraseFromPasteboard(board)
                #expect(duplicate == nil)
                #expect(store.phrases.isEmpty)
                return data
            })
        #expect(first != nil)
        #expect(store.phrases.count == 1)
        board.clearContents()
        #expect(await model.createPhraseFromPasteboard(board) == nil)
        board.setString("下次主动新建", forType: .string)
        #expect(await model.createPhraseFromPasteboard(board) != nil)
        #expect(store.phrases.count == 2)
    }

    @Test func clipboardCreationPublishesOnMainAndKeepsInitialGroup() async throws {
        let (vm, store) = try makeViewModel()
        store.addNew(content: "A", group: "原组")
        store.addNew(content: "B", group: "其他组")
        vm.switchFilter(.group("原组"))
        let board = pasteboards.make()

        board.setString("新内容", forType: .string)
        let subscription = vm.$statusMessage.dropFirst().sink { _ in
            #expect(Thread.isMainThread)
        }
        defer { subscription.cancel() }
        let id = await vm.createPhraseFromPasteboard(board) { board in
            if Thread.isMainThread { vm.switchFilter(.group("其他组")) }
            return board.string(forType: .string)
        }
        let created = try #require(id)
        #expect(store.phrase(id: created)?.group == "原组")
    }

    @Test(arguments: [false, true])
    func emptyPasteboardPayloadsAreAbsent(withText: Bool) async throws {
        let board = pasteboards.make()
        let item = NSPasteboardItem()
        item.setData(Data(), forType: .rtf)
        item.setData(Data(), forType: .png)
        if withText { item.setString("{clipboard}", forType: .string) }
        board.clearContents()
        try #require(board.writeObjects([item]))
        try #require(board.data(forType: .rtf)?.isEmpty == true)
        let (vm, store) = try makeViewModel()
        let id = await vm.createPhraseFromPasteboard(board)
        #expect((id != nil) == withText)
        #expect(store.phrases.count == (withText ? 1 : 0))
        #expect(vm.statusMessage == (withText ? "已从剪贴板新建短语" : ""))
        if withText {
            #expect(store.phrases.first?.hasAttachments == false)
            #expect(store.phrases.first?.content == "{clipboard}")
        }
        #expect(ManagerViewModel.acceptedImageAttachment(Data()) == nil)
        #expect(ManagerViewModel.acceptedRTFAttachment(Data()) == nil)
    }

    @Test func createPhraseFromPasteboardKeepsRichText() async throws {
        let pasteboard = pasteboards.make()
        let item = NSPasteboardItem()
        item.setString("格式文本", forType: .string)
        let rtf = Data("rtf-payload".utf8)
        item.setData(rtf, forType: .rtf)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let (viewModel, store) = try makeViewModel()
        let id = try #require(await viewModel.createPhraseFromPasteboard(pasteboard))

        #expect(store.phrase(id: id)?.content == "格式文本")
        #expect(store.phrase(id: id)?.rtfData == rtf)
        #expect(viewModel.selectedId == id)
    }

    @Test func createPhraseFromPasteboardPublishesOnce() async throws {
        let pasteboard = pasteboards.make()
        let item = NSPasteboardItem()
        item.setString("一次写入", forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let (viewModel, store) = try makeViewModel()
        var emissions = 0
        let cancellable = store.$phrases.dropFirst().sink { _ in emissions += 1 }

        _ = await viewModel.createPhraseFromPasteboard(pasteboard)

        #expect(emissions == 1)
        withExtendedLifetime(cancellable) {}
    }

    @Test func imageAttachmentIsCappedAtBoundary() {
        let limit = ManagerViewModel.maxImageAttachmentBytes
        #expect(ManagerViewModel.acceptedImageAttachment(Data(count: limit))?.count == limit)
        #expect(ManagerViewModel.acceptedImageAttachment(Data(count: limit + 1)) == nil)
        #expect(ManagerViewModel.acceptedImageAttachment(nil) == nil)
    }

    @Test func invalidClipboardImageFallsBackToPNGOrReportsConversionFailure() async throws {
        let (vm, store) = try makeViewModel()
        let board = pasteboards.make()

        let item = NSPasteboardItem()
        item.setData(Data([0, 1, 2]), forType: .tiff)
        item.setData(try #require(ScreenshotService.pngData(from: TestSupport.makeImage())), forType: .png)
        #expect(board.writeObjects([item]))
        let created = try #require(await vm.createPhraseFromPasteboard(board))
        let image = try #require(store.phrase(id: created)?.imageData)
        #expect(NSBitmapImageRep(data: image)?.pixelsWide == 64)
        #expect(!vm.statusIsError)
    }

    @Test(arguments: [true, false])
    func invalidClipboardImageIsNotReportedAsOversized(withText: Bool) async throws {
        let (vm, store) = try makeViewModel()
        let board = pasteboards.make()

        let item = NSPasteboardItem()
        item.setData(Data([0, 1, 2]), forType: .tiff)
        if withText { item.setString("保留", forType: .string) }
        #expect(board.writeObjects([item]))
        let id = await vm.createPhraseFromPasteboard(board)
        #expect((id != nil) == withText)
        #expect(vm.statusMessage.contains("无法转换"))
        #expect(!vm.statusMessage.contains("超过"))
        #expect(vm.statusIsError == !withText)
        if withText { #expect(store.phrases.first?.content == "保留") }
    }

    @Test func oversizedClipboardTIFFIsRejectedBeforeDecoding() async throws {
        let pasteboard = pasteboards.make()
        let item = NSPasteboardItem()
        // Above the decode guard, which is looser than the stored PNG cap.
        item.setData(
            Data(count: ManagerViewModel.maxClipboardImageBytes + 1), forType: .tiff)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let (viewModel, store) = try makeViewModel()

        #expect(await viewModel.createPhraseFromPasteboard(pasteboard) == nil)
        #expect(store.phrases.isEmpty)
        #expect(viewModel.statusMessage.contains("图片超过 192 MB"))
        // The view must not replace this specific failure with "nothing to save".
        #expect(viewModel.statusIsError)

        let empty = pasteboards.make()
        empty.clearContents()
        #expect(await viewModel.createPhraseFromPasteboard(empty) == nil)
        #expect(!viewModel.statusIsError, "an empty clipboard leaves the fallback to the view")
    }

    @Test func compressedClipboardImageRespectsPixelBudget() async throws {
        let data = try #require(ScreenshotService.pngData(from: TestSupport.makeImage(width: 80, height: 40)))
        #expect(await ManagerViewModel.pngAttachment(fromImageData: data, maxPixels: 3199) == nil)
        #expect(await ManagerViewModel.pngAttachment(fromImageData: data, maxPixels: 3200) != nil)
    }

    @Test func imageAttachmentIsStoredAsPNG() async throws {
        let pasteboard = pasteboards.make()
        let source = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: source)
        NSColor.systemRed.setFill()
        NSRect(x: 0, y: 0, width: 2, height: 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        let tiff = try #require(source.tiffRepresentation)

        let item = NSPasteboardItem()
        item.setData(tiff, forType: .tiff)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let (viewModel, store) = try makeViewModel()
        let id = try #require(await viewModel.createPhraseFromPasteboard(pasteboard))
        let stored = try #require(store.phrase(id: id)?.imageData)

        #expect(stored.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(viewModel.statusMessage == "已从剪贴板新建图片短语")
    }

    @Test func richTextOnlyPasteboardKeepsReadablePlainFallback() async throws {
        let pasteboard = pasteboards.make()
        let rtf = Data(
            #"{\rtf1\ansi\ansicpg1252 {\fonttbl\f0\fswiss Helvetica;}\f0\fs24 Rich text}"#.utf8)
        let item = NSPasteboardItem()
        item.setData(rtf, forType: .rtf)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let (viewModel, store) = try makeViewModel()
        let id = try #require(await viewModel.createPhraseFromPasteboard(pasteboard))

        #expect(store.phrase(id: id)?.content == "Rich text")
        #expect(store.phrase(id: id)?.rtfData == rtf)
    }

    @Test func oversizedRTFWithPNGFallbackReportsSavedImage() async throws {
        let (vm, store) = try makeViewModel()
        let board = pasteboards.make()

        let item = NSPasteboardItem()
        item.setData(Data([0, 1, 2]), forType: .tiff)
        item.setData(try #require(ScreenshotService.pngData(from: TestSupport.makeImage())), forType: .png)
        item.setData(Data(count: ManagerViewModel.maxRTFAttachmentBytes + 1), forType: .rtf)
        #expect(board.writeObjects([item]))
        let id = try #require(await vm.createPhraseFromPasteboard(board))
        let phrase = try #require(store.phrase(id: id))
        #expect(phrase.content.isEmpty)
        #expect(phrase.rtfData == nil)
        #expect(phrase.imageData != nil)
        #expect(vm.statusMessage.contains("富文本超过"))
        #expect(vm.statusMessage.contains("已保留图片"))
        #expect(!vm.statusMessage.contains("纯文本"))
    }

    @Test func oversizedRTFIsDroppedButPlainTextSurvives() async throws {
        let pasteboard = pasteboards.make()
        let item = NSPasteboardItem()
        item.setString("纯文本仍在", forType: .string)
        item.setData(
            Data(count: ManagerViewModel.maxRTFAttachmentBytes + 1), forType: .rtf)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let (viewModel, store) = try makeViewModel()
        let id = try #require(await viewModel.createPhraseFromPasteboard(pasteboard))

        #expect(store.phrase(id: id)?.content == "纯文本仍在")
        #expect(store.phrase(id: id)?.rtfData == nil)
        #expect(viewModel.statusMessage.contains("富文本超过"))
    }

    @Test func rtfAttachmentIsCappedAtBoundary() {
        let limit = ManagerViewModel.maxRTFAttachmentBytes
        #expect(ManagerViewModel.acceptedRTFAttachment(Data(count: limit))?.count == limit)
        #expect(ManagerViewModel.acceptedRTFAttachment(Data(count: limit + 1)) == nil)
        #expect(ManagerViewModel.acceptedRTFAttachment(nil) == nil)
    }

    @Test func editingContentDropsStoredAttachments() async throws {
        let pasteboard = pasteboards.make()
        let item = NSPasteboardItem()
        item.setString("格式文本", forType: .string)
        item.setData(Data("rtf".utf8), forType: .rtf)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let (viewModel, store) = try makeViewModel()
        let id = try #require(await viewModel.createPhraseFromPasteboard(pasteboard))

        viewModel.contentBinding.wrappedValue = "改过的纯文本"

        #expect(store.phrase(id: id)?.content == "改过的纯文本")
        #expect(store.phrase(id: id)?.rtfData == nil)
        #expect(viewModel.editing?.rtfData == nil)
        #expect(viewModel.editing?.hasAttachments == false)
    }

    @Test func createPhraseFromPasteboardRejectsEmptyClipboard() async throws {
        let pasteboard = pasteboards.make()
        pasteboard.clearContents()
        let (viewModel, store) = try makeViewModel()

        #expect(await viewModel.createPhraseFromPasteboard(pasteboard) == nil)
        #expect(store.phrases.isEmpty)
    }

    @Test func exportSizeLimitProtectsExistingFileAndAllowsExactBoundary() async throws {
        let (vm, store) = try makeViewModel()
        let url = store.fileURL.deletingLastPathComponent().appendingPathComponent("export.json")
        let original = Data("已有的备份".utf8)
        try original.write(to: url)
        let item = Phrase(content: "中文", rtfData: Data(count: 39), imageData: Data(count: 60))
        let size = try PhraseStore.encodeJSON([item], preservingArrayOrder: true).count
        for limit in [110, size - 1] {
            #expect(await vm.exportFile(to: url, phrases: [item], maxBytes: limit) == false)
            #expect(vm.statusMessage.contains("拆分"))
            #expect(try Data(contentsOf: url) == original)
            #expect(!vm.isExporting)
        }
        #expect(await vm.exportFile(to: url, phrases: [item], maxBytes: size))
        #expect(try Data(contentsOf: url).count == size)
        #expect(await vm.importFile(at: url))
        #expect(store.phrases.first?.imageData == item.imageData)
    }

    @Test func exportCannotOverwriteLibraryThroughAliasesOrDirectly() async throws {
        let (viewModel, store) = try makeViewModel()
        let first = store.addNew(title: "一")
        store.addNew(title: "二")
        await store.waitForPendingWrites()
        let file = store.fileURL
        let original = try Data(contentsOf: file)
        let root = file.deletingLastPathComponent()
        let link = root.appendingPathComponent("link.json")
        let alias = root.appendingPathComponent("alias.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try FileManager.default.linkItem(at: file, to: alias)
        for target in [link, alias, file] {
            #expect(await viewModel.exportFile(to: target, phrases: [first]) == false)
            #expect(viewModel.statusMessage.contains("短语库"))
            #expect(try Data(contentsOf: file) == original)
        }
        #expect(await viewModel.exportFile(to: file) == false)
        #expect(await viewModel.exportFile(to: root.appendingPathComponent("备份.json")))
    }

    @Test func exportCurrentFilterWritesOnlyVisiblePhrases() async throws {
        let (viewModel, store) = try makeViewModel()
        store.addNew(title: "工作", group: "工作")
        store.addNew(title: "生活", group: "生活")
        viewModel.filter = .group("工作")

        let url = try TestSupport.makeTempDirectory().appendingPathComponent("filtered.json")
        #expect(await viewModel.exportFile(to: url, phrases: viewModel.visiblePhrases))

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([Phrase].self, from: data)
        #expect(decoded.map(\.title) == ["工作"])
    }

    @Test func corruptStoreSurfacesDataWarning() throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("not json".utf8).write(to: url)
        let store = PhraseStore(fileURL: url)
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())

        #expect(viewModel.dataWarning != nil)
        viewModel.dismissDataWarning()
        #expect(viewModel.dataWarning == nil)
    }

    /// Startup uses an asynchronous store, so the corruption notice arrives after
    /// the view model exists. Capturing it once in `init` silently dropped it.
    @Test func asynchronousCorruptLoadSurfacesDataWarning() async throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("not json".utf8).write(to: url)
        let store = PhraseStore(fileURL: url, loadsAsynchronously: true)
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        #expect(viewModel.dataWarning == nil)

        await store.waitForLoad()

        #expect(viewModel.dataWarning?.contains("无法读取") == true)
    }

    @Test func successfulSaveClearsPreviousSaveError() throws {
        let dir = try TestSupport.makeTempDirectory()
        let url = dir.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: url)
        let store = PhraseStore(fileURL: url)
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }

        viewModel.newPhrase()
        #expect(viewModel.dataWarning != nil)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        #expect(store.save())
        #expect(viewModel.dataWarning == nil)
    }

    @Test func moveWithinFilterWritesBackToGlobalOrder() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a", group: "工作")
        let b = store.addNew(title: "b", group: "生活")
        let c = store.addNew(title: "c", group: "工作")

        viewModel.filter = .group("工作")
        #expect(viewModel.visiblePhrases.map(\.id) == [a.id, c.id])

        viewModel.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)

        #expect(viewModel.visiblePhrases.map(\.id) == [c.id, a.id])
        #expect(store.sortedPhrases().map(\.id) == [c.id, b.id, a.id])
    }

    @Test func searchDisablesManualReordering() throws {
        let (viewModel, store) = try makeViewModel()
        let a = store.addNew(title: "a", content: "zzz")
        let b = store.addNew(title: "b", content: "aaa")
        viewModel.searchText = "a"

        #expect(!viewModel.canReorder)
        let visibleBefore = viewModel.visiblePhrases.map(\.id)
        let storeBefore = store.sortedPhrases().map(\.id)

        viewModel.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)

        #expect(viewModel.visiblePhrases.map(\.id) == visibleBefore)
        #expect(store.sortedPhrases().map(\.id) == storeBefore)
        #expect(storeBefore == [a.id, b.id])
    }

    @Test func searchSupportsPinyin() throws {
        let (viewModel, store) = try makeViewModel()
        store.addNew(title: "问候", content: "您好，请问有什么可以帮您？")
        store.addNew(title: "邮箱", content: "hello@example.com")

        viewModel.searchText = "nihao"

        #expect(viewModel.visiblePhrases.count == 1)
        #expect(viewModel.visiblePhrases.first?.title == "问候")
    }

    @Test func selectSwitchesFilterAndSearch() throws {
        let (viewModel, store) = try makeViewModel()
        let work = store.addNew(title: "工作", content: "内容", group: "工作")
        viewModel.filter = .favorites
        viewModel.searchText = "zzz"

        viewModel.select(id: work.id)

        #expect(viewModel.filter == .all)
        #expect(viewModel.searchText.isEmpty)
        #expect(viewModel.selectedId == work.id)
        #expect(viewModel.editing?.id == work.id)
    }

    @Test func switchFilterSelectsFirstVisible() throws {
        let (viewModel, store) = try makeViewModel()
        let work = store.addNew(title: "工作", content: "内容", group: "工作")
        store.addNew(title: "生活", content: "内容", group: "生活")

        viewModel.switchFilter(.group("工作"))

        #expect(viewModel.selectedId == work.id)
        #expect(viewModel.editing?.id == work.id)
    }

    @Test func sidebarCountsCoverAllFiltersAndRefresh() throws {
        let (viewModel, store) = try makeViewModel()
        let work = store.addNew(title: "a", group: "工作")
        let loose = store.addNew(title: "b")
        store.toggleFavorite(id: work.id)

        #expect(viewModel.count(for: .all) == 2)
        #expect(viewModel.count(for: .favorites) == 1)
        #expect(viewModel.count(for: .ungrouped) == 1)
        #expect(viewModel.count(for: .group(" 工作 ")) == 1)
        #expect(viewModel.ungroupedCount == 1)

        store.delete(id: loose.id)
        #expect(viewModel.count(for: .all) == 1)
        #expect(viewModel.count(for: .ungrouped) == 0)
    }

    @Test func switchingFilterClearsBatchSelection() throws {
        let (viewModel, store) = try makeViewModel()
        let ungrouped = store.addNew(title: "a")
        let work = store.addNew(title: "b", group: "工作")
        viewModel.isBatchMode = true
        viewModel.batchSelection = [ungrouped.id, work.id]

        viewModel.switchFilter(.group("工作"))

        #expect(viewModel.batchSelection.isEmpty)
        #expect(viewModel.isBatchMode)
    }

    @Test func cachedVisiblePhrasesRefreshWhenStoreChanges() throws {
        let (viewModel, store) = try makeViewModel()
        let first = store.addNew(title: "A")
        #expect(viewModel.visiblePhrases.count == 1)  // fills the cache

        store.addNew(title: "B")
        #expect(viewModel.visiblePhrases.count == 2)

        store.delete(id: first.id)
        #expect(viewModel.visiblePhrases.map(\.title) == ["B"])

        viewModel.searchText = "zzz"
        #expect(viewModel.visiblePhrases.isEmpty)
        viewModel.searchText = ""
        #expect(viewModel.visiblePhrases.count == 1)
    }

    @Test func importsExcelAndSkipsDuplicates() async throws {
        let (viewModel, store) = try makeViewModel()
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("QuickReplyCoreTests/Fixtures/phrases.xlsx")

        #expect(await viewModel.importFile(at: fixture))
        #expect(store.phrases.count == 4)
        #expect(viewModel.statusMessage == "已导入 4 条短语，跳过 1 条重复，另跳过 1 行非短语数据")

        #expect(await viewModel.importFile(at: fixture))
        #expect(store.phrases.count == 4)
        #expect(viewModel.statusMessage == "没有新增短语（5 条已存在），另跳过 1 行非短语数据")
    }

    @Test func importRejectsOversizedFileBeforeReading() async throws {
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("oversized.xlsx")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ExcelImporter.maxFileSize + 1))
        try handle.close()

        let (viewModel, _) = try makeViewModel()

        #expect(await viewModel.importFile(at: url) == false)
        #expect(viewModel.statusMessage.contains("超过 20 MB"))
    }

    @Test func importRejectsUndecodableTextInsteadOfMojibake() async throws {
        let (viewModel, store) = try makeViewModel()
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("gbk.txt")
        try Data([0xC4, 0xE3, 0xBA, 0xC3]).write(to: url)  // GBK "你好"

        #expect(await viewModel.importFile(at: url) == false)
        #expect(store.phrases.isEmpty)
        #expect(viewModel.statusMessage.contains("编码"))
    }

    @Test func importAcceptsUTF16TextWithBOM() async throws {
        let (viewModel, store) = try makeViewModel()
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("utf16.txt")
        try "第一行\n第二行".write(to: url, atomically: true, encoding: .utf16)

        #expect(await viewModel.importFile(at: url))
        #expect(store.phrases.map(\.content) == ["第一行", "第二行"])
    }

    @Test func importRejectsLegacyXLS() async throws {
        let (viewModel, store) = try makeViewModel()
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("old.xls")
        try Data().write(to: url)

        #expect(await viewModel.importFile(at: url) == false)
        #expect(viewModel.statusMessage.contains("xls"))
        #expect(store.phrases.isEmpty)
    }

    @Test func exportFailureReportsMessage() async throws {
        let (viewModel, store) = try makeViewModel()
        store.addNew(title: "A")
        let url = try TestSupport.makeTempDirectory()
            .appendingPathComponent("missing/sub/out.json")

        #expect(await viewModel.exportFile(to: url) == false)
        #expect(viewModel.statusMessage.contains("导出失败"))
    }
}
