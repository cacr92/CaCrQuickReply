import AppKit
import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public enum AnnotationTool: String, CaseIterable, Sendable {
    case select, arrow, line, rectangle, ellipse, text, freehand, pixelate, highlighter, spotlight, redact
}

extension AnnotationTool {
    // A new highlight has a fixed fill. An existing one can still be recolored as a rectangle.
    var usesPresetColor: Bool {
        switch self {
        case .highlighter, .pixelate, .spotlight, .redact: false
        case .select, .rectangle, .ellipse, .arrow, .line, .text, .freehand: true
        }
    }

    var usesPresetStroke: Bool { usesPresetColor && self != .text }

    var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .freehand: return "pencil.tip"
        case .text: return "textformat"
        case .pixelate: return "square.grid.3x3.fill"
        case .redact: return "eye.slash.fill"
        case .spotlight: return "flashlight.on.fill"
        case .highlighter: return "highlighter"
        }
    }

    var displayName: String {
        switch self {
        case .select: return "选择"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .line: return "直线"
        case .freehand: return "画笔"
        case .text: return "文字"
        case .pixelate: return "马赛克"
        case .redact: return "隐私遮挡"
        case .spotlight: return "聚光灯"
        case .highlighter: return "高亮"
        }
    }
}

public struct ObjectID: Hashable, Sendable {
    public let value: UUID
    public init() { self.value = UUID() }
}

public enum StrokePattern: String, Codable, CaseIterable, Equatable, Sendable {
    case solid
    case dashed
    case dotted

    public func apply(to context: CGContext, lineWidth: CGFloat) {
        switch self {
        case .solid:
            context.setLineDash(phase: 0, lengths: [])
        case .dashed:
            context.setLineDash(phase: 0, lengths: [lineWidth * 3, lineWidth * 2])
        case .dotted:
            context.setLineDash(phase: 0, lengths: [0, max(lineWidth * 2, 6)])
        }
    }
}

public enum ArrowHeadStyle: String, Codable, CaseIterable, Equatable, Sendable {
    /// Open "V" head.
    case standard
    /// Solid triangle head.
    case filled
    /// Solid heads at both ends.
    case double
    /// Shaft widens from tail to a solid head.
    case tapered
}

public struct StrokeStyle: Equatable, Sendable {
    public var color: AnnotationColor
    public var lineWidth: CGFloat
    public var opacity: CGFloat
    public var filled: Bool
    public var pattern: StrokePattern
    /// Only arrows use this.
    public var arrowHead: ArrowHeadStyle

    public init(
        color: AnnotationColor = .red,
        lineWidth: CGFloat = 3,
        opacity: CGFloat = 1,
        filled: Bool = false,
        pattern: StrokePattern = .solid,
        arrowHead: ArrowHeadStyle = .standard
    ) {
        self.color = color
        self.lineWidth = lineWidth
        self.opacity = opacity
        self.filled = filled
        self.pattern = pattern
        self.arrowHead = arrowHead
    }
}

