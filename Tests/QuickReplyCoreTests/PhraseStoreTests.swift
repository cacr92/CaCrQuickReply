import Combine
import Foundation
import Testing

@testable import QuickReplyCore

struct PhraseStoreTests {
    @Test func cleanedGroupSuffixesAreReservedBeforeNumbering() {
        let suffix = "收藏（分组）\u{FFFC}"
        let numbered = "\u{FFFC}收藏（分组 2）"
        let groups = ["收藏", suffix, numbered, "收藏\u{FFFC}", "收藏（分组）\u{FFFC}\u{FFFC}"]
        let titles = groups.map { PhraseStore.groupTitle($0, among: groups) }
        #expect(titles[0] == "收藏（分组 3）")
        #expect(titles[1] == "收藏（分组）")
        #expect(titles[2] == "收藏（分组 2）")
        #expect(Set(titles).count == groups.count)
        #expect(Set(titles).isDisjoint(with: PhraseStore.reservedGroupNames))
        let literal = groups + ["收藏（分组）"]
        #expect(Set(literal.map { PhraseStore.groupTitle($0, among: literal) }).count == literal.count)
        #expect(PhraseStore.groupTitle("收藏（分组）", among: literal) == "收藏（分组）")
    }

    @Test func groupQueriesShareOneSnapshotUntilPhrasesChange() throws {
        let store = try TestSupport.makeStore()
        let row = store.addNew(content: "首条", group: " 工作 ")
        #expect(store.groups == ["工作"])
        #expect(store.cachedGroupSnapshot?.count(for: "工作") == 1)
        store.toggleFavorite(id: row.id)
        #expect(store.cachedGroupSnapshot == nil)
        _ = store.groups
        #expect(store.cachedGroupSnapshot?.favoriteCount == 1)
        store.setGroup(ids: [row.id], group: nil)
        #expect(store.groups.isEmpty)
        #expect(store.cachedGroupSnapshot?.ungroupedCount == 1)
        store.delete(id: row.id)
        #expect(store.cachedGroupSnapshot == nil)
    }

    @Test func usagePrecisionSurvivesTouchAndLegacyOrMalformedFractions() throws {
        let store = try TestSupport.makeStore()
        let phrase = store.addNew(content: "用量")
        store.touch(id: phrase.id)
        let used = try #require(store.phrase(id: phrase.id)?.lastUsedAt)
        store.flushPendingSave()
        let reloaded = PhraseStore(fileURL: store.fileURL)
        #expect(reloaded.phrase(id: phrase.id)?.lastUsedAt == used)
        for time in [-0.25, 1_700_000_000.125, 1_700_000_000.875] {
            var row = phrase
            row.lastUsedAt = Date(timeIntervalSince1970: time)
            let data = try PhraseStore.encodeJSON([row])
            #expect(try PhraseStore.decodeJSON(data).first?.lastUsedAt == row.lastUsedAt)
            let encoded = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            let stamp = try #require(encoded[0]["lastUsedAt"] as? String)
            #expect(!stamp.contains("."))
            for invalid in [nil, -0.1, 1, 2] as [Double?] {
                var fields = encoded[0]
                fields["lastUsedAtFraction"] = invalid
                let legacy = try PhraseStore.decodeJSON(JSONSerialization.data(withJSONObject: [fields]))
                #expect(legacy.first?.lastUsedAt == Date(timeIntervalSince1970: floor(time)))
            }
        }
    }

