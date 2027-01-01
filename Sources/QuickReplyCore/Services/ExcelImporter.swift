import CoreXLSX
import Foundation
import XMLCoder
import ZIPFoundation

public struct ExcelImportResult: Equatable, Sendable {
    public let phrases: [Phrase]
    public let skippedRows: Int

    public init(phrases: [Phrase], skippedRows: Int) {
        self.phrases = phrases
        self.skippedRows = skippedRows
    }
}

public enum ExcelImportError: LocalizedError, Equatable {
    case tooLarge
    case unreadable
    case noWorksheet
    case empty

    public var errorDescription: String? {
        switch self {
        case .tooLarge: return "Excel 文件过大（压缩包超过 20 MB 或解压后超过 64 MB）"
        case .unreadable: return "无法读取 Excel 文件，请确认它是 .xlsx 格式"
        case .noWorksheet: return "Excel 中没有可读取的工作表"
        case .empty: return "Excel 中没有可导入的短语"
        }
    }
}

/// Reads phrases from an .xlsx export. Accepts the iPhrase layout
/// (分类 / 标题 / 内容, in that order) and recognizes those headers in any column.
public enum ExcelImporter {
    private enum Column: CaseIterable {
        case group
        case title
        case content
    }

    public static let maxFileSize = 20 * 1024 * 1024
    /// A 20 MB zip can expand to gigabytes of XML; cap declared and actual output before CoreXLSX parses it.
    public static let maxUncompressedSize = 64 * 1024 * 1024
    private static let maxArchiveEntryCount = 4_096

    public static func parse(
        data: Data,
        maxUncompressedSize: Int = ExcelImporter.maxUncompressedSize
    ) throws -> ExcelImportResult {
        guard data.count <= maxFileSize else { throw ExcelImportError.tooLarge }

        let archive: Archive
        do {
            archive = try Archive(data: data, accessMode: .read)
        } catch {
            throw ExcelImportError.unreadable
        }
        try validateArchive(archive, maxUncompressedSize: maxUncompressedSize)

        let file: XLSXFile
        do {
            file = try XLSXFile(data: data)
        } catch {
            throw ExcelImportError.unreadable
        }

        let paths: [String]
        do {
            paths = try file.parseWorksheetPaths()
        } catch {
            throw ExcelImportError.unreadable
        }
        guard !paths.isEmpty else { throw ExcelImportError.noWorksheet }

        // `parseSharedStrings()` returns nil only when the part is absent; a
        // decode failure means the workbook is corrupt and rows would be lost.
        let sharedStrings: SharedStrings?
        do {
            sharedStrings = try file.parseSharedStrings()
        } catch {
            throw ExcelImportError.unreadable
        }

        let styles = decodePart(NumericStyles.self, path: "xl/styles.xml", archive: archive)
        let date1904 = uses1904DateSystem(archive: archive)

        // A workbook may lead with a cover or notes sheet that also contains
        // text; pick the most promising sheet instead of the first parseable one.
        var best: SheetCandidate?
        for path in paths {
            let worksheet: Worksheet
            do {
                worksheet = try file.parseWorksheet(at: path)
            } catch {
                throw ExcelImportError.unreadable
            }
            let inlineRuns = inlineRichTextRuns(in: worksheet, archive: archive, path: path)
            guard
                let candidate = try parse(
                    worksheet: worksheet,
                    sharedStrings: sharedStrings,
                    styles: styles,
                    inlineRuns: inlineRuns,
                    date1904: date1904)
            else { continue }
            if isPreferred(candidate, over: best) { best = candidate }
        }
        guard let best else { throw ExcelImportError.empty }
        return best.result
    }

    /// Sheets with a recognized header win; otherwise the sheet with more
    /// phrases wins, and a tie keeps the sheet that appears first.
    private static func isPreferred(_ candidate: SheetCandidate, over current: SheetCandidate?) -> Bool {
        guard let current else { return true }
        if candidate.hasHeader != current.hasHeader { return candidate.hasHeader }
        return candidate.result.phrases.count > current.result.phrases.count
    }

    private struct SheetCandidate {
        let result: ExcelImportResult
        let hasHeader: Bool
    }