public struct AnnotationColor: RawRepresentable, Codable, CaseIterable, Hashable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercase = trimmed.lowercased()
        if Self.presetColors.keys.contains(lowercase) {
            self.rawValue = lowercase
            return
        }

        let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard hex.count == 6, UInt32(hex, radix: 16) != nil else { return nil }
        self.rawValue = "#\(hex.uppercased())"
    }

    public init(nsColor: NSColor) {
        guard let rgb = nsColor.usingColorSpace(.deviceRGB) else {
            self.rawValue = Self.black.rawValue
            return
        }

        self.rawValue = String(
            format: "#%02X%02X%02X",
            Int(round(rgb.redComponent * 255)),
            Int(round(rgb.greenComponent * 255)),
            Int(round(rgb.blueComponent * 255))
        )
    }

    public static let red = AnnotationColor(rawValue: "red")!
    public static let orange = AnnotationColor(rawValue: "orange")!
    public static let yellow = AnnotationColor(rawValue: "yellow")!
    public static let green = AnnotationColor(rawValue: "green")!
    public static let blue = AnnotationColor(rawValue: "blue")!
    public static let purple = AnnotationColor(rawValue: "purple")!
    public static let white = AnnotationColor(rawValue: "white")!
    public static let black = AnnotationColor(rawValue: "black")!

    public static let allCases: [AnnotationColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .white, .black,
    ]

    public var cgColor: CGColor {
        if let preset = Self.presetColors[rawValue]?.color {
            return preset
        }

        let hex = rawValue.dropFirst()
        guard let value = UInt32(hex, radix: 16) else {
            return Self.presetColors[Self.black.rawValue]!.color
        }

        return CGColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    public var hexRGB: String {
        if rawValue.hasPrefix("#") {
            return rawValue
        }

        guard let components = cgColor.components, components.count >= 3 else { return "#000000" }
        return String(
            format: "#%02X%02X%02X",
            Int(round(components[0] * 255)),
            Int(round(components[1] * 255)),
            Int(round(components[2] * 255))
        )
    }

    public var nsColor: NSColor { NSColor(cgColor: cgColor)! }

    public var displayName: String {
        Self.presetColors[rawValue]?.name ?? rawValue
    }

    private static let presetColors: [String: (name: String, color: CGColor)] = [
        "red": ("红色", CGColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)),
        "orange": ("橙色", CGColor(red: 1, green: 0.58, blue: 0, alpha: 1)),
        "yellow": ("黄色", CGColor(red: 1, green: 0.8, blue: 0, alpha: 1)),
        "green": ("绿色", CGColor(red: 0.2, green: 0.78, blue: 0.35, alpha: 1)),
        "blue": ("蓝色", CGColor(red: 0, green: 0.48, blue: 1, alpha: 1)),
        "purple": ("紫色", CGColor(red: 0.69, green: 0.32, blue: 0.87, alpha: 1)),
        "white": ("白色", CGColor(red: 1, green: 1, blue: 1, alpha: 1)),
        "black": ("黑色", CGColor(red: 0, green: 0, blue: 0, alpha: 1)),
    ]
}

public protocol AnnotationObject: AnyObject, Sendable {
    var id: ObjectID { get }
    var style: StrokeStyle { get set }
    var bounds: CGRect { get }
    /// The drawn path's own rect, without the stroke `bounds` covers.
    var pathBounds: CGRect { get }
    /// Line, arrow and freehand strokes can have length without enclosing an area.
    var isMeaningful: Bool { get }
    func hitTest(point: CGPoint, threshold: CGFloat) -> Bool
    func render(in context: CGContext)
    func move(by delta: CGSize)
    /// Resizes the geometry into `newBounds` (the object's `pathBounds`).
    func resize(to newBounds: CGRect)
    func copy() -> any AnnotationObject
}

extension AnnotationObject {
    public var pathBounds: CGRect { bounds }

    public var isMeaningful: Bool {
        let bounds = pathBounds
        return !bounds.isEmpty && (bounds.width >= 1 || bounds.height >= 1)
    }
}

public protocol RectBasedAnnotation: AnnotationObject {
    var rect: CGRect { get set }
}

extension RectBasedAnnotation {
    public var pathBounds: CGRect { rect }

    public func move(by delta: CGSize) {
        rect.origin.x += delta.width
        rect.origin.y += delta.height
    }

    public func resize(to newBounds: CGRect) {
        rect = newBounds
    }
}

public protocol TwoPointAnnotation: AnnotationObject {
    var start: CGPoint { get set }
    var end: CGPoint { get set }
    var controlPoint: CGPoint? { get set }
}

extension TwoPointAnnotation {
    func appendUntrimmedPath(in ctx: CGContext) {
        ctx.move(to: start)
        if let controlPoint {
            ctx.addQuadCurve(to: end, control: controlPoint)
        } else {
            ctx.addLine(to: end)
        }
    }

    /// A click can have padded bounds even before the user draws the shaft.
    public var isMeaningful: Bool {
        abs(end.x - start.x) >= 1 || abs(end.y - start.y) >= 1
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
        hitsShaft(point: point, threshold: threshold)
    }

    func hitsShaft(point: CGPoint, threshold: CGFloat) -> Bool {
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
}