    @Test func crudAndPersistenceRoundtrip() throws {
        let store = try TestSupport.makeStore()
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

    @Test func bulkMutationsPublishOnce() throws {
        let store = try TestSupport.makeStore()
        let ids = (0..<20).map { _ in store.addNew(title: "t", content: "c").id }
        var emissions = 0
        let cancellable = store.$phrases.dropFirst().sink { _ in emissions += 1 }

        store.setFavorite(ids: Set(ids), isFavorite: true)
        #expect(emissions == 1)

        emissions = 0
        store.setGroup(ids: Set(ids), group: "工作")
        #expect(emissions == 1)

        emissions = 0
        store.renameGroup("工作", to: "售后")
        #expect(emissions == 1)

        emissions = 0
        store.mergeGroups(["售后"], into: "客服")
        #expect(emissions == 1)

        emissions = 0
        store.move(
            fromOffsets: IndexSet(integer: 0),
            toOffset: ids.count,
            within: store.phrases.map(\.id))
        #expect(emissions == 1)

        withExtendedLifetime(cancellable) {}
    }

    @Test func deferredDraftUpdateWritesOnlyWhenFlushed() throws {
        let store = try TestSupport.makeStore()
        var phrase = store.addNew(title: "a", content: "old")
        phrase.content = "new"

        store.update(phrase, persist: false)
        // The in-memory edit is visible but the file still holds the old value.
        #expect(store.phrase(id: phrase.id)?.content == "new")
        #expect(PhraseStore(fileURL: store.fileURL).phrases.first?.content == "old")

        store.flushPendingSave()
        #expect(PhraseStore(fileURL: store.fileURL).phrases.first?.content == "new")
    }

    @Test func importUniqueSkipsDuplicates() throws {
        let store = try TestSupport.makeStore()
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

    /// The dedup key must keep fields apart even when their text contains the
    /// separator a joined key would use (U+001F appears in pasted text).
    @Test func importUniqueKeepsFieldsContainingTheUnitSeparatorApart() throws {
        let store = try TestSupport.makeStore()
        let separator = "\u{1F}"

        let summary = store.importUnique([
            Phrase(title: "a\(separator)b", content: "c"),
            Phrase(title: "a", content: "b\(separator)c"),
            Phrase(title: "a\(separator)b", content: "c"),
        ])

        #expect(summary.added == 2)
        #expect(summary.skipped == 1)
        #expect(store.phrases.count == 2)
    }

    @Test func touchUpdatesUsage() throws {
        let store = try TestSupport.makeStore()
        let phrase = store.addNew(content: "x")
        store.touch(id: phrase.id)
        #expect(store.phrases.first?.useCount == 1)
        #expect(store.phrases.first?.lastUsedAt != nil)
    }

    @Test func touchDoesNotOverflowAnImportedMaxCount() throws {
        let source = try TestSupport.makeStore()
        source.addNew(content: "x")
        var phrase = try #require(source.phrases.first)
        phrase.useCount = Int.max
        source.update(phrase)
        let data = try source.exportJSON()

        let store = try TestSupport.makeStore()
        try store.importJSON(data)
        let imported = try #require(store.phrases.first)
        store.touch(id: imported.id)

        #expect(store.phrases.first?.useCount == Int.max)
    }

    @Test func touchDefersPersistenceUntilFlushed() throws {
        let store = try TestSupport.makeStore()
        let phrase = store.addNew(content: "x")
        store.touch(id: phrase.id)

        // The paste path updates memory immediately and writes on the debounce.
        #expect(PhraseStore(fileURL: store.fileURL).phrases.first?.useCount == 0)
        store.flushPendingSave()
        let reloaded = try #require(PhraseStore(fileURL: store.fileURL).phrases.first)
        #expect(reloaded.useCount == 1)
        #expect(reloaded.lastUsedAt != nil)
    }

    @Test func addRenumbersAnImportedMaxSortOrderInsteadOfOverflowing() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "a")
        var existing = try #require(store.phrases.first)
        existing.sortOrder = Int.max
        store.update(existing)

        let added = store.addNew(title: "b")

        #expect(store.sortedPhrases().last?.id == added.id)
        #expect(Set(store.phrases.map(\.sortOrder)).count == 2)
    }

