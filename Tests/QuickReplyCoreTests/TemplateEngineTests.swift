import XCTest
import QuickReplyCore

final class TemplateEngineTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    func testBuiltinDateAndTime() {
        let result = TemplateEngine.expand("{date} {time}", date: fixedDate)
        XCTAssertNotNil(result.text.range(of: "\\d{4}-\\d{2}-\\d{2}", options: .regularExpression))
        XCTAssertNotNil(result.text.range(of: "\\d{2}:\\d{2}", options: .regularExpression))
        XCTAssertTrue(result.customVariables.isEmpty)
    }

    func testClipboardVariable() {
        let result = TemplateEngine.expand("内容：{clipboard}", clipboard: "剪贴板文字")
        XCTAssertEqual(result.text, "内容：剪贴板文字")

        let empty = TemplateEngine.expand("[{clipboard}]")
        XCTAssertEqual(empty.text, "[]")
    }

    func testCustomVariablesReportedThenReplaced() {
        let first = TemplateEngine.expand("你好{称呼}，{日期}愉快")
        XCTAssertEqual(first.customVariables, ["称呼", "日期"])
        XCTAssertEqual(first.text, "你好{称呼}，{日期}愉快")

        let second = TemplateEngine.expand(
            "你好{称呼}，{日期}愉快",
            values: ["称呼": "张三", "日期": "今天"]
        )
        XCTAssertEqual(second.text, "你好张三，今天愉快")
        XCTAssertTrue(second.customVariables.isEmpty)
    }

    func testDuplicateVariableReportedOnce() {
        let result = TemplateEngine.expand("{x}{x}{x}")
        XCTAssertEqual(result.customVariables, ["x"])
    }

    func testPlainTextUnchanged() {
        let result = TemplateEngine.expand("没有变量")
        XCTAssertEqual(result.text, "没有变量")
        XCTAssertTrue(result.customVariables.isEmpty)
    }
}