    private static func validateArchive(_ archive: Archive, maxUncompressedSize: Int) throws {
        guard maxUncompressedSize >= 0 else { throw ExcelImportError.tooLarge }
        var declaredSizes: [UInt64] = []
        var entryCount = 0

        for entry in archive {
            entryCount += 1
            guard entryCount <= maxArchiveEntryCount else { throw ExcelImportError.tooLarge }
            declaredSizes.append(entry.uncompressedSize)
        }
        guard expandedSizeWithinLimit(declaredSizes, limit: maxUncompressedSize) else {
            throw ExcelImportError.tooLarge
        }

        var actualSize = 0
        do {
            for entry in archive {
                _ = try archive.extract(entry, bufferSize: 16 * 1024, skipCRC32: true) { chunk in
                    let (sum, overflow) = actualSize.addingReportingOverflow(chunk.count)
                    guard !overflow, sum <= maxUncompressedSize else { throw ExcelImportError.tooLarge }
                    actualSize = sum
                }
            }
        } catch let error as ExcelImportError {
            throw error
        } catch {
            throw ExcelImportError.unreadable
        }
    }

    /// A ZIP64 header can declare sizes whose sum wraps; check for overflow
    /// before adding and reject negative limits instead of trapping in UInt64.
    static func expandedSizeWithinLimit(_ sizes: [UInt64], limit: Int) -> Bool {
        let maxSize = UInt64(clamping: limit)
        var expanded: UInt64 = 0
        for size in sizes {
            let (sum, overflow) = expanded.addingReportingOverflow(size)
            guard !overflow, sum <= maxSize else { return false }
            expanded = sum
        }
        return true
    }

    private static func parse(
        worksheet: Worksheet,
        sharedStrings: SharedStrings?,
        styles: NumericStyles?,
        inlineRuns: [String: String],
        date1904: Bool
    ) throws -> SheetCandidate? {
        let rows = (worksheet.data?.rows ?? []).sorted { $0.reference < $1.reference }
        guard !rows.isEmpty else { return nil }

        let merges = try mergedRanges(in: worksheet)
        var rowCells: [UInt: [String: String]] = [:]
        for row in rows {
            rowCells[row.reference] = try cellsByColumn(
                row,
                sharedStrings: sharedStrings,
                styles: styles,
                inlineRuns: inlineRuns,
                date1904: date1904)
        }
        func cells(for row: Row, columns: [String]? = nil) -> [String: String] {
            applyingMerges(
                rowCells[row.reference] ?? [:],
                row: row.reference,
                merges: merges,
                columns: columns,
                rowCells: rowCells
            )
        }

        // Allow a title row above the header, but only scan a few rows and
        // rank distinct fields so repeated aliases cannot outweigh a complete header.
        var headerIndex: Int?
        var headerMapping: [Column: String]?
        var hasPositionalContent = false
        for (index, row) in rows.prefix(5).enumerated() {
            let values = cells(for: row)
            if let candidate = headerCandidate(cells: values, afterData: hasPositionalContent),
                candidate.count > (headerMapping?.count ?? 0)
            {
                headerIndex = index
                headerMapping = candidate
                if candidate.count == Column.allCases.count { break }
                continue
            }
            // Once a mapped table has data, later phrase values cannot change its columns.
            let contentColumn = headerMapping?[.content] ?? "C"
            if let body = values[contentColumn], !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if headerMapping != nil { break }
                hasPositionalContent = true
            }
        }

        // Rows above a detected header may be data in a headerless sheet that
        // looked like a header; parse them positionally instead of dropping them.
        var dataRows: [(row: Row, header: [Column: String]?)] = []
        if let headerIndex, let headerMapping {
            dataRows += rows.prefix(headerIndex).map { (row: $0, header: nil as [Column: String]?) }
            dataRows += rows.dropFirst(headerIndex + 1).map { (row: $0, header: headerMapping) }
        } else {
            dataRows = rows.map { (row: $0, header: nil as [Column: String]?) }
        }

