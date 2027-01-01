import Foundation

/// The subset of phrases a surface asks for; shared by the peek filters, the
/// manager sidebar and the status-bar menu so the scope rules cannot drift.
public enum PhraseScope: Equatable, Sendable {
    case all
    case favorites
    case recent
    case ungrouped
    case group(String)

    public func matches(_ phrase: Phrase) -> Bool {
        switch self {
        case .all:
            return true
        case .favorites:
            return phrase.isFavorite
        case .recent:
            return phrase.lastUsedAt != nil
        case .ungrouped:
            return PhraseStore.isUngrouped(phrase.group)
        case .group(let group):
            return PhraseStore.normalizedGroup(phrase.group)
                == PhraseStore.normalizedGroup(group)
        }
    }

    public func filter(_ phrases: [Phrase]) -> [Phrase] {
        phrases.filter(matches)
    }
}

/// Filters and scores with the shared relevance rules. Callers keep their own
/// tie-break ordering because peek and manager rank equal scores differently.
public enum PhraseSearch {
    public static func ranked(
        _ phrases: [Phrase],
        query: FuzzySearch.PreparedQuery
    ) -> [(phrase: Phrase, score: Int, match: FuzzySearch.Match)] {
        phrases.compactMap { phrase in
            guard let match = FuzzySearch.match(query, phrase: phrase) else { return nil }
            return (phrase, match.score, match)
        }
    }
}

/// One pass over the phrases for every sidebar badge and the group menu.
public struct PhraseGroupSnapshot: Equatable, Sendable {
    public let groups: [String]
    public let countsByGroup: [String: Int]
    public let ungroupedCount: Int
    public let favoriteCount: Int

    public init(phrases: [Phrase]) {
        var counts: [String: Int] = [:]
        var ungrouped = 0
        var favorites = 0
        for phrase in phrases {
            if phrase.isFavorite { favorites += 1 }
            if let group = PhraseStore.normalizedGroup(phrase.group) {
                counts[group, default: 0] += 1
            } else {
                ungrouped += 1
            }
        }
        groups = counts.keys.sorted()
        countsByGroup = counts
        ungroupedCount = ungrouped
        favoriteCount = favorites
    }

    public func count(for group: String?) -> Int {
        guard let group = PhraseStore.normalizedGroup(group) else { return ungroupedCount }
        return countsByGroup[group] ?? 0
    }
}