    @Test func importRenumbersAnImportedMaxSortOrderInsteadOfOverflowing() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "base")
        var existing = try #require(store.phrases.first)
        existing.sortOrder = Int.max
        store.update(existing)

        let source = try TestSupport.makeStore()
        source.addNew(title: "imported")

        let added = try store.importJSON(source.exportJSON())

        #expect(added == 1)
        #expect(store.sortedPhrases().last?.title == "imported")
        #expect(Set(store.phrases.map(\.sortOrder)).count == 2)
    }

    /// One increment away from `Int.max` is not enough headroom for a whole
    /// import, so the store must renumber before the loop, not just at the cap.
    @Test func importJSONNearMaxSortOrderDoesNotOverflow() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "base")
        var existing = try #require(store.phrases.first)
        existing.sortOrder = Int.max - 1
        store.update(existing)

        let source = try TestSupport.makeStore()
        source.addNew(title: "one")
        source.addNew(title: "two")

        let added = try store.importJSON(source.exportJSON())

        #expect(added == 2)
        #expect(store.sortedPhrases().map(\.title) == ["base", "one", "two"])
        #expect(Set(store.phrases.map(\.sortOrder)).count == 3)
    }

    @Test func importLinesNearMaxSortOrderDoesNotOverflow() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "base")
        var existing = try #require(store.phrases.first)
        existing.sortOrder = Int.max - 1
        store.update(existing)

        let summary = store.importLines("line one\nline two")

        #expect(summary.added == 2)
        #expect(Set(store.phrases.map(\.sortOrder)).count == 3)
    }

    @Test func linePreparationDeduplicatesBeforeApplyingToTheCurrentStore() throws {
        let store = try TestSupport.makeStore()
        let lines = PhraseStore.PreparedLines(
            String(repeating: " 重复 \r\n", count: 2000) + "\n第二行\u{0B}第三行\u{2028}  \r重复")
        #expect(lines.phrases.map(\.content) == ["重复", "第二行", "第三行"])
        #expect(lines.repetitions == 2000)
        store.addNew(content: "第二行")
        let summary = store.importLines(lines)
        #expect(summary == ImportSummary(added: 2, skipped: 2001))
        #expect(store.phrases.map(\.content) == ["第二行", "重复", "第三行"])
    }

    @Test func importLinesSkipsExistingAndRepeatedRows() throws {
        let store = try TestSupport.makeStore()

        let first = store.importLines("第一行\n第一行\n  第二行  \n")
        #expect(first.added == 2)
        #expect(first.skipped == 1)

        let second = store.importLines("第一行\n第二行\n第三行")
        #expect(second.added == 1)
        #expect(second.skipped == 2)
        #expect(store.phrases.count == 3)
    }

    @Test func importUniqueNearMaxSortOrderDoesNotOverflow() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "base")
        var existing = try #require(store.phrases.first)
        existing.sortOrder = Int.max - 1
        store.update(existing)

        let summary = store.importUnique([
            Phrase(title: "one", content: "one"),
            Phrase(title: "two", content: "two"),
        ])

        #expect(summary.added == 2)
        #expect(Set(store.phrases.map(\.sortOrder)).count == 3)
    }

    @Test func groupsAreDerivedFromPhrases() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "a", group: "工作")
        store.addNew(title: "b", group: "生活")
        store.addNew(title: "c", group: "工作")
        store.addNew(title: "d")
        #expect(store.groups == ["工作", "生活"])
    }

    @Test func emptyGroupsAreNotInvented() throws {
        let store = try TestSupport.makeStore()
        #expect(store.groups.isEmpty)

        let phrase = store.addNew(title: "a", group: "常用")
        store.deleteGroup("常用")
        #expect(store.groups.isEmpty)
        #expect(store.phrase(id: phrase.id)?.group == nil)
    }

    @Test func moveReordersVisibleSubset() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")
        #expect(store.sortedPhrases().map(\.id) == [a.id, b.id, c.id])

        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 3, within: store.sortedPhrases().map(\.id))
        #expect(store.sortedPhrases().map(\.id) == [b.id, c.id, a.id])

        store.move(fromOffsets: IndexSet(integer: 2), toOffset: 0, within: store.sortedPhrases().map(\.id))
        #expect(store.sortedPhrases().map(\.title) == ["a", "b", "c"])
    }

    @Test func staleMoveOffsetsAreIgnoredInsteadOfTrapping() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")

        // Only the in-range offset takes part; 5 and 99 come from a list that
        // shrank while a drag was in flight.
        store.move(fromOffsets: IndexSet([0, 5, 99]), toOffset: 2, within: [a.id, b.id, c.id])
        #expect(store.sortedPhrases().map(\.id) == [b.id, a.id, c.id])

        let order = store.sortedPhrases().map(\.id)
        store.move(fromOffsets: IndexSet([7, 42]), toOffset: 0, within: order)
        #expect(store.sortedPhrases().map(\.id) == order)
    }

    @Test func restoringReorderedSnapshotKeepsManualOrderAndExplicitSubsetOrder() throws {
        let source = try TestSupport.makeStore()
        for title in ["A", "B", "C"] { source.addNew(title: title) }
        source.move(fromOffsets: IndexSet(integer: 2), toOffset: 0, within: source.sortedPhrases().map(\.id))
        let restored = try TestSupport.makeStore()
        restored.addNew(title: "先前")
        let snapshot = try Data(contentsOf: source.fileURL)
        #expect(try restored.importJSON(snapshot) == 3)
        #expect(restored.sortedPhrases().map(\.title) == ["先前", "C", "A", "B"])
        #expect(try restored.importJSON(snapshot) == 0)

        let subset = Array(source.sortedPhrases().reversed())
        let other = try TestSupport.makeStore()
        #expect(try other.importJSON(source.exportJSON(subset)) == 3)
        #expect(other.sortedPhrases().map(\.title) == ["B", "A", "C"])
    }

    @Test func importExportRoundtrip() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "一", content: "1")
        store.addNew(title: "二", content: "2")
        let data = try store.exportJSON()

        let other = try TestSupport.makeStore()
        let added = try other.importJSON(data)
        #expect(added == 2)
        #expect(other.phrases.map(\.title).sorted() == ["一", "二"])

        let addedLines = other.importLines("第一行\n\n  第二行  \n")
        #expect(addedLines.added == 2)
        #expect(other.phrases.count == 4)
    }

    @Test func bulkImportsPublishTheListOnce() throws {
        let source = try TestSupport.makeStore()
        source.addNew(title: "一", content: "1")
        source.addNew(title: "二", content: "2")
        source.addNew(title: "三", content: "3")
        let json = try source.exportJSON()

        let store = try TestSupport.makeStore()
        var emissions = 0
        let cancellable = store.$phrases.dropFirst().sink { _ in emissions += 1 }

        #expect(try store.importJSON(json) == 3)
        #expect(emissions == 1)

        #expect(store.importLines("a\nb\nc").added == 3)
        #expect(emissions == 2)

        #expect(store.importUnique([Phrase(title: "四", content: "4")]).added == 1)
        #expect(emissions == 3)
        withExtendedLifetime(cancellable) {}
    }

    @Test func invalidJSONImportThrows() throws {
        let store = try TestSupport.makeStore()
        #expect(throws: (any Error).self) {
            try store.importJSON(Data("not json".utf8))
        }
    }

    @Test func missingFileSeedsSamples() throws {
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("phrases.json")
        let store = PhraseStore(fileURL: url)
        #expect(store.phrases.count == 3)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func corruptFileIsBackedUpAndReseeded() throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try Data("definitely not json {".utf8).write(to: url)

        let store = PhraseStore(fileURL: url)
        #expect(store.phrases.count == 3)
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("phrases.json.corrupt-") }
        #expect(backups.count == 1)
        #expect(store.recoveryNotice?.contains("phrases.json.corrupt-") == true)
    }

    @Test func corruptBackupNamesDoNotCollide() throws {
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        let now = Date(timeIntervalSince1970: 0)
        let first = PhraseStore.corruptBackupURL(for: url, now: now)
        try Data().write(to: first)
        let second = PhraseStore.corruptBackupURL(for: url, now: now)

        #expect(first.lastPathComponent.hasPrefix("phrases.json.corrupt-"))
        #expect(second != first)
    }

    @Test func failedRecoveryKeepsEarlierCorruptBackup() throws {
        let directory = try TestSupport.makeTempDirectory()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let url = directory.appendingPathComponent("phrases.json")
        let original = Data("definitely not json {".utf8)
        try original.write(to: url)
        let previousBackup = directory.appendingPathComponent("phrases.json.corrupt")
        let previousData = Data("previous incident".utf8)
        try previousData.write(to: previousBackup)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: directory.path)

        let store = PhraseStore(fileURL: url)

        // The failed move must not take the earlier incident's only backup
        // with it, and the unreadable source must stay untouched.
        #expect(store.isReadOnly)
        #expect(try Data(contentsOf: previousBackup) == previousData)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func protectedStoreRejectsAddRestoreAndImportWithoutPublishingChanges() throws {
        let file = try TestSupport.makeTempDirectory().appendingPathComponent("phrases.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let store = PhraseStore(fileURL: file)
        try #require(store.isReadOnly)
        var updates = 0
        let observation = store.$phrases.dropFirst().sink { _ in updates += 1 }
        store.add(Phrase(content: "直接添加"))
        store.addNew(content: "新建")
        store.restore(Phrase(content: "撤销"))
        #expect(store.importParsed([Phrase(content: "导入")]) == 0)
        #expect(store.importLines("文本").added == 0)
        #expect(store.importUnique([Phrase(content: "表格")]).added == 0)
        #expect(store.phrases.isEmpty)
        #expect(updates == 0)
        #expect(store.saveError?.contains("只读") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.path).isEmpty)
        withExtendedLifetime(observation) {}
    }

    @Test func unreadableFileIsNotTreatedAsCorrupt() throws {
        // A path that exists but cannot be read (here: a directory) is an I/O
        // failure; moving it aside and reseeding would destroy recoverable data.
        let directory = try TestSupport.makeTempDirectory()
        let url = directory.appendingPathComponent("phrases.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        let store = PhraseStore(fileURL: url)

        #expect(store.phrases.isEmpty)
        #expect(store.isReadOnly)
        #expect(FileManager.default.fileExists(atPath: url.path))
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("phrases.json.corrupt") }
        #expect(backups.isEmpty)
        #expect(store.saveError == nil)
        #expect(store.recoveryNotice?.contains("无法读取") == true)
        #expect(store.recoveryNotice?.contains("停止写入") == true)
    }

    @Test func failedCorruptBackupBlocksWritesInsteadOfOverwriting() throws {
        let directory = try TestSupport.makeTempDirectory()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let url = directory.appendingPathComponent("phrases.json")
        let original = Data("definitely not json {".utf8)
        try original.write(to: url)
        // A read-only directory makes moving the corrupt file fail, so the
        // store must refuse to write anything.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: directory.path)

        let store = PhraseStore(fileURL: url)

        #expect(store.phrases.isEmpty)
        #expect(store.isReadOnly)
        #expect(store.recoveryNotice?.contains("已停止写入") == true)
        // One incident, one alert: only the recovery notice is raised here.
        #expect(store.saveError == nil)
        #expect(store.save() == false)
        #expect(store.saveError?.contains("只读") == true)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func addAssignsNextOrderButKeepsExplicitOrder() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "a")
        let explicit = Phrase(title: "explicit", sortOrder: 50)
        store.add(explicit)
        let next = store.addNew(title: "next")

        #expect(store.phrase(id: explicit.id)?.sortOrder == 50)
        #expect(store.phrase(id: next.id)?.sortOrder == 51)
        #expect(store.sortedPhrases().map(\.title) == ["a", "explicit", "next"])
    }

    @Test func moveKeepsFilteredSubsetSlots() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let c = store.addNew(title: "c")
        let d = store.addNew(title: "d")

        // Reorder only b and d, as a filtered list would: their slots swap.
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 2, within: [b.id, d.id])

        #expect(store.sortedPhrases().map(\.id) == [a.id, d.id, c.id, b.id])
    }

    @Test func unknownIdsAreIgnored() throws {
        let store = try TestSupport.makeStore()
        let phrase = store.addNew(title: "a")
        let ghost = UUID()

        store.update(Phrase(id: ghost, title: "ghost"))
        store.delete(id: ghost)
        store.toggleFavorite(id: ghost)
        store.touch(id: ghost)
        store.move(fromOffsets: IndexSet(integer: 0), toOffset: 1, within: [])

        #expect(store.phrases.count == 1)
        #expect(store.phrase(id: phrase.id)?.title == "a")
        #expect(store.phrase(id: ghost) == nil)
    }

    @Test func groupsTrimWhitespaceAndDropBlanks() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "a", group: "  工作  ")
        store.addNew(title: "b", group: "   ")

        #expect(store.groups == ["工作"])
        #expect(store.phrases.first?.group == "工作")
    }

    @Test func duplicateIDsAreRepairedBeforeReorderingOrDeleting() throws {
        let file = try TestSupport.makeStore().fileURL
        let first = Phrase(content: "一", sortOrder: .max)
        let second = Phrase(id: first.id, content: "二", sortOrder: 2, imageData: Data([42]))
        try PhraseStore.encodeJSON([first, second]).write(to: file)
        let store = PhraseStore(fileURL: file)
        #expect(store.recoveryNotice != nil)
        #expect(store.phrases.first?.id == first.id)
        let recovered = try #require(store.phrases.last)
        try #require(recovered.id != first.id)
        #expect(recovered.imageData == second.imageData)
        #expect(PhraseStore(fileURL: file).phrases.last?.id == recovered.id)
        store.addNew(content: "三")
        store.delete(id: first.id)
        #expect(store.phrases.map(\.content) == ["二", "三"])
    }

    @Test func directAndContentBasedImportsKeepUniqueIDs() throws {
        let store = try TestSupport.makeStore()
        let first = store.addNew(content: "一")
        store.add(Phrase(id: first.id, content: "二"))
        let result = store.importUnique([
            Phrase(id: first.id, content: "三"), Phrase(id: first.id, content: "四"),
        ])
        #expect(result.added == 2)
        #expect(Set(store.phrases.map(\.id)).count == 4)
        #expect(store.importParsed([first]) == 0)
    }

    @Test func loadingNormalizesLegacyPaddedGroups() throws {
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("phrases.json")
        let legacy = Phrase(title: "旧数据", content: "原文", group: " 工作 ")
        try PhraseStore.encodeJSON([legacy]).write(to: url)

        let store = PhraseStore(fileURL: url)

        #expect(store.phrases.first?.group == "工作")
    }

    @Test func ungroupedAndManualOrderRulesAreShared() {
        #expect(PhraseStore.isUngrouped(nil))
        #expect(PhraseStore.isUngrouped(" \n "))
        #expect(!PhraseStore.isUngrouped(" 工作 "))

        // Imported data can reuse a sortOrder; createdAt keeps the order stable.
        let older = Phrase(title: "older", content: "", sortOrder: 1, createdAt: Date(timeIntervalSince1970: 1))
        let newer = Phrase(title: "newer", content: "", sortOrder: 1, createdAt: Date(timeIntervalSince1970: 2))
        let first = Phrase(title: "first", content: "", sortOrder: 0, createdAt: Date(timeIntervalSince1970: 3))
        #expect(PhraseStore.manualOrdered([newer, older, first]).map(\.title) == ["first", "older", "newer"])
        #expect(PhraseStore.isOrderedBefore(older, newer))
    }

    @Test func restoringTheLastRowAfterReorderPublishesOnlyTheFinalOrder() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "A")
        let b = store.addNew(title: "B")
        let c = store.addNew(title: "C")
        store.delete(id: c.id)
        store.move(fromOffsets: [1], toOffset: 0, within: [a.id, b.id])
        var published: [[UUID]] = []
        let observation = store.$phrases.dropFirst().sink {
            published.append(PhraseStore.manualOrdered($0).map(\.id))
        }
        defer { observation.cancel() }
        store.restore(c, at: 2, after: b.id)
        #expect(published == [[b.id, c.id, a.id]])
        #expect(PhraseStore(fileURL: store.fileURL).sortedPhrases().map(\.id) == [b.id, c.id, a.id])
    }

    @Test func restoreReinsertsDeletedPhraseAtItsIndex() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "a")
        let b = store.addNew(title: "b")
        let index = try #require(store.phrases.firstIndex(where: { $0.id == a.id }))
        let snapshot = try #require(store.phrase(id: a.id))

        store.delete(id: a.id)
        store.restore(snapshot, at: index)

        #expect(store.sortedPhrases().map(\.id) == [a.id, b.id])
    }

    @MainActor
    @Test(arguments: [false, true])
    func saveFailureAndRecoveryShareFeedbackAndBackup(background: Bool) async throws {
        let fm = FileManager.default
        let root = try TestSupport.makeTempDirectory()
        let folder = root.appendingPathComponent("library")
        let moved = root.appendingPathComponent("moved")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("phrases.json")
        var row = Phrase(content: "原内容")
        try PhraseStore.encodeJSON([row]).write(to: file)
        let store = PhraseStore(fileURL: file)
        store.savesInBackground = background
        var failures: [Bool] = []
        let feedback = store.$saveError.dropFirst().sink { failures.append($0 != nil) }
        defer { feedback.cancel() }

        try fm.moveItem(at: folder, to: moved)
        row.content = "重试后保存"
        store.update(row, persist: false)
        #expect(store.save() == background)
        await store.waitForPendingWrites()
        #expect(store.saveError?.hasPrefix("保存失败") == true)
        #expect(!fm.fileExists(atPath: folder.path))

        try fm.moveItem(at: moved, to: folder)
        #expect(store.save())
        await store.waitForPendingWrites()
        // The main-queue completion may have enqueued a second write for the backup.
        await store.waitForPendingWrites()
        #expect(failures == [true, false])
        #expect(store.saveError == nil)
        #expect(PhraseStore(fileURL: file).phrase(id: row.id)?.content == row.content)
        let backups = try fm.contentsOfDirectory(
            at: folder.appendingPathComponent("Backups"), includingPropertiesForKeys: nil)
        try #require(backups.count == 1)
        #expect(try Data(contentsOf: backups[0]) == Data(contentsOf: file))
    }

    @Test func saveFailureIsReported() throws {
        let directory = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }

        let store = PhraseStore(fileURL: file)
        #expect(store.save() == false)
        #expect(store.saveError != nil)
    }

    /// Production mode returns before the write; failures surface afterwards
    /// through `saveError` instead of blocking the main thread.
    @MainActor
    @Test func backgroundSaveReportsFailureAfterPendingWritesFinish() async throws {
        let directory = try TestSupport.makeTempDirectory()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let file = directory.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: file)
        let store = PhraseStore(fileURL: file)
        store.savesInBackground = true

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        #expect(store.save())
        await store.waitForPendingWrites()

        #expect(store.saveError != nil)
    }

    @MainActor
    @Test func backgroundSaveWritesTheSnapshotOffMain() async throws {
        let store = try TestSupport.makeStore()
        store.savesInBackground = true

        store.addNew(title: "后台保存")
        await store.waitForPendingWrites()

        #expect(PhraseStore(fileURL: store.fileURL).phrases.map(\.title) == ["后台保存"])
    }

    @MainActor
    @Test func asynchronousLoadPublishesTheSnapshot() async throws {
        let source = try TestSupport.makeStore()
        source.addNew(title: "已存在")
        let loaded = PhraseStore(fileURL: source.fileURL, loadsAsynchronously: true)
        #expect(!loaded.isLoaded)

        await loaded.waitForLoad()

        #expect(loaded.isLoaded)
        #expect(loaded.phrases.map(\.title) == ["已存在"])
    }

    @Test func waitForLoadAfterCompletionReturnsImmediately() async throws {
        let store = try TestSupport.makeStore()
        #expect(store.isLoaded)
        await store.waitForLoad()
    }

    @MainActor
    @Test func concurrentWaitForLoadWaitersAllResume() async throws {
        let source = try TestSupport.makeStore()
        source.addNew(title: "已存在")
        let loaded = PhraseStore(fileURL: source.fileURL, loadsAsynchronously: true)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<16 {
                group.addTask { await loaded.waitForLoad() }
            }
            await group.waitForAll()
        }

        #expect(loaded.isLoaded)
        #expect(loaded.phrases.map(\.title) == ["已存在"])
    }

    @Test func backupPruningLeavesUnrelatedFilesAndDirectoriesAlone() throws {
        let root = try TestSupport.makeTempDirectory()
        let source = root.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: source)
        let fm = FileManager.default
        let folder = root.appendingPathComponent("Backups")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let temporary = "phrases-\(formatter.string(from: day)).json.tmp"
        let names = ["phrases-000-custom.json", "phrases-2000-02-31.json", temporary]
        for name in names { try Data([7]).write(to: folder.appendingPathComponent(name)) }
        let subfolder = folder.appendingPathComponent("phrases-1998-01-01.json")
        try fm.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("phrases-1999-01-01.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(PhraseStore.createDailyBackup(at: source, now: day, keep: 1))
        for name in names { #expect(try Data(contentsOf: folder.appendingPathComponent(name)) == Data([7])) }
        #expect(fm.fileExists(atPath: subfolder.path))
        #expect(fm.fileExists(atPath: link.path))
        #expect(!PhraseStore.createDailyBackup(at: subfolder, now: day, keep: 1))
    }

    @MainActor
    @Test func terminationBacksUpUneditedLibraryAfterLoading() async throws {
        let root = try TestSupport.makeTempDirectory()
        let file = root.appendingPathComponent("phrases.json")
        let original = try PhraseStore.encodeJSON([Phrase(content: "未编辑")]) + Data("\n".utf8)
        try original.write(to: file)
        let store = PhraseStore(fileURL: file, loadsAsynchronously: true)
        store.savesInBackground = true
        #expect(await store.saveBeforeTermination())
        #expect(store.phrases.first?.content == "未编辑")
        #expect(store.writeGeneration == 0)
        #expect(try Data(contentsOf: file) == original)
        let backups = root.appendingPathComponent("Backups")
        let fm = FileManager.default
        try #require(fm.fileExists(atPath: backups.path))
        let files = try fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        try #require(files.count == 1)
        #expect(try Data(contentsOf: files[0]) == original)
    }

    @MainActor
    @Test func terminationSkipsBackupForProtectedLibrary() async throws {
        let root = try TestSupport.makeTempDirectory()
        let file = root.appendingPathComponent("phrases.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let store = PhraseStore(fileURL: file, loadsAsynchronously: true)
        #expect(await store.saveBeforeTermination())
        #expect(store.isReadOnly)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Backups").path))
    }

    @Test func dailyBackupFailureCanBeRetried() throws {
        let directory = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: file)
        let backups = directory.appendingPathComponent("Backups")
        try Data("blocked".utf8).write(to: backups)

        let store = PhraseStore(fileURL: file)
        #expect(store.createDailyBackup() == false)

        try FileManager.default.removeItem(at: backups)
        #expect(store.createDailyBackup() == true)
        #expect(FileManager.default.fileExists(atPath: backups.path))
    }

    @Test func terminationFlushCreatesTodaysBackup() throws {
        let store = try TestSupport.makeStore()
        store.flushPendingSave()

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let backups = store.fileURL.deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
        let today = backups.appendingPathComponent(
            "phrases-\(formatter.string(from: Date())).json")
        #expect(FileManager.default.fileExists(atPath: today.path))
    }

    @Test func failedDailyBackupCopyLeavesNoPartialSnapshot() throws {
        let directory = try TestSupport.makeTempDirectory()
        let file = directory.appendingPathComponent("phrases.json")
        try Data("[]".utf8).write(to: file)
        let day = Date(timeIntervalSince1970: 1_700_000_000)

        let created = PhraseStore.createDailyBackup(at: file, now: day, keep: 7) {
            _, destination in
            // A copy that dies midway must not leave a file the next run would
            // mistake for a complete snapshot.
            try Data("partial".utf8).write(to: destination)
            throw CocoaError(.fileWriteUnknown)
        }
        #expect(!created)

        let backups = directory.appendingPathComponent("Backups")
        #expect(try FileManager.default.contentsOfDirectory(atPath: backups.path).isEmpty)

        #expect(PhraseStore.createDailyBackup(at: file, now: day, keep: 7))
        let files = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        try #require(files.count == 1)
        #expect(files[0].hasSuffix(".json"))
        #expect(!files[0].hasSuffix(".tmp"))
        #expect(try Data(contentsOf: backups.appendingPathComponent(files[0])) == Data("[]".utf8))
    }

    @Test func equivalentBatchChangesAndDuplicateImportsLeaveStorageUntouched() throws {
        let store = try TestSupport.makeStore()
        let row = Phrase(title: "a", content: "body", group: "工作", sortOrder: Int.max)
        store.add(row)
        let generation = store.writeGeneration
        var emissions = 0
        let observer = store.$phrases.dropFirst().sink { _ in emissions += 1 }
        defer { observer.cancel() }

        store.setFavorite(ids: [row.id], isFavorite: false)
        store.setGroup(ids: [row.id], group: " 工作 ")
        store.renameGroup("工作", to: "工作")
        store.mergeGroups(["工作", "其他"], into: "工作")
        #expect(store.importParsed([row]) == 0)
        #expect(store.importUnique([row]) == ImportSummary(added: 0, skipped: 1))
        #expect(store.writeGeneration == generation)
        #expect(store.phrases.first?.sortOrder == Int.max)
        #expect(emissions == 0)

        store.setFavorite(ids: [row.id], isFavorite: true)
        #expect(store.writeGeneration == generation + 1)
        #expect(emissions == 1)
        #expect(PhraseStore(fileURL: store.fileURL).phrase(id: row.id)?.isFavorite == true)
    }

    @Test func groupRenameMergeAndDelete() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "a", group: "工作")
        let b = store.addNew(title: "b", group: "客服")
        let c = store.addNew(title: "c", group: "客服")

        store.renameGroup("工作", to: " 项目 ")
        #expect(store.phrase(id: a.id)?.group == "项目")

        store.mergeGroups(["客服"], into: "项目")
        #expect(store.groups == ["项目"])
        #expect(store.phrase(id: b.id)?.group == "项目")
        #expect(store.phrase(id: c.id)?.group == "项目")

        store.deleteGroup("项目")
        #expect(store.groups.isEmpty)
        #expect(store.phrase(id: a.id)?.group == nil)
    }

    @Test func rememberingIsIndependentOfTheValuesUsedForThisFill() throws {
        let store = try TestSupport.makeStore()
        let id = store.addNew(content: "{姓名} {地址}").id
        store.setLastVariables(id: id, values: ["姓名": "原名", "地址": "旧址"])
        store.setLastVariables(id: id, values: ["姓名": "临时", "地址": "新址"], remember: false, excluding: ["地址"])
        let loaded = PhraseStore(fileURL: store.fileURL)
        #expect(loaded.phrase(id: id)?.lastVariables == ["姓名": "原名"])
        #expect(loaded.phrase(id: id)?.neverRememberVariables == ["地址"])
        loaded.setLastVariables(id: id, values: ["姓名": "新名", "地址": "隐私"])
        #expect(loaded.phrase(id: id)?.lastVariables == ["姓名": "新名"])
        var conflicting = try #require(loaded.phrase(id: id))
        conflicting.lastVariables = ["地址": "不可回填"]
        let decoded = try PhraseStore.decodeJSON(PhraseStore.encodeJSON([conflicting]))
        #expect(decoded.first?.lastVariables == nil)
        loaded.setLastVariables(id: id, values: ["地址": "允许"], excluding: [])
        #expect(loaded.phrase(id: id)?.lastVariables == ["地址": "允许"])
        #expect(loaded.phrase(id: id)?.neverRememberVariables == nil)
        #expect(loaded.clearVariableHistory())
        #expect(loaded.clearVariableHistory())
        #expect(PhraseStore(fileURL: loaded.fileURL).phrase(id: id)?.lastVariables == nil)
    }

    @Test func blankOverridesRespectVariablePrivacyAndClearing() throws {
        let store = try TestSupport.makeStore()
        let id = store.addNew(content: "{称呼=老师}{姓名}{地址=家}").id
        let defaults = ["称呼": "老师", "地址": "家"]
        store.setLastVariables(
            id: id, values: ["称呼": "", "姓名": "", "地址": ""], defaults: defaults, excluding: ["地址"])
        let loaded = PhraseStore(fileURL: store.fileURL)
        #expect(loaded.phrase(id: id)?.lastVariables == ["称呼": ""])
        loaded.setLastVariables(id: id, values: ["称呼": "临时"], remember: false)
        #expect(loaded.phrase(id: id)?.lastVariables == ["称呼": ""])
        loaded.setLastVariables(id: id, values: ["称呼": ""], defaults: defaults, excluding: ["称呼"])
        #expect(PhraseStore(fileURL: loaded.fileURL).phrase(id: id)?.lastVariables == nil)
    }

    @Test func setLastVariablesSkipsEmptyValuesAndPersists() throws {
        let store = try TestSupport.makeStore()
        let phrase = store.addNew(title: "a", content: "{称呼}")

        store.setLastVariables(id: phrase.id, values: ["称呼": "张三", "空": ""])

        #expect(store.phrase(id: phrase.id)?.lastVariables == ["称呼": "张三"])
        let reloaded = PhraseStore(fileURL: store.fileURL)
        #expect(reloaded.phrase(id: phrase.id)?.lastVariables == ["称呼": "张三"])
    }

    @Test func dailyBackupKeepsOneFilePerDayAndPrunes() async throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "a")
        // addNew queues today's automatic backup on the write queue; let it land
        // first, otherwise it can race the explicit snapshots and the prune.
        await store.waitForPendingWrites()
        let directory = store.fileURL.deletingLastPathComponent().appendingPathComponent("Backups")
        let calendar = Calendar(identifier: .gregorian)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        for offset in 0..<9 {
            let day = try #require(calendar.date(byAdding: .day, value: offset, to: base))
            store.createDailyBackup(now: day, keep: 7)
        }
        var files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 7)

        store.createDailyBackup(now: base, keep: 7)
        files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 7)
    }

    @Test func dailyBackupWithNonPositiveKeepDeletesNothing() throws {
        let store = try TestSupport.makeStore()
        let directory = store.fileURL.deletingLastPathComponent().appendingPathComponent("Backups")
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        #expect(store.createDailyBackup(now: base, keep: 0))
        #expect(store.createDailyBackup(now: base.addingTimeInterval(86_400), keep: 0))

        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 2, "keep <= 0 must not delete existing snapshots")
    }

    @Test func synchronousSavesAndFlushesShareOneAutomaticBackup() async throws {
        let store = try TestSupport.makeStore()
        let directory = store.fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Core clients may save off the main actor while backup completion is dispatched.
        for index in 0..<12 {
            store.addNew(title: "短语 \(index)")
            store.flushPendingSave()
        }
        await store.waitForPendingWrites()
        let backups = try FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent("Backups"), includingPropertiesForKeys: nil)
        let backup = try #require(backups.first)
        #expect(backups.count == 1)
        #expect(PhraseStore(fileURL: backup).phrases.map(\.title) == ["短语 0"])
        #expect(PhraseStore(fileURL: store.fileURL).phrases.map(\.title) == store.phrases.map(\.title))
    }

    @Test func repeatedSavesDoNotScanForBackupEveryTime() async throws {
        let store = try TestSupport.makeStore()
        let directory = store.fileURL.deletingLastPathComponent().appendingPathComponent("Backups")

        store.addNew(title: "a")
        store.addNew(title: "b")
        // The automatic copy now runs off the main thread.
        await store.waitForPendingWrites()

        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1, "saves on the same day must reuse one backup")
    }

    @Test func exportSubsetWritesOnlyThosePhrases() throws {
        let store = try TestSupport.makeStore()
        let a = store.addNew(title: "a")
        store.addNew(title: "b")

        let data = try store.exportJSON([try #require(store.phrase(id: a.id))])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([Phrase].self, from: data)
        #expect(decoded.map(\.title) == ["a"])
    }

    @Test func supportDirectoryOverrideKeepsUITestDataOutOfProduction() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = PhraseStore.defaultFileURL(environment: ["QUICKREPLY_SUPPORT_DIR": dir.path])
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
        #expect(url.lastPathComponent == "phrases.json")
        #expect(FileManager.default.fileExists(atPath: dir.path))
    }
}
