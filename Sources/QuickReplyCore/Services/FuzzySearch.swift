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
        // A low entry cap evicts the next phrase on every pass through a larger list.
        cache.totalCostLimit = 2_000_000
        return cache
    }()

    public enum Field: Equatable, Sendable {
        case alias, title, content, group, pinyin
    }

    public struct Hit: Sendable {
        public let field: Field
        /// A slice carries the original range and its exact source, even after edits.
        public let literal: Substring?
        let score: Int
    }

    public struct Match: Sendable {
        public let hits: [Hit]
        public let score: Int

        public func preview(_ field: Field, fallback: String) -> String {
            guard let slice = hits.first(where: { $0.field == field })?.literal else {
                return TextPreview.singleLine(fallback)
            }
            let source = slice.base
            guard var start = source.index(slice.startIndex, offsetBy: -6, limitedBy: source.startIndex),
                start > source.startIndex
            else { return TextPreview.singleLine(fallback) }
            if let stop = source[start..<slice.startIndex].lastIndex(where: { $0.isNewline || "。！？!?".contains($0) }) {
                start = source.index(after: stop)
            }
            return "…" + TextPreview.singleLine(String(source[start...].prefix(220)), limit: 219)
        }
    }

    public static let comparison: String.CompareOptions = [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]

    fileprivate struct Term: Sendable {
        let variants: [String]
        let latin: String?

        init(_ text: String) {
            latin = text.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) } ? text : nil
            var forms = [text]
            // Convert only the query. A transliterated copy of the document has different string indices.
            if text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
                for reverse in [false, true] {
                    if let form = text.applyingTransform(StringTransform("Hans-Hant"), reverse: reverse),
                        !form.isEmpty, !forms.contains(form)
                    {
                        forms.append(form)
                    }
                }
            }
            variants = forms
        }
    }

    /// Query parsed once and reused for every phrase in a list.
    public struct PreparedQuery: Sendable {
        public let text: String
        fileprivate let terms: [Term]
    }

    public static func prepare(_ rawQuery: String) -> PreparedQuery? {
        let text = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let folded = text.folding(options: comparison, locale: nil)
        // A pasted document keeps literal search instead of triggering thousands of scans per phrase.
        let parts = folded.split(maxSplits: 32, whereSeparator: \.isWhitespace)
        var seen = Set<Substring>()
        let terms =
            parts.count > 32 ? [Term(folded)] : parts.filter { seen.insert($0).inserted }.map { Term(String($0)) }
        return PreparedQuery(text: folded, terms: terms)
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
        match(query, phrase: phrase)?.score
    }

    public static func match(_ query: PreparedQuery, phrase: Phrase) -> Match? {
        guard !query.terms.isEmpty else { return nil }
        let aliases =
            phrase.searchAliases?.prefix(maximumSearchLength)
            .split { $0 == "," || $0 == "，" || $0 == "、" || $0.isWhitespace }
            .map(String.init) ?? []
        let title = phrase.title.prefix(maximumSearchLength)
        lazy var body = phrase.content.prefix(maximumSearchLength)
        lazy var group = (phrase.group ?? "").prefix(maximumSearchLength)
        lazy var pinyin = pinyinIndex(for: pinyinSource(for: phrase))
        var hits = [Hit]()
        for term in query.terms {
            if let alias = aliasHit(term, aliases: aliases) {
                hits.append(alias)
            } else if let hit = literalHit(term, in: title, field: .title, prefix: 120, contains: 100) {
                hits.append(hit)
            } else if let hit = literalHit(term, in: body, field: .content, prefix: 90, contains: 80) {
                hits.append(hit)
            } else if let hit = literalHit(term, in: group, field: .group, prefix: 40, contains: 40) {
                hits.append(hit)
            } else {
                guard let latin = term.latin, let score = pinyinScore(latin, in: pinyin) else { return nil }
                hits.append(Hit(field: .pinyin, literal: nil, score: score))
            }
        }
        return Match(hits: hits, score: hits.reduce(0) { $0 + $1.score } / hits.count)
    }

    private static func aliasHit(_ term: Term, aliases: [String]) -> Hit? {
        var prefix: Hit?
        for alias in aliases {
            let sigil = alias.first.map { "/:;；：".contains($0) } == true
            for form in term.variants {
                let text = sigil && form.first != alias.first ? alias.dropFirst() : alias[...]
                if let range = text.range(of: form, options: comparison.union(.anchored)), !range.isEmpty {
                    if range.upperBound == text.endIndex { return Hit(field: .alias, literal: text[range], score: 160) }
                    if prefix == nil { prefix = Hit(field: .alias, literal: text[range], score: 135) }
                }
            }
        }
        return prefix
    }

    private static func literalHit(
        _ term: Term, in text: Substring, field: Field, prefix: Int, contains: Int
    ) -> Hit? {
        var other: Hit?
        for form in term.variants {
            guard let range = text.range(of: form, options: comparison), !range.isEmpty,
                range.lowerBound.samePosition(in: text.base) != nil,
                range.upperBound.samePosition(in: text.base) != nil
            else { continue }
            if range.lowerBound == text.startIndex { return Hit(field: field, literal: text[range], score: prefix) }
            if other == nil { other = Hit(field: field, literal: text[range], score: contains) }
        }
        return other
    }

    /// Transliteration costs more than direct matching, so it uses a shorter prefix.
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

    private static func pinyinScore(_ query: String, in index: (full: String, initials: String)) -> Int? {
        if index.full.contains(query) || index.initials.contains(query) { return 30 }
        guard isSubsequence(query, of: index.full) else { return nil }
        // CFStringTransform gives syllables, not a score. Keep a single omitted letter close to a full spelling.
        guard let first = query.first, query.utf8.count >= 3 else { return 25 }
        candidate: for start in index.full.indices where index.full[start] == first {
            var letters = index.full[start...].makeIterator()
            var skipped = false
            for letter in query {
                if letters.next() == letter { continue }
                guard !skipped, letters.next() == letter else { continue candidate }
                skipped = true
            }
            return 30
        }
        return 25
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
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
