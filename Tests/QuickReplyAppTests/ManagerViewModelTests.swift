import Foundation
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct ManagerViewModelTests {
    private func makeViewModel() throws -> (ManagerViewModel, PhraseStore) {
        let store = try TestSupport.makeStore()
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        return (viewModel, store)
    }

    @Test func newPhraseCreatesSelectedDraft() throws {
        let (viewModel, store) = try makeViewModel()
        viewModel.newPhrase()
        #expect(store.phrases.count == 1)
        #expect(viewModel.editing != nil)
        #expect(viewModel.selectedId == viewModel.editing?.id)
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

    @Test func importAndExportFiles() throws {
        let (viewModel, store) = try makeViewModel()
        store.addNew(title: "一", content: "1")
        store.addNew(title: "二", content: "2")

        let directory = try TestSupport.makeTempDirectory()
        let jsonFile = directory.appendingPathComponent("export.json")
        #expect(viewModel.exportFile(to: jsonFile))
        #expect(FileManager.default.fileExists(atPath: jsonFile.path))

        let (secondViewModel, secondStore) = try makeViewModel()
        #expect(secondViewModel.importFile(at: jsonFile))
        #expect(secondStore.phrases.count == 2)

        let textFile = directory.appendingPathComponent("lines.txt")
        try "第一行\n第二行\n".write(to: textFile, atomically: true, encoding: .utf8)
        #expect(secondViewModel.importFile(at: textFile))
        #expect(secondStore.phrases.count == 4)
    }

    @Test func newPhraseInheritsGroupAndEnterSetting() throws {
        let store = try TestSupport.makeStore()
        let settings = TestSupport.makeSettings()
        settings.pressEnterByDefault = true
        let viewModel = ManagerViewModel(store: store, settings: settings)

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
        let original = store.addNew(title: "原标题", content: "内容", group: "工作")

        let copyId = try #require(viewModel.duplicate(id: original.id))

        #expect(store.phrases.count == 2)
        let copy = try #require(store.phrase(id: copyId))
        #expect(copy.title == "原标题 副本")
        #expect(copy.content == "内容")
        #expect(copy.group == "工作")
        #expect(viewModel.selectedId == copyId)
        #expect(viewModel.editing?.id == copyId)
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

    @Test func importsExcelAndSkipsDuplicates() throws {
        let (viewModel, store) = try makeViewModel()
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("QuickReplyCoreTests/Fixtures/phrases.xlsx")

        #expect(viewModel.importFile(at: fixture))
        #expect(store.phrases.count == 4)
        #expect(viewModel.statusMessage == "已导入 4 条短语，跳过 1 条重复")

        #expect(viewModel.importFile(at: fixture))
        #expect(store.phrases.count == 4)
        #expect(viewModel.statusMessage == "没有新增短语（5 条已存在）")
    }
}
