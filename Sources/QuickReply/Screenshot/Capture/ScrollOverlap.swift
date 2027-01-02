import Accelerate
import CoreGraphics
import Foundation

/// Vision estimates movement. The compositor still needs to know if the shared rows agree.
struct ScrollOverlap {
    struct Sample {
        // Keep native row positions. Reducing the height would round small scrolls to zero.
        static let pixelLimit = 131_072
        let columns: Int
        let height: Int
        private let bytes: Data
        private let values: [Float]

        init?(_ frame: CGImage) {
            let width = min(64, frame.width, Self.pixelLimit / max(frame.height, 1))
            guard width >= 12, frame.height >= 24,
                let context = CGContext(
                    data: nil, width: width, height: frame.height, bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return nil }
            context.interpolationQuality = .none
            // Ignore scrollbars and narrow edge indicators.
            context.draw(frame, in: CGRect(x: -2, y: 0, width: width + 4, height: frame.height))
            guard let data = context.makeImage()?.dataProvider?.data as Data?,
                data.count == width * frame.height
            else { return nil }
            var floats = [Float](repeating: 0, count: data.count)
            vDSP.convertElements(of: Array(data), to: &floats)
            values = floats
            bytes = data
            columns = width
            height = frame.height
        }

        private func line(_ row: Int) -> ArraySlice<Float> {
            values[(row * columns)..<((row + 1) * columns)]
        }

        struct Check {
            var contradicts = false
            var replacement = 0
        }

        func check(_ next: Sample, rows: Range<Int>, offset: Int) -> Check {
            guard columns == next.columns, height == next.height, offset > -rows.count, offset < rows.count,
                rows.lowerBound >= 0, rows.upperBound <= height
            else { return Check() }
            let overlap = (rows.lowerBound + max(0, -offset))..<(rows.upperBound - max(0, offset))
            guard overlap.count >= 16 else { return Check() }
            var measured = 0
            var different = 0
            var textured = 0
            let step = max(1, overlap.count / 128)
            for y in stride(from: overlap.lowerBound, to: overlap.upperBound - 1, by: step) {
                let before = line(y + offset)
                measured += 1
                if vDSP.distanceSquared(before, line(y + offset + 1)) > Float(columns * 12 * 12) {
                    textured += 1
                }
                if vDSP.distanceSquared(before, next.line(y)) > Float(columns * 24 * 24) {
                    different += 1
                }
            }
            // Blank pages and small animations carry too little evidence to overrule Vision.
            if textured * 5 >= measured && different * 3 >= measured * 2 { return Check(contradicts: true) }
            guard offset > 0, different * 3 <= measured else { return Check() }
            // Shift the cut only when the default seam crosses a repaint. Require a stable run.
            var stable = 0
            for distance in 1...min(64, overlap.count) {
                let y = overlap.upperBound - distance
                if vDSP.distanceSquared(line(y + offset), next.line(y)) <= Float(columns * 6 * 6) {
                    stable += 1
                    if stable == 4 { return Check(replacement: distance == 4 ? 0 : distance - 2) }
                } else {
                    stable = 0
                }
            }
            return Check()
        }

        // A missed registration is only recoverable from unique, byte-identical row groups.
        // Foundation's forward/backward searches reject repeated cards and blank bands.
        func locate(_ next: Sample, rows: Range<Int>) -> Int? {
            guard columns == next.columns, height == next.height, rows.count >= 24,
                rows.lowerBound >= 0, rows.upperBound <= height
            else { return nil }
            let search = (rows.lowerBound * columns)..<(rows.upperBound * columns)
            var votes: [Int: Int] = [:]
            for y in stride(from: rows.lowerBound, through: rows.upperBound - 4, by: max(4, rows.count / 16)) {
                let anchor = next.bytes[(y * columns)..<((y + 4) * columns)]
                guard let found = bytes.range(of: anchor, in: search), found.lowerBound.isMultiple(of: columns),
                    bytes.range(of: anchor, options: .backwards, in: search) == found
                else { continue }
                let offset = found.lowerBound / columns - y
                votes[offset, default: 0] += 1
            }
            guard votes.count == 1, let match = votes.first, match.value >= 3,
                !check(next, rows: rows, offset: match.key).contradicts
            else { return nil }
            return match.key
        }
    }

    private var references: [(bottom: Int, sample: Sample)] = []

    mutating func remember(_ sample: Sample?, bottom: Int) {
        references.removeAll { $0.bottom >= bottom }
        if let sample { references.append((bottom, sample)) }
        if references.count > 3 { references.removeFirst() }
    }

    func recover(_ sample: Sample, bottom: Int, rows: Range<Int>) -> Int? {
        let offsets = references.compactMap { reference in
            reference.sample.locate(sample, rows: rows).map { reference.bottom - bottom + $0 }
        }
        guard Set(offsets).count == 1 else { return nil }
        return offsets.first
    }
}
