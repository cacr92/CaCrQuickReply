import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class ArrowObject: AnnotationObject, @unchecked Sendable {
    public let id = ObjectID()
    public var style: StrokeStyle
    public var start: CGPoint
    public var end: CGPoint
    public var controlPoint: CGPoint?
    public var headLength: CGFloat = 15

    public init(start: CGPoint, end: CGPoint, style: StrokeStyle = StrokeStyle()) {
        self.start = start
        self.end = end
        self.style = style
    }

    /// Endpoints only: `bounds` includes the arrowhead, so a click would
    /// otherwise commit a stray head.
    public var isMeaningful: Bool {
        abs(end.x - start.x) >= 1 || abs(end.y - start.y) >= 1
    }

    /// Arrowhead length scales with stroke width for visual consistency.
    private var effectiveHeadLength: CGFloat {
        let points = AnnotationGeometry.curvePoints(
            start: start, control: controlPoint, end: end, count: controlPoint == nil ? 1 : 32)
        let shaftLength = zip(points, points.dropFirst()).reduce(CGFloat.zero) {
            $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)
        }
        return min(max(headLength, style.lineWidth * 3), max(2, shaftLength * 0.5))
    }

    public var bounds: CGRect {
        let length = effectiveHeadLength
        let radius = style.lineWidth / 2
        let padding = max(length, style.arrowHead == .tapered ? style.lineWidth : radius)
        var result = pathBounds.insetBy(dx: -padding, dy: -padding)
        func includeHead(tip: CGPoint, tail: CGPoint) {
            let angle = AnnotationGeometry.curveEndAngle(start: tail, control: controlPoint, end: tip)
            let (first, second) = headCorners(tip: tip, angle: angle, length: headSize(length), spread: headSpread)
            let extra = style.arrowHead == .standard ? radius : 0
            for corner in [first, second] {
                result = result.union(CGRect(origin: corner, size: .zero).insetBy(dx: -extra, dy: -extra))
            }
        }
        includeHead(tip: end, tail: start)
        if style.arrowHead == .double { includeHead(tip: start, tail: end) }
        return result
    }

    private var headSpread: CGFloat { style.arrowHead == .standard ? .pi / 6 : .pi / 7 }

    private func headSize(_ length: CGFloat) -> CGFloat {
        switch style.arrowHead {
        case .standard: return length
        case .double, .filled: return length * 1.2
        case .tapered: return length * 1.3
        }
    }

    public var pathBounds: CGRect {
        let control = controlPoint ?? start
        let minX = min(min(start.x, end.x), control.x)
        let minY = min(min(start.y, end.y), control.y)
        let maxX = max(max(start.x, end.x), control.x)
        let maxY = max(max(start.y, end.y), control.y)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        if let controlPoint {
            return AnnotationGeometry.distanceToQuadraticCurve(
                point: point,
                start: start,
                control: controlPoint,
                end: end
            ) <= threshold + style.lineWidth / 2
        }

        return AnnotationGeometry.distanceToSegment(point: point, start: start, end: end)
            <= threshold + style.lineWidth / 2
    }

    public func render(in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(style.color.cgColor)
        ctx.setFillColor(style.color.cgColor)
        ctx.setLineWidth(style.lineWidth)
        ctx.setAlpha(style.opacity)
        let hl = headSize(effectiveHeadLength)
        let endAngle = AnnotationGeometry.curveEndAngle(start: start, control: controlPoint, end: end)

        switch style.arrowHead {
        case .standard:
            strokeShaft(in: ctx, cap: .round)
            ctx.setLineDash(phase: 0, lengths: [])
            let (p1, p2) = headCorners(tip: end, angle: endAngle, length: hl, spread: headSpread)
            ctx.move(to: end)
            ctx.addLine(to: p1)
            ctx.move(to: end)
            ctx.addLine(to: p2)
            ctx.strokePath()
        case .filled, .double:
            let trim = hl * 0.8
            strokeShaft(in: ctx, cap: .butt, trimStart: style.arrowHead == .double ? trim : 0, trimEnd: trim)
            fillHead(in: ctx, tip: end, angle: endAngle, length: hl)
            if style.arrowHead == .double {
                let startAngle = AnnotationGeometry.curveEndAngle(start: end, control: controlPoint, end: start)
                fillHead(in: ctx, tip: start, angle: startAngle, length: hl)
            }
        case .tapered:
            fillTaperedShaft(in: ctx, headLength: hl)
            fillHead(in: ctx, tip: end, angle: endAngle, length: hl)
        }
        ctx.restoreGState()
    }

    private func strokeShaft(in ctx: CGContext, cap: CGLineCap, trimStart: CGFloat = 0, trimEnd: CGFloat = 0) {
        // Dotted uses zero-length dashes; a butt cap draws nothing for them.
        ctx.setLineCap(style.pattern == .dotted ? .round : cap)
        style.pattern.apply(to: ctx, lineWidth: style.lineWidth)
        if trimStart == 0 && trimEnd == 0 {
            ctx.move(to: start)
            if let controlPoint {
                ctx.addQuadCurve(to: end, control: controlPoint)
            } else {
                ctx.addLine(to: end)
            }
        } else {
            ctx.addLines(between: shaftPoints(trimStart: trimStart, trimEnd: trimEnd))
        }
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    /// The shaft as a polyline, shortened by `trimStart` / `trimEnd` along its length
    /// so it ends at the base of a solid head instead of poking through its tip.
    private func shaftPoints(trimStart: CGFloat, trimEnd: CGFloat) -> [CGPoint] {
        let points = AnnotationGeometry.curvePoints(
            start: start, control: controlPoint, end: end, count: controlPoint == nil ? 1 : 32)
        var lengths: [CGFloat] = [0]
        for (a, b) in zip(points, points.dropFirst()) { lengths.append(lengths.last! + hypot(b.x - a.x, b.y - a.y)) }
        let total = lengths.last!
        let from = min(trimStart, total / 2)
        let to = max(total - trimEnd, from)
        func point(at distance: CGFloat) -> CGPoint {
            guard let i = lengths.firstIndex(where: { $0 >= distance }), i > 0 else { return points[0] }
            let t = (distance - lengths[i - 1]) / max(lengths[i] - lengths[i - 1], .ulpOfOne)
            return CGPoint(
                x: points[i - 1].x + (points[i].x - points[i - 1].x) * t,
                y: points[i - 1].y + (points[i].y - points[i - 1].y) * t)
        }
        let inner = zip(points, lengths).filter { $0.1 > from && $0.1 < to }.map(\.0)
        return [point(at: from)] + inner + [point(at: to)]
    }

    private func headCorners(tip: CGPoint, angle: CGFloat, length: CGFloat, spread: CGFloat) -> (CGPoint, CGPoint) {
        (
            CGPoint(x: tip.x - length * cos(angle - spread), y: tip.y - length * sin(angle - spread)),
            CGPoint(x: tip.x - length * cos(angle + spread), y: tip.y - length * sin(angle + spread))
        )
    }

    private func fillHead(in ctx: CGContext, tip: CGPoint, angle: CGFloat, length: CGFloat) {
        let (p1, p2) = headCorners(tip: tip, angle: angle, length: length, spread: headSpread)
        ctx.move(to: tip)
        ctx.addLine(to: p1)
        ctx.addLine(to: p2)
        ctx.closePath()
        ctx.fillPath()
    }

    /// A filled outline that is thin at the tail and as wide as the stroke near the head.
    private func fillTaperedShaft(in ctx: CGContext, headLength: CGFloat) {
        let points = shaftPoints(trimStart: 0, trimEnd: headLength * 0.8)
        let total = zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        guard total > 0 else { return }
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        var travelled: CGFloat = 0
        for (i, p) in points.enumerated() {
            if i > 0 { travelled += hypot(p.x - points[i - 1].x, p.y - points[i - 1].y) }
            let a = points[max(i - 1, 0)]
            let b = points[min(i + 1, points.count - 1)]
            let angle = atan2(b.y - a.y, b.x - a.x)
            let progress = min(travelled / max(total, 1), 1)
            let half = style.lineWidth * (0.15 + 0.85 * progress)
            left.append(CGPoint(x: p.x - half * sin(angle), y: p.y + half * cos(angle)))
            right.append(CGPoint(x: p.x + half * sin(angle), y: p.y - half * cos(angle)))
        }
        ctx.addLines(between: left + right.reversed())
        ctx.closePath()
        ctx.fillPath()
    }

    public func move(by delta: CGSize) {
        start.x += delta.width
        start.y += delta.height
        end.x += delta.width
        end.y += delta.height
        controlPoint?.x += delta.width
        controlPoint?.y += delta.height
    }

    public func resize(to newBounds: CGRect) {
        let old = pathBounds
        start = AnnotationGeometry.mapPoint(start, from: old, to: newBounds)
        end = AnnotationGeometry.mapPoint(end, from: old, to: newBounds)
        controlPoint = controlPoint.map {
            AnnotationGeometry.mapPoint($0, from: old, to: newBounds)
        }
    }

    public func copy() -> any AnnotationObject {
        let c = ArrowObject(start: start, end: end, style: style)
        c.controlPoint = controlPoint
        c.headLength = headLength
        return c
    }
}
