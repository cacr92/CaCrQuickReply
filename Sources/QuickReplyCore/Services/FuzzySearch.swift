import CoreFoundation
import Foundation

public enum FuzzySearch {
    private final class PinyinIndex {
        let full: String
        let initials: String

        init(full: String, initials: String) {
            self.full = full
            self.initials = initials
        }
    }

    // NSCache is thread-safe and self-evicts under memory pressure; a plain
    // dictionary can retain pinyin for every edited phrase version forever.
    private static let pinyinCache: NSCache<NSString, PinyinIndex> = {
        let cache = NSCache<NSString, PinyinIndex>()
        cache.countLimit = 512
        cache.totalCostLimit = 2_000_000
        return cache
    }()

    /// Query parsed once and reused for every phrase in a list.
    public struct PreparedQuery: Sendable {
        public let text: String
        let isLatin: Bool
        let compact: String
    }

    public static func prepare(_ rawQuery: String) -> PreparedQuery? {
        let text = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        let isLatin = text.range(of: "^[a-z0-9 ]+$", options: .regularExpression) != nil
        return PreparedQuery(
            text: text,
            isLatin: isLatin,
            compact: isLatin ? text.replacingOccurrences(of: " ", with: "") : ""
        )
    }

    /// Returns nil when the phrase does not match, otherwise a score (higher = better).
    public static func score(query rawQuery: String, phrase: Phrase) -> Int? {
        guard let query = prepare(rawQuery) else { return nil }
        return score(query, phrase: phrase)
    }

    /// Content can be a pasted document of megabytes; searching all of it on
    /// every keystroke blocks typing. 16K characters keeps ordinary phrases
    /// fully searchable while bounding the scan.
    public static let maximumSearchLength = 16_384

    public static func score(_ query: PreparedQuery, phrase: Phrase) -> Int? {
        // One case-insensitive scan per field; an anchored match is just a
        // match at index zero, so asking twice would double the work.
        var best = 0
        best = max(
            best,
            matchScore(
                phrase.title.prefix(Self.maximumSearchLength), query.text,
                anchored: 120, substring: 100))
        best = max(
            best,
            matchScore(
                phrase.content.prefix(Self.maximumSearchLength), query.text,
                anchored: 90, substring: 80))
        if let group = phrase.group, !group.isEmpty {
            best = max(
                best,
                matchScore(
                    group.prefix(Self.maximumSearchLength), query.text, anchored: 40, substring: 40))
        }

        // Pinyin and initials matching for latin queries ("nihao"/"nh" -> 您好).
        // Skip when a substring match already outranks anything pinyin can add.
        if query.isLatin && !query.compact.isEmpty && best < 30 {
            let index = pinyinIndex(for: pinyinSource(for: phrase))
            if isSubsequence(query.compact, of: index.full) { best = max(best, 30) }
            if isSubsequence(query.compact, of: index.initials) { best = max(best, 25) }
        }
        return best > 0 ? best : nil
    }

    private static func matchScore<S: StringProtocol>(
        _ text: S, _ query: String, anchored: Int, substring: Int
    ) -> Int {
        guard let range = text.range(of: query, options: .caseInsensitive) else { return 0 }
        return range.lowerBound == text.startIndex ? anchored : substring
    }

    /// Pinyin only needs a bounded prefix; transforming an entire pasted
    /// document would dominate every search. Substring search still sees all.
    private static func pinyinSource(for phrase: Phrase) -> String {
        String(phrase.title.prefix(200)) + " " + String(phrase.content.prefix(200))
    }

    static func pinyinIndex(for text: String) -> (full: String, initials: String) {
        let key = text as NSString
        if let cached = pinyinCache.object(forKey: key) { return (cached.full, cached.initials) }
        let latin = toLatin(text)
        let syllables = latin.split(separator: " ").map(String.init)
        let full = syllables.joined().lowercased()
        let initials = syllables.compactMap { $0.first }.map(String.init).joined().lowercased()
        let index = PinyinIndex(full: full, initials: initials)
        pinyinCache.setObject(
            index,
            forKey: key,
            cost: text.utf8.count + full.utf8.count + initials.utf8.count
        )
        return (full, initials)
    }

    private static func toLatin(_ text: String) -> String {
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        return mutable as String
    }

    static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var iterator = haystack.makeIterator()
        for character in needle {
            var found = false
            while let next = iterator.next() {
                if next == character {
                    found = true
                    break
                }
            }
            if !found { return false }
        }
        return true
    }
}
