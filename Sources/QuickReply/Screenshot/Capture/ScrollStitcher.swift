import AppKit
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import CoreGraphics

public enum StitchResult: Sendable {
    case stitched(yOffset: Int)
    case noChange
    case reversedScroll
    case alignmentFailed
}

/// Incrementally stitches captured frames into a single tall image.
/// The offset is detected externally (by ScrollCaptureController via Vision)
/// and passed in. This class only handles the pixel compositing.
///
/// Rows inside a sticky footer are never appended while scrolling; the most
/// recent frame's footer is added once at the bottom of `mergedImage`.
///
/// Each new frame is reduced to just its new rows and kept as an independent
/// segment; `mergedImage` composites the segments once. A stitch is therefore
/// O(scrolled rows), instead of re-compositing the whole body every time — that
/// made long captures quadratic and progressively laggier.
public final class ScrollStitcher: @unchecked Sendable {
    /// Body segments in top-to-bottom order, each an independent copy of only
    /// its new rows.
    private var segments: [CGImage] = []
    private var lastFrame: CGImage?
    private var fixedRegions: ScrollFixedRegions?
    private var footerHeight: Int { fixedRegions?.footer ?? 0 }
    private var bodyHeight = 0
    var totalHeight: Int { bodyHeight + footerHeight }
    var frameCount: Int { segments.count }

    public init() {}

    /// The stitched page including the sticky footer, if any.
    var mergedImage: CGImage? {
        guard !segments.isEmpty else { return nil }
        var images = segments
        if footerHeight > 0, let lastFrame,
            let footer = lastFrame.cropping(
                to: CGRect(
                    x: 0, y: lastFrame.height - footerHeight,
                    width: lastFrame.width, height: footerHeight
                ))
        {
            images.append(footer)
        }
        return Self.stack(images)
    }

    public func setInitialFrame(_ frame: CGImage) {
        segments = [frame]
        lastFrame = frame
        fixedRegions = nil
        bodyHeight = frame.height
    }

    /// Excludes the bottom `footer` rows of every frame from the stitched body
    /// and keeps `header` rows at the top out of stitched crop regions. Called
    /// once, right after the initial frame and before any stitch; kept
    /// idempotent because a rebase may re-detect the fixed regions.
    func setFixedHeights(header: Int = 0, footer: Int) {
        guard fixedRegions == nil, let first = segments.first, footer >= 0, footer < first.height else { return }
        if footer > 0 {
            let body = CGRect(x: 0, y: 0, width: first.width, height: first.height - footer)
            guard let trimmed = first.cropping(to: body) else { return }
            segments[0] = trimmed
            bodyHeight -= footer
        }
        fixedRegions = ScrollFixedRegions(header: max(0, header), footer: footer)
    }

    func setFooterHeight(_ height: Int) {
        setFixedHeights(footer: height)
    }

    /// Append a whole scrolling area after alignment failed. The overlap with
    /// the previous segment is unknown, so this may duplicate rows; skipping
    /// the frame instead would silently drop content the user captured.
    func appendFrame(_ frame: CGImage, scrollingArea: CGRect) -> StitchResult {
        guard !segments.isEmpty else {
            setInitialFrame(frame)
            return .stitched(yOffset: 0)
        }
        guard
            let segment = frame.cropping(to: scrollingArea),
            let snapshot = Self.snapshot(segment)
        else { return .alignmentFailed }

        segments.append(snapshot)
        lastFrame = frame
        bodyHeight += snapshot.height
        return .stitched(yOffset: snapshot.height)
    }

    /// Signed movement relative to the last accepted frame. The first viewport stays intact.
    public func stitch(newFrame: CGImage, detectedOffset: Int) -> StitchResult {
        guard !segments.isEmpty else {
            setInitialFrame(newFrame)
            return .stitched(yOffset: 0)
        }
        if detectedOffset < 0 { return trimTail(by: detectedOffset, newFrame: newFrame) }
        guard detectedOffset > 0 else { return .noChange }

        let regions = fixedRegions ?? ScrollFixedRegions()
        guard let rows = regions.scrollingRows(in: newFrame.height), detectedOffset < rows.count,
            let newRows = newFrame.cropping(
                to: CGRect(
                    x: 0, y: rows.upperBound - detectedOffset,
                    width: newFrame.width, height: detectedOffset
                )),
            let segment = Self.snapshot(newRows)
        else {
            return .alignmentFailed
        }

        segments.append(segment)
        lastFrame = newFrame
        bodyHeight += segment.height
        return .stitched(yOffset: detectedOffset)
    }

    private func trimTail(by offset: Int, newFrame: CGImage) -> StitchResult {
        guard let first = segments.first else { return .alignmentFailed }
        let target = max(first.height, bodyHeight + offset)
        var end = segments.count
        var height = bodyHeight
        while height > target {
            end -= 1
            height -= segments[end].height
        }

        // Prepare the one partial strip before dropping anything, so a failed crop leaves the image intact.
        if height < target {
            let strip = segments[end]
            let rect = CGRect(x: 0, y: 0, width: strip.width, height: target - height)
            guard let crop = strip.cropping(to: rect), let kept = Self.snapshot(crop) else { return .alignmentFailed }
            segments[end] = kept
            end += 1
        }
        segments.removeSubrange(end...)
        bodyHeight = target
        lastFrame = newFrame
        return .reversedScroll
    }

    /// Composites the segments (top to bottom) into one image. CGContext origin
    /// is bottom-left, so the first segment is drawn at the top.
    private static func stack(_ images: [CGImage]) -> CGImage? {
        guard let first = images.first else { return nil }
        let width = first.width
        let height = images.reduce(0) { $0 + $1.height }
        guard height > 0,
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: first.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }

        var y = height
        for image in images {
            y -= image.height
            ctx.draw(image, in: CGRect(x: 0, y: y, width: width, height: image.height))
        }
        return ctx.makeImage()
    }

    /// Renders `image` into its own buffer so a stitched frame can be released
    /// instead of staying alive through a crop that references it.
    static func snapshot(_ image: CGImage) -> CGImage? {
        guard image.width > 0, image.height > 0,
            let ctx = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
}
