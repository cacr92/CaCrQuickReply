import XCTest
import QuickReplyCore

final class FuzzySearchTests: XCTestCase {
    private let phrase = Phrase(title: "问候开场", content: "您好，请问有什么可以帮您？")

    func testChineseSubstring() {
        XCTAssertNotNil(FuzzySearch.score(query: "您好", phrase: phrase))
        XCTAssertNil(FuzzySearch.score(query: "不存在的词", phrase: phrase))
    }

    func testFullPinyin() {
        XCTAssertNotNil(FuzzySearch.score(query: "nihao", phrase: phrase))
        XCTAssertNotNil(FuzzySearch.score(query: "wenhou", phrase: phrase))
    }

    func testPinyinInitials() {
        XCTAssertNotNil(FuzzySearch.score(query: "whkc", phrase: phrase))
    }

    func testTitleScoresHigherThanContent() {
        let titleScore = FuzzySearch.score(query: "问候", phrase: phrase)
        let contentScore = FuzzySearch.score(query: "请问", phrase: phrase)
        XCTAssertNotNil(titleScore)
        XCTAssertNotNil(contentScore)
        XCTAssertGreaterThan(titleScore!, contentScore!)
    }

    func testEmptyQueryReturnsNil() {
        XCTAssertNil(FuzzySearch.score(query: "   ", phrase: phrase))
    }

    func testLatinContent() {
        let latin = Phrase(title: "邮箱", content: "hello@example.com")
        XCTAssertNotNil(FuzzySearch.score(query: "hello", phrase: latin))
    }
}
