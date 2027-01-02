import AppKit
import CoreGraphics
import Testing

@testable import QuickReply

/// Rendering is the export path: output size, crop, canvas growth and the two
/// objects whose pixels are shared across the document (spotlight, pixelate).
struct AnnotationRendererTests {
    private let source = TestSupport.makeImage(width: 200, height: 100)

    @Test func pixelBudgetChecksDimensionsWithoutMultiplicationOverflow() {
        #expect(ImagePixelBudget.defaultLimit == 48_000_000)
        #expect(!ImagePixelBudget.allows(width: Int.max, height: 2, limit: Int.max))
        #expect(!ImagePixelBudget.allows(width: 0, height: 2, limit: 10))
        #expect(!ImagePixelBudget.allows(width: 1, height: 0, limit: 10))
        #expect(ImagePixelBudget.allows(width: 8000, height: 6000, limit: ImagePixelBudget.defaultLimit))
    }

    @MainActor
    @Test(arguments: [
        (ArrowHeadStyle.standard, 169, 114), (.filled, 161, 113), (.double, 161, 113),
        (.double, 87, 113), (.tapered, 158, 115),
    ])
    func paintedArrowheadsAreSelectable(style: ArrowHeadStyle, x: Int, y: Int) throws {
        let source = TestSupport.makeImage(width: 320, height: 240, color: .white)
        let arrow = ArrowObject(
            start: CGPoint(x: 50, y: 96), end: CGPoint(x: 200, y: 96),
            style: StrokeStyle(lineWidth: 12, arrowHead: style))
        let document = AnnotationDocument(imageSize: CGSize(width: 320, height: 240))
        document.addObject(arrow)
        document.clearSelection()
        let image = try #require(AnnotationRenderer.render(sourceImage: source, objects: document.objects))
        let pixel = try #require(TestSupport.color(of: image, x: x, y: y))
        try #require(pixel.redComponent - pixel.blueComponent > 0.3)
        let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
        #expect(document.objectAt(point: point)?.id == arrow.id)
        #expect(document.objectAt(point: point, threshold: 0)?.id == arrow.id)
        #expect(document.objectAt(point: CGPoint(x: x, y: 96))?.id == arrow.id)
        #expect(document.objectAt(point: CGPoint(x: 125, y: 119)) == nil)
    }

    @Test(arguments: [false, true])
    func linesAndStandardArrowsShareThePathUntilTheHead(curved: Bool) throws {
        let start = CGPoint(x: 20, y: 30)
        let end = CGPoint(x: 180, y: 30)
        let style = StrokeStyle(color: .red, lineWidth: 4, arrowHead: .standard)
        let line = LineObject(start: start, end: end, style: style)
        let arrow = ArrowObject(start: start, end: end, style: style)
        if curved {
            line.controlPoint = CGPoint(x: 100, y: 70)
            arrow.controlPoint = line.controlPoint
        }
        let lineImage = try #require(AnnotationRenderer.render(sourceImage: source, objects: [line]))
        let arrowImage = try #require(AnnotationRenderer.render(sourceImage: source, objects: [arrow]))
        let shaft = CGRect(x: 0, y: 0, width: 150, height: 100)
        let lineShaft = try #require(lineImage.cropping(to: shaft))
        let arrowShaft = try #require(arrowImage.cropping(to: shaft))
        let midpoint = try #require(TestSupport.color(of: lineShaft, x: 100, y: curved ? 50 : 30))
        #expect(midpoint.redComponent - midpoint.blueComponent > 0.3)
        let pixels = try #require(pngData(of: lineShaft))
        #expect(pixels == pngData(of: arrowShaft))
        let fullLine = try #require(pngData(of: lineImage))
        let fullArrow = try #require(pngData(of: arrowImage))
        #expect(fullLine != fullArrow)
    }

