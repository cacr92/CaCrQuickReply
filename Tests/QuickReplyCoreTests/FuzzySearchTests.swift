import QuickReplyCore
import Testing

struct FuzzySearchTests {
    private let phrase = Phrase(title: "问候开场", content: "您好，请问有什么可以帮您？")

    @Test func chineseSubstring() {
        #expect(FuzzySearch.score(query: "您好", phrase: phrase) != nil)
        #expect(FuzzySearch.score(query: "不存在的词", phrase: phrase) == nil)
    }

    @Test(arguments: ["nihao", "wenhou", "whkc", "nh"])
    func pinyinAndInitials(query: String) {
        #expect(FuzzySearch.score(query: query, phrase: phrase) != nil)
    }

    @Test func titleScoresHigherThanContent() throws {
        let titleScore = try #require(FuzzySearch.score(query: "问候", phrase: phrase))
        let contentScore = try #require(FuzzySearch.score(query: "请问", phrase: phrase))
        #expect(titleScore > contentScore)
    }

    @Test func emptyQueryReturnsNil() {
        #expect(FuzzySearch.score(query: "   ", phrase: phrase) == nil)
    }

    @Test func latinContent() {
        let latin = Phrase(title: "邮箱", content: "hello@example.com")
        #expect(FuzzySearch.score(query: "hello", phrase: latin) != nil)
    }
}
