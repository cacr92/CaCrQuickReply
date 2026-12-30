import Foundation
import QuickReplyCore

/// A separate process keeps XCTest, desktop services and instrumentation out of Release measurements.
@main
struct Benchmarks {
    enum Failure: Error { case unexpectedResult }

    struct Measurement {
        let name: String
        let times: [UInt64]
        var median: UInt64 { (times[14] + times[15]) / 2 }
        var p95: UInt64 { times[28] }

        init(name: String, times: [UInt64]) {
            precondition(times.count == 30)
            self.name = name
            self.times = times.sorted()
        }
    }

    static func measure() throws -> [Measurement] {
        let phrases = (0..<1_000).map { index in
            Phrase(
                title: index.isMultiple(of: 4) ? "订单 \(index)" : "回复 \(index)",
                content: "您好，您的编号是 \(index)。", group: "服务")
        }
        guard let query = FuzzySearch.prepare("订单") else { throw Failure.unexpectedResult }
        let template = String(repeating: "{称呼}，{clipboard}。", count: 100)
        let expected = String(repeating: "您好，已收到。", count: 100)
        var search: [UInt64] = []
        var expansion: [UInt64] = []
        for sample in 0...30 {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = PhraseSearch.ranked(phrases, query: query)
            let middle = DispatchTime.now().uptimeNanoseconds
            let expanded = TemplateEngine.expandForFill(template, clipboard: "已收到", values: ["称呼": "您好"])
            let end = DispatchTime.now().uptimeNanoseconds
            guard result.count == 250, result.allSatisfy({ $0.score == 120 && $0.phrase.title.hasPrefix("订单") }),
                expanded?.text == expected
            else { throw Failure.unexpectedResult }
            if sample > 0 {
                search.append(middle - start)
                expansion.append(end - middle)
            }
        }
        return [Measurement(name: "search-1000", times: search), Measurement(name: "expand-200", times: expansion)]
    }

    static func main() throws {
        for result in try measure() {
            print(
                "BENCHMARK \(result.name) samples=\(result.times.count) median_ns=\(result.median) p95_ns=\(result.p95)"
            )
        }
    }
}
