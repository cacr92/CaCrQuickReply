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
    }

    @Test func displayTitleTruncatesLongContent() {
        let phrase = Phrase(content: String(repeating: "a", count: 30))
        #expect(phrase.displayTitle == String(repeating: "a", count: 20))
    }

    @Test func emptyPhraseHasPlaceholderTitle() {
        #expect(Phrase().displayTitle == "（空短语）")
    }
}
