import Foundation
import QuickReplyCore
import Testing

struct PhraseTests {
    @Test func displayTitlePrefersTrimmedTitle() {
        let phrase = Phrase(title: "  问候  ", content: "您好")
        #expect(phrase.displayTitle == "问候")
    }

    @Test func displayTitleFallsBackToFirstLineOfContent() {
        let phrase = Phrase(content: "第一行\n第二行")
        #expect(phrase.displayTitle == "第一行 第二行")

        let crlf = Phrase(content: "第一行\r\n第二行")
        #expect(crlf.displayTitle == "第一行 第二行")
        #expect(!crlf.displayTitle.contains("\r"))
    }

    @Test func displayTitleTruncatesLongContent() {
        let phrase = Phrase(content: String(repeating: "a", count: 30))
        #expect(phrase.displayTitle == String(repeating: "a", count: 20))
    }

    @Test func emptyPhraseHasPlaceholderTitle() {
        #expect(Phrase().displayTitle == "（空短语）")
    }

    @Test func emptyAttachmentsDoNotChangePreviewsOrSurviveEditing() {
        var phrase = Phrase(rtfData: Data(), imageData: Data())
        #expect(!phrase.hasAttachments)
        #expect(phrase.displayTitle == "（空短语）")
        #expect(phrase.displayContent.isEmpty)
        phrase.rtfData = Data([1])
        phrase.imageData = Data()
        #expect(phrase.displayContent == "（富文本）")
        phrase.rtfData = Data()
        #expect(!phrase.hasAttachments)
    }

    @Test func releaseMetadataKeepsThePersistedPhraseSchema() throws {
        let phrase = Phrase(title: "样本", content: "保留字段", isFavorite: true, lastVariables: ["称呼": "客户"])
        let labels = Mirror(reflecting: phrase).children.compactMap(\.label)
        #if DEBUG
            #expect(String(reflecting: Phrase.self) == "QuickReplyCore.Phrase")
            #expect(labels.contains("lastVariables"))
        #else
            #expect(String(reflecting: Phrase.self) == "K7t.Phrase")
            #expect(labels.isEmpty)
        #endif
        let data = try JSONEncoder().encode(phrase)
        let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(record["isFavorite"] as? Bool == true)
        #expect(record["lastVariables"] as? [String: String] == phrase.lastVariables)
        #expect(try JSONDecoder().decode(Phrase.self, from: data) == phrase)
    }

    @Test func newFieldsRoundtripThroughJSON() throws {
        let phrase = Phrase(
            title: "格式",
            content: "纯文本",
            lastVariables: ["称呼": "张三"],
            rtfData: Data("rtf".utf8),
            imageData: Data("png".utf8)
        )
        let data = try JSONEncoder().encode(phrase)
        let decoded = try JSONDecoder().decode(Phrase.self, from: data)
        #expect(decoded == phrase)
    }

    @Test func legacyJSONWithoutNewFieldsStillDecodes() throws {
        let json = """
            {"id":"\(UUID().uuidString)","title":"旧","content":"内容","isFavorite":false,
             "pressEnterAfter":false,"sortOrder":1,"createdAt":"2023-11-14T22:13:20Z","useCount":0}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let phrase = try decoder.decode(Phrase.self, from: Data(json.utf8))
        #expect(phrase.title == "旧")
        #expect(phrase.lastVariables == nil)
        #expect(phrase.rtfData == nil)
    }

    @Test func richTextOnlyPhraseUsesReadablePlaceholders() {
        let phrase = Phrase(content: "", rtfData: Data("rtf".utf8))
        #expect(phrase.displayTitle == "（富文本短语）")
        #expect(phrase.displayContent == "（富文本）")
        #expect(phrase.hasAttachments)
    }

    @Test func imagePhraseUsesReadablePlaceholders() {
        let phrase = Phrase(content: "", imageData: Data([1, 2, 3]))
        #expect(phrase.displayTitle == "（图片短语）")
        #expect(phrase.displayContent == "（图片）")
        #expect(phrase.hasAttachments)
    }
}
