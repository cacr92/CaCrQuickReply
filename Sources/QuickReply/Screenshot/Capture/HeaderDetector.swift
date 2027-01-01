// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import CoreGraphics

/// Detects sticky/frozen headers at the top of captured frames by comparing
/// pixel rows between two consecutive frames, ignoring small indicator changes.
enum HeaderDetector {
    /// Number of columns to sample per row for comparison.
    private static let sampleColumns = 20
    /// Per-pixel difference tolerance (accounts for sub-pixel rendering differences).
    private static let tolerance: Int = 2
    /// A one-row match is usually a border or anti-aliasing noise, not a
    /// sticky region; excluding it would gain nothing and risks misalignment.
    private static let minimumFixedRows = 2

    /// Detect the sticky header height by comparing two consecutive frames.
    static func detectHeaderHeight(frame1: CGImage, frame2: CGImage) -> Int {
        unchangedRowCount(frame1: frame1, frame2: frame2, fromBottom: false)
    }

    /// Number of pixel rows in a sticky footer.
    static func detectFooterHeight(frame1: CGImage, frame2: CGImage) -> Int {
        unchangedRowCount(frame1: frame1, frame2: frame2, fromBottom: true)
    }

    private static func unchangedRowCount(frame1: CGImage, frame2: CGImage, fromBottom: Bool) -> Int {
        let width = min(frame1.width, frame2.width)
        let height = min(frame1.height, frame2.height)
        guard width > sampleColumns, height > minimumFixedRows else { return 0 }

        guard let data1 = frame1.dataProvider?.data,
            let data2 = frame2.dataProvider?.data
        else { return 0 }

        guard let ptr1 = CFDataGetBytePtr(data1),
            let ptr2 = CFDataGetBytePtr(data2),
            frame1.bitsPerPixel >= 24,
            frame2.bitsPerPixel == frame1.bitsPerPixel
        else { return 0 }

        let bpr1 = frame1.bytesPerRow
        let bpr2 = frame2.bytesPerRow
        let bpp = frame1.bitsPerPixel / 8

        let colStep = max(1, width / sampleColumns)
        var matchingRun = 0
        var fixedHeight = 0

        // A height cap leaves tall fixed bars inside Vision's scrolling area.
        for scanned in 0..<height {
            let row = fromBottom ? height - 1 - scanned : scanned
            var changedColumn = false
            var col = 0
            while col < width {
                let offset1 = row * bpr1 + col * bpp
                let offset2 = row * bpr2 + col * bpp

                let dr = abs(Int(ptr1[offset1]) - Int(ptr2[offset2]))
                let dg = abs(Int(ptr1[offset1 + 1]) - Int(ptr2[offset2 + 1]))
                let db = abs(Int(ptr1[offset1 + 2]) - Int(ptr2[offset2 + 2]))

                if dr > tolerance || dg > tolerance || db > tolerance {
                    if changedColumn { return fixedHeight }
                    changedColumn = true
                }
                col += colStep
            }
            // Bridge a one-sample indicator only if fully matching rows confirm the band beyond it.
            matchingRun = changedColumn ? 0 : matchingRun + 1
            if matchingRun >= minimumFixedRows { fixedHeight = scanned + 1 }
        }
        // Without a changed row there is no evidence of a fixed boundary.
        return 0
    }
}
