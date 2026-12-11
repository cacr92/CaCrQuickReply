import Foundation
import Testing

@testable import QuickReplyCore

struct PhraseQueriesTests {
    private func phrase(
        _ title: String,
        group: String? = nil,
        favorite: Bool = false,
        lastUsed: Date? = nil
    ) -> Phrase {
        Phrase(title: title, group: group, isFavorite: favorite, lastUsedAt: lastUsed)
    }

    @Test func scopeMatchesTheSameRulesEverywhere() {
        let work = phrase("工作", group: " 工作 ", favorite: true, lastUsed: Date())
        let loose = phrase("未分组")
        let phrases = [work, loose]

        #expect(PhraseScope.all.filter(phrases).count == 2)
        #expect(PhraseScope.favorites.filter(phrases).map(\.title) == ["工作"])
        #expect(PhraseScope.recent.filter(phrases).map(\.title) == ["工作"])
        #expect(PhraseScope.ungrouped.filter(phrases).map(\.title) == ["未分组"])
        #expect(PhraseScope.group("工作").filter(phrases).map(\.title) == ["工作"])
        #expect(PhraseScope.group(" 工作 ").filter(phrases).map(\.title) == ["工作"])
    }

    @Test func snapshotCountsGroupsFavoritesAndUngroupedInOnePass() {
        let snapshot = PhraseGroupSnapshot(phrases: [
            phrase("a", group: "工作", favorite: true),
            phrase("b", group: " 工作 "),
            phrase("c", group: "生活"),
            phrase("d"),
        ])

        #expect(snapshot.groups == ["工作", "生活"])
        #expect(snapshot.countsByGroup == ["工作": 2, "生活": 1])
        #expect(snapshot.count(for: " 工作 ") == 2)
        #expect(snapshot.count(for: nil) == 1)
        #expect(snapshot.ungroupedCount == 1)
        #expect(snapshot.favoriteCount == 1)
    }

    @Test func searchRankingDropsMissesAndKeepsScores() throws {
        let ranked = PhraseSearch.ranked(
            [
                phrase("needle"),
                phrase("haystack"),
                phrase("another needle"),
            ],
            query: try #require(FuzzySearch.prepare("needle"))
        )

        #expect(ranked.map(\.phrase.title) == ["needle", "another needle"])
        #expect(ranked.first?.score == 120)
    }
}
