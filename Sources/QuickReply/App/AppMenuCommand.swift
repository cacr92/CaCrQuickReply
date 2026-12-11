import Foundation

/// Shared labels and status-bar icons for the app commands that appear in both
/// the main menu and the status bar menu, so the two never drift apart.
enum AppMenuCommand: CaseIterable {
    case about
    case checkForUpdates
    case captureArea
    case captureScrolling
    case manage
    case settings
    case quit

    var title: String {
        switch self {
        case .about: return "关于 \(AppInfo.displayName)"
        case .checkForUpdates: return "检查更新…"
        case .captureArea: return "截图…"
        case .captureScrolling: return "长截图…"
        case .manage: return "管理短语…"
        case .settings: return "设置…"
        case .quit: return "退出 \(AppInfo.displayName)"
        }
    }

    var symbol: String {
        switch self {
        case .about: return "info.circle"
        case .checkForUpdates: return "arrow.triangle.2.circlepath"
        case .captureArea: return "camera.viewfinder"
        case .captureScrolling: return "arrow.down.to.line"
        case .manage: return "list.bullet.rectangle"
        case .settings: return "gearshape"
        case .quit: return "power"
        }
    }
}
