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

    public static func score(_ query: PreparedQuery, phrase: Phrase) -> Int? {
        let title = phrase.title.lowercased()
        let content = phrase.content.lowercased()
        let group = (phrase.group ?? "").lowercased()

        var best = 0
        if !title.isEmpty {
            if title.hasPrefix(query.text) {
                best = max(best, 120)
            } else if title.contains(query.text) {
                best = max(best, 100)
            }
        }
        if content.hasPrefix(query.text) {
            best = max(best, 90)
        } else if content.contains(query.text) {
            best = max(best, 80)
        }
        if !group.isEmpty && group.contains(query.text) { best = max(best, 40) }

        // Pinyin and initials matching for latin queries ("nihao"/"nh" -> 您好).
        if query.isLatin && !query.compact.isEmpty {
            let index = pinyinIndex(for: phrase.title + " " + phrase.content)
            if isSubsequence(query.compact, of: index.full) { best = max(best, 30) }
            if isSubsequence(query.compact, of: index.initials) { best = max(best, 25) }
        }
        return best > 0 ? best : nil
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
