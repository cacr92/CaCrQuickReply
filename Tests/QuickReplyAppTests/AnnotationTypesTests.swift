import AppKit
import CoreGraphics
import Testing

@testable import QuickReply

struct AnnotationTypesTests {
    // MARK: - Colors

    @Test func colorParsesPresetsCaseInsensitively() {
        #expect(AnnotationColor(rawValue: "red") == .red)
        #expect(AnnotationColor(rawValue: " RED ")?.rawValue == "red")
        #expect(AnnotationColor(rawValue: "#FF0000")?.rawValue == "#FF0000")
        #expect(AnnotationColor(rawValue: "ff8800")?.rawValue == "#FF8800")
    }

    @Test func colorRejectsInvalidValues() {
        #expect(AnnotationColor(rawValue: "") == nil)
        #expect(AnnotationColor(rawValue: "#FFF") == nil)
        #expect(AnnotationColor(rawValue: "gggggg") == nil)
        #expect(AnnotationColor(rawValue: "reddish") == nil)
    }

    @Test func colorConvertsToCGColorAndBack() {
        let color = AnnotationColor(rawValue: "#00FF00")
        let cg = color?.cgColor
        #expect(cg?.components?.count ?? 0 >= 3)
        #expect(cg?.components?[0] == 0)
        #expect(cg?.components?[1] == 1)
        #expect(cg?.components?[2] == 0)

        let fromColor = AnnotationColor(nsColor: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        #expect(fromColor.rawValue == "#00FF00")
    }

    @Test func colorDisplayNameAndHex() {
        #expect(AnnotationColor.allCases.map(\.displayName) == ["红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "白色", "黑色"])
        #expect(AnnotationColor(rawValue: "#00FF00")?.displayName == "#00FF00")
        #expect(AnnotationColor.red.hexRGB.hasPrefix("#"))
        #expect(AnnotationColor.red.hexRGB.count == 7)
    }

    @Test func colorRoundTripsThroughCodable() throws {
        let data = try JSONEncoder().encode(AnnotationColor.purple)
        let decoded = try JSONDecoder().decode(AnnotationColor.self, from: data)
        #expect(decoded == .purple)
    }

    // MARK: - Identity and styles

    @Test func objectIDsAreUnique() {
        let first = ObjectID()
        #expect(first != ObjectID())
    }

    @Test func styleEnumsRoundTripRawValues() {
        for pattern in StrokePattern.allCases {
            #expect(StrokePattern(rawValue: pattern.rawValue) == pattern)
        }
        for head in ArrowHeadStyle.allCases {
            #expect(ArrowHeadStyle(rawValue: head.rawValue) == head)
        }
    }

    @Test func strokedRectanglesAndEllipsesIncludeTheStrokeInBounds() {
        let rect = CGRect(x: 10, y: 10, width: 20, height: 20)
        let stroked = rect.insetBy(dx: -2.5, dy: -2.5)

        let rectangle = RectangleObject(rect: rect, style: StrokeStyle(lineWidth: 5))
        let ellipse = EllipseObject(rect: rect, style: StrokeStyle(lineWidth: 5))
        #expect(rectangle.bounds == stroked)
        #expect(ellipse.bounds == stroked)
        // Minimum-size checks ignore the stroke.
        #expect(rectangle.pathBounds == rect)
        #expect(ellipse.pathBounds == rect)
        // A filled shape has no stroke outside the path.
        #expect(
            RectangleObject(rect: rect, style: StrokeStyle(lineWidth: 5, filled: true)).bounds == rect)
        #expect(EllipseObject(rect: rect, style: StrokeStyle(lineWidth: 5, filled: true)).bounds == rect)

        let arrow = ArrowObject(
            start: CGPoint(x: 1, y: 2), end: CGPoint(x: 3, y: 4),
            style: StrokeStyle(lineWidth: 5))
        #expect(arrow.pathBounds == CGRect(x: 1, y: 2, width: 2, height: 2))
        #expect(arrow.bounds.width > arrow.pathBounds.width)
    }

