import Foundation
import QuickReplyCore
import Testing

struct PhraseStoreTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStore() throws -> PhraseStore {
        let url = try makeTempDirectory().appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: url)
        return PhraseStore(fileURL: url)
    }

    @Test func crudAndPersistenceRoundtrip() throws {
        let store = try makeStore()
        #expect(store.phrases.isEmpty)

        var phrase = Phrase(title: "测试", content: "内容", group: "工作")
        store.add(phrase)
        #expect(store.phrases.count == 1)

        phrase.title = "改名"
        store.update(phrase)
        store.toggleFavorite(id: phrase.id)

        let reloaded = PhraseStore(fileURL: store.fileURL)
        #expect(reloaded.phrases.first?.title == "改名")
        #expect(reloaded.phrases.first?.isFavorite == true)

        store.delete(id: phrase.id)
        #expect(store.phrases.isEmpty)
    }

    @Test func importUniqueSkipsDuplicates() throws {
        let store = try makeStore()
        store.addNew(title: "A", content: "one")

        let summary = store.importUnique([
            Phrase(title: "A", content: "one"),
            Phrase(title: "B", content: "two"),
            Phrase(title: "B", content: "two"),
            Phrase(title: "B", content: "two", group: "工作"),
        ])

        #expect(summary.added == 2)
        #expect(summary.skipped == 2)
        #expect(store.phrases.count == 3)
    }

    @Test func touchUpdatesUsage() throws {
        let store = try makeStore()
        let phrase = store.addNew(content: "x")
        store.touch(id: phrase.id)
        #expect(store.phrases.first?.useCount == 1)
        #expect(store.phrases.first?.lastUsedAt != nil)
    }

    @Test func groupsAreDerivedFromPhrases() throws {
        let store = try makeStore()
        store.addNew(title: "a", group: "工作")
        store.addNew(title: "b", group: "生活")
        store.addNew(title: "c", group: "工作")
        store.addNew(title: "d")
        #expect(store.groups == ["工作", "生活"])
    }

    @Test func moveReordersVisibleSubset() throws {
        let store = try makeStore()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")
        #expect(store.sortedPhrases().map(\.id) == [a.id, b.id, c.id])

        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3, within: store.sortedPhrases().map(\.id))
        #expect(store.sortedPhrases().map(\.id) == [b.id, c.id, a.id])

        store.move(fromOffsets: IndexSet(integer: 2), toOffset: 0, within: store.sortedPhrases().map(\.id))
        #expect(store.sortedPhrases().map(\.title) == ["a", "b", "c"])
    }

    @Test func importExportRoundtrip() throws {
        let store = try makeStore()
        store.addNew(title: "一", content: "1")
        store.addNew(title: "二", content: "2")
        let data = try store.exportJSON()

        let other = try makeStore()
        let added = try other.importJSON(data)
        #expect(added == 2)
        #expect(other.phrases.map(\.title).sorted() == ["一", "二"])

        let addedLines = other.importLines("第一行\n\n  第二行  \n")
        #expect(addedLines == 2)
        #expect(other.phrases.count == 4)
    }

    @Test func invalidJSONImportThrows() throws {
        let store = try makeStore()
        #expect(throws: (any Error).self) {
            try store.importJSON(Data("not json".utf8))
        }
    }

    @Test func missingFileSeedsSamples() throws {
        let url = try makeTempDirectory().appendingPathComponent("phrases.json")
        let store = PhraseStore(fileURL: url)
        #expect(store.phrases.count == 3)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func corruptFileIsBackedUpAndReseeded() throws {
        let url = try makeTempDirectory().appendingPathComponent("phrases.json")
        try Data("definitely not json {".utf8).write(to: url)

        let store = PhraseStore(fileURL: url)
        #expect(store.phrases.count == 3)
        #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))
    }
}
