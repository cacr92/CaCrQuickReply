import QuickReplyCore
import Testing

struct FuzzySearchTests {
    private let phrase = Phrase(title: "问候开场", content: "您好，请问有什么可以帮您？")

    @Test func preparedQueryMatchesTheRawScore() throws {
        let prepared = try #require(FuzzySearch.prepare("  NIHAO  "))
        #expect(
            FuzzySearch.score(prepared, phrase: phrase)
                == FuzzySearch.score(query: "  NIHAO  ", phrase: phrase))
    }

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

    @Test func groupMatchesButScoresLower() throws {
        let phrase = Phrase(title: "x", content: "y", group: "工作")
        let score = try #require(FuzzySearch.score(query: "工作", phrase: phrase))
        #expect(score == 40)
    }

    @Test func queryIsTrimmedAndCaseInsensitive() throws {
        let phrase = Phrase(title: "Email", content: "Hello@Example.com")
        let titleScore = try #require(FuzzySearch.score(query: "  EMAIL  ", phrase: phrase))
        let contentScore = try #require(FuzzySearch.score(query: "HELLO", phrase: phrase))
        #expect(titleScore == 120)
        #expect(contentScore == 90)
    }

    @Test func titlePrefixOutranksTitleSubstring() throws {
        let prefix = Phrase(title: "工作汇报", content: "")
        let substring = Phrase(title: "本周工作汇报", content: "")
        let prefixScore = try #require(FuzzySearch.score(query: "工作", phrase: prefix))
        let substringScore = try #require(FuzzySearch.score(query: "工作", phrase: substring))
        #expect(prefixScore > substringScore)
    }

    @Test func compactPinyinKeepsItsScoreBelowLiteralMatches() {
        let phrase = Phrase(title: "工作汇报", content: "")
        #expect(FuzzySearch.score(query: "g z h b", phrase: phrase) == 30)
        #expect(FuzzySearch.score(query: "gongzuo", phrase: phrase) == 30)
        let literal = Phrase(title: "工作汇报", content: "gzhb")
        #expect(FuzzySearch.score(query: "gzhb", phrase: literal) == 90)
    }

    @Test func pinyinInitialsMatchAsSubsequence() throws {
        let phrase = Phrase(title: "工作汇报", content: "本周进展")
        let score = try #require(FuzzySearch.score(query: "gzhb", phrase: phrase))
        #expect(score == 30)  // initials are a subsequence of the full pinyin
    }

    @Test func longContentStillMatchesBeyondThePinyinPrefix() {
        let phrase = Phrase(content: String(repeating: "a", count: 5_000) + "needle")
        #expect(FuzzySearch.score(query: "needle", phrase: phrase) != nil)
    }

    @Test func longTitleStillMatchesCaseInsensitively() {
        let phrase = Phrase(title: String(repeating: "A", count: 5_000) + "Needle")
        #expect(FuzzySearch.score(query: "needle", phrase: phrase) == 100)
    }

    @Test func contentSearchIsBoundedToTheScanLimit() {
        let limit = FuzzySearch.maximumSearchLength
        let within = Phrase(
            content: String(repeating: "a", count: limit - 10) + "needle")
        let beyond = Phrase(
            content: String(repeating: "a", count: limit) + "needle")
        #expect(FuzzySearch.score(query: "needle", phrase: within) != nil)
        #expect(FuzzySearch.score(query: "needle", phrase: beyond) == nil)
    }

    @Test func titleAndGroupSearchAreBoundedToTheScanLimit() {
        let limit = FuzzySearch.maximumSearchLength
        let titleWithin = Phrase(title: String(repeating: "a", count: limit - 10) + "needle")
        let titleBeyond = Phrase(title: String(repeating: "a", count: limit) + "needle")
        #expect(FuzzySearch.score(query: "needle", phrase: titleWithin) != nil)
        #expect(FuzzySearch.score(query: "needle", phrase: titleBeyond) == nil)

        let groupWithin = Phrase(group: String(repeating: "a", count: limit - 10) + "needle")
        let groupBeyond = Phrase(group: String(repeating: "a", count: limit) + "needle")
        #expect(FuzzySearch.score(query: "needle", phrase: groupWithin) != nil)
        #expect(FuzzySearch.score(query: "needle", phrase: groupBeyond) == nil)
    }
}