    @Test func expandedCanvasIncludesShortThickArrowCaps() throws {
        let arrow = ArrowObject(
            start: CGPoint(x: 4, y: 4), end: CGPoint(x: 8, y: 4),
            style: StrokeStyle(lineWidth: 12, arrowHead: .standard))
        #expect(arrow.bounds.minX <= -2)
        #expect(arrow.bounds.minY <= -3)
        let expanded = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: [arrow], expandsCanvas: true))
        #expect(expanded.width > source.width)
        #expect(expanded.height > source.height)
        arrow.style.arrowHead = .tapered
        #expect(arrow.bounds.minY <= -8)
        let normal = try #require(AnnotationRenderer.render(sourceImage: source, objects: [arrow]))
        #expect(normal.width == source.width)
    }

    @Test func expandedCanvasRespectsPixelBudget() {
        let shape = RectangleObject(rect: CGRect(x: 185, y: 85, width: 30, height: 30))
        #expect(
            AnnotationRenderer.render(sourceImage: source, objects: [shape], expandsCanvas: true, maxPixels: 20_000)
                == nil)
        #expect(AnnotationRenderer.render(sourceImage: source, objects: [shape], maxPixels: 20_000) != nil)
    }

    @Test func renderWithoutObjectsKeepsSourceSize() throws {
        let rendered = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: []))
        #expect(rendered.width == 200)
        #expect(rendered.height == 100)
    }

    @Test func cropRectProducesCroppedSizeAndKeepsSourcePixels() throws {
        let rendered = try #require(
            AnnotationRenderer.render(
                sourceImage: source,
                objects: [],
                cropRect: CGRect(x: 50, y: 20, width: 60, height: 40)
            ))
        #expect(rendered.width == 60)
        #expect(rendered.height == 40)

        let color = try #require(TestSupport.color(of: rendered, x: 10, y: 10))
        #expect(color.blueComponent > 0.9)
    }

    @Test func expandsCanvasGrowsForOutOfBoundsAnnotations() throws {
        let object = RectangleObject(
            rect: CGRect(x: -20, y: -20, width: 50, height: 50),
            style: StrokeStyle(lineWidth: 2)
        )
        let canvas = AnnotationRenderer.canvasRect(
            imageSize: CGSize(width: 200, height: 100), objects: [object])
        #expect(canvas.width > 200)
        #expect(canvas.height > 100)
        #expect(canvas.minX < 0)

        let rendered = try #require(
            AnnotationRenderer.render(
                sourceImage: source, objects: [object], expandsCanvas: true))
        #expect(rendered.width == Int(canvas.width))
        #expect(rendered.height == Int(canvas.height))
    }

    @Test func containedObjectsDoNotGrowCanvas() {
        let object = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        let canvas = AnnotationRenderer.canvasRect(
            imageSize: CGSize(width: 200, height: 100), objects: [object])
        #expect(canvas == CGRect(x: 0, y: 0, width: 200, height: 100))
    }

    /// A stroke is centered on its path, so half of it lies outside the
    /// shape's rect; the canvas must grow or export clips the edge stroke.
    @Test func strokedShapesAtTheImageEdgeGrowTheCanvasForTheirStroke() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let objects: [any AnnotationObject] = [
            RectangleObject(rect: rect, style: StrokeStyle(lineWidth: 6)),
            EllipseObject(rect: rect, style: StrokeStyle(lineWidth: 6)),
        ]
        for object in objects {
            let canvas = AnnotationRenderer.canvasRect(
                imageSize: CGSize(width: 200, height: 100), objects: [object])
            #expect(canvas.minX < 0, "the left edge stroke would be clipped")
            #expect(canvas.minY < 0, "the top edge stroke would be clipped")
            #expect(canvas.width > 200)
            #expect(canvas.height > 100)
        }
    }

    @Test func filledShapesAtTheImageEdgeKeepTheCanvas() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let objects: [any AnnotationObject] = [
            RectangleObject(rect: rect, style: StrokeStyle(lineWidth: 6, filled: true)),
            EllipseObject(rect: rect, style: StrokeStyle(lineWidth: 6, filled: true)),
        ]
        for object in objects {
            let canvas = AnnotationRenderer.canvasRect(
                imageSize: CGSize(width: 200, height: 100), objects: [object])
            #expect(canvas == CGRect(x: 0, y: 0, width: 200, height: 100))
        }
    }

    @Test(arguments: [(StrokePattern.solid, false), (.dashed, false), (.dotted, false), (.solid, true)])
    func closedShapesRespectOpacityAndFill(pattern: StrokePattern, filled: Bool) throws {
        let background = TestSupport.makeImage(width: 300, height: 80, color: .white)
        let style = StrokeStyle(color: .black, lineWidth: 4, opacity: 0.5, filled: filled, pattern: pattern)
        let rect = CGRect(x: 10, y: 10, width: 80, height: 60)
        let rounded = RectangleObject(rect: rect.offsetBy(dx: 100, dy: 0), style: style)
        rounded.cornerRadius = 16
        let objects: [any AnnotationObject] = [
            RectangleObject(rect: rect, style: style), rounded,
            EllipseObject(rect: rect.offsetBy(dx: 200, dy: 0), style: style),
        ]
        let image = try #require(AnnotationRenderer.render(sourceImage: background, objects: objects))
        Attachment.record(try #require(pngData(of: image)), named: "Closed-\(filled ? "fill" : pattern.rawValue).png")
        let pixels = NSBitmapImageRep(cgImage: image)
        for center in [50, 150, 250] {
            let inside = try #require(pixels.colorAt(x: center, y: 40)?.usingColorSpace(.deviceRGB))
            if filled {
                #expect((0.4...0.6).contains(inside.redComponent))
            } else {
                #expect(inside.redComponent > 0.95)
                let edge = (center - 20...center + 20).compactMap { x in
                    pixels.colorAt(x: x, y: 10)?.usingColorSpace(.deviceRGB)?.redComponent
                }
                #expect((0.4...0.6).contains(try #require(edge.min())))
            }
        }
    }

    @Test func filledRectangleChangesPixelsInsideOnly() throws {
        let rectangle = RectangleObject(
            rect: CGRect(x: 10, y: 10, width: 20, height: 20),
            style: StrokeStyle(color: .red, filled: true)
        )
        let rendered = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: [rectangle]))

        let inside = try #require(TestSupport.color(of: rendered, x: 15, y: 15))
        let outside = try #require(TestSupport.color(of: rendered, x: 80, y: 80))
        #expect(inside.redComponent > 0.8)
        #expect(outside.blueComponent > 0.9)
    }

    /// Dotted strokes use zero-length dashes; a butt cap draws nothing, so a
    /// dotted outline must still produce visible pixels along its path.
    @Test func dottedOutlinesRenderVisibleDots() throws {
        let rectangle = RectangleObject(
            rect: CGRect(x: 10, y: 10, width: 80, height: 40),
            style: StrokeStyle(color: .red, lineWidth: 3, pattern: .dotted)
        )
        let ellipse = EllipseObject(
            rect: CGRect(x: 110, y: 10, width: 80, height: 40),
            style: StrokeStyle(color: .red, lineWidth: 3, pattern: .dotted)
        )
        let rendered = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: [rectangle, ellipse]))

        func isRed(_ x: Int, _ y: Int) -> Bool {
            guard let color = TestSupport.color(of: rendered, x: x, y: y) else { return false }
            return color.redComponent > 0.8 && color.blueComponent < 0.3
        }
        let topEdge = (10...90).contains { isRed($0, 10) }
        let midline = (110...190).contains { isRed($0, 30) }
        #expect(topEdge)
        #expect(midline)
    }

    @Test func spotlightDimsOutsideItsHole() throws {
        let spotlight = SpotlightObject(rect: CGRect(x: 20, y: 20, width: 40, height: 40))
        let rendered = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: [spotlight]))

        let inside = try #require(TestSupport.color(of: rendered, x: 40, y: 40))
        let outside = try #require(TestSupport.color(of: rendered, x: 5, y: 5))
        #expect(inside.blueComponent > 0.9)
        #expect(outside.blueComponent < 0.6)
    }

    /// The canvas margin exists so annotations outside the image are not
    /// clipped; dimming it would paint an opaque frame around the screenshot.
    @Test func spotlightLeavesTheExpandedCanvasMarginTransparent() throws {
        let object = RectangleObject(
            rect: CGRect(x: -20, y: -20, width: 50, height: 50),
            style: StrokeStyle(lineWidth: 2)
        )
        let spotlight = SpotlightObject(rect: CGRect(x: 100, y: 40, width: 40, height: 40))
        let canvas = AnnotationRenderer.canvasRect(
            imageSize: CGSize(width: 200, height: 100), objects: [object])
        let rendered = try #require(
            AnnotationRenderer.render(
                sourceImage: source, objects: [object, spotlight], expandsCanvas: true))
        #expect(rendered.width == Int(canvas.width))

        // (2, 2) sits in the added margin, left of the original image.
        let margin = try #require(TestSupport.color(of: rendered, x: 2, y: 2))
        #expect(margin.alphaComponent == 0, "the added margin must stay transparent")
    }

    @Test func pixelateMakesPixelsUniformWithinABlock() throws {
        let textured = TestSupport.makeRowIndexedImage(width: 100, height: 100)
        let pixelate = PixelateObject(
            rect: CGRect(x: 0, y: 0, width: 50, height: 50),
            blockSize: 10
        )
        let rendered = try #require(
            AnnotationRenderer.render(sourceImage: textured, objects: [pixelate]))

        // Two pixels inside the same 10×10 block must end up identical.
        let first = try #require(TestSupport.color(of: rendered, x: 2, y: 2))
        let second = try #require(TestSupport.color(of: rendered, x: 8, y: 8))
        #expect(abs(first.redComponent - second.redComponent) < 0.01)

        // Row 18 is the next 10-pixel block and must not be averaged into row 8.
        let third = try #require(TestSupport.color(of: rendered, x: 2, y: 18))
        #expect(abs(first.redComponent - third.redComponent) > 0.01)
    }

    @Test func renderPreservesSourceColorSpace() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(
            CGContext(
                data: nil,
                width: 32,
                height: 32,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let source = try #require(context.makeImage())

        let rendered = try #require(AnnotationRenderer.render(sourceImage: source, objects: []))
        let renderedSpace = try #require(rendered.colorSpace)
        #expect(CFEqual(renderedSpace, space))
    }

    /// A zero or negative block size must not hang the preview grid loop.
    @Test func pixelateGridTerminatesForNonPositiveBlockSizes() throws {
        for blockSize in [CGFloat(0), -12] {
            let object = PixelateObject(
                rect: CGRect(x: 10, y: 10, width: 40, height: 40),
                blockSize: blockSize
            )
            let context = try #require(
                CGContext(
                    data: nil,
                    width: 100,
                    height: 100,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
            object.render(in: context)
            #expect(context.makeImage() != nil)
        }
    }

    @Test func pixelateReusesCachedRedactionAcrossRedraws() throws {
        let source = TestSupport.makeRowIndexedImage(width: 100, height: 100)
        let object = PixelateObject(
            rect: CGRect(x: 0, y: 0, width: 50, height: 50),
            blockSize: 10
        )
        let context = try #require(
            CGContext(
                data: nil,
                width: 100,
                height: 100,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))

        #expect(object.renderWithSource(in: context, sourceImage: source))
        #expect(object.renderWithSource(in: context, sourceImage: source))
        #expect(object.redactionBuildCount == 1)

        object.rect.origin.x += 10
        #expect(object.renderWithSource(in: context, sourceImage: source))
        #expect(object.redactionBuildCount == 2)
    }

    @Test func composeDrawsObjectsAndTheDraftSpotlightTogether() throws {
        let context = try #require(
            CGContext(
                data: nil,
                width: 200,
                height: 100,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)

        let rectangle = RectangleObject(
            rect: CGRect(x: 10, y: 10, width: 20, height: 20),
            style: StrokeStyle(color: .red, filled: true))
        let draftSpotlight = SpotlightObject(rect: CGRect(x: 100, y: 20, width: 40, height: 40))
        let composed = AnnotationRenderer.compose(
            [rectangle],
            draft: draftSpotlight,
            sourceImage: nil,
            canvas: CGRect(x: 0, y: 0, width: 200, height: 100),
            extraSpotlight: draftSpotlight.rect,
            in: context
        )
        #expect(composed)

        let image = try #require(context.makeImage())
        let insideRectangle = try #require(TestSupport.color(of: image, x: 15, y: 15))
        let insideDraftHole = try #require(TestSupport.color(of: image, x: 120, y: 40))
        let outside = try #require(TestSupport.color(of: image, x: 5, y: 5))
        #expect(insideRectangle.redComponent > 0.8)
        #expect(insideDraftHole.blueComponent > 0.9)
        #expect(outside.blueComponent < 0.6)
    }

    @Test func failedPixelationDoesNotReturnTheUnredactedSource() {
        let pixelate = PixelateObject(
            rect: CGRect(x: 10, y: 10, width: 20, height: 20),
            blockSize: 10,
            pixelationBuilder: { _, _ in nil }
        )

        #expect(AnnotationRenderer.render(sourceImage: source, objects: [pixelate]) == nil)
    }

    @Test func failedPixelationCoversThePreviewWithOpaqueFallback() throws {
        let pixelate = PixelateObject(
            rect: CGRect(x: 10, y: 10, width: 20, height: 20),
            blockSize: 10,
            pixelationBuilder: { _, _ in nil }
        )
        let context = try #require(
            CGContext(
                data: nil,
                width: 200,
                height: 100,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)

        let second = PixelateObject(
            rect: CGRect(x: 40, y: 10, width: 20, height: 20),
            blockSize: 10,
            pixelationBuilder: { _, _ in nil })
        let draft = RectangleObject(
            rect: CGRect(x: 70, y: 10, width: 20, height: 20),
            style: StrokeStyle(color: .red, filled: true))
        let complete = AnnotationRenderer.compose(
            [pixelate, second], draft: draft, sourceImage: source,
            canvas: CGRect(x: 0, y: 0, width: 200, height: 100), in: context)
        #expect(!complete)

        let preview = try #require(context.makeImage())
        let covered = try #require(TestSupport.color(of: preview, x: 15, y: 15))
        let outside = try #require(TestSupport.color(of: preview, x: 80, y: 80))
        let secondCover = try #require(TestSupport.color(of: preview, x: 45, y: 15))
        let laterDraft = try #require(TestSupport.color(of: preview, x: 75, y: 15))
        #expect(secondCover.blueComponent < 0.05)
        #expect(secondCover.alphaComponent > 0.99)
        #expect(laterDraft.redComponent > 0.8)
        #expect(covered.redComponent < 0.05)
        #expect(covered.greenComponent < 0.05)
        #expect(covered.blueComponent < 0.05)
        #expect(outside.blueComponent > 0.9)
    }

    /// The line-style control is offered for these tools, so the render must
    /// actually change when the pattern changes.
    @Test func dashedPatternChangesRectangleEllipseAndFreehandRendering() throws {
        let rect = CGRect(x: 20, y: 20, width: 160, height: 60)
        let solidStyle = StrokeStyle(lineWidth: 6)
        var dashedStyle = solidStyle
        dashedStyle.pattern = .dashed
        let pairs: [(any AnnotationObject, any AnnotationObject)] = [
            (RectangleObject(rect: rect, style: solidStyle), RectangleObject(rect: rect, style: dashedStyle)),
            (EllipseObject(rect: rect, style: solidStyle), EllipseObject(rect: rect, style: dashedStyle)),
            (
                FreehandObject(
                    points: [CGPoint(x: 20, y: 50), CGPoint(x: 180, y: 50)],
                    style: solidStyle),
                FreehandObject(
                    points: [CGPoint(x: 20, y: 50), CGPoint(x: 180, y: 50)],
                    style: dashedStyle)
            ),
        ]
        for (solid, dashed) in pairs {
            let solidImage = try #require(
                AnnotationRenderer.render(sourceImage: source, objects: [solid]))
            let dashedImage = try #require(
                AnnotationRenderer.render(sourceImage: source, objects: [dashed]))
            let solidData = try #require(pngData(of: solidImage))
            let dashedData = try #require(pngData(of: dashedImage))
            #expect(solidData != dashedData, "\(type(of: solid)) must honor StrokePattern")
        }
    }

    /// `.filled`/`.double` arrows use a butt cap; a dotted pattern of
    /// zero-length dashes would otherwise leave only the head visible.
    @Test func dottedFilledArrowKeepsItsShaftVisible() throws {
        let arrow = ArrowObject(
            start: CGPoint(x: 10, y: 50),
            end: CGPoint(x: 90, y: 50),
            style: StrokeStyle(color: .red, lineWidth: 4, pattern: .dotted, arrowHead: .filled)
        )
        let whiteSource = TestSupport.makeImage(width: 100, height: 100, color: .white)
        let rendered = try #require(
            AnnotationRenderer.render(sourceImage: whiteSource, objects: [arrow]))

        var redPixels = 0
        for x in 20..<70 {
            for y in 46..<54 {
                guard let color = TestSupport.color(of: rendered, x: x, y: y) else { continue }
                if color.redComponent > 0.9, color.greenComponent < 0.5, color.blueComponent < 0.5 {
                    redPixels += 1
                }
            }
        }
        #expect(redPixels > 0, "a dotted filled arrow must still draw its shaft")
    }

    private func pngData(of image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    @Test func renderAppliesObjectsInArrayOrder() throws {
        let red = RectangleObject(
            rect: CGRect(x: 10, y: 10, width: 30, height: 30),
            style: StrokeStyle(color: .red, filled: true)
        )
        let green = RectangleObject(
            rect: CGRect(x: 20, y: 20, width: 30, height: 30),
            style: StrokeStyle(color: .green, filled: true)
        )
        let rendered = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: [red, green]))

        // The overlap is painted by the later object.
        let overlap = try #require(TestSupport.color(of: rendered, x: 30, y: 30))
        #expect(overlap.greenComponent > overlap.redComponent)
    }
}
