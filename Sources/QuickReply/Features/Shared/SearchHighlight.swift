import Foundation
import SwiftUI

/// Case-insensitive ranges of `query` inside `text`, used to emphasize matches.
enum SearchHighlight {
    static func ranges(of rawQuery: String, in text: String) -> [Range<String.Index>] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
            let range = text.range(
                of: query,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: searchStart..<text.endIndex
            )
        {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }
}

extension Text {
    /// A selected list row already uses the accent color as its background.
    static func highlighted(_ text: String, query: String) -> Text {
        let ranges = SearchHighlight.ranges(of: query, in: text)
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
