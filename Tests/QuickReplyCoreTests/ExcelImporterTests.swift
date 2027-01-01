import Foundation
import Testing
import ZIPFoundation

@testable import QuickReplyCore

struct ExcelImporterTests {
    private func fixture(_ name: String) throws -> Data {
        let url = try #require(
            Bundle.module.url(forResource: name, withExtension: "xlsx", subdirectory: "Fixtures")
        )
        return try Data(contentsOf: url)
    }

    @Test func readsHeaderColumnsAndMultilineContent() throws {
        let result = try ExcelImporter.parse(data: try fixture("phrases"))
        #expect(result.phrases.count == 5)
        #expect(result.skippedRows == 1)

        let welcome = try #require(result.phrases.first)
        #expect(welcome.group == "常用")
        #expect(welcome.title == "问候")
        #expect(welcome.content == "您好，请问有什么可以帮您？")

        let multiline = try #require(result.phrases.first { $0.title == "提交" })
        #expect(multiline.content == "第一行\n第二行")

        let untitled = try #require(result.phrases.first { $0.title == "无标题" })
        #expect(untitled.group == nil)
        #expect(untitled.content == "只有内容")
    }

    @Test func readsHeaderlessIPhraseLayout() throws {
        let result = try ExcelImporter.parse(data: try fixture("phrases-positional"))
        try #require(result.phrases.count == 2)
        #expect(result.skippedRows == 0)
        #expect(result.phrases[0].group == "常用")
        #expect(result.phrases[0].title == "欢迎")
        #expect(result.phrases[0].content == "欢迎使用 QuickReply")
    }

    @Test func doesNotTreatPhraseTextAsHeader() throws {
        let data = try workbook(rows: [
            ["常用", "Content", "第一条内容"],
            ["常用", "问候", "第二条内容"],
        ])
        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == 2)
        #expect(result.skippedRows == 0)
        #expect(result.phrases[0].title == "Content")
        #expect(result.phrases[0].content == "第一条内容")
        #expect(result.phrases[1].group == "常用")
        #expect(result.phrases[1].content == "第二条内容")
    }

    @Test(arguments: ["内容", "Content", "text"])
    func positionalBodyLabelKeepsFollowingColumns(_ label: String) throws {
        let data = try workbook(rows: [
            ["常用", "甲", "正文一"], [nil, nil, label], ["常用", "乙", "正文二"],
        ])
        let result = try ExcelImporter.parse(data: data)
        #expect(result.skippedRows == 0)
        #expect(result.phrases.map(\.content) == ["正文一", label, "正文二"])
        #expect(result.phrases.map(\.title) == ["甲", "", "乙"])
        #expect(result.phrases.map(\.group) == ["常用", nil, "常用"])
    }

    @Test func duplicateHeaderLabelsUseTheLeftmostColumn() throws {
        let data = try workbook(rows: [
            ["分类", "标题", "Name", "内容", "Content"],
            ["常用", "左侧标题", "右侧标题", "左侧内容", "右侧内容"],
        ])
        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == 1)
        #expect(result.phrases[0].title == "左侧标题")
        #expect(result.phrases[0].content == "左侧内容")
    }

    @Test(arguments: [false, true])
    func repeatedAliasesCannotOutrankACompleteHeader(reordered: Bool) throws {
        let rows = [
            ["分类", "标题", "内容"],
            ["术语", "Name", "Content", "Text", "Title"],
            ["业务", "问候", "你好"],
        ]
        let data = try workbook(
            rows: rows.map { row in
                var cells = row
                if reordered { cells.swapAt(0, 2) }
                return cells
            })
        let result = try ExcelImporter.parse(data: data)
        #expect(result.skippedRows == 0)
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == 2)
        let restored = PhraseStore(fileURL: store.fileURL)
        let exported = try PhraseStore.decodeJSON(restored.exportJSON())
        for phrases in [result.phrases, restored.phrases, exported] {
            #expect(phrases.map(\.group) == ["术语", "业务"])
            #expect(phrases.map(\.title) == ["Name", "问候"])
            #expect(phrases.map(\.content) == ["Content", "你好"])
        }
    }

    @Test(arguments: [false, true])
    func phraseLabelsCannotReplaceAnEstablishedLayout(shifted: Bool) throws {
        let rows: [[String?]] =
            shifted
            ? [
                [nil, "标题", nil, nil, "内容"],
                [nil, "欢迎", nil, nil, "欢迎您"],
                ["分类", "标题", "内容", nil, "这里是正文"],
                [nil, "结束", nil, nil, "谢谢光临"],
            ]
            : [
                ["常用", "问候", "您好"],
                ["术语", "Name", "Content"],
                ["常用", "结束", "再见"],
            ]
        let result = try ExcelImporter.parse(data: workbook(rows: rows))
        #expect(result.skippedRows == 0)
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == 3)
        let restored = PhraseStore(fileURL: store.fileURL)
        let exported = try PhraseStore.decodeJSON(restored.exportJSON())
        for phrases in [result.phrases, exported] {
            #expect(phrases.map(\.content) == (shifted ? ["欢迎您", "这里是正文", "谢谢光临"] : ["您好", "Content", "再见"]))
            #expect(phrases.map(\.title) == (shifted ? ["欢迎", "标题", "结束"] : ["问候", "Name", "结束"]))
            #expect(phrases.map(\.group) == (shifted ? [nil, nil, nil] : ["常用", "术语", "常用"]))
        }
    }

    @Test func keepsDataRowsAboveTheDetectedHeader() throws {
        let data = try workbook(rows: [
            ["常用", "前置短语", "表头之前的内容"],
            [nil, nil, nil],
            ["分类", "标题", "内容"],
            ["常用", "问候", "您好"],
        ])
        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == 2)
        #expect(result.skippedRows == 1)
        #expect(result.phrases[0].title == "前置短语")
        #expect(result.phrases[0].content == "表头之前的内容")
        #expect(result.phrases[1].title == "问候")
        #expect(result.phrases[1].content == "您好")
    }

    @Test func mergedBannerAboveHeaderDoesNotBecomeAPhrase() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>短语列表</t></is></c></row>
            <row r="2"><c r="C2" t="inlineStr"><is><t>前置正文</t></is></c></row>
            <row r="3"><c r="A3" t="inlineStr"><is><t>分类</t></is></c>
            <c r="B3" t="inlineStr"><is><t>标题</t></is></c><c r="C3" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="4"><c r="C4" t="inlineStr"><is><t>您好</t></is></c></row>
            </sheetData><mergeCells count="1"><mergeCell ref="A1:C1"/></mergeCells></worksheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet))
        #expect(result.phrases.map(\.content) == ["前置正文", "您好"])
        #expect(result.skippedRows == 1)
    }

    @Test func shiftedMergedBannerDoesNotBecomePositionalContent() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" t="inlineStr"><is><t>短语列表</t></is></c></row>
            <row r="2"><c r="C2" t="inlineStr"><is><t>分类</t></is></c>
            <c r="D2" t="inlineStr"><is><t>标题</t></is></c><c r="E2" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="3"><c r="E3" t="inlineStr"><is><t>您好</t></is></c></row>
            </sheetData><mergeCells count="1"><mergeCell ref="C1:E1"/></mergeCells></worksheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet))
        #expect(result.phrases.map(\.content) == ["您好"])
        #expect(result.skippedRows == 1)
    }

    @Test func titleRowAboveHeaderIsCountedAsSkipped() throws {
        let data = try workbook(rows: [
            ["短语列表", nil, nil],
            ["分类", "标题", "内容"],
            ["常用", "问候", "您好"],
        ])
        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == 1)
        #expect(result.skippedRows == 1)
        #expect(result.phrases[0].title == "问候")
    }

    @Test func acceptsSingleCellContentHeader() throws {
        let data = try workbook(rows: [
            ["内容"],
            ["第一条"],
            ["第二条"],
        ])
        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == 2)
        #expect(result.phrases[0].content == "第一条")
        #expect(result.phrases[1].content == "第二条")
    }

    @Test func acceptsHeaderWithUnknownExtraColumns() throws {
        let data = try workbook(rows: [
            ["分类", "标题", "内容", "备注"],
            ["常用", "问候", "您好", "忽略我"],
        ])
        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == 1)
        #expect(result.phrases[0].group == "常用")
        #expect(result.phrases[0].content == "您好")
    }

    private func numericWorkbook(_ values: [Double], code: String, id: Int = 164) throws -> Data {
        let rows = values.enumerated().map { offset, value in
            #"<row r="\#(offset + 1)"><c r="C\#(offset + 1)" s="1"><v>\#(value)</v></c></row>"#
        }.joined()
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            \(rows)
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="1"><numFmt numFmtId="164" formatCode="\(xmlEscaped(code))"/></numFmts>
            <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="\(id)" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs></styleSheet>
            """
        return try workbook(sheetXML: sheet, stylesXML: styles)
    }

    @Test(arguments: [14, 22, 164])
    func excelLeapDayKeepsEarlyDatesDistinct(id: Int) throws {
        let data = try numericWorkbook(
            [1, 2, 59, 60, 61, 62].map { Double($0) + 0.5 },
            code: "yyyy-mm-dd hh:mm:ss", id: id)
        let result = try ExcelImporter.parse(data: data)
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = .gmt
        formatter.dateStyle = .short
        formatter.timeStyle = id == 14 ? .none : (id == 22 ? .short : .medium)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let days = [(1, 1), (1, 2), (2, 28), (3, 1), (3, 2)]
        var expected = try days.map { month, day in
            let date = try #require(calendar.date(from: DateComponents(year: 1900, month: month, day: day, hour: 12)))
            return formatter.string(from: date)
        }
        formatter.dateStyle = .none
        let noon = formatter.string(from: Date(timeIntervalSince1970: 43_200))
        expected.insert(id == 14 ? "1900-02-29" : "1900-02-29 " + noon, at: 3)
        #expect(result.phrases.map(\.content) == expected)
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == 6)
        #expect(PhraseStore(fileURL: store.fileURL).phrases.map(\.content) == expected)
    }

    @Test func excelLeapDayRespectsMidnightRounding() throws {
        let justBefore = [60.0, 61.0].map { $0 - 0.25 / 86_400 }
        func contents(_ values: [Double], _ id: Int) throws -> [String] {
            let data = try numericWorkbook(values, code: "yyyy-mm-dd hh:mm:ss", id: id)
            return try ExcelImporter.parse(data: data).phrases.map(\.content)
        }
        // A date-only cell hides the time. A timestamp displays rounded seconds.
        let dates = try contents([59, 60], 14)
        let timestamps = try contents([60, 61], 164)
        #expect(try contents(justBefore, 14) == dates)
        #expect(try contents(justBefore, 164) == timestamps)
    }

    @Test(arguments: [22, 164])
    func daylightSavingDoesNotShiftWorkbookTimes(id: Int) throws {
        let data = try numericWorkbook(
            [45360.5, 45361.5, 45361.979166666664, 45362.020833333336, 45599.5],
            code: "yyyy-mm-dd hh:mm:ss", id: id)
        let result = try ExcelImporter.parse(data: data)
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateStyle = .short
        formatter.timeStyle = id == 22 ? .short : .medium
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(formatter.timeZone)
        let expected = try [(3, 9, 12, 0), (3, 10, 12, 0), (3, 10, 23, 30), (3, 11, 0, 30), (11, 3, 12, 0)].map {
            month, day, hour, minute in
            let components = DateComponents(year: 2024, month: month, day: day, hour: hour, minute: minute)
            return formatter.string(from: try #require(calendar.date(from: components)))
        }
        #expect(result.phrases.map(\.content) == expected)
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == expected.count)
        #expect(PhraseStore(fileURL: store.fileURL).phrases.map(\.content) == expected)
    }

    @Test func formatsDatePercentAndCurrencyCells() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="2"><c r="A2" s="1"><v>45292</v></c></row>
            <row r="3"><c r="A3" s="2"><v>0.5</v></c></row>
            <row r="4"><c r="A4" s="3"><v>1234.5</v></c></row>
            <row r="5"><c r="A5" s="4"><v>45292</v></c></row>
            <row r="6"><c r="A6"><v>1234.5</v></c></row>
            <row r="7"><c r="A7" s="5"><v>45292.5</v></c></row>
            <row r="8"><c r="A8" s="6"><v>45292.50034722222</v></c></row>
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="5">
            <numFmt numFmtId="164" formatCode="yyyy-mm-dd"/>
            <numFmt numFmtId="165" formatCode="0.00%"/>
            <numFmt numFmtId="166" formatCode="&quot;¥&quot;#,##0.00"/>
            <numFmt numFmtId="167" formatCode="yyyy-mm-dd hh:mm"/>
            <numFmt numFmtId="168" formatCode="yyyy-mm-dd hh:mm:ss"/>
            </numFmts>
            <cellXfs count="7">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="165" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="166" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="14" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="167" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="168" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs>
            </styleSheet>
            """
        let result = try ExcelImporter.parse(data: try workbook(sheetXML: sheet, stylesXML: styles))
        try #require(result.phrases.count == 7)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(calendar.date(from: DateComponents(year: 2024, month: 1, day: 1)))
        let dateFormatter = DateFormatter()
        dateFormatter.locale = .current
        dateFormatter.timeZone = .current
        dateFormatter.dateStyle = .short
        dateFormatter.timeStyle = .none
        #expect(result.phrases[0].content == dateFormatter.string(from: date))
        #expect(result.phrases[3].content == dateFormatter.string(from: date))

        let percentFormatter = NumberFormatter()
        percentFormatter.locale = .current
        percentFormatter.numberStyle = .percent
        percentFormatter.minimumFractionDigits = 2
        percentFormatter.maximumFractionDigits = 2
        #expect(result.phrases[1].content == percentFormatter.string(from: 0.5))

        let currencyFormatter = NumberFormatter()
        currencyFormatter.locale = .current
        currencyFormatter.numberStyle = .currency
        currencyFormatter.currencySymbol = "¥"
        currencyFormatter.minimumFractionDigits = 2
        currencyFormatter.maximumFractionDigits = 2
        #expect(result.phrases[2].content == currencyFormatter.string(from: 1234.5))

        #expect(result.phrases[4].content == "1234.5")

        var dateTimeCalendar = Calendar(identifier: .gregorian)
        dateTimeCalendar.timeZone = .current
        let dateTime = try #require(
            dateTimeCalendar.date(from: DateComponents(year: 2024, month: 1, day: 1, hour: 12)))
        let dateTimeFormatter = DateFormatter()
        dateTimeFormatter.locale = .current
        dateTimeFormatter.timeZone = .current
        dateTimeFormatter.dateStyle = .short
        dateTimeFormatter.timeStyle = .short
        #expect(result.phrases[5].content == dateTimeFormatter.string(from: dateTime))
        dateTimeFormatter.timeStyle = .medium
        #expect(result.phrases[6].content == dateTimeFormatter.string(from: dateTime.addingTimeInterval(30)))
    }

    @Test func outOfRangeStyleIndexFallsBackToTheRawValue() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="2"><c r="A2" s="9"><v>1234.5</v></c></row>
            </sheetData></worksheet>
            """
        // One cell format, but the cell asks for index 9: a malformed workbook
        // must not index past the style table.
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <cellXfs count="1">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            </cellXfs>
            </styleSheet>
            """
        let result = try ExcelImporter.parse(data: try workbook(sheetXML: sheet, stylesXML: styles))
        try #require(result.phrases.count == 1)
        #expect(result.phrases[0].content == "1234.5")
    }

    @Test func nonFiniteDateSerialFallsBackToTheRawValue() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="2"><c r="A2" s="1"><v>1e309</v></c></row>
            <row r="3"><c r="A3" s="1"><v>nan</v></c></row>
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy-mm-dd"/></numFmts>
            <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs>
            </styleSheet>
            """
        let result = try ExcelImporter.parse(data: try workbook(sheetXML: sheet, stylesXML: styles))
        try #require(result.phrases.count == 2)
        #expect(result.phrases[0].content == "1e309")
        #expect(result.phrases[1].content == "nan")
    }

    @Test(arguments: [
        ("hh:mm:ss.00", "00:01:05.10", "00:01:05.40"),
        ("mm:ss.000", "01:05.100", "01:05.400"),
        ("hh:mm:ss.0 AM/PM", "12:01:05.1 AM", "12:01:05.4 AM"),
        ("[h]:mm:ss.000", "0:01:05.100", "0:01:05.400"),
        ("[m]:ss.0", "1:05.1", "1:05.4"),
        ("[ss].00", "65.10", "65.40"),
    ])
    func fractionalSecondsSurviveImport(code: String, first: String, second: String) throws {
        let data = try numericWorkbook([65.1 / 86_400, 65.4 / 86_400], code: code)
        let result = try ExcelImporter.parse(data: data)
        #expect(result.phrases.map(\.content) == [first, second])
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == 2)
        let restored = PhraseStore(fileURL: store.fileURL)
        #expect(restored.phrases.map(\.content) == [first, second])
    }

    @Test(arguments: [
        ("hh:mm:ss.00", "00:01:00.00", "00:00:00.00"),
        ("[h]:mm:ss.00", "0:01:00.00", "24:00:00.00"),
        ("[ss].00", "60.00", "86400.00"),
    ])
    func fractionalSecondsRoundBeforeCarry(code: String, minute: String, day: String) throws {
        let data = try numericWorkbook([59.999 / 86_400, 86_399.999 / 86_400], code: code)
        let result = try ExcelImporter.parse(data: data)
        #expect(result.phrases.map(\.content) == [minute, day])
    }

    @Test(arguments: [
        ("mm:ss", 164, "01:05", "01:25"), ("hh:mm:ss", 164, "00:01:05", "00:01:25"),
        ("[m]:ss", 164, "1:05", "1:25"), ("", 45, "01:05", "01:25"),
        ("", 21, "0:01:05", "0:01:25"), ("", 19, "12:01:05 AM", "12:01:25 AM"),
        ("", 47, "0105.4", "0125.4"), ("m:ss", 164, "1:05", "1:25"),
        ("hh:mm:ss AM/PM", 164, "12:01:05 AM", "12:01:25 AM"),
    ])
    func timeSecondsSurviveDeduplication(code: String, id: Int, first: String, second: String) throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" s="1"><v>\(65.4 / 86400)</v></c></row>
            <row r="2"><c r="C2" s="1"><v>\(85.4 / 86400)</v></c></row>
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="1"><numFmt numFmtId="164" formatCode="\(code)"/></numFmts>
            <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="\(id)" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs>
            </styleSheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet, stylesXML: styles))
        #expect(result.phrases.map(\.content) == [first, second])
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == 2)
        let restored = PhraseStore(fileURL: store.fileURL)
        #expect(restored.phrases.map(\.content) == [first, second])
    }

    @Test(arguments: [
        ("[h]", "36"), ("[m]", "2160"), ("[s]", "129630"), ("[m]:ss", "2160:30"),
        (#"0\%"#, "1.50034722222222"), (#"0\h"#, "1.50034722222222"),
        ("0&quot;%&quot;", "1.50034722222222"), ("0&quot;h&quot;", "1.50034722222222"),
        ("[h]:mm:ss", "36:00:30"), ("&quot;[h]&quot;0", "1.50034722222222"), ("builtin46", "36:00:30"),
    ])
    func elapsedUnitsAndMinuteSeconds(code: String, expected: String) throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" s="1"><v>1.50034722222222</v></c></row>
            <row r="2"><c r="C2" s="1"><v>1e99</v></c></row>
            </sheetData></worksheet>
            """
        let id = code == "builtin46" ? 46 : 164
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="1"><numFmt numFmtId="164" formatCode="\(code)"/></numFmts>
            <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="\(id)" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs></styleSheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet, stylesXML: styles))
        #expect(result.phrases.map(\.content) == [expected, "1e99"])
    }

    @Test(arguments: [
        ("0.00%;-0%;0.0%", 0.1234, 2, false),
        ("0.00%;-0%;0.0%", -0.126, 0, false),
        ("0.00%;-0%;0.0%", 0.0, 1, false),
        ("0.00%;-0%", -0.126, 0, false),
        ("¥0.00;-¥0;¥0.0", 1.234, 2, true),
        ("¥0.00;-¥0;¥0.0", -12.56, 0, true),
        ("0.00%;-¥0.00", -12.56, 2, true),
        (#"0.00%\;;-¥0.00"#, -12.56, 2, true),
        ("0.00%&quot;.&quot;", 0.1234, 2, false),
        ("0.00% &quot;p.a.&quot;", 0.1234, 2, false),
        (#"0.00%\."#, 0.1234, 2, false),
        ("&quot;¥&quot;#,##0.00&quot;.&quot;", 123.45, 2, true),
        (#"¥0.00\."#, 123.45, 2, true),
    ])
    func plainFormatSectionsRespectSignAndUnit(code: String, value: Double, digits: Int, currency: Bool) throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" s="1"><v>\(value)</v></c></row>
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="1"><numFmt numFmtId="164" formatCode="\(code)"/></numFmts>
            <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs></styleSheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet, stylesXML: styles))
        let expected = NumberFormatter()
        expected.locale = .current
        expected.numberStyle = currency ? .currency : .percent
        if currency { expected.currencySymbol = "¥" }
        expected.minimumFractionDigits = digits
        expected.maximumFractionDigits = digits
        #expect(result.phrases.first?.content == expected.string(from: NSNumber(value: value)))
    }

    @Test(arguments: ["[>=1]0%;[<1]0.000%", "[Blue][<1]0.000%;[Red][>=1]0%", "[>=1]0%;0.000%"])
    func conditionalFormatsKeepDistinctPercentages(code: String) throws {
        let values = [0.502, 0.504, 1, 1.5, 1.72]
        let result = try ExcelImporter.parse(data: numericWorkbook(values, code: code))
        let formatter = NumberFormatter()
        formatter.numberStyle = .percent
        let expected = try values.map { value in
            formatter.minimumFractionDigits = value < 1 ? 3 : 0
            formatter.maximumFractionDigits = value < 1 ? 3 : 0
            return try #require(formatter.string(from: NSNumber(value: value)))
        }
        #expect(result.phrases.map(\.content) == expected)
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == values.count)
        let restored = PhraseStore(fileURL: store.fileURL)
        let exported = try PhraseStore.decodeJSON(restored.exportJSON())
        #expect(exported.map(\.content) == expected)
    }

    @Test(arguments: [
        ("[>=1]¥0.00;[<1]0.00%", 0.5), ("[Red][<=0.5]0.00%;¥0.00", 0.5),
        ("[>2]¥0.00;[=1]0.00%;[h]", 1.0), ("[<>0]¥0.00;0.00%", 0.0),
        ("[>0]¥0.00;[<-1]0.00%;[h]", -2.0), ("[>1]¥0.00;[<0]¥0;0.00%;@", 1.0),
    ])
    func conditionsSelectTheMatchingUnit(code: String, value: Double) throws {
        let result = try ExcelImporter.parse(data: numericWorkbook([value], code: code))
        let formatter = NumberFormatter()
        formatter.numberStyle = .percent
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        #expect(result.phrases.first?.content == formatter.string(from: NSNumber(value: value)))
    }

    @Test func elapsedFormatSectionsDoNotLeakAcrossSigns() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" s="1"><v>0.5</v></c></row>
            <row r="2"><c r="C2" s="2"><v>0.5</v></c></row>
            <row r="3"><c r="C3" s="2"><v>0</v></c></row>
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="2">
            <numFmt numFmtId="164" formatCode="0%;[h]"/>
            <numFmt numFmtId="165" formatCode="&quot;;&quot;[h];[m]:ss;[m]:ss"/>
            </numFmts>
            <cellXfs count="3">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="165" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs></styleSheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet, stylesXML: styles))
        let percentage = NumberFormatter.localizedString(from: 0.5, number: .percent)
        #expect(result.phrases.map(\.content) == [percentage, "12", "0:00"])
    }

    /// `[h]:mm` and month-only codes used to format to an empty string, which
    /// made the import drop the row as if the content cell were blank.
    @Test func elapsedAndMonthOnlyFormatsDoNotDropRows() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="2"><c r="A2" s="1"><v>1.5</v></c></row>
            <row r="3"><c r="A3" s="2"><v>45292</v></c></row>
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="2">
            <numFmt numFmtId="164" formatCode="[h]:mm"/>
            <numFmt numFmtId="165" formatCode="mmm"/>
            </numFmts>
            <cellXfs count="3">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="165" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs>
            </styleSheet>
            """
        let result = try ExcelImporter.parse(data: try workbook(sheetXML: sheet, stylesXML: styles))
        #expect(result.skippedRows == 0)
        try #require(result.phrases.count == 2)
        #expect(result.phrases[0].content == "36:00")
        #expect(result.phrases[1].content == "45292")
    }

    /// Excel keeps a merged region's value only in its top-left cell; the
    /// covered cells must read as that value instead of empty.
    @Test func mergedCellsRepeatTheirAnchorValue() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1">
            <c r="A1" t="inlineStr"><is><t>分类</t></is></c>
            <c r="B1" t="inlineStr"><is><t>标题</t></is></c>
            <c r="C1" t="inlineStr"><is><t>内容</t></is></c>
            </row>
            <row r="2">
            <c r="A2" t="inlineStr"><is><t>常用</t></is></c>
            <c r="B2" t="inlineStr"><is><t>问候</t></is></c>
            <c r="C2" t="inlineStr"><is><t>您好</t></is></c>
            </row>
            <row r="3">
            <c r="B3" t="inlineStr"><is><t>告别</t></is></c>
            <c r="C3" t="inlineStr"><is><t>再见</t></is></c>
            </row>
            </sheetData>
            <mergeCells count="1"><mergeCell ref="A2:A3"/></mergeCells>
            </worksheet>
            """
        let result = try ExcelImporter.parse(data: try workbook(sheetXML: sheet))
        try #require(result.phrases.count == 2)
        #expect(result.phrases[0].group == "常用")
        #expect(result.phrases[1].group == "常用")
    }

    /// A cover sheet often has text in the content column too; the real data
    /// sheet must win because it has the recognized header (and more phrases).
    @Test func prefersTheDataSheetOverACoverSheet() throws {
        let cover = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>导出说明</t></is></c></row>
            <row r="2"><c r="C2" t="inlineStr"><is><t>仅供内部使用</t></is></c></row>
            </sheetData></worksheet>
            """
        let dataSheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1">
            <c r="A1" t="inlineStr"><is><t>分类</t></is></c>
            <c r="B1" t="inlineStr"><is><t>标题</t></is></c>
            <c r="C1" t="inlineStr"><is><t>内容</t></is></c>
            </row>
            <row r="2">
            <c r="A2" t="inlineStr"><is><t>常用</t></is></c>
            <c r="B2" t="inlineStr"><is><t>问候</t></is></c>
            <c r="C2" t="inlineStr"><is><t>您好</t></is></c>
            </row>
            <row r="3">
            <c r="A3" t="inlineStr"><is><t>常用</t></is></c>
            <c r="B3" t="inlineStr"><is><t>告别</t></is></c>
            <c r="C3" t="inlineStr"><is><t>再见</t></is></c>
            </row>
            </sheetData></worksheet>
            """
        let withData = try workbook(sheetXML: dataSheet)
        let both = try replacingEntry("xl/worksheets/sheet1.xml", in: withData, with: cover)

        let result = try ExcelImporter.parse(data: both)
        try #require(result.phrases.count == 2)
        #expect(result.phrases[0].content == "您好")
        #expect(result.phrases[0].group == "常用")
    }

    @Test(arguments: [false, true])
    func bodyWhitespaceSurvivesImportAndDeduplication(rich: Bool) throws {
        let body =
            rich
            ? #"<r><t xml:space="preserve"> 正</t></r><r><t xml:space="preserve">文 </t></r>"#
            : #"<t xml:space="preserve"> 正文 </t>"#
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" t="inlineStr"><is>\(body)</is></c></row>
            <row r="2"><c r="C2" t="inlineStr"><is><t>正文</t></is></c></row>
            <row r="3"><c r="C3" t="inlineStr"><is><t xml:space="preserve">   </t></is></c></row>
            </sheetData></worksheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet))
        #expect(result.skippedRows == 1)
        let store = try TestSupport.makeStore()
        #expect(store.importUnique(result.phrases).added == 2)
        #expect(store.importUnique(result.phrases).skipped == 2)
        let restored = PhraseStore(fileURL: store.fileURL)
        #expect(restored.phrases.map(\.content) == [" 正文 ", "正文"])
    }

    /// Inline strings can be split into formatting runs; the cell must read
    /// as the concatenation instead of an empty string.
    @Test func inlineRichTextRunsAreJoinedInsteadOfDropped() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="2"><c r="A2" t="inlineStr"><is><r><rPr><b/></rPr><t>加粗</t></r><r><t>普通</t></r></is></c></row>
            </sheetData></worksheet>
            """
        let result = try ExcelImporter.parse(data: try workbook(sheetXML: sheet))
        try #require(result.phrases.count == 1)
        #expect(result.phrases[0].content == "加粗普通")
    }

    /// Workbooks saved with the 1904 date system store serials 1462 days later
    /// than the default 1900 system; reading them as 1900 shifts dates by years.
    @Test(arguments: [false, true])
    func datesInThe1904SystemAreShiftedBack(withRichText: Bool) throws {
        let row = """
            <row r="4"><c r="A4" t="inlineStr"><is>
            <r><t xml:space="preserve"> 甲</t></r><r><t xml:space="preserve">乙 </t></r>
            </is></c></row>
            """
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="A1" t="inlineStr"><is><t>内容</t></is></c></row>
            <row r="2"><c r="A2" s="1"><v>0</v></c></row>
            <row r="3"><c r="A3" s="1"><v>1</v></c></row>
            \(withRichText ? row : "")
            <row r="5"><c r="A5" s="1"><v>59</v></c></row>
            <row r="6"><c r="A6" s="1"><v>60</v></c></row>
            </sheetData></worksheet>
            """
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy-mm-dd"/></numFmts>
            <cellXfs count="2">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs>
            </styleSheet>
            """
        let workbookXML = """
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><workbookPr date1904="1"/><sheets><sheet name="短语" sheetId="2" r:id="rId2"/></sheets></workbook>
            """
        let withSheet = try workbook(sheetXML: sheet, stylesXML: styles)
        let data = try replacingEntry("xl/workbook.xml", in: withSheet, with: workbookXML)

        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == (withRichText ? 5 : 4))
        if withRichText {
            #expect(result.phrases[2].content == " 甲乙 ")
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let first = try #require(
            calendar.date(from: DateComponents(year: 1904, month: 1, day: 1)))
        let second = try #require(
            calendar.date(from: DateComponents(year: 1904, month: 1, day: 2)))
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = .current
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        #expect(result.phrases[0].content == formatter.string(from: first))
        #expect(result.phrases[1].content == formatter.string(from: second))
        let leapDay = try #require(calendar.date(from: DateComponents(year: 1904, month: 2, day: 29)))
        let march = try #require(calendar.date(from: DateComponents(year: 1904, month: 3, day: 1)))
        #expect(
            result.phrases.suffix(2).map(\.content) == [formatter.string(from: leapDay), formatter.string(from: march)])
    }

    @Test(arguments: [false, true])
    func emptyPatternFillPreservesNumberFormats(custom: Bool) throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" s="1"><v>45292.5</v></c></row>
            <row r="2"><c r="C2" s="2"><v>0.5</v></c></row>
            <row r="3"><c r="C3" s="3"><v>0.75</v></c></row>
            </sheetData></worksheet>
            """
        let formats =
            custom
            ? #"<numFmts count="1"><numFmt numFmtId="164" formatCode="0.00%"/></numFmts>"#
            : #"<numFmts count="0"/>"#
        let styles = """
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            \(formats)
            <fills count="2"><fill><patternFill/></fill><fill><patternFill patternType="gray125"/></fill></fills>
            <cellXfs count="3">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
            <xf numFmtId="22" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            <xf numFmtId="\(custom ? 164 : 10)" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
            </cellXfs></styleSheet>
            """
        let explicit = styles.replacingOccurrences(of: "<patternFill/>", with: #"<patternFill patternType="none"/>"#)
        let reference = try ExcelImporter.parse(data: workbook(sheetXML: sheet, stylesXML: explicit))
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet, stylesXML: styles))
        try #require(reference.phrases.count == 3)
        #expect(reference.phrases[0].content != "45292.5")
        #expect(reference.phrases[1].content != "0.5")
        #expect(reference.phrases[2].content == "0.75")
        #expect(result.phrases.map(\.content) == reference.phrases.map(\.content))
    }

    @Test func corruptStylesFallBackToRawValuesInsteadOfFailingImport() throws {
        let data = try replacingEntry("xl/styles.xml", in: try fixture("phrases"), with: "not xml")
        let result = try ExcelImporter.parse(data: data)
        try #require(result.phrases.count == 5)
        #expect(result.phrases[0].content == "您好，请问有什么可以帮您？")
    }

    @Test(arguments: ["D1:XFE1", "D0:F1", "D1:F1048577", "D1::F2", "D1:ß2", "D1:ZZZZZZZZZZZZZZZZ1"])
    func invalidMergedAddressesAreRejected(_ range: String) throws {
        let data = try mergedWorkbook(range)
        #expect(throws: ExcelImportError.unreadable) { try ExcelImporter.parse(data: data) }
    }

    @Test func maximumLegalMergedAddressIsAccepted() throws {
        let result = try ExcelImporter.parse(data: mergedWorkbook("C1:XFD1048576"))
        #expect(result.phrases.map(\.content) == ["正文"])
    }

    private func mergedWorkbook(_ range: String) throws -> Data {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" t="inlineStr"><is><t>正文</t></is></c></row>
            </sheetData><mergeCells count="1"><mergeCell ref="\(range)"/></mergeCells></worksheet>
            """
        return try workbook(sheetXML: sheet)
    }

    @Test func rejectsNonXLSXData() {
        #expect(throws: ExcelImportError.self) {
            try ExcelImporter.parse(data: Data("not a zip".utf8))
        }
    }

    @Test func rejectsOversizedFiles() {
        let data = Data(count: 20 * 1024 * 1024 + 1)
        #expect(throws: ExcelImportError.tooLarge) {
            try ExcelImporter.parse(data: data)
        }
    }

    @Test func rejectsArchiveThatExpandsBeyondTheLimit() throws {
        let payload = Data(repeating: 7, count: 100)
        let archive = try Archive(data: Data(), accessMode: .create)
        try archive.addEntry(
            with: "xl/worksheets/sheet1.xml",
            type: .file,
            uncompressedSize: Int64(payload.count),
            compressionMethod: .deflate
        ) { position, size in
            payload.subdata(in: Int(position)..<(Int(position) + size))
        }
        let data = try #require(archive.data)

        #expect(throws: ExcelImportError.tooLarge) {
            try ExcelImporter.parse(data: data, maxUncompressedSize: 50)
        }
    }

    @Test func rejectsArchiveWhoseDeclaredSizeHidesActualExpansion() throws {
        let payload = Data(repeating: 7, count: 100)
        let archive = try Archive(data: Data(), accessMode: .create)
        try archive.addEntry(
            with: "xl/worksheets/sheet1.xml",
            type: .file,
            uncompressedSize: Int64(payload.count),
            compressionMethod: .deflate
        ) { position, size in
            payload.subdata(in: Int(position)..<(Int(position) + size))
        }
        var data = try #require(archive.data)
        let centralDirectorySignature = Data([0x50, 0x4b, 0x01, 0x02])
        let centralDirectoryEntry = try #require(data.range(of: centralDirectorySignature))
        let declaredSizeRange = (centralDirectoryEntry.lowerBound + 24)..<(centralDirectoryEntry.lowerBound + 28)
        data.replaceSubrange(declaredSizeRange, with: Data(repeating: 0, count: 4))

        let tamperedArchive = try Archive(data: data, accessMode: .read)
        #expect(tamperedArchive.map(\.uncompressedSize) == [0])
        #expect(throws: ExcelImportError.tooLarge) {
            try ExcelImporter.parse(data: data, maxUncompressedSize: 50)
        }
    }

    @Test func rejectsArchivesWithTooManyEntries() throws {
        let archive = try Archive(data: Data(), accessMode: .create)
        for index in 0...4_096 {
            try archive.addEntry(
                with: "xl/worksheets/sheet\(index).xml",
                type: .file,
                uncompressedSize: Int64(0),
                compressionMethod: .none
            ) { _, _ in Data() }
        }
        let data = try #require(archive.data)

        #expect(throws: ExcelImportError.tooLarge) {
            try ExcelImporter.parse(data: data)
        }
    }

    @Test func declaredSizeSumCannotWrapPastTheLimit() {
        #expect(!ExcelImporter.expandedSizeWithinLimit([UInt64.max, 1], limit: 1024))
        #expect(!ExcelImporter.expandedSizeWithinLimit([UInt64.max], limit: Int.max))
        #expect(ExcelImporter.expandedSizeWithinLimit([512, 512], limit: 1024))
        #expect(!ExcelImporter.expandedSizeWithinLimit([512, 513], limit: 1024))
    }

    @Test func negativeExpandedLimitIsRejectedWithoutTrapping() {
        #expect(!ExcelImporter.expandedSizeWithinLimit([1], limit: -1))
        #expect(ExcelImporter.expandedSizeWithinLimit([], limit: -1))
    }

    /// Rebuilds the archive with one entry replaced or added, to simulate a
    /// corrupt part inside an otherwise valid workbook.
    private func replacingEntry(_ path: String, in data: Data, with replacement: String) throws -> Data {
        let source = try Archive(data: data, accessMode: .read)
        let output = try Archive(data: Data(), accessMode: .create)
        var replaced = false
        func write(_ path: String, _ contents: Data) throws {
            try output.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(contents.count),
                compressionMethod: .deflate
            ) { position, size in
                contents.subdata(in: Int(position)..<(Int(position) + size))
            }
        }
        for entry in source {
            var contents = Data()
            if entry.path == path {
                contents = Data(replacement.utf8)
                replaced = true
            } else {
                _ = try source.extract(entry, consumer: { contents.append($0) })
            }
            try write(entry.path, contents)
        }
        if !replaced {
            try write(path, Data(replacement.utf8))
        }
        return try #require(output.data)
    }

    /// Builds a workbook whose data sheet holds `rows` as inline strings; an
    /// empty slot leaves the cell out. `nil` marks a missing cell.
    private func workbook(rows: [[String?]]) throws -> Data {
        let body = rows.enumerated().map { (rowIndex, cells) in
            let cellXML = cells.enumerated().compactMap { (columnIndex, value) -> String? in
                guard let value else { return nil }
                let reference = "\(columnName(columnIndex))\(rowIndex + 1)"
                return
                    "<c r=\"\(reference)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscaped(value))</t></is></c>"
            }.joined()
            return "<row r=\"\(rowIndex + 1)\">\(cellXML)</row>"
        }.joined()
        let sheet =
            "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
            + "<sheetData>\(body)</sheetData></worksheet>"
        return try replacingEntry("xl/worksheets/sheet2.xml", in: try fixture("phrases"), with: sheet)
    }

    private func workbook(sheetXML: String, stylesXML: String) throws -> Data {
        let withSheet = try workbook(sheetXML: sheetXML)
        return try replacingEntry("xl/styles.xml", in: withSheet, with: stylesXML)
    }

    private func workbook(sheetXML: String) throws -> Data {
        try replacingEntry("xl/worksheets/sheet2.xml", in: try fixture("phrases"), with: sheetXML)
    }

    private func columnName(_ index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var number = index + 1
        var name = ""
        while number > 0 {
            name = String(letters[(number - 1) % 26]) + name
            number = (number - 1) / 26
        }
        return name
    }

    private func xmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    @Test(arguments: ["-1", "abc", "999999999999999999999", "888888"])
    func invalidSharedStringFailsTheWholeImport(_ index: String) throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" t="inlineStr"><is><t>有效正文</t></is></c></row>
            <row r="2"><c r="C2" t="s"><v>\(index)</v></c></row>
            </sheetData></worksheet>
            """
        let data = try workbook(sheetXML: sheet)
        #expect(throws: ExcelImportError.unreadable) { try ExcelImporter.parse(data: data) }
    }

    @Test func blankSharedCellHasNoIndexToResolve() throws {
        let sheet = """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
            <row r="1"><c r="C1" t="inlineStr"><is><t>有效正文</t></is></c></row>
            <row r="2"><c r="C2" t="s"/></row>
            </sheetData></worksheet>
            """
        let result = try ExcelImporter.parse(data: workbook(sheetXML: sheet))
        #expect(result.phrases.map(\.content) == ["有效正文"])
        #expect(result.skippedRows == 1)
    }

    @Test func rejectsCorruptSharedStringsInsteadOfImportingEmptyRows() throws {
        let data = try replacingEntry(
            "xl/sharedStrings.xml", in: try fixture("phrases"), with: "this is not xml")
        #expect(throws: ExcelImportError.unreadable) {
            try ExcelImporter.parse(data: data)
        }
    }

    @Test func corruptWorksheetIsReportedInsteadOfSilentlySkipped() throws {
        let data = try replacingEntry(
            "xl/worksheets/sheet2.xml", in: try fixture("phrases"), with: "this is not xml")
        #expect(throws: ExcelImportError.unreadable) {
            try ExcelImporter.parse(data: data)
        }
    }

    @Test func rejectsWorkbookWithoutPhrases() throws {
        #expect(throws: ExcelImportError.empty) {
            try ExcelImporter.parse(data: try fixture("empty"))
        }
    }
}