    /// Resizing used the stroke-padded `bounds` as the source rectangle, so
    /// every drag remapped the geometry from a larger box and the shape drifted
    /// away from the handle even at the first step.
    @Test func strokeObjectsResizeFromTheirPathBounds() {
        let line = LineObject(
            start: .zero, end: CGPoint(x: 100, y: 50),
            style: StrokeStyle(lineWidth: 10))
        line.resize(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(line.start == .zero)
        #expect(line.end == CGPoint(x: 200, y: 100))

        let arrow = ArrowObject(
            start: CGPoint(x: 10, y: 20), end: CGPoint(x: 110, y: 70),
            style: StrokeStyle(lineWidth: 10))
        arrow.resize(to: CGRect(x: 10, y: 20, width: 200, height: 100))
        #expect(arrow.start == CGPoint(x: 10, y: 20))
        #expect(arrow.end == CGPoint(x: 210, y: 120))

        let freehand = FreehandObject(
            points: [.zero, CGPoint(x: 50, y: 25), CGPoint(x: 100, y: 50)],
            style: StrokeStyle(lineWidth: 10))
        freehand.resize(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(freehand.points == [.zero, CGPoint(x: 100, y: 50), CGPoint(x: 200, y: 100)])

        // A perfectly horizontal stroke has zero height; it must still accept
        // a vertical resize instead of returning early.
        let horizontal = FreehandObject(
            points: [CGPoint(x: 0, y: 10), CGPoint(x: 100, y: 10)],
            style: StrokeStyle(lineWidth: 4))
        horizontal.resize(to: CGRect(x: 0, y: 0, width: 100, height: 40))
        #expect(horizontal.points.allSatisfy { $0.y == 20 })
    }

    @Test(arguments: [AnnotationTool.pixelate, .spotlight, .rectangle, .ellipse, .highlighter])
    func areaToolsRequireANonemptyPath(_ tool: AnnotationTool) throws {
        func draft(to end: CGPoint) throws -> any AnnotationObject {
            try #require(AnnotationObjectFactory.make(tool: tool, from: .zero, to: end, style: StrokeStyle()))
        }

        #expect(try !draft(to: CGPoint(x: 0, y: 20)).isMeaningful)
        #expect(try !draft(to: CGPoint(x: 20, y: 0)).isMeaningful)
        #expect(try draft(to: CGPoint(x: 1, y: 1)).isMeaningful)
        #expect(try draft(to: CGPoint(x: 0.5, y: 20)).isMeaningful)
    }

    /// A click has no dragged extent; stroke bounds pad by line width and the
    /// arrow head, which used to make it pass the minimum-size check.
    @Test func clickIsNotMeaningfulForStrokeTools() {
        let point = CGPoint(x: 12, y: 8)
        let line = LineObject(start: point, end: point, style: StrokeStyle(lineWidth: 3))
        let arrow = ArrowObject(start: point, end: point, style: StrokeStyle(lineWidth: 3))
        let freehand = FreehandObject(points: [point, point], style: StrokeStyle(lineWidth: 3))
        #expect(!line.isMeaningful)
        #expect(!arrow.isMeaningful)
        #expect(!freehand.isMeaningful)

        #expect(LineObject(start: point, end: CGPoint(x: 15, y: 8)).isMeaningful)
        #expect(ArrowObject(start: point, end: CGPoint(x: 12, y: 11)).isMeaningful)
        freehand.addPoint(CGPoint(x: 13, y: 8))
        #expect(freehand.isMeaningful)
        #expect(!RectangleObject(rect: .zero).isMeaningful)
    }

    /// A short arrow keeps its head behind the tail instead of overshooting it.
    @Test func shortArrowHeadIsClampedToTheShaft() {
        let short = ArrowObject(
            start: .zero, end: CGPoint(x: 4, y: 0), style: StrokeStyle(lineWidth: 3))
        #expect(short.bounds.minX >= -2.1)

        let long = ArrowObject(
            start: .zero, end: CGPoint(x: 100, y: 0), style: StrokeStyle(lineWidth: 3))
        #expect(long.bounds.minX <= -14.9, "long arrows keep the full head")
    }

    @Test func annotationToolCoversEditorTools() {
        let tools = Set(AnnotationTool.allCases)
        #expect(tools.contains(.select))
        #expect(tools.contains(.rectangle))
        #expect(tools.contains(.ellipse))
        #expect(tools.contains(.arrow))
        #expect(tools.contains(.line))
        #expect(tools.contains(.freehand))
        #expect(tools.contains(.text))
        #expect(tools.contains(.pixelate))
        #expect(tools.contains(.spotlight))
        #expect(tools.contains(.highlighter))
    }

    // MARK: - Geometry helpers

    @Test func distanceToSegmentHandlesInsideAndOutside() {
        let start = CGPoint(x: 0, y: 0)
        let end = CGPoint(x: 100, y: 0)

        #expect(AnnotationGeometry.distanceToSegment(point: CGPoint(x: 50, y: 0), start: start, end: end) == 0)
        #expect(AnnotationGeometry.distanceToSegment(point: CGPoint(x: 50, y: 10), start: start, end: end) == 10)
        // Beyond the end, distance is measured to the endpoint.
        #expect(AnnotationGeometry.distanceToSegment(point: CGPoint(x: 130, y: 0), start: start, end: end) == 30)
        // Degenerate segment falls back to point distance.
        #expect(
            AnnotationGeometry.distanceToSegment(point: CGPoint(x: 3, y: 4), start: start, end: start) == 5)
    }

    @Test func areaAndStrokeTransformsPreserveGeometryThroughTheDocumentInterface() {
        let rect = CGRect(x: 20, y: 30, width: 40, height: 50)
        let target = CGRect(x: 10, y: 15, width: 30, height: 20)
        let delta = CGSize(width: 7, height: -3)
        let areas: [any RectBasedAnnotation] = [
            RectangleObject(rect: rect), EllipseObject(rect: rect),
            PixelateObject(rect: rect), SpotlightObject(rect: rect),
        ]
        for area in areas {
            let object: any AnnotationObject = area
            object.move(by: delta)
            #expect(object.pathBounds == rect.offsetBy(dx: 7, dy: -3))
            object.resize(to: target)
            #expect(area.rect == target)
        }

        let end = CGPoint(x: 60, y: 30)
        let strokes: [any TwoPointAnnotation] = [
            LineObject(start: rect.origin, end: end), ArrowObject(start: rect.origin, end: end),
        ]
        for stroke in strokes {
            stroke.controlPoint = CGPoint(x: 40, y: 80)
            let object: any AnnotationObject = stroke
            #expect(object.hitTest(point: CGPoint(x: 40, y: 55), threshold: 0))
            object.move(by: delta)
            #expect(object.pathBounds == rect.offsetBy(dx: 7, dy: -3))
            object.resize(to: target)
            #expect(stroke.start == target.origin)
            #expect(stroke.end == CGPoint(x: 40, y: 15))
            #expect(stroke.controlPoint == CGPoint(x: 25, y: 35))
        }
    }

    @Test func quadraticCurveHitsBothEnds() {
        let start = CGPoint(x: 0, y: 0)
        let control = CGPoint(x: 50, y: 100)
        let end = CGPoint(x: 100, y: 0)

        #expect(AnnotationGeometry.quadraticPoint(t: 0, start: start, control: control, end: end) == start)
        #expect(AnnotationGeometry.quadraticPoint(t: 1, start: start, control: control, end: end) == end)

        let distance = AnnotationGeometry.distanceToQuadraticCurve(
            point: CGPoint(x: 50, y: 0), start: start, control: control, end: end)
        #expect(distance > 0)
    }

    @Test func curveEndAnglePointsAlongTheCurve() {
        let right = AnnotationGeometry.curveEndAngle(
            start: CGPoint(x: 0, y: 0), control: nil, end: CGPoint(x: 100, y: 0))
        #expect(abs(right) < 0.001)

        let left = AnnotationGeometry.curveEndAngle(
            start: CGPoint(x: 100, y: 0), control: nil, end: CGPoint(x: 0, y: 0))
        #expect(abs(abs(left) - .pi) < 0.001)
    }

    @Test func bezierSmoothingHandlesEmptySingleAndMultiPointPaths() {
        #expect(BezierSmoothing.smoothPath(from: []).isEmpty)

        let single = BezierSmoothing.smoothPath(from: [CGPoint(x: 5, y: 5)])
        #expect(single.currentPoint == CGPoint(x: 5, y: 5))

        let line = BezierSmoothing.smoothPath(
            from: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)])
        #expect(line.boundingBox == CGRect(x: 0, y: 0, width: 10, height: 10))

        let curve = BezierSmoothing.smoothPath(
            from: [
                CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10),
                CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 10),
            ])
        #expect(!curve.isEmpty)
        // CGRect.contains excludes max edges, so compare the bounds directly.
        #expect(curve.boundingBox.minX <= 0)
        #expect(curve.boundingBox.maxX >= 30)
        #expect(curve.boundingBox.maxY >= 10)
    }

    @Test func textObjectsUseTheSameMediumWeightTheyWereMeasuredWith() throws {
        let text = TextObject(text: "标注", origin: .zero, fontSize: 56)
        let font = try #require(NSFont(name: text.fontName, size: text.fontSize))
        let medium = NSFont.systemFont(ofSize: text.fontSize, weight: .medium)
        #expect(NSFontManager.shared.weight(of: font) == NSFontManager.shared.weight(of: medium))
        #expect(
            NSFontManager.shared.weight(of: medium)
                != NSFontManager.shared.weight(of: .systemFont(ofSize: text.fontSize)))
    }
}
