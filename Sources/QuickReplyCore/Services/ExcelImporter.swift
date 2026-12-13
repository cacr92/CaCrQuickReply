import CoreXLSX
import Foundation
import ZIPFoundation

public struct ExcelImportResult: Equatable {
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
    private enum Column {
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

        for path in paths {
            let worksheet: Worksheet
            do {
                worksheet = try file.parseWorksheet(at: path)
            } catch {
                throw ExcelImportError.unreadable
            }
            if let result = parse(worksheet: worksheet, sharedStrings: sharedStrings) {
                return result
            }
        }
        throw ExcelImportError.empty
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

    private static func parse(worksheet: Worksheet, sharedStrings: SharedStrings?) -> ExcelImportResult? {
        let rows = (worksheet.data?.rows ?? []).sorted { $0.reference < $1.reference }
        guard !rows.isEmpty else { return nil }

        // Allow a title row above the header, but only scan a few rows and
        // prefer the row that recognizes the most labels: a phrase whose text
        // is exactly "内容" must not be mistaken for the header.
        var headerIndex: Int?
        var headerMapping: [Column: String]?
        var bestLabelCount = 0
        for (index, row) in rows.prefix(5).enumerated() {
            guard let candidate = headerCandidate(in: row, sharedStrings: sharedStrings) else { continue }
            if candidate.labelCount > bestLabelCount {
                bestLabelCount = candidate.labelCount
                headerIndex = index
                headerMapping = candidate.map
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
            let cells = cellsByColumn(row, sharedStrings: sharedStrings)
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

            let content = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else {
                skippedRows += 1
                continue
            }

            let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
            phrases.append(
                Phrase(
                    title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                    content: content,
                    group: trimmedGroup.isEmpty ? nil : trimmedGroup
                )
            )
        }
        return phrases.isEmpty ? nil : ExcelImportResult(phrases: phrases, skippedRows: skippedRows)
    }

    private struct HeaderCandidate {
        let map: [Column: String]
        let labelCount: Int
    }

    /// Scans left to right so duplicate labels resolve to the same column on
    /// every run. A lone content label is trusted only when the row has no other
    /// cells; otherwise it is more likely phrase data than a header.
    private static func headerCandidate(
        in row: Row,
        sharedStrings: SharedStrings?
    ) -> HeaderCandidate? {
        let cells = cellsByColumn(row, sharedStrings: sharedStrings)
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
        return HeaderCandidate(map: map, labelCount: labelCount)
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

    private static func cellsByColumn(_ row: Row, sharedStrings: SharedStrings?) -> [String: String] {
        var result: [String: String] = [:]
        for cell in row.cells {
            result[cell.reference.column.value] = text(of: cell, sharedStrings: sharedStrings)
        }
        return result
    }

    private static func text(of cell: Cell, sharedStrings: SharedStrings?) -> String {
        if cell.type == .sharedString {
            guard let rawIndex = cell.value,
                let index = Int(rawIndex),
                let sharedStrings,
                sharedStrings.items.indices.contains(index)
            else { return "" }
            let item = sharedStrings.items[index]
            if let text = item.text { return text }
            return item.richText.compactMap(\.text).joined()
        }
        if let inline = cell.inlineString?.text { return inline }
        return cell.value ?? ""
    }
}