        var phrases: [Phrase] = []
        var skippedRows = 0
        for (row, header) in dataRows {
            // A shifted table's banner can itself start in the positional content column.
            if header == nil, let headerMapping, headerMapping.count > 1,
                merges.contains(where: { merge in
                    merge.rows.contains(row.reference) && merge.first == "C"
                        && headerMapping.values.allSatisfy {
                            !columnBefore($0, merge.first) && !columnBefore(merge.last, $0)
                        }
                })
            {
                skippedRows += 1
                continue
            }
            // Above a recognized header, keep vertical merges but do not spread a banner into column C.
            let columns = header.map { Array($0.values) } ?? (headerIndex == nil ? ["A", "B", "C"] : nil)
            let cells = cells(for: row, columns: columns)
            let group: String
            let title: String
            let rawContent: String
            if let header {
                group = header[.group].flatMap { cells[$0] } ?? ""
                title = header[.title].flatMap { cells[$0] } ?? ""
                rawContent = header[.content].flatMap { cells[$0] } ?? ""
            } else {
                group = cells["A"] ?? ""
                title = cells["B"] ?? ""
                rawContent = cells["C"] ?? ""
            }

            guard !rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                skippedRows += 1
                continue
            }

            let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
            phrases.append(
                Phrase(
                    title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                    content: rawContent,
                    group: trimmedGroup.isEmpty ? nil : trimmedGroup
                )
            )
        }
        guard !phrases.isEmpty else { return nil }
        return SheetCandidate(
            result: ExcelImportResult(phrases: phrases, skippedRows: skippedRows),
            hasHeader: headerIndex != nil
        )
    }

    /// Scans left to right so duplicate labels resolve to the same column on
    /// every run. A lone content label is trusted only when the row has no other
    /// cells; otherwise it is more likely phrase data than a header.
    private static func headerCandidate(
        cells: [String: String], afterData: Bool
    ) -> [Column: String]? {
        var map: [Column: String] = [:]
        var labelCount = 0
        for column in cells.keys.sorted(by: columnBefore) {
            guard let field = headerField(for: cells[column] ?? "") else { continue }
            labelCount += 1
            if map[field] == nil { map[field] = column }
        }
        // A header is only trusted when it names the content column; otherwise
        // fall back to the iPhrase positional layout.
        guard map[.content] != nil else { return nil }
        let nonEmptyCount = cells.values.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
        guard labelCount >= 2 || nonEmptyCount == 1 else { return nil }
        // Preserve a complete header after introductory rows, but never consume a partial match in phrase data.
        if afterData && (map.count != Column.allCases.count || labelCount != nonEmptyCount) { return nil }
        return map
    }

    private static func headerField(for value: String) -> Column? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "分类", "分组", "category", "group": return .group
        case "标题", "title", "name": return .title
        case "内容", "content", "text": return .content
        default: return nil
        }
    }

    /// Excel columns sort by letter count first: Z < AA < AB.
    private static func columnBefore(_ lhs: String, _ rhs: String) -> Bool {
        lhs.count == rhs.count ? lhs < rhs : lhs.count < rhs.count
    }

    private struct MergedRange {
        let first: String
        let last: String
        let rows: ClosedRange<UInt>
    }

    private static func mergedRanges(in worksheet: Worksheet) throws -> [MergedRange] {
        try (worksheet.mergeCells?.items ?? []).map { cell in
            let parts = cell.reference.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                let start = cellPosition(parts[0]),
                let end = cellPosition(parts[1])
            else { throw ExcelImportError.unreadable }
            let reversed = columnBefore(end.column, start.column)
            return MergedRange(
                first: reversed ? end.column : start.column,
                last: reversed ? start.column : end.column,
                rows: min(start.row, end.row)...max(start.row, end.row))
        }
    }

    private static func cellPosition(_ reference: Substring) -> (column: String, row: UInt)? {
        guard reference.utf8.count <= 10 else { return nil }
        let letters = reference.prefix { $0.isASCII && $0.isLetter }
        let digits = reference.dropFirst(letters.count)
        guard (1...3).contains(letters.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
            let row = UInt(digits), (1...1_048_576).contains(row)
        else { return nil }
        let column = letters.uppercased()
        guard !columnBefore("XFD", column) else { return nil }
        return (column, row)
    }

    // Header detection needs the anchor. Only resolve the requested data
    // columns even if the merged range spans an entire worksheet.
    private static func applyingMerges(
        _ cells: [String: String],
        row: UInt,
        merges: [MergedRange],
        columns: [String]?,
        rowCells: [UInt: [String: String]]
    ) -> [String: String] {
        guard !merges.isEmpty else { return cells }
        var result = cells
        for merge in merges where merge.rows.contains(row) {
            guard let value = rowCells[merge.rows.lowerBound]?[merge.first],
                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            for letters in columns ?? [merge.first] {
                guard !columnBefore(letters, merge.first), !columnBefore(merge.last, letters) else { continue }
                if (result[letters] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result[letters] = value
                }
            }
        }
        return result
    }

    private static func cellsByColumn(
        _ row: Row,
        sharedStrings: SharedStrings?,
        styles: NumericStyles?,
        inlineRuns: [String: String],
        date1904: Bool
    ) throws -> [String: String] {
        var result: [String: String] = [:]
        for cell in row.cells {
            var text = try text(
                of: cell,
                sharedStrings: sharedStrings,
                styles: styles,
                date1904: date1904)
            if text.isEmpty, let runs = inlineRuns[cell.reference.description] { text = runs }
            result[cell.reference.column.value] = text
        }
        return result
    }

    /// `workbookPr@date1904` moves the serial epoch to 1904-01-01; such
    /// workbooks store every date 1462 days later than the 1900 system.
    private static func uses1904DateSystem(archive: Archive) -> Bool {
        let workbook = decodePart(WorkbookDateSystem.self, path: "xl/workbook.xml", archive: archive)
        return workbook?.properties?.date1904 ?? false
    }

    private static func decodePart<T: Decodable>(_ type: T.Type, path: String, archive: Archive) -> T? {
        guard let entry = archive[path] else { return nil }
        var xml = Data()
        guard (try? archive.extract(entry, bufferSize: 16 * 1024) { xml.append($0) }) != nil
        else { return nil }
        let decoder = XMLDecoder()
        decoder.trimValueWhitespaces = false
        decoder.shouldProcessNamespaces = true
        return try? decoder.decode(type, from: xml)
    }

    private struct WorkbookDateSystem: Decodable {
        let properties: Properties?

        enum CodingKeys: String, CodingKey {
            case properties = "workbookPr"
        }

        struct Properties: Decodable {
            let date1904: Bool?
        }
    }

    /// CoreXLSX's `InlineString` only keeps a direct `<is><t>`; a cell split
    /// into formatting runs (`<is><r><t>`) decodes as empty, so recover those
    /// runs from the raw XML with the decoder CoreXLSX itself uses.
    private static func inlineRichTextRuns(
        in worksheet: Worksheet,
        archive: Archive,
        path: String
    ) -> [String: String] {
        let hasRunOnlyCells = (worksheet.data?.rows ?? []).contains { row in
            row.cells.contains { $0.type == .inlineStr && $0.inlineString?.text == nil }
        }
        guard hasRunOnlyCells else { return [:] }
        // CoreXLSX returns root-relative paths ("/xl/..."); archive entries have no leading slash.
        let entryPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let sheet = decodePart(RichTextSheet.self, path: entryPath, archive: archive)
        else { return [:] }

        var runs: [String: String] = [:]
        for row in sheet.data?.rows ?? [] {
            for cell in row.cells {
                guard let inline = cell.inlineString, inline.text == nil, !inline.runs.isEmpty
                else { continue }
                runs[cell.reference] = inline.runs.compactMap(\.text).joined()
            }
        }
        return runs
    }

    private struct RichTextSheet: Decodable {
        let data: SheetData?

        enum CodingKeys: String, CodingKey {
            case data = "sheetData"
        }

        struct SheetData: Decodable {
            let rows: [Row]

            enum CodingKeys: String, CodingKey {
                case rows = "row"
            }
        }

        struct Row: Decodable {
            let cells: [Cell]

            enum CodingKeys: String, CodingKey {
                case cells = "c"
            }
        }

        struct Cell: Decodable {
            let reference: String
            let inlineString: InlineString?

            enum CodingKeys: String, CodingKey {
                case reference = "r"
                case inlineString = "is"
            }
        }

        struct InlineString: Decodable {
            let text: String?
            let runs: [Run]

            enum CodingKeys: String, CodingKey {
                case text = "t"
                case runs = "r"
            }
        }

        struct Run: Decodable {
            let text: String?

            enum CodingKeys: String, CodingKey {
                case text = "t"
            }
        }
    }

    private static func text(
        of cell: Cell,
        sharedStrings: SharedStrings?,
        styles: NumericStyles?,
        date1904: Bool
    ) throws -> String {
        if cell.type == .sharedString {
            guard let rawIndex = cell.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                !rawIndex.isEmpty
            else { return "" }
            guard let index = Int(rawIndex), let sharedStrings,
                sharedStrings.items.indices.contains(index)
            else { throw ExcelImportError.unreadable }
            let item = sharedStrings.items[index]
            if let text = item.text { return text }
            return item.richText.compactMap(\.text).joined()
        }
        if let inline = cell.inlineString?.text { return inline }
        guard let raw = cell.value else { return "" }
        guard let index = cell.styleIndex, let styles,
            let formats = styles.cellXfs?.items, formats.indices.contains(index)
        else { return raw }
        return formattedText(raw: raw, format: formats[index], styles: styles, date1904: date1904) ?? raw
    }

    // Decode only CoreXLSX's numeric tables. Its full Styles model requires patternType even on an empty fill.
    private struct NumericStyles: Decodable {
        let cellXfs: CellFormats?
        let numFmts: NumberFormats?
    }

    // Built-in number format ids from the OOXML spec.
    private static let builtinDateFormatIds: Set<Int> = [
        14, 15, 16, 17, 18, 19, 20, 21, 22,
        27, 28, 29, 30, 31, 32, 33, 34, 35, 36,
        45, 46, 47, 50, 51, 52, 53, 54, 55, 56, 57, 58,
    ]
    private static let builtinTimeFormatIds: Set<Int> = [18, 19, 20, 21, 22, 45, 46, 47]
    private static let builtinTimeOnlyFormatIds: Set<Int> = [18, 19, 20, 21, 45, 46, 47]
    private static let builtinPercentFormatIds: Set<Int> = [9, 10]
    private static let builtinCurrencyFormatIds: Set<Int> = [5, 6, 7, 8, 42, 43, 44]
    private static let currencySymbols = ["$", "¥", "€", "£", "￥"]

    /// Excel stores dates, percentages and currency as raw numbers whose visible
    /// form lives in the cell style; reproduce that form instead of importing
    /// `45292` or `0.5`.
    private static func formattedText(
        raw: String,
        format: Format,
        styles: NumericStyles,
        date1904: Bool
    ) -> String? {
        let rawCode = styles.numFmts?.items.first { $0.id == format.numberFormatId }?.formatCode
        let code = rawCode.map { numericSection($0, for: raw) }
        // Recognize durations before date detection strips bracketed units.
        if let duration = code ?? (format.numberFormatId == 46 ? "[h]:mm:ss" : nil),
            duration.contains("["), let serial = Double(raw),
            let elapsed = formatElapsedTime(serial: serial, code: duration)
        {
            return elapsed
        }
        if builtinDateFormatIds.contains(format.numberFormatId) || (code.map(isDateCode) ?? false) {
            guard let serial = Double(raw), serial.isFinite,
                (-1_000_000...10_000_000).contains(serial)
            else { return nil }
            if let clock = formatClock(serial: serial, code: code, formatId: format.numberFormatId) {
                return clock
            }
            return formatDate(serial, date1904: date1904, code: code, formatId: format.numberFormatId)
        }
        if builtinPercentFormatIds.contains(format.numberFormatId)
            || (code.map { strippedLiterals($0).contains("%") } ?? false)
        {
            guard let value = Double(raw) else { return nil }
            return formatPercent(value, code: code, formatId: format.numberFormatId)
        }
        if builtinCurrencyFormatIds.contains(format.numberFormatId)
            || (code.flatMap(currencySymbol) != nil)
        {
            guard let value = Double(raw) else { return nil }
            return formatCurrency(value, code: code, formatId: format.numberFormatId)
        }
        return nil
    }

    /// Conditions take precedence over the usual positive, negative and zero sections.
    private static func numericSection(_ code: String, for raw: String) -> String {
        guard code.contains(";") || code.contains("["), let value = Double(raw),
            let tokens = try? NSRegularExpression(pattern: #""[^"]*"|\\.|;"#)
        else { return code }
        let separators = tokens.matches(in: code, range: NSRange(code.startIndex..., in: code))
            .compactMap { Range($0.range, in: code) }
            .filter { code[$0] == ";" }
        var sections: [String] = []
        var start = code.startIndex
        for separator in separators.prefix(3) {
            sections.append(String(code[start..<separator.lowerBound]))
            start = separator.upperBound
        }
        if sections.count < 3 { sections.append(String(code[start...])) }
        if code.contains("[") {
            var conditional = false
            for section in sections {
                if let matches = matchesCondition(in: section, value: value) {
                    if matches { return section }
                    conditional = true
                } else if conditional {
                    return section
                }
            }
            if conditional { return "" }
        }
        if value < 0, sections.count > 1 { return sections[1] }
        if value == 0, sections.count > 2 { return sections[2] }
        return sections[0]
    }

    private static func matchesCondition(in section: String, value: Double) -> Bool? {
        let text = unquotedFormat(section)
        guard let range = text.range(of: #"\[[<>=][^\]]+\]"#, options: .regularExpression) else { return nil }
        let condition = text[range].dropFirst().dropLast()
        let comparison = condition.prefix { "<>=".contains($0) }
        guard let limit = Double(condition.dropFirst(comparison.count)), limit.isFinite else { return nil }
        switch comparison {
        case "<": return value < limit
        case "<=": return value <= limit
        case ">": return value > limit
        case ">=": return value >= limit
        case "=": return value == limit
        case "<>": return value != limit
        default: return nil
        }
    }

    private static func unquotedFormat(_ code: String) -> String {
        code.replacingOccurrences(of: #""[^"]*"|\\."#, with: "", options: .regularExpression)
    }

    /// Keep bracketed units until elapsed time has been distinguished from a clock.
    private static func strippedLiterals(_ code: String) -> String {
        unquotedFormat(code)
            .replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
            .lowercased()
    }

    private static func isDateCode(_ code: String) -> Bool {
        strippedLiterals(code).rangeOfCharacter(from: CharacterSet(charactersIn: "ymdhs")) != nil
    }

    private static let builtinClocks = [19: "h:mm:ss am/pm", 21: "h:mm:ss", 45: "mm:ss", 47: "mmss.0"]

    // Round once at the displayed precision, before splitting hours, minutes and seconds.
    private static func roundedSeconds(_ seconds: Double, code: String) -> (whole: Int, fraction: String, code: String)
    {
        guard let range = code.range(of: #"s\]?\.0{1,3}(?!0)"#, options: .regularExpression),
            let dot = code[range].firstIndex(of: ".")
        else { return (Int(seconds.rounded()), "", code) }
        let digits = code[dot..<range.upperBound].count - 1
        let scale = digits == 1 ? 10 : (digits == 2 ? 100 : 1_000)
        let ticks = Int((seconds * Double(scale)).rounded())
        let fraction = String(format: ".%0*d", digits, ticks % scale)
        return (ticks / scale, fraction, code.replacingCharacters(in: dot..<range.upperBound, with: ""))
    }

    // Excel clocks have no time zone. CoreXLSX rounds to whole seconds, including for mmss.0.
    private static func formatClock(serial: Double, code: String?, formatId: Int) -> String? {
        guard let tokens = code.map(strippedLiterals) ?? builtinClocks[formatId] else { return nil }
        let time = roundedSeconds((serial - floor(serial)) * 86_400, code: tokens)
        let pattern: String
        switch time.code {
        case "mm:ss": pattern = "mm:ss"
        case "m:ss": pattern = "m:ss"
        case "h:mm:ss": pattern = "H:mm:ss"
        case "hh:mm:ss": pattern = "HH:mm:ss"
        case "h:mm:ss am/pm": pattern = "h:mm:ss a"
        case "hh:mm:ss am/pm": pattern = "hh:mm:ss a"
        case "mmss": pattern = "mmss"
        default: return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat =
            time.fraction.isEmpty
            ? pattern : pattern.replacingOccurrences(of: "ss", with: "ss'\(time.fraction)'")
        return formatter.string(from: Date(timeIntervalSince1970: Double(time.whole)))
    }

    private static func formatDate(
        _ serial: Double, date1904: Bool, code: String?, formatId: Int
    ) -> String? {
        let hasDate: Bool
        let hasTime: Bool
        let tokens = code.map(strippedLiterals)
        if let tokens {
            hasDate = tokens.rangeOfCharacter(from: CharacterSet(charactersIn: "yd")) != nil
            hasTime = tokens.rangeOfCharacter(from: CharacterSet(charactersIn: "hs")) != nil
        } else {
            hasDate = !builtinTimeOnlyFormatIds.contains(formatId)
            hasTime = builtinTimeFormatIds.contains(formatId)
        }
        // Month-only codes such as `mmm` have no date or time style to apply;
        // returning nil falls back to the raw value instead of a blank cell.
        guard hasDate || hasTime else { return nil }
        // Apply the display precision before deciding which side of the fictitious leap day we're on.
        let displayed = hasTime ? (serial * 86_400).rounded() / 86_400 : floor(serial)
        let leapDay = hasDate && !date1904 && (60..<61).contains(displayed)
        let adjusted = !date1904 && (1..<60).contains(displayed) ? displayed + 1 : displayed
        // Excel days are always 24 hours. CoreXLSX's local calendar shifts wall times at DST transitions.
        let unixEpochSerial = date1904 ? 24_107.0 : 25_569.0
        let date = Date(timeIntervalSince1970: ((adjusted - unixEpochSerial) * 86_400).rounded())
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.timeZone = .gmt
        formatter.dateStyle = hasDate && !leapDay ? .short : .none
        let includesSeconds = tokens?.contains("s") == true
        formatter.timeStyle = hasTime ? (includesSeconds ? .medium : .short) : .none
        if leapDay { return hasTime ? "1900-02-29 " + formatter.string(from: date) : "1900-02-29" }
        return formatter.string(from: date)
    }

    /// `[h]`, `[m]` and `[s]` mean elapsed time that can exceed 24 hours, which
    /// DateFormatter cannot show; compute it from the serial instead.
    private static func formatElapsedTime(serial: Double, code: String) -> String? {
        guard serial.isFinite, (0...10_000_000).contains(serial) else { return nil }
        let code = unquotedFormat(code)
        guard
            let regex = try? NSRegularExpression(
                pattern: "\\[(h{1,2}|m{1,2}|s{1,2})\\]", options: [.caseInsensitive]),
            let match = regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
            let range = Range(match.range(at: 1), in: code),
            let unit = code[range].lowercased().first
        else { return nil }
        let time = roundedSeconds(serial * 86_400, code: code.lowercased())
        let totalSeconds = time.whole
        let tokens = strippedLiterals(code)
        let seconds = String(format: ":%02d", totalSeconds % 60) + time.fraction
        switch unit {
        case "s": return String(totalSeconds) + time.fraction
        case "m":
            let minutes = String(totalSeconds / 60)
            return tokens.contains("s") ? minutes + seconds : minutes
        default:
            var hours = String(totalSeconds / 3_600)
            if tokens.contains("m") { hours += String(format: ":%02d", totalSeconds % 3_600 / 60) }
            if tokens.contains("s") { hours += seconds }
            return hours
        }
    }

    private static func formatPercent(_ value: Double, code: String?, formatId: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.numberStyle = .percent
        let digits = fractionDigits(in: code) ?? (formatId == 10 ? (2, 2) : (0, 0))
        formatter.minimumFractionDigits = digits.min
        formatter.maximumFractionDigits = digits.max
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static func formatCurrency(_ value: Double, code: String?, formatId: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.numberStyle = .currency
        if let code, let symbol = currencySymbol(in: code) {
            formatter.currencySymbol = symbol
        }
        let digits = fractionDigits(in: code) ?? ([5, 6].contains(formatId) ? (0, 0) : (2, 2))
        formatter.minimumFractionDigits = digits.min
        formatter.maximumFractionDigits = digits.max
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// Reads the visible symbol from `[$$-409]`, `"¥"#,##0.00` or `€#,##0`.
    private static func currencySymbol(in code: String) -> String? {
        let bracket = try? NSRegularExpression(pattern: "\\[\\$([^\\]-]+)-[^\\]]*\\]")
        if let bracket,
            let match = bracket.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
            let range = Range(match.range(at: 1), in: code)
        {
            return String(code[range])
        }
        let withoutBrackets = code.replacingOccurrences(
            of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        return currencySymbols.first { withoutBrackets.contains($0) }
    }

    /// `0.00` keeps two decimals; `0.##` shows at most two and no trailing zero.
    private static func fractionDigits(in code: String?) -> (min: Int, max: Int)? {
        guard let code else { return nil }
        let tokens = strippedLiterals(code)
        guard let dot = tokens.lastIndex(of: ".") else { return (0, 0) }
        let decimals = tokens[tokens.index(after: dot)...].prefix { $0 == "0" || $0 == "#" }
        return (decimals.prefix { $0 == "0" }.count, decimals.count)
    }
}
