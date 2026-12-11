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
    private var headerHeight = 0
    private var footerHeight = 0
    private var appliedFooterHeight: Int?
    private var bodyHeight = 0
    private(set) var totalHeight: Int = 0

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
        headerHeight = 0
        footerHeight = 0
        appliedFooterHeight = nil
        bodyHeight = frame.height
        totalHeight = frame.height
    }

    /// Excludes the bottom `footer` rows of every frame from the stitched body
    /// and keeps `header` rows at the top out of stitched crop regions. Called
    /// once, right after the initial frame and before any stitch; kept
    /// idempotent because a rebase may re-detect the fixed regions.
    func setFixedHeights(header: Int = 0, footer: Int) {
        guard appliedFooterHeight == nil, footer > 0, footer < bodyHeight,
            let first = segments.first,
            let trimmed = first.cropping(
                to: CGRect(x: 0, y: 0, width: first.width, height: first.height - footer))
        else { return }
        headerHeight = min(max(0, header), bodyHeight - footer)
        footerHeight = footer
        appliedFooterHeight = footer
        segments[0] = trimmed
        bodyHeight -= footer
        totalHeight = bodyHeight + footerHeight
    }

    func setFooterHeight(_ height: Int) {
        setFixedHeights(header: headerHeight, footer: height)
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
        totalHeight = bodyHeight + footerHeight
        return .stitched(yOffset: snapshot.height)
    }

    /// Stitch a new frame that is scrolled `detectedOffset` pixel rows further down.
    public func stitch(newFrame: CGImage, detectedOffset: Int) -> StitchResult {
        guard !segments.isEmpty else {
            setInitialFrame(newFrame)
            return .stitched(yOffset: 0)
        }
        guard detectedOffset > 0 else { return detectedOffset < 0 ? .reversedScroll : .noChange }

        let contentBottom = newFrame.height - footerHeight
        // A sticky header reduces the rows a scroll can produce; an offset that
        // only fits by starting the crop inside the header must not stitch.
        let scrollingHeight = contentBottom - headerHeight
        guard scrollingHeight > 0, detectedOffset < scrollingHeight,
            let newRows = newFrame.cropping(
                to: CGRect(
                    x: 0, y: contentBottom - detectedOffset,
                    width: newFrame.width, height: detectedOffset
                )),
            let segment = Self.snapshot(newRows)
        else {
            return .alignmentFailed
        }

        segments.append(segment)
        lastFrame = newFrame
        bodyHeight += segment.height
        totalHeight = bodyHeight + footerHeight
        return .stitched(yOffset: detectedOffset)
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
    private static func snapshot(_ image: CGImage) -> CGImage? {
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
