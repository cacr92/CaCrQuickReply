import QuickReplyCore
import Testing

struct FuzzySearchTests {
    @Test func aliasesRankByExactThenPrefixBeforeDirectTitle() throws {
        let exact = Phrase(title: "进度", searchAliases: "tx，/tk22，/Tk、退款查询, chongqing")
        let prefix = Phrase(searchAliases: "tks")
        let title = Phrase(title: "tk")
        let query = try #require(FuzzySearch.prepare("ＴＫ"))
        let ranked = PhraseSearch.ranked([title, prefix, exact], query: query).sorted { $0.score > $1.score }
        #expect(ranked.map(\.phrase.id) == [exact.id, prefix.id, title.id])
        let hit = try #require(ranked.first?.match.hits.first)
        #expect(hit.field == .alias)
        #expect(hit.literal == "Tk")
        #expect(FuzzySearch.score(query: "/tk", phrase: exact) == ranked.first?.score)
        #expect(FuzzySearch.score(query: "退款查询 chongqing", phrase: exact) != nil)
        #expect(FuzzySearch.score(query: "k22", phrase: exact) == nil)
    }

    @Test func originalRangesAndPreviewSurviveWidthEmojiAndChineseConversion() throws {
        let lead = String(repeating: "👩🏾‍💻e\u{301}，", count: 103)
        let phrase = Phrase(title: "訂單", content: lead + "服務Ａ１２，三天到账", group: "售后")
        let query = try #require(FuzzySearch.prepare("订单 服务 A12 售後 a12"))
        let match = try #require(FuzzySearch.match(query, phrase: phrase))
        #expect(match.hits.map(\.field) == [.title, .content, .content, .group])
        #expect(match.hits.compactMap(\.literal) == ["訂單", "服務", "Ａ１２", "售后"])
        #expect(match.hits.first(where: { $0.field == .content })?.literal?.startIndex == lead.endIndex)
        #expect(match.preview(.content, fallback: phrase.content) == "…👩🏾‍💻e\u{301}，👩🏾‍💻e\u{301}，服務Ａ１２，三天到账")
        #expect(match.preview(.title, fallback: phrase.title) == "訂單")
        let latin = try #require(FuzzySearch.prepare("dingdan"))
        let phonetic = try #require(FuzzySearch.match(latin, phrase: phrase))
        #expect(phonetic.hits.map(\.field) == [.pinyin])
        #expect(phonetic.hits.first?.literal == nil)
    }

    @Test func documentLengthQueriesRemainLiteralAndDoNotDropTerms() {
        let document = (1...35).map(String.init).joined(separator: " ")
        #expect(FuzzySearch.score(query: document, phrase: Phrase(title: document)) == 120)
        #expect(FuzzySearch.score(query: document, phrase: Phrase(title: String(document.dropLast()))) == nil)
    }

    @Test func allTermsMaySpanTitleGroupAndBody() {
        let order = Phrase(title: "退款进度", content: "预计三天内到账", group: "客服")
        #expect(FuzzySearch.score(query: "客服 退款 三天", phrase: order) != nil)
        #expect(FuzzySearch.score(query: "三天\t退款  三天\n", phrase: order) != nil)
        #expect(FuzzySearch.score(query: "三天 退款 超时", phrase: order) == nil)
    }

    @Test func compactPinyinOutranksLooseSubsequences() throws {
        let exact = Phrase(title: "退款")
        let loose = Phrase(title: "天气预报更新提醒客户")
        for query in ["tk", "ＴＫ"] {
            let strong = try #require(FuzzySearch.score(query: query, phrase: exact))
            let weak = try #require(FuzzySearch.score(query: query, phrase: loose))
            #expect(strong > weak)
        }
    }

    @Test func shortPinyinGapInsideGreetingRetainsTheEstablishedScore() {
        let greeting = Phrase(title: "订单确认 0001", content: "您好，您的订单编号为 0001。", group: "售后")
        for query in ["nh", "nihao", "ninhao"] {
            #expect(FuzzySearch.score(query: query, phrase: greeting) == 30)
        }
        #expect(FuzzySearch.score(query: "nihao", phrase: Phrase(content: "您昨天下单的商品已备好")) == 25)
    }

    @Test func foldedWidthAndAccentsWorkInsideMixedText() {
        let phrase = Phrase(title: "客户Ｃａｆé", content: "👩🏾‍💻 Ａ１２")
        #expect(FuzzySearch.score(query: "cafe", phrase: phrase) == 100)
        #expect(FuzzySearch.score(query: "A12 👩🏾‍💻", phrase: phrase) != nil)
    }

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
