import Foundation
import QuickReplyCore
import Testing

struct TemplateEngineTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func builtinDateAndTimeExpand() {
        let result = TemplateEngine.expand("{date} {time}", date: fixedDate)
        #expect(!result.text.contains("{"))
        #expect(result.customVariables.isEmpty)
        #expect(result.text.range(of: "\\d{4}-\\d{2}-\\d{2}", options: .regularExpression) != nil)
        #expect(result.text.range(of: "\\d{2}:\\d{2}", options: .regularExpression) != nil)
    }

    @Test(arguments: ["{date}", "{time}", "{datetime}"])
    func datetimeVariablesLeaveNoPlaceholder(template: String) {
        let result = TemplateEngine.expand(template, date: fixedDate)
        #expect(!result.text.contains("{"))
        #expect(result.customVariables.isEmpty)
    }

    @Test func clipboardVariable() {
        let result = TemplateEngine.expand("内容：{clipboard}", clipboard: "剪贴板文字")
        #expect(result.text == "内容：剪贴板文字")
        #expect(TemplateEngine.expand("[{clipboard}]").text == "[]")
    }

    @Test func customVariablesReportedThenReplaced() {
        let first = TemplateEngine.expand("你好{称呼}，{日期}愉快")
        #expect(first.customVariables == ["称呼", "日期"])
        #expect(first.text == "你好{称呼}，{日期}愉快")

        let second = TemplateEngine.expand(
            "你好{称呼}，{日期}愉快",
            values: ["称呼": "张三", "日期": "今天"]
        )
        #expect(second.text == "你好张三，今天愉快")
        #expect(second.customVariables.isEmpty)
    }

    @Test func duplicateVariableReportedOnce() {
        #expect(TemplateEngine.expand("{x}{x}{x}").customVariables == ["x"])
    }

    @Test func plainTextUnchanged() {
        let result = TemplateEngine.expand("没有变量")
        #expect(result.text == "没有变量")
        #expect(result.customVariables.isEmpty)
    }

    @Test func missingValuesStayReportedAndUntouched() {
        let result = TemplateEngine.expand("{a}{b}", values: ["a": "1"])
        #expect(result.text == "1{b}")
        #expect(result.customVariables == ["b"])
    }

    @Test func replacementValuesAreNotExpandedAgain() {
        let result = TemplateEngine.expand("{a}", values: ["a": "{date}"])
        #expect(result.text == "{date}")
        #expect(result.customVariables.isEmpty)
    }

    @Test func unmatchedBracesAreLeftAlone() {
        let result = TemplateEngine.expand("{} {未闭合")
        #expect(result.text == "{} {未闭合")
        #expect(result.customVariables.isEmpty)
    }
}
