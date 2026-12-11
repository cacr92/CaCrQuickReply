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
        #expect(result.phrases.count == 2)
        #expect(result.skippedRows == 0)
        #expect(result.phrases[0].group == "常用")
        #expect(result.phrases[0].title == "欢迎")
        #expect(result.phrases[0].content == "欢迎使用 QuickReply")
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

    @Test func rejectsWorkbookWithoutPhrases() throws {
        #expect(throws: ExcelImportError.empty) {
            try ExcelImporter.parse(data: try fixture("empty"))
        }
    }
}
