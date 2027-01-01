import Combine
import Foundation
import QuickReplyCore

enum PanelPosition: String, CaseIterable, Identifiable {
    case statusBar
    case mouse

    var id: String { rawValue }

    var label: String {
        switch self {
        case .statusBar: return "菜单栏图标下方"
        case .mouse: return "鼠标指针附近"
        }
    }
}

final class SettingsStore: ObservableObject {
    @Published private(set) var applicationRules: [String: ApplicationRule]

    func setRule(_ rule: ApplicationRule, for bundleID: String) {
        guard !bundleID.isEmpty else { return }
        var updated = applicationRules
        updated[bundleID] = rule == ApplicationRule() ? nil : rule
        guard updated != applicationRules, let encoded = try? JSONEncoder().encode(updated) else { return }
        defaults.set(encoded, forKey: "applicationRules")
        applicationRules = updated
    }

    @Published var pressEnterByDefault: Bool {
        didSet {
            if oldValue != pressEnterByDefault { defaults.set(pressEnterByDefault, forKey: "pressEnterByDefault") }
        }
    }
    @Published var hotKeyTrigger: HotKeyTrigger {
        didSet {
            if oldValue != hotKeyTrigger { defaults.set(hotKeyTrigger.rawValue, forKey: "hotKeyTrigger") }
        }
    }
    @Published var doubleTapModifier: DoubleTapDetector.Modifier {
        didSet {
            if oldValue != doubleTapModifier { defaults.set(doubleTapModifier.rawValue, forKey: "doubleTapModifier") }
        }
    }
    @Published var clipboardHistoryPaused: Bool {
        didSet {
            if oldValue != clipboardHistoryPaused {
                defaults.set(clipboardHistoryPaused, forKey: "clipboardHistoryPaused")
            }
        }
    }
    @Published var panelPosition: PanelPosition {
        didSet {
            if oldValue != panelPosition { defaults.set(panelPosition.rawValue, forKey: "panelPosition") }
        }
    }
    @Published var appTheme: AppTheme {
        didSet {
            if oldValue != appTheme { defaults.set(appTheme.rawValue, forKey: "appTheme") }
        }
    }
    /// URL scheme fill is off by default: any process that knows a phrase UUID
    /// could otherwise inject text into the frontmost app without consent.
    @Published var allowURLFill: Bool {
        didSet {
            if oldValue != allowURLFill { defaults.set(allowURLFill, forKey: "allowURLFill") }
        }
    }
    /// User-defined order of the peek panel's filter chips; empty means the
    /// default order (groups first, then the built-in filters).
    @Published var peekFilterOrder: [String] {
        didSet {
            if oldValue != peekFilterOrder { defaults.set(peekFilterOrder, forKey: "peekFilterOrder") }
        }
    }
    /// Last annotation color/width; new captures start with the user's choice.
    @Published var annotationColor: AnnotationColor {
        didSet {
            if oldValue != annotationColor { defaults.set(annotationColor.rawValue, forKey: "annotationColor") }
        }
    }
    @Published var annotationLineWidth: Double {
        didSet {
            if oldValue != annotationLineWidth { defaults.set(annotationLineWidth, forKey: "annotationLineWidth") }
        }
    }
    @Published var annotationPattern: StrokePattern {
        didSet {
            if oldValue != annotationPattern { defaults.set(annotationPattern.rawValue, forKey: "annotationPattern") }
        }
    }
    @Published var annotationArrowHead: ArrowHeadStyle {
        didSet {
            if oldValue != annotationArrowHead {
                defaults.set(annotationArrowHead.rawValue, forKey: "annotationArrowHead")
            }
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        applicationRules =
            defaults.data(forKey: "applicationRules").flatMap {
                try? JSONDecoder().decode([String: ApplicationRule].self, from: $0)
            } ?? [:]
        pressEnterByDefault = defaults.bool(forKey: "pressEnterByDefault")
        hotKeyTrigger = defaults.string(forKey: "hotKeyTrigger").flatMap(HotKeyTrigger.init(rawValue:)) ?? .shortcut
        doubleTapModifier =
            defaults.string(forKey: "doubleTapModifier").flatMap(DoubleTapDetector.Modifier.init(rawValue:)) ?? .control
        clipboardHistoryPaused = defaults.bool(forKey: "clipboardHistoryPaused")
        panelPosition =
            defaults.string(forKey: "panelPosition").flatMap(PanelPosition.init(rawValue:)) ?? .statusBar
        appTheme =
            defaults.string(forKey: "appTheme").flatMap(AppTheme.init(rawValue:)) ?? .system
        allowURLFill = defaults.bool(forKey: "allowURLFill")
        peekFilterOrder = defaults.stringArray(forKey: "peekFilterOrder") ?? []
        annotationColor =
            defaults.string(forKey: "annotationColor").flatMap(AnnotationColor.init(rawValue:))
            ?? .red
        let storedLineWidth = defaults.object(forKey: "annotationLineWidth") as? Double ?? 3
        annotationLineWidth = min(max(storedLineWidth, 1), 12)
        annotationPattern =
            defaults.string(forKey: "annotationPattern").flatMap(StrokePattern.init(rawValue:))
            ?? .solid
        annotationArrowHead =
            defaults.string(forKey: "annotationArrowHead").flatMap(ArrowHeadStyle.init(rawValue:))
            ?? .standard
    }

    var annotationStyle: StrokeStyle {
        StrokeStyle(
            color: annotationColor,
            lineWidth: CGFloat(annotationLineWidth),
            pattern: annotationPattern,
            arrowHead: annotationArrowHead)
    }

    func updateAnnotationStyle(_ style: StrokeStyle) {
        let width = min(max(Double(style.lineWidth), 1), 12)
        if annotationColor != style.color { annotationColor = style.color }
        if annotationLineWidth != width { annotationLineWidth = width }
        if annotationPattern != style.pattern { annotationPattern = style.pattern }
        if annotationArrowHead != style.arrowHead { annotationArrowHead = style.arrowHead }
    }
}
