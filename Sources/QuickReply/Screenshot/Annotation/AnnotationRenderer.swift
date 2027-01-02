import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public enum AnnotationRenderer {
    /// Room kept around annotations that stick out of the image.
    public static let canvasMargin: CGFloat = 12

    static func drawClosedShape(_ path: CGPath, style: StrokeStyle, in context: CGContext) {
        context.saveGState()
        context.setAlpha(style.opacity)
        context.addPath(path)
        if style.filled {
            context.setFillColor(style.color.cgColor)
            context.fillPath()
        } else {
            context.setStrokeColor(style.color.cgColor)
            context.setLineWidth(style.lineWidth)
            // Dotted uses zero-length dashes; a butt cap draws nothing for them.
            context.setLineCap(style.pattern == .dotted ? .round : .butt)
            style.pattern.apply(to: context, lineWidth: style.lineWidth)
            context.strokePath()
        }
        context.restoreGState()
    }

    /// The image rect grown to hold every annotation that sticks out of it, in image coordinates.
    public static func canvasRect(imageSize: CGSize, objects: [any AnnotationObject]) -> CGRect {
        let image = CGRect(origin: .zero, size: imageSize)
        // Rounding each piece (not the union) keeps the image's own edges exact.
        return objects.reduce(image) { rect, object in
            image.contains(object.bounds)
                ? rect : rect.union(object.bounds.insetBy(dx: -canvasMargin, dy: -canvasMargin).integral)
        }
    }

    /// Shared by the editor canvas, the pre-capture preview and the exporter so
    /// every surface dims spotlights and redacts pixelation the same way.
    /// Pixelation needs source pixels; previews pass nil and keep the
    /// placeholder grid. Returns false when a pixelation pass cannot read the
    /// source, which only the exporter treats as fatal.
    @discardableResult
    static func compose(
        _ objects: [any AnnotationObject],
        draft: (any AnnotationObject)? = nil,
        sourceImage: CGImage?,
        canvas: CGRect,
        extraSpotlight: CGRect? = nil,
        in ctx: CGContext
    ) -> Bool {
        SpotlightObject.renderDim(for: objects, extra: extraSpotlight, canvas: canvas, in: ctx)
        // Every subsequent redaction still needs its preview cover, even when export must fail.
        var complete = true
        let layers = objects + (draft.map { [$0] } ?? [])
        let covers = layers.compactMap { $0 as? PixelateObject }.filter { $0.solidColor != nil }
        for object in layers {
            if (object as? PixelateObject)?.solidColor != nil { continue }
            if let pixelate = object as? PixelateObject, let sourceImage {
                if !pixelate.renderWithSource(
                    in: ctx, sourceImage: sourceImage, canvasSize: canvas.size, covers: covers)
                {
                    complete = false
                }
            } else {
                object.render(in: ctx)
            }
        }
        // Solid redactions always win over reordering, drafts and source-backed effects.
        for mask in covers { mask.render(in: ctx) }
        return complete
    }

    /// Renders the source image with annotations drawn on top, optionally cropped.
    /// `cropRect` is in image coordinates with top-left origin (y grows down),
    /// matching AnnotationObject.bounds. `CGImage.cropping(to:)` uses the same
    /// top-left pixel space, so the rect is passed through unchanged.
    /// With `expandsCanvas` (and no crop), annotations outside the image grow the
    /// output; the added area is transparent.
    public static func render(
        sourceImage: CGImage,
        objects: [any AnnotationObject],
        cropRect: CGRect? = nil,
        expandsCanvas: Bool = false,
        maxPixels: Int = ImagePixelBudget.defaultLimit,
        annotationSize: CGSize? = nil
    ) -> CGImage? {
        let imageSize = CGSize(width: sourceImage.width, height: sourceImage.height)
        // The overlay can already have drawings when the actual frozen pixel dimensions arrive.
        let drawingSize = annotationSize ?? imageSize
        guard drawingSize.width > 0, drawingSize.height > 0,
            !expandsCanvas || drawingSize == imageSize
        else { return nil }
        let canvas =
            expandsCanvas && cropRect == nil
            ? canvasRect(imageSize: imageSize, objects: objects)
            : CGRect(origin: .zero, size: imageSize)
        guard let width = Int(exactly: canvas.width), let height = Int(exactly: canvas.height),
            ImagePixelBudget.allows(width: width, height: height, limit: maxPixels)
        else { return nil }

        guard
            let ctx = CGContext(
                data: nil,
                width: width, height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: sourceImage.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }

        ctx.draw(
            sourceImage,
            in: CGRect(
                x: -canvas.minX, y: canvas.maxY - imageSize.height,
                width: imageSize.width, height: imageSize.height
            ))

        ctx.saveGState()
        ctx.translateBy(x: -canvas.minX, y: canvas.maxY)
        ctx.scaleBy(x: imageSize.width / drawingSize.width, y: -imageSize.height / drawingSize.height)

        // Dim only the screenshot itself; the expanded margin is transparent
        // canvas added for out-of-bounds annotations, not content.
        let composed = compose(
            objects,
            sourceImage: sourceImage,
            canvas: CGRect(origin: .zero, size: drawingSize),
            in: ctx
        )
        ctx.restoreGState()
        guard composed else { return nil }

        guard var outputImage = ctx.makeImage() else { return nil }

        if let crop = cropRect {
            // Round to the nearest pixel; `cropping(to:)` would otherwise round outward.
            let rounded = CGRect(
                x: crop.minX.rounded(), y: crop.minY.rounded(),
                width: crop.maxX.rounded() - crop.minX.rounded(),
                height: crop.maxY.rounded() - crop.minY.rounded()
            )
            let clipped = rounded.intersection(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            if !clipped.isEmpty, let cropped = outputImage.cropping(to: clipped) {
                outputImage = cropped
            }
        }

        return outputImage
    }
}
