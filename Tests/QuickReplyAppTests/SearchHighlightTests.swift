import Foundation
import QuickReplyCore
import Testing

@testable import QuickReply

@Suite("SearchHighlight")
struct SearchHighlightTests {
    @Test func originalLabelsMergeOverlappingTermsAndPreserveGraphemes() throws {
        let text = "👩🏾‍💻 退款进度，Ａbc e\u{301} 👩🏾‍💻"
        let raw = "退款 款进度 abc e 👩🏾‍💻"
        let query = try #require(FuzzySearch.prepare(raw))
        let match = try #require(FuzzySearch.match(query, phrase: Phrase(content: text)))
        let ranges = SearchHighlight.ranges(of: raw, in: text, match: match)
        #expect(ranges.map { String(text[$0]) } == ["👩🏾‍💻", "退款进度", "Ａbc", "e\u{301}", "👩🏾‍💻"])
        let emoji = SearchHighlight.ranges(of: "👩", in: text)
        #expect(emoji.allSatisfy { text[$0] == "👩🏾‍💻" })
    }

    @Test func emptyQueryMatchesNothing() {
        #expect(SearchHighlight.ranges(of: "", in: "您好").isEmpty)
        #expect(SearchHighlight.ranges(of: "   ", in: "您好").isEmpty)
    }

    @Test func matchesCaseInsensitively() {
        let text = "Hello World"
        let ranges = SearchHighlight.ranges(of: "hello", in: text)
        #expect(ranges.count == 1)
        #expect(ranges.first.map { String(text[$0]) } == "Hello")
    }

    @Test func matchesEveryOccurrence() {
        let text = "abcABCabc"
        let ranges = SearchHighlight.ranges(of: "abc", in: text)
        #expect(ranges.map { String(text[$0]) } == ["abc", "ABC", "abc"])
    }

    @Test func handlesCJKText() {
        let text = "感谢您的咨询，感谢您的耐心"
        let ranges = SearchHighlight.ranges(of: "感谢", in: text)
        #expect(ranges.count == 2)
        #expect(ranges.allSatisfy { String(text[$0]) == "感谢" })
    }

    @Test func queryLongerThanTextMatchesNothing() {
        #expect(SearchHighlight.ranges(of: "hello world", in: "hi").isEmpty)
        #expect(SearchHighlight.ranges(of: "x", in: "").isEmpty)
    }
}

@Suite("TextPreview")
struct TextPreviewTests {
    @Test func titleAndListPreviewsShareNewlineHandlingButUseDifferentLimits() {
        let content = "甲\r\n乙\r丙\n" + String(repeating: "好", count: 220)
        #expect(Phrase(content: content).displayTitle == "甲 乙 丙 " + String(repeating: "好", count: 14))
        #expect(TextPreview.singleLine(content) == "甲 乙 丙 " + String(repeating: "好", count: 214) + "…")
        #expect(TextPreview.singleLine(content, limit: 0, truncationMarker: "") == "")
    }

    @Test func longTextIsBoundedAndSingleLine() {
        let text = String(repeating: "a", count: 300) + "\n尾部"
        let preview = TextPreview.singleLine(text)
        #expect(preview.count == 221)
        #expect(!preview.contains("\n"))
        #expect(preview.hasSuffix("…"))
    }

    @Test func attachmentPlaceholdersAreRemovedOnlyFromLabels() {
        let raw = "售后\u{fffc}\u{fffc}服务"
        #expect(TextPreview.singleLine(raw) == "售后服务")
        #expect(TextPreview.singleLine("\u{fffc}\u{0301}文字").unicodeScalars.first == "\u{0301}")
        #expect(PhraseStore.groupTitle(raw, among: [raw]) == "售后服务")
        #expect(PhraseStore.groupTitle("\u{fffc}", among: []) == "附件")
        #expect(TextPreview.singleLine("👩‍💻中文") == "👩‍💻中文")
        #expect(PhraseStore.normalizedGroup(raw) == raw)
        let groups = ["附件", "\u{fffc}", "\u{fffc}\u{fffc}", "附件（分组）"]
        #expect(Set(groups.map { PhraseStore.groupTitle($0, among: groups) }).count == groups.count)
        #expect(PhraseStore.groupTitle(raw, among: [raw, "售后服务"]) == "售后服务（分组）")
        #expect(PhraseStore.groupTitle("全部\u{fffc}", among: ["全部"]) == "全部（分组 2）")
    }

    @Test func shortTextIsUnchanged() {
        #expect(TextPreview.singleLine("第一行\n第二行") == "第一行 第二行")
        #expect(TextPreview.singleLine(String(repeating: "a", count: 220)).count == 220)
    }
}
