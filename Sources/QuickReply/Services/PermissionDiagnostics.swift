import AppKit
import ApplicationServices

enum TargetAccess: Equatable {
    case granted, notGranted, unknown

    static func evaluate(
        perApplication: Bool, bundleID: String?, general: () -> Bool, target: (String?) -> Bool
    ) -> Self {
        guard perApplication else { return general() ? .granted : .notGranted }
        guard let bundleID, !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return target(nil) ? .granted : .unknown
        }
        return target(bundleID) ? .granted : .notGranted
    }

    static func current(in pid: pid_t) -> Self {
        guard pid > 0, !UITestMode.isActive() else { return .unknown }
        if #available(macOS 27.3, *) {
            return current(for: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        }
        return current(for: nil)
    }

    static func read<Value>(
        in pid: pid_t?, checking: (pid_t) -> Self = current(in:), query: (pid_t) -> Value?
    ) -> Value? {
        guard let pid, pid > 0, !UITestMode.isActive(), checking(pid) == .granted else { return nil }
        return query(pid)
    }

    @available(macOS 27.3, *)
    static func options(for identifier: String?) -> [String: Any] {
        [
            kAXTrustedCheckOptionTargetBundleIdentifier as String:
                identifier ?? (kAXTrustedCheckTargetAllApplications as String),
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false,
        ]
    }

    static func current(for bundleID: String?) -> Self {
        guard !UITestMode.isActive() else { return .unknown }
        if #available(macOS 27.3, *) {
            let all = kAXTrustedCheckTargetAllApplications as String
            // The check is advisory. Never request consent or reuse a result for a later AX read.
            return evaluate(
                perApplication: true, bundleID: bundleID == all ? nil : bundleID, general: AXIsProcessTrusted
            ) { identifier in
                AXIsProcessTrustedWithOptions(options(for: identifier) as CFDictionary)
            }
        }
        return evaluate(perApplication: false, bundleID: bundleID, general: AXIsProcessTrusted, target: { _ in false })
    }
}

/// A single in-memory result. Never retain the phrase, the clipboard, or an AX element.
struct FillReport {
    struct Target {
        let name: String
        let bundleID: String?
    }

    enum Focus: String {
        case unknown = "无法确认"
        case same = "焦点一致"
        case changed = "焦点已变化"
    }

    enum Outcome: String {
        case blocked = "按键未获授权，未填入"
        case targetChanged = "目标应用已变化，未填入"
        case cancelled = "填入已取消"
        case focusChanged = "输入焦点已变化，未填入"
        case clipboardChanged = "剪贴板已变化，未填入"
        case writeFailed = "剪贴板写入失败"
        case copied = "已复制，未发送粘贴指令"
        case sent = "已发送粘贴指令"
    }

    let target: Target?
    let focus: Focus
    let outcome: Outcome
}

struct PermissionDiagnostics {
    var report: FillReport?
    var access: TargetAccess = .unknown
    var screenRecording = false
    var doubleTapEnabled = false
    var monitorRunning = false

    var targetDescription: String {
        guard let target = report?.target else { return report == nil ? "尚未尝试填入" : "无法识别目标应用" }
        switch access {
        case .granted: return target.name + " · 允许访问"
        case .notGranted: return target.name + " · 未获授权"
        case .unknown: return target.name + " · 无法判断"
        }
    }

    var monitorDescription: String {
        guard doubleTapEnabled else { return "未启用" }
        return monitorRunning ? "已安装全局监听" : "全局监听未启动"
    }
}
