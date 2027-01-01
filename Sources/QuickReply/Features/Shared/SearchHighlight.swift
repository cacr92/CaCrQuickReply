import Foundation
import QuickReplyCore
import SwiftUI

/// Case-insensitive ranges of `query` inside `text`, used to emphasize matches.
enum SearchHighlight {
    static func ranges(of rawQuery: String, in text: String, match: FuzzySearch.Match? = nil) -> [Range<String.Index>] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let terms = match?.hits.compactMap { $0.literal.map(String.init) } ?? [query]
        var ranges: [Range<String.Index>] = []
        for term in terms where !term.isEmpty {
            var start = text.startIndex
            while start < text.endIndex,
                let range = text.range(of: term, options: FuzzySearch.comparison, range: start..<text.endIndex),
                !range.isEmpty
            {
                let composed = (text as NSString).rangeOfComposedCharacterSequences(for: NSRange(range, in: text))
                guard let safe = Range(composed, in: text) else { break }
                ranges.append(safe)
                start = safe.upperBound
            }
        }
        // Overlapping terms must not render part of a grapheme twice.
        var merged: [Range<String.Index>] = []
        for next in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, last.overlaps(next) {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, next.upperBound)
            } else {
                merged.append(next)
            }
        }
        return merged
    }
}

extension Text {
    /// A selected list row already uses the accent color as its background.
    static func highlighted(_ text: String, query: String, match: FuzzySearch.Match? = nil) -> Text {
        let ranges = SearchHighlight.ranges(of: query, in: text, match: match)
        guard !ranges.isEmpty else { return Text(text) }
        var result = Text("")
        var cursor = text.startIndex
        for range in ranges {
            result =
                result + Text(text[cursor..<range.lowerBound])
                + Text(text[range]).bold().underline()
            cursor = range.upperBound
        }
        return result + Text(text[cursor...])
    }
}
