import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class PixelateObject: AnnotationObject, @unchecked Sendable {
    public let id = ObjectID()
    public var style: StrokeStyle
    public var rect: CGRect
    public var blockSize: CGFloat = 12

    /// Redaction is expensive and the canvas redraws on every drag tick.
    private var cachedSource: CGImage?
    private var cachedCropRect = CGRect.zero
    private var cachedBlockSize: CGFloat = 0
    private var cachedRedacted: CGImage?
    private(set) var redactionBuildCount = 0
    private let pixelationBuilder: (CGImage, CGFloat) -> CGImage?

    public convenience init(rect: CGRect, blockSize: CGFloat = 12) {
        self.init(rect: rect, blockSize: blockSize, pixelationBuilder: Self.makePixelatedImage)
    }

    init(rect: CGRect, blockSize: CGFloat, pixelationBuilder: @escaping (CGImage, CGFloat) -> CGImage?) {
        self.rect = rect
        self.style = StrokeStyle()
        self.blockSize = blockSize
        self.pixelationBuilder = pixelationBuilder
    }

    public var bounds: CGRect { rect }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        rect.insetBy(dx: -threshold, dy: -threshold).contains(point)
    }

    public func render(in ctx: CGContext) {
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 0.3))
        ctx.fill(rect)
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.2))
        ctx.setLineWidth(0.5)
        var x = rect.minX
        while x <= rect.maxX {
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += blockSize
        }
        var y = rect.minY
        while y <= rect.maxY {
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += blockSize
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Apply the selected redaction filter on the source image region.
    /// `rect` is in image coordinates (top-left origin, matching source image pixel dimensions).
    /// The CGContext is assumed to be in a flipped coordinate system (isFlipped NSView).
    public func renderWithSource(in ctx: CGContext, sourceImage: CGImage) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return true }

        // Redaction bounds already use source-image pixel coordinates with a top-left origin.
        let cropRect = CGRect(
            x: rect.origin.x,
            y: rect.origin.y,
            width: rect.width,
            height: rect.height
        ).intersection(
            CGRect(
                x: 0,
                y: 0,
                width: CGFloat(sourceImage.width),
                height: CGFloat(sourceImage.height)
            ))

        guard !cropRect.isEmpty else { return true }

        let redacted: CGImage
        if cachedSource === sourceImage, cachedCropRect == cropRect,
            cachedBlockSize == blockSize,
            let cached = cachedRedacted
        {
            redacted = cached
        } else {
            guard
                let cropped = sourceImage.cropping(to: cropRect),
                let made = pixelationBuilder(cropped, blockSize)
            else {
                cover(cropRect, in: ctx)
                return false
            }
            cachedSource = sourceImage
            cachedCropRect = cropRect
            cachedBlockSize = blockSize
            cachedRedacted = made
            redactionBuildCount += 1
            redacted = made
        }

        draw(redacted, in: cropRect, context: ctx)
        return true
    }

    private func draw(_ image: CGImage, in rect: CGRect, context ctx: CGContext) {
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    private func cover(_ rect: CGRect, in context: CGContext) {
        context.saveGState()
        context.setBlendMode(.normal)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(rect)
        context.restoreGState()
    }

    private static func makePixelatedImage(from image: CGImage, blockSize: CGFloat) -> CGImage? {
        let block = max(4, Int(blockSize.rounded()))
        let tinyWidth = max(1, image.width / block)
        let tinyHeight = max(1, image.height / block)
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard
            let downsampledContext = CGContext(
                data: nil,
                width: tinyWidth,
                height: tinyHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        else { return nil }
        downsampledContext.interpolationQuality = .low
        downsampledContext.draw(image, in: CGRect(x: 0, y: 0, width: tinyWidth, height: tinyHeight))
        guard let downsampled = downsampledContext.makeImage() else { return nil }

        let chunkyWidth = max(1, tinyWidth / 2)
        let chunkyHeight = max(1, tinyHeight / 2)
        guard
            let chunkyContext = CGContext(
                data: nil,
                width: chunkyWidth,
                height: chunkyHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        else { return nil }
        chunkyContext.interpolationQuality = .low
        chunkyContext.draw(downsampled, in: CGRect(x: 0, y: 0, width: chunkyWidth, height: chunkyHeight))
        guard let chunky = chunkyContext.makeImage() else { return nil }

        guard
            let outputContext = CGContext(
                data: nil,
                width: max(1, image.width),
                height: max(1, image.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        else { return nil }
        outputContext.interpolationQuality = .none
        outputContext.draw(chunky, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return outputContext.makeImage()
    }

    public func move(by delta: CGSize) {
        rect.origin.x += delta.width
        rect.origin.y += delta.height
    }

    public func resize(to newBounds: CGRect) {
        rect = newBounds
    }

    public func copy() -> any AnnotationObject {
        let copy = PixelateObject(rect: rect, blockSize: blockSize, pixelationBuilder: pixelationBuilder)
        copy.style = style
        return copy
    }
}
