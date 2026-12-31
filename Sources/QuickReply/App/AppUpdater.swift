import AppKit
import Foundation
import Sparkle

@MainActor
protocol AppUpdaterBackend: AnyObject {
    var automaticallyDownloadsUpdates: Bool { get set }
    var onReadyToInstall: ((String, @escaping () -> Void) -> Bool)? { get set }
    func start()
    func checkForUpdates()
}

/// Thin Sparkle wrapper: the rest of the app never imports Sparkle.
@MainActor
final class AppUpdater {
    enum InstallDecision: Equatable {
        case restartNow
        case installOnQuit
    }

    private let backend: any AppUpdaterBackend

    /// `nil` when the bundle carries no feed URL (UI-test build), so no updater
    /// or network activity starts there.
    convenience init?(bundle: Bundle = .main) {
        self.init(
            feedURL: bundle.object(forInfoDictionaryKey: "SUFeedURL"),
            makeBackend: { SparkleUpdaterBackend() },
            prompt: Self.presentInstallPrompt
        )
    }

    init?(
        feedURL: Any?,
        makeBackend: () -> any AppUpdaterBackend,
        prompt: @escaping (String) -> InstallDecision
    ) {
        guard feedURL is String else { return nil }
        let backend = makeBackend()
        backend.automaticallyDownloadsUpdates = true
        backend.onReadyToInstall = { version, immediateInstall in
            switch prompt(version) {
            case .restartNow:
                immediateInstall()
                return true
            case .installOnQuit:
                return false
            }
        }
        self.backend = backend
        backend.start()
    }

    func checkForUpdates() {
        backend.checkForUpdates()
    }

    private static func presentInstallPrompt(version: String) -> InstallDecision {
        UpdateInstallPrompt.present(version: version)
    }
}

@MainActor
enum UpdateInstallPrompt {
    static func makeAlert(version: String, appName: String) -> NSAlert {
        let versionText = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let updateName = versionText.isEmpty ? "新版本" : "新版本 \(versionText)"
        return AppAlert.make(
            message: "更新已下载完成",
            informative:
                "\(updateName) 已下载并准备好安装。立即重新启动可马上完成更新；选择“退出时安装”后，将在下次退出 \(appName) 时自动安装。",
            buttons: ["立即重新启动", "退出时安装"]
        )
    }

    static func decision(for response: NSApplication.ModalResponse) -> AppUpdater.InstallDecision {
        response == .alertFirstButtonReturn ? .restartNow : .installOnQuit
    }

    static func present(version: String) -> AppUpdater.InstallDecision {
        NSApp.activate()
        let response = makeAlert(version: version, appName: AppInfo.displayName).runModal()
        return decision(for: response)
    }
}

@MainActor
private final class SparkleUpdaterBackend: NSObject, AppUpdaterBackend, SPUUpdaterDelegate {
    var automaticallyDownloadsUpdates: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    var onReadyToInstall: ((String, @escaping () -> Void) -> Bool)?

    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)

    func start() {
        controller.startUpdater()
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        onReadyToInstall?(item.displayVersionString, immediateInstallHandler) ?? false
    }
}
