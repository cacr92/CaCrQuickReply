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
    /// Shared by the settings slider and the stored-value migration so the UI
    /// never offers a delay that PasteService silently raises.
    static let restoreDelayRange: ClosedRange<Double> = 0.15...0.6

    @Published var pressEnterByDefault: Bool { didSet { persist() } }
    @Published var restoreClipboard: Bool { didSet { persist() } }
    @Published var restoreDelay: Double { didSet { persist() } }
    @Published var hotKeyTrigger: HotKeyTrigger { didSet { persist() } }
    @Published var doubleTapModifier: DoubleTapDetector.Modifier { didSet { persist() } }
    @Published var clipboardHistoryPaused: Bool { didSet { persist() } }
    @Published var panelPosition: PanelPosition { didSet { persist() } }
    @Published var appTheme: AppTheme { didSet { persist() } }
    /// URL scheme fill is off by default: any process that knows a phrase UUID
    /// could otherwise inject text into the frontmost app without consent.
    @Published var allowURLFill: Bool { didSet { persist() } }
    /// User-defined order of the peek panel's filter chips; empty means the
    /// default order (groups first, then the built-in filters).
    @Published var peekFilterOrder: [String] { didSet { persist() } }
    /// Last annotation color/width; new captures start with the user's choice.
    @Published var annotationColor: AnnotationColor { didSet { persist() } }
    @Published var annotationLineWidth: Double { didSet { persist() } }
    @Published var annotationPattern: StrokePattern { didSet { persist() } }
    @Published var annotationArrowHead: ArrowHeadStyle { didSet { persist() } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pressEnterByDefault = defaults.bool(forKey: "pressEnterByDefault")
        restoreClipboard = defaults.object(forKey: "restoreClipboard") as? Bool ?? true
        let storedRestoreDelay = defaults.object(forKey: "restoreDelay") as? Double ?? 0.25
        restoreDelay = min(
            max(storedRestoreDelay, Self.restoreDelayRange.lowerBound),
            Self.restoreDelayRange.upperBound)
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
        annotationColor = style.color
        annotationLineWidth = min(max(Double(style.lineWidth), 1), 12)
        annotationPattern = style.pattern
        annotationArrowHead = style.arrowHead
    }

    private func persist() {
        defaults.set(pressEnterByDefault, forKey: "pressEnterByDefault")
        defaults.set(restoreClipboard, forKey: "restoreClipboard")
        defaults.set(restoreDelay, forKey: "restoreDelay")
        defaults.set(hotKeyTrigger.rawValue, forKey: "hotKeyTrigger")
        defaults.set(doubleTapModifier.rawValue, forKey: "doubleTapModifier")
        defaults.set(clipboardHistoryPaused, forKey: "clipboardHistoryPaused")
        defaults.set(panelPosition.rawValue, forKey: "panelPosition")
        defaults.set(appTheme.rawValue, forKey: "appTheme")
        defaults.set(allowURLFill, forKey: "allowURLFill")
        defaults.set(peekFilterOrder, forKey: "peekFilterOrder")
        defaults.set(annotationColor.rawValue, forKey: "annotationColor")
        defaults.set(annotationLineWidth, forKey: "annotationLineWidth")
        defaults.set(annotationPattern.rawValue, forKey: "annotationPattern")
        defaults.set(annotationArrowHead.rawValue, forKey: "annotationArrowHead")
    }
}
