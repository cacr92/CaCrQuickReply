import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class PixelateObject: RectBasedAnnotation, @unchecked Sendable {
    public let id = ObjectID()
    public var style: StrokeStyle
    public var rect: CGRect
    public var blockSize: CGFloat = 12
    let solidColor: AnnotationColor?
    let batch: ObjectID?

    /// Redaction is expensive and the canvas redraws on every drag tick.
    private var cachedSource: CGImage?
    private var cachedCropRect = CGRect.zero
    private var cachedBlockSize: CGFloat = 0
    private var cachedCovers: [Cover] = []
    private var cachedRedacted: CGImage?
    private(set) var redactionBuildCount = 0
    private let pixelationBuilder: @Sendable (CGImage, CGFloat) -> CGImage?

    public convenience init(rect: CGRect, blockSize: CGFloat = 12) {
        self.init(rect: rect, blockSize: blockSize, pixelationBuilder: Self.makePixelatedImage)
    }

    convenience init(rect: CGRect, solidColor: AnnotationColor, batch: ObjectID? = nil) {
        self.init(
            rect: rect, blockSize: 12, solidColor: solidColor, batch: batch,
            pixelationBuilder: Self.makePixelatedImage)
    }

    init(
        rect: CGRect, blockSize: CGFloat, solidColor: AnnotationColor? = nil, batch: ObjectID? = nil,
        pixelationBuilder: @escaping @Sendable (CGImage, CGFloat) -> CGImage?
    ) {
        self.rect = rect
        self.solidColor = solidColor
        self.batch = batch
        self.style = StrokeStyle()
        self.blockSize = blockSize
        self.pixelationBuilder = pixelationBuilder
    }

    public var bounds: CGRect { rect }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        rect.insetBy(dx: -threshold, dy: -threshold).contains(point)
    }

    public func render(in ctx: CGContext) {
        if let solidColor {
            guard !rect.isEmpty else { return }
            ctx.saveGState()
            // Round outwards in destination pixels even for fractional Retina crops.
            ctx.setShouldAntialias(false)
            ctx.setBlendMode(.copy)
            ctx.setAlpha(1)
            ctx.setFillColor(solidColor.cgColor)
            ctx.fill(ctx.convertToUserSpace(ctx.convertToDeviceSpace(rect).integral))
            ctx.restoreGState()
            return
        }
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 0.3))
        ctx.fill(rect)
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.2))
        ctx.setLineWidth(0.5)
        // A zero or negative block size would advance neither loop and hang
        // the canvas; keep the preview grid at least one point apart.
        let step = max(1, blockSize)
        var x = rect.minX
        while x <= rect.maxX {
            ctx.move(to: CGPoint(x: x, y: rect.minY))
            ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
            x += step
        }
        var y = rect.minY
        while y <= rect.maxY {
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += step
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Read the mask in source pixels and draw it back in the overlay's coordinate space.
    public func renderWithSource(in ctx: CGContext, sourceImage: CGImage, canvasSize: CGSize? = nil) -> Bool {
        renderWithSource(in: ctx, sourceImage: sourceImage, canvasSize: canvasSize, covers: [])
    }

    private struct Cover: Equatable {
        let rect: CGRect
        let color: AnnotationColor
    }

    func renderWithSource(
        in ctx: CGContext, sourceImage: CGImage, canvasSize: CGSize?, covers: [PixelateObject]
    ) -> Bool {
        if solidColor != nil {
            render(in: ctx)
            return true
        }
        guard rect.width > 0, rect.height > 0 else { return true }
        let pixels = CGSize(width: sourceImage.width, height: sourceImage.height)
        let canvas = canvasSize ?? pixels
        guard canvas.width > 0, canvas.height > 0 else { return false }
        let x = pixels.width / canvas.width
        let y = pixels.height / canvas.height
        let mapped = rect.applying(CGAffineTransform(scaleX: x, y: y))
        let cropRect = (canvas == pixels ? rect : mapped.integral).intersection(CGRect(origin: .zero, size: pixels))
        guard !cropRect.isEmpty else { return true }
        let destination = cropRect.applying(CGAffineTransform(scaleX: 1 / x, y: 1 / y))

        // A mosaic straddling a cover must never average hidden pixels into adjacent blocks.
        let local = covers.compactMap { mask -> Cover? in
            guard let color = mask.solidColor, !mask.rect.isEmpty else { return nil }
            let protected = mask.rect.applying(CGAffineTransform(scaleX: x, y: y)).integral.intersection(
                cropRect.integral)
            guard !protected.isEmpty else { return nil }
            return Cover(rect: protected.offsetBy(dx: -floor(cropRect.minX), dy: -floor(cropRect.minY)), color: color)
        }
        let redacted: CGImage
        if cachedSource === sourceImage, cachedCropRect == cropRect,
            cachedBlockSize == blockSize, cachedCovers == local,
            let cached = cachedRedacted
        {
            redacted = cached
        } else {
            guard
                let cropped = sourceImage.cropping(to: cropRect),
                let safe = local.isEmpty
                    ? cropped
                    : AnnotationRenderer.render(
                        sourceImage: cropped, objects: local.map { PixelateObject(rect: $0.rect, solidColor: $0.color) }
                    ),
                let made = pixelationBuilder(safe, blockSize)
            else {
                cover(destination, in: ctx)
                return false
            }
            cachedSource = sourceImage
            cachedCropRect = cropRect
            cachedBlockSize = blockSize
            cachedCovers = local
            cachedRedacted = made
            redactionBuildCount += 1
            redacted = made
        }

        draw(redacted, in: destination, context: ctx)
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

    private static let makePixelatedImage: @Sendable (CGImage, CGFloat) -> CGImage? = { image, blockSize in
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
        return downsampledContext.makeImage()
    }

    public func copy() -> any AnnotationObject {
        let copy = PixelateObject(
            rect: rect, blockSize: blockSize, solidColor: solidColor, batch: batch,
            pixelationBuilder: pixelationBuilder)
        copy.style = style
        return copy
    }
}
