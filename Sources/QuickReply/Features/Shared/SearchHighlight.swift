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
    /// Renders `text` with every match of `query` emphasized in `accent`.
    static func highlighted(
        _ text: String,
        query: String,
        accent: Color = .accentColor
    ) -> Text {
        let ranges = SearchHighlight.ranges(of: query, in: text)
        guard !ranges.isEmpty else { return Text(text) }
        var result = Text("")
        var cursor = text.startIndex
        for range in ranges {
            result =
                result + Text(text[cursor..<range.lowerBound])
                + Text(text[range]).foregroundStyle(accent).bold()
            cursor = range.upperBound
        }
        return result + Text(text[cursor...])
    }
}
