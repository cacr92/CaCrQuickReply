import Foundation
import QuickReplyCore
import Testing

struct TemplateEngineTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func boundedFillsCountUTF8BeforeAppendingEachReplacement() throws {
        let bytes = TemplateEngine.maximumFillBytes
        #expect(bytes == 1_048_576)
        let half = String(repeating: "💬", count: bytes / 8)
        let atLimit = try #require(TemplateEngine.expandForFill("{clipboard}{clipboard:plain}", clipboard: half))
        #expect(atLimit.text.utf8.count == bytes)
        #expect(TemplateEngine.expandForFill("{clipboard}{clipboard}!", clipboard: half) == nil)
        #expect(TemplateEngine.expandForFill("!{姓名}{姓名}", values: ["姓名": half]) == nil)
        #expect(TemplateEngine.expandForFill("{clipboard}{姓名}!", clipboard: half, values: ["姓名": half]) == nil)
        #expect(TemplateEngine.expandForFill("{date}{clipboard}{clipboard}", clipboard: half) == nil)
        #expect(TemplateEngine.expandForFill(String(repeating: "{clipboard}", count: 1000), clipboard: half) == nil)
    }

    @Test func fillBudgetExcludesLiteralTextAndUnresolvedPromptSyntax() throws {
        let long = String(repeating: "x", count: TemplateEngine.maximumFillBytes + 1)
        let literal = long + #"{{clipboard}} {"a": 1}"#
        let result = try #require(TemplateEngine.expandForFill(literal, clipboard: long))
        let suffix = #"{clipboard} {"a": 1}"#
        #expect(result.text.hasSuffix(suffix))
        #expect(result.text.dropLast(suffix.count) == long)
        #expect(TemplateEngine.expandForFill(long + "{clipboard}", clipboard: "") == nil)
        let almostFull = String(long.dropLast(2))
        let template = "{clipboard}{x=很长的默认值}"
        let first = try #require(TemplateEngine.expandForFill(template, clipboard: almostFull))
        #expect(first.customVariables == ["x"] && first.defaults["x"] == "很长的默认值")
        let final = try #require(TemplateEngine.expandForFill(template, clipboard: almostFull, values: ["x": "!"]))
        #expect(final.text.utf8.count == TemplateEngine.maximumFillBytes)
        #expect(TemplateEngine.expandForFill(template, clipboard: almostFull, values: ["x": "中"]) == nil)
    }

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

    @Test func datetimeCustomFormatDescribesTheWholeOutput() {
        let locale = Locale(identifier: "en_US_POSIX")
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        let result = TemplateEngine.expand(
            "{datetime:yyyy-MM-dd HH:mm}", date: fixedDate, locale: locale)
        #expect(result.text == formatter.string(from: fixedDate))

        let fallback = TemplateEngine.expand("{datetime}", date: fixedDate, locale: locale)
        #expect(fallback.text == formatter.string(from: fixedDate))
    }

    @Test func detectsClipboardUsageWithoutExpanding() {
        #expect(TemplateEngine.usesClipboard("内容：{clipboard}"))
        #expect(TemplateEngine.usesClipboard("{clipboard}"))
        #expect(TemplateEngine.usesClipboard("{clipboard:plain}"))
        #expect(!TemplateEngine.usesClipboard("今天 {date}"))
        #expect(!TemplateEngine.usesClipboard("{clipboard2}"))
        #expect(!TemplateEngine.usesClipboard("clipboard"))
    }

    @Test(arguments: [
        "{{clipboard}}", "{clipboard:", "{{clipboard:plain}}", "{{{clipboard}}}",
        "{{clipboard}}和{clipboard:plain}", "😀 {clipboard:}", "前{clipboard}{clipboard}",
    ])
    func clipboardTokenDetectionMatchesExpansion(template: String) {
        let result = TemplateEngine.expand(template, clipboard: "被读取")
        #expect(TemplateEngine.usesClipboard(template) == result.text.contains("被读取"))
    }

    @Test func clipboardVariable() {
        let result = TemplateEngine.expand("内容：{clipboard}", clipboard: "剪贴板文字")
        #expect(result.text == "内容：剪贴板文字")
        #expect(TemplateEngine.expand("[{clipboard}]").text == "[]")
        #expect(TemplateEngine.expand("{clipboard:plain}", clipboard: "文字").text == "文字")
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

    @Test func builtinAcceptsCustomDateFormat() {
        let result = TemplateEngine.expand("{date:yyyy年M月d日}", date: fixedDate)
        #expect(result.text.range(of: "\\d{4}年\\d{1,2}月\\d{1,2}日", options: .regularExpression) != nil)
        #expect(result.customVariables.isEmpty)
    }

    @Test func timeAcceptsCustomFormat() {
        let result = TemplateEngine.expand("{time:HH-mm}", date: fixedDate)
        #expect(result.text.range(of: "\\d{2}-\\d{2}", options: .regularExpression) != nil)
        #expect(result.customVariables.isEmpty)
    }

    @Test func customVariableDefaultIsReportedForPrefill() {
        let first = TemplateEngine.expand("你好{称呼=客户}")
        #expect(first.text == "你好{称呼=客户}")
        #expect(first.customVariables == ["称呼"])
        #expect(first.defaults["称呼"] == "客户")

        let second = TemplateEngine.expand("你好{称呼=客户}", values: ["称呼": "张三"])
        #expect(second.text == "你好张三")
        #expect(second.customVariables.isEmpty)
    }

    @Test func suppliedValueWinsOverDefault() {
        let result = TemplateEngine.expand("{x=1}", values: ["x": "2"])
        #expect(result.text == "2")
        #expect(result.customVariables.isEmpty)
    }

    @Test func clipboardIsNotMistakenForCustomVariable() {
        let result = TemplateEngine.expand("{clipboard}", clipboard: "文字")
        #expect(result.text == "文字")
        #expect(result.customVariables.isEmpty)
    }

    /// JSON payloads and code fragments must not be offered as fill-in
    /// variables, which would replace their braces with user input.
    @Test func jsonAndCodeBracesStayLiteral() {
        let json = #"{"name": "张三", "count": 1}"#
        let jsonResult = TemplateEngine.expand(json)
        #expect(jsonResult.text == json)
        #expect(jsonResult.customVariables.isEmpty)

        let code = "function f() { return 1; }"
        let codeResult = TemplateEngine.expand(code)
        #expect(codeResult.text == code)
        #expect(codeResult.customVariables.isEmpty)

        let multiline = "if (x) {\n  y()\n}"
        let multilineResult = TemplateEngine.expand(multiline)
        #expect(multilineResult.text == multiline)
        #expect(multilineResult.customVariables.isEmpty)
    }

    @Test(arguments: [
        #"{"a":{"b":{"c":1}}}"#,
        #"{"配置":{"子项":{"空":{}}}}"#,
        "if (a) { if (b) { if (c) { work(); }}}",
    ])
    func nestedLiteralClosuresSurviveExpansion(_ source: String) {
        let result = TemplateEngine.expand(source)
        #expect(result.text == source)
        #expect(result.customVariables.isEmpty)
    }

    @Test func escapedAndActiveVariablesInsideNestedText() {
        let source = #"{"a":{"b":"{姓名}","c":"{{clipboard}}"}} {{date}} }} "#
        let result = TemplateEngine.expand(source, clipboard: "不应读取", values: ["姓名": "小李"])
        #expect(result.text == #"{"a":{"b":"小李","c":"{clipboard}"}} {date} } "#)
        #expect(!TemplateEngine.usesClipboard(source))
        #expect(TemplateEngine.expand("{{{clipboard}}}", clipboard: "值").text == "{值}")
    }

    @Test func doubledBracesEscapeLiteralBraces() {
        let result = TemplateEngine.expand("字面量 {{date}}，变量 {date}", date: fixedDate)
        #expect(result.customVariables.isEmpty)
        let expanded = TemplateEngine.expand("{date}", date: fixedDate).text
        #expect(result.text == "字面量 {date}，变量 \(expanded)")

        let escaped = TemplateEngine.expand("{{称呼}}")
        #expect(escaped.text == "{称呼}")
        #expect(escaped.customVariables.isEmpty)
    }
}
