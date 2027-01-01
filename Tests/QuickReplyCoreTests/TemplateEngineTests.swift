import Foundation
import QuickReplyCore
import Testing

struct TemplateEngineTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func plainTemplatesOptInToTheFormEditorWithoutEnablingControlTokens() throws {
        let plain = "{#结束} {单号} / {单号=未知} {{clipboard}} {clipboard}"
        #expect(throws: TemplateEngine.Form.Problem.invalidSyntax) { try TemplateEngine.Form(plain) }
        let form = try TemplateEngine.Form(plain, allowPlainTemplate: true)
        let result = form.evaluate([:]) { "{date}" }
        #expect(result.values == ["单号": "未知"])
        #expect(result.text == "{#结束} 未知 / 未知 {clipboard} {date}")
        #expect(
            form.evaluate(["单号": "21"]) { "原文" }.text
                == TemplateEngine.expand(plain, clipboard: "原文", values: ["单号": "21"]).text)
    }

    @Test func formEvaluationKeepsNestedClausesPrivateAndValuesLiteral() throws {
        let source =
            "{#表单}{#选择:状态|已发货|已退款}{#如果:状态!=已退款}，{#单行:编号=甲}和{编号}"
            + "{#可选:备注}{#多行:说明}{clipboard}{clipboard:plain}{#结束}{#结束}"
            + "{#如果:编号!=乙}，编号可见{#结束}。{{clipboard}}"
        let form = try TemplateEngine.Form(source)
        #expect(form.defines("说明") && !form.defines("clipboard"))
        var reads = 0
        let hidden = form.evaluate(["状态": "已退款", "编号": "秘密", "备注": "是"]) {
            reads += 1
            return "绝不读取"
        }
        #expect(hidden.values == ["状态": "已退款"])
        #expect(hidden.text == "已退款。{clipboard}")
        #expect(!hidden.usesClipboard && reads == 0)
        let visible = form.evaluate(["备注": "是", "说明": "两行\n{date}"]) {
            reads += 1
            return "剪"
        }
        #expect(visible.fields.map(\.name) == ["状态", "编号", "备注", "说明"])
        #expect(visible.text == "已发货，甲和甲两行\n{date}剪剪，编号可见。{clipboard}")
        #expect(visible.usesClipboard && reads == 1)
        #expect(TemplateEngine.usesClipboard(source, values: ["备注": "是"]))
        #expect(form.evaluate(["备注": "是"], clipboard: { nil }).problem == .unavailableClipboard)
        #expect(form.evaluate(["状态": "已取消"]).problem == .invalidValue("状态"))
        #expect(form.restoredValues(["状态": "已取消", "编号": "甲", "旧": "旧"]) == ["编号": "甲"])
        #expect(TemplateEngine.expand(source, values: ["状态": "已退款"]).text == hidden.text)
    }

    @Test func formNumberToggleAndDateUseOneInstantAcrossEveryPreview() throws {
        let source = "{#表单}{#日期:当天} {#时间:时刻} {datetime} {#数值:金额=12.30} {#勾选:加急}"
        let form = try TemplateEngine.Form(source, date: fixedDate)
        let stamp = TemplateEngine.expand("{datetime}", date: fixedDate).text
        let state = form.evaluate([:])
        #expect(state.text == "\(stamp) \(stamp) 12.30 否")
        let field = try #require(state.fields.first)
        #expect(field.date(from: field.value(for: fixedDate)) != nil)
        #expect(field.date(from: "2025-02-30") == nil)
        #expect(form.evaluate(["金额": "1.2元"]).problem == .invalidValue("金额"))
        #expect(form.evaluate(["加急": "真"]).problem == .invalidValue("加急"))
        #expect(form.evaluate(["时刻": "24:10"]).problem == .invalidValue("时刻"))
        #expect(form.evaluate(["金额": "-10.2", "加急": "是"]).text == "\(stamp) \(stamp) -10.2 是")
        #expect(TemplateEngine.expandForFill("{datetime}", date: fixedDate)?.text == stamp)
        #expect(TemplateEngine.expandForFill(source, date: fixedDate)?.text == state.text)
        #expect(TemplateEngine.expandForFill("{#选择:状态|甲|乙}")?.text == "{#选择:状态|甲|乙}")
        let json = #"{"a":{"b":"{姓名}"}}"#
        #expect(try TemplateEngine.Form("{#表单}" + json).evaluate(["姓名": "甲"]).text == #"{"a":{"b":"甲"}}"#)
    }

    @Test(arguments: [
        "{#结束}", "{#如果:状态=甲}甲{#结束}", "{#可选:附言}甲", "{#选择:名称|一个}",
        "{#选择:名称|甲|甲}", "{#选择:名称|甲|}", "{#日期:日=无效}", "{#多行:名称}{#数值:名称}",
        "{#勾选:clipboard}", "{#未知:名称}", "{#如果}", "{姓名}{#如果:姓名}甲{#结束}",
    ])
    func malformedFormsNeverFillPartialReplies(_ raw: String) {
        let source = TemplateEngine.Form.prefix + raw
        #expect(throws: TemplateEngine.Form.Problem.invalidSyntax) { try TemplateEngine.Form(source) }
        #expect(TemplateEngine.expandForFill(source) == nil)
    }

    @Test func formsEnforceUTF8BudgetAndDoNotReparseAnswers() throws {
        let form = try TemplateEngine.Form("{#表单}{内容}{内容}")
        let half = String(repeating: "🤝", count: TemplateEngine.maximumFillBytes / 8)
        #expect(form.evaluate(["内容": half]).text.utf8.count == TemplateEngine.maximumFillBytes)
        let tooLong = form.evaluate(["内容": half + "!"])
        #expect(tooLong.problem == .tooLarge && tooLong.text.isEmpty)
        #expect(form.evaluate(["内容": "{clipboard}"]).text == "{clipboard}{clipboard}")
        #expect(try TemplateEngine.Form("{#表单}{#可选:提示}说明{#结束}").evaluate([:]).text.isEmpty)
    }

    @Test func formChoicesControlVisibleFieldsAndOptionalOutput() throws {
        let template = "{#表单}{#选择:状态|待发货|已发货}{#如果:状态=已发货}，单号{单号}{#结束}{#可选:提醒}，请查收{#结束}"
        let pending = try #require(TemplateEngine.expandForFill(template, values: ["状态": "待发货", "单号": "隐私"]))
        #expect(pending.text == "待发货")
        let sent = try #require(TemplateEngine.expandForFill(template, values: ["状态": "已发货", "单号": "AX1", "提醒": "是"]))
        #expect(sent.text == "已发货，单号AX1，请查收")
        #expect(sent.customVariables.isEmpty)
    }

    @Test func hiddenClipboardDoesNotRequireReadingOrCountTowardsTheBudget() throws {
        let template = "{#表单}回复{#可选:引用}{clipboard}{clipboard}{#结束}"
        #expect(!TemplateEngine.usesClipboard(template))
        let large = String(repeating: "大", count: 180_000)
        let result = try #require(TemplateEngine.expandForFill(template, clipboard: large, values: ["引用": "否"]))
        #expect(result.text == "回复")
        #expect(TemplateEngine.expandForFill(template, clipboard: large, values: ["引用": "是"]) == nil)
    }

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
