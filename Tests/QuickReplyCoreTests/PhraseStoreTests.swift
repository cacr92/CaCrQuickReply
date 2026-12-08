import XCTest
import QuickReplyCore

final class PhraseStoreTests: XCTestCase {
    private func makeStore() throws -> PhraseStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickReplyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: url)
        return PhraseStore(fileURL: url)
    }

    func testCRUDAndPersistenceRoundtrip() throws {
        let store = try makeStore()
        XCTAssertTrue(store.phrases.isEmpty)

        var phrase = Phrase(title: "测试", content: "内容", group: "工作")
        store.add(phrase)
        XCTAssertEqual(store.phrases.count, 1)

        phrase.title = "改名"
        store.update(phrase)
        store.toggleFavorite(id: phrase.id)

        let reloaded = PhraseStore(fileURL: store.fileURL)
        XCTAssertEqual(reloaded.phrases.count, 1)
        XCTAssertEqual(reloaded.phrases.first?.title, "改名")
        XCTAssertEqual(reloaded.phrases.first?.isFavorite, true)

        store.delete(id: phrase.id)
        XCTAssertTrue(store.phrases.isEmpty)
    }

    func testTouchUpdatesUsage() throws {
        let store = try makeStore()
        let phrase = store.addNew(content: "x")
        store.touch(id: phrase.id)
        XCTAssertEqual(store.phrases.first?.useCount, 1)
        XCTAssertNotNil(store.phrases.first?.lastUsedAt)
    }

    func testGroups() throws {
        let store = try makeStore()
        _ = store.addNew(title: "a", group: "工作")
        _ = store.addNew(title: "b", group: "生活")
        _ = store.addNew(title: "c", group: "工作")
        _ = store.addNew(title: "d")
        XCTAssertEqual(store.groups, ["工作", "生活"])
    }

    func testMoveReordersVisibleSubset() throws {
        let store = try makeStore()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")
        let ids = store.sortedPhrases().map(\.id)
        XCTAssertEqual(ids, [a.id, b.id, c.id])

        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3, within: ids)
        XCTAssertEqual(store.sortedPhrases().map(\.id), [b.id, c.id, a.id])

        store.move(fromOffsets: IndexSet(integer: 2), toOffset: 0, within: store.sortedPhrases().map(\.id))
        XCTAssertEqual(store.sortedPhrases().map(\.title), ["a", "b", "c"])
    }

    func testImportExport() throws {
        let store = try makeStore()
        _ = store.addNew(title: "一", content: "1")
        _ = store.addNew(title: "二", content: "2")
        let data = try store.exportJSON()

        let other = try makeStore()
        let added = try other.importJSON(data)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(other.phrases.map(\.title).sorted(), ["一", "二"])

        XCTAssertEqual(other.importLines("第一行\n\n  第二行  \n"), 2)
        XCTAssertEqual(other.phrases.count, 4)
    }
}
