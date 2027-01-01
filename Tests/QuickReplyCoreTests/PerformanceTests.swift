import Testing

@testable import QuickReplyBenchmarks

struct PerformanceTests {
    @Test func releaseMeasurementsRequireValidResultsAndDiscardWarmup() throws {
        let samples = try Benchmarks.measure()
        #expect(samples.map(\.name) == ["search-1000", "expand-200", "pinyin-512", "pinyin-513", "pinyin-1000"])
        for result in samples {
            #expect(result.times.count == 30)
            #expect(result.p95 >= result.median)
        }
    }

    @Test func summarizesThirtySamplesUsingNearestRank() {
        let result = Benchmarks.Measurement(name: "sample", times: (1...30).map { UInt64(2 * $0) }.reversed())
        #expect(result.median == 31)
        #expect(result.p95 == 58)
    }
}
