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

enum ClipboardCommand: String, Identifiable {
    case ignore = "忽略下一次复制"
    case cancelIgnore = "取消忽略下一次复制"
    case resume = "恢复记录"
    case fiveMinutes = "暂停 5 分钟"
    case fifteenMinutes = "暂停 15 分钟"
    case oneHour = "暂停 1 小时"
    case plainText = "仅记录纯文本"
    case sensitive = "忽略疑似敏感内容"
    case applications = "按应用排除…"

    var id: String { rawValue }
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
            if !clipboardHistoryPaused {
                clipboardResume = nil
                if clipboardPauseUntil != nil {
                    clipboardPauseUntil = nil
                    defaults.removeObject(forKey: "clipboardPauseUntil")
                }
            }
            if oldValue != clipboardHistoryPaused {
                defaults.set(clipboardHistoryPaused, forKey: "clipboardHistoryPaused")
            }
        }
    }

    @Published private(set) var clipboardPauseUntil: Date?
    @Published var ignoreNextCopy = false
    @Published var clipboardPlainTextOnly: Bool {
        didSet { defaults.set(clipboardPlainTextOnly, forKey: "clipboardPlainTextOnly") }
    }
    @Published var skipSensitiveCopies: Bool {
        didSet { defaults.set(skipSensitiveCopies, forKey: "skipSensitiveCopies") }
    }
    @Published var showingApplicationRules = false
    private var clipboardResume: AnyCancellable?
    private let scheduler: AppScheduler
    private let now: () -> Date

    var clipboardStatus: String {
        if let until = clipboardPauseUntil {
            return "暂停至 " + until.formatted(date: .omitted, time: .shortened)
        }
        if clipboardHistoryPaused { return "已暂停记录" }
        return ignoreNextCopy ? "将忽略下一次复制" : "剪贴板隐私"
    }

    var clipboardCommands: [[ClipboardCommand]] {
        var timing: [ClipboardCommand] = [.fiveMinutes, .fifteenMinutes, .oneHour]
        if clipboardHistoryPaused { timing.insert(.resume, at: 0) }
        return [[ignoreNextCopy ? .cancelIgnore : .ignore], timing, [.plainText, .sensitive, .applications]]
    }

    func clipboardCheckmark(_ command: ClipboardCommand) -> Bool? {
        switch command {
        case .plainText: return clipboardPlainTextOnly
        case .sensitive: return skipSensitiveCopies
        default: return nil
        }
    }

    func performClipboardCommand(_ command: ClipboardCommand) {
        switch command {
        case .ignore: ignoreNextCopy = true
        case .cancelIgnore: ignoreNextCopy = false
        case .resume: clipboardHistoryPaused = false
        case .fiveMinutes: pauseClipboard(for: 300)
        case .fifteenMinutes: pauseClipboard(for: 900)
        case .oneHour: pauseClipboard(for: 3600)
        case .plainText: clipboardPlainTextOnly.toggle()
        case .sensitive: skipSensitiveCopies.toggle()
        case .applications: showingApplicationRules = true
        }
    }

    private func pauseClipboard(for seconds: TimeInterval) {
        clipboardHistoryPaused = true
        clipboardPauseUntil = now().addingTimeInterval(seconds)
        defaults.set(clipboardPauseUntil, forKey: "clipboardPauseUntil")
        refreshClipboardDeadline()
    }

    // The dispatch clock can stop during sleep. Reconcile the wall-clock deadline on wake and launch.
    func refreshClipboardDeadline() {
        guard let until = clipboardPauseUntil else { return }
        let remaining = until.timeIntervalSince(now())
        guard remaining > 0 else {
            clipboardHistoryPaused = false
            return
        }
        clipboardResume = Just(until)
            .delay(for: .seconds(remaining), scheduler: scheduler)
            .sink { [weak self] deadline in
                guard let self, self.clipboardPauseUntil == deadline else { return }
                self.clipboardHistoryPaused = false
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
    @Published var screenshotTextMode: ScreenshotText.Mode {
        didSet {
            if oldValue != screenshotTextMode {
                defaults.set(screenshotTextMode.rawValue, forKey: "screenshotTextMode")
            }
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

    init(defaults: UserDefaults = .standard, scheduler: AppScheduler = .main, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.scheduler = scheduler
        self.now = now
        applicationRules =
            defaults.data(forKey: "applicationRules").flatMap {
                try? JSONDecoder().decode([String: ApplicationRule].self, from: $0)
            } ?? [:]
        pressEnterByDefault = defaults.bool(forKey: "pressEnterByDefault")
        hotKeyTrigger = defaults.string(forKey: "hotKeyTrigger").flatMap(HotKeyTrigger.init(rawValue:)) ?? .shortcut
        doubleTapModifier =
            defaults.string(forKey: "doubleTapModifier").flatMap(DoubleTapDetector.Modifier.init(rawValue:)) ?? .control
        clipboardHistoryPaused = defaults.bool(forKey: "clipboardHistoryPaused")
        clipboardPlainTextOnly = defaults.bool(forKey: "clipboardPlainTextOnly")
        skipSensitiveCopies = defaults.object(forKey: "skipSensitiveCopies") as? Bool ?? true
        panelPosition =
            defaults.string(forKey: "panelPosition").flatMap(PanelPosition.init(rawValue:)) ?? .statusBar
        appTheme =
            defaults.string(forKey: "appTheme").flatMap(AppTheme.init(rawValue:)) ?? .system
        screenshotTextMode =
            defaults.string(forKey: "screenshotTextMode").flatMap(ScreenshotText.Mode.init(rawValue:)) ?? .automatic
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
        if clipboardHistoryPaused {
            clipboardPauseUntil = defaults.object(forKey: "clipboardPauseUntil") as? Date
            refreshClipboardDeadline()
        }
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
