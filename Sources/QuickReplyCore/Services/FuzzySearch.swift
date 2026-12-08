import CoreFoundation
import Foundation

public enum FuzzySearch {
    private struct PinyinIndex {
        let full: String
        let initials: String
    }

    private static var pinyinCache: [String: PinyinIndex] = [:]

    /// Returns nil when the phrase does not match, otherwise a score (higher = better).
    public static func score(query rawQuery: String, phrase: Phrase) -> Int? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return nil }

        let title = phrase.title.lowercased()
        let content = phrase.content.lowercased()
        let group = (phrase.group ?? "").lowercased()

        var best = 0
        if !title.isEmpty && title.contains(query) { best = max(best, 100) }
        if content.contains(query) { best = max(best, 80) }
        if !group.isEmpty && group.contains(query) { best = max(best, 40) }

        // Pinyin and initials matching for latin queries ("nihao"/"nh" -> 您好).
        if query.range(of: "^[a-z0-9 ]+$", options: .regularExpression) != nil {
            let index = pinyinIndex(for: phrase.title + " " + phrase.content)
            let compact = query.replacingOccurrences(of: " ", with: "")
            if !compact.isEmpty {
                if isSubsequence(compact, of: index.full) { best = max(best, 30) }
                if isSubsequence(compact, of: index.initials) { best = max(best, 25) }
            }
        }
        return best > 0 ? best : nil
    }

    static func pinyinIndex(for text: String) -> (full: String, initials: String) {
        if let cached = pinyinCache[text] { return (cached.full, cached.initials) }
        let latin = toLatin(text)
        let syllables = latin.split(separator: " ").map(String.init)
        let full = syllables.joined().lowercased()
        let initials = syllables.compactMap { $0.first }.map(String.init).joined().lowercased()
        if pinyinCache.count > 2000 { pinyinCache.removeAll() }
        pinyinCache[text] = PinyinIndex(full: full, initials: initials)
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
