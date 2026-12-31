import Foundation
import Testing

@testable import QuickReply

@MainActor
struct AppUpdaterTests {
    @Test func configuredUpdaterEnablesAutomaticDownloadsBeforeStartingAndForwardsManualChecks() throws {
        var createdBackends = 0
        #expect(
            AppUpdater(
                feedURL: nil,
                makeBackend: {
                    createdBackends += 1
                    return TestUpdaterBackend()
                },
                prompt: {
                    _ in .installOnQuit
                }) == nil)
        #expect(
            AppUpdater(
                feedURL: 1,
                makeBackend: {
                    createdBackends += 1
                    return TestUpdaterBackend()
                },
                prompt: {
                    _ in .installOnQuit
                }) == nil)
        #expect(createdBackends == 0)

        let backend = TestUpdaterBackend()
        let updater = try #require(
            AppUpdater(
                feedURL: "https://example.invalid/appcast.xml",
                makeBackend: {
                    createdBackends += 1
                    return backend
                },
                prompt: { _ in .installOnQuit }))
        #expect(createdBackends == 1)
        #expect(backend.automaticDownloadsAtStart == true)
        #expect(backend.startCount == 1)
        #expect(backend.checkCount == 0)
        updater.checkForUpdates()
        updater.checkForUpdates()
        #expect(backend.checkCount == 2)
        #expect(backend.startCount == 1)
    }

    /// Sparkle only starts when the bundle declares a feed URL; the test
    /// runner's bundle has none, so no updater (and no network) is created.
    @Test func updaterIsSkippedWithoutFeedURL() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil)
        #expect(AppUpdater() == nil)
    }

    @Test func readyUpdateRestartsImmediatelyWhenUserChoosesIt() throws {
        let backend = TestUpdaterBackend()
        var promptedVersions: [String] = []
        var immediateInstalls = 0
        let updater = try #require(
            AppUpdater(
                feedURL: "https://example.invalid/appcast.xml",
                makeBackend: { backend },
                prompt: { version in
                    promptedVersions.append(version)
                    return .restartNow
                }))

        let handled = backend.readyToInstall(version: "1.0.3") {
            immediateInstalls += 1
        }

        #expect(handled)
        #expect(promptedVersions == ["1.0.3"])
        #expect(immediateInstalls == 1)
        withExtendedLifetime(updater) {}
    }

    @Test func readyUpdateWaitsForQuitWhenUserDeclinesRestart() throws {
        let backend = TestUpdaterBackend()
        var promptedVersions: [String] = []
        var immediateInstalls = 0
        let updater = try #require(
            AppUpdater(
                feedURL: "https://example.invalid/appcast.xml",
                makeBackend: { backend },
                prompt: { version in
                    promptedVersions.append(version)
                    return .installOnQuit
                }))

        let handled = backend.readyToInstall(version: "1.0.3") {
            immediateInstalls += 1
        }

        #expect(!handled)
        #expect(promptedVersions == ["1.0.3"])
        #expect(immediateInstalls == 0)
        withExtendedLifetime(updater) {}
    }

    @Test func productionPlistEnablesAutomaticChecksAndDownloads() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])

        #expect(plist["SUEnableAutomaticChecks"] as? Bool == true)
        #expect(plist["SUAutomaticallyUpdate"] as? Bool == true)
        #expect(plist["SUScheduledCheckInterval"] as? Int == 86_400)
        #expect(
            plist["SUFeedURL"] as? String
                == "https://github.com/cacr92/CaCrQuickReply/releases/latest/download/appcast.xml")
    }

    @Test func installPromptOffersImmediateRestartOrInstallOnQuit() {
        let alert = UpdateInstallPrompt.makeAlert(version: "1.0.3", appName: "CaCrQuickReply")

        #expect(alert.messageText == "更新已下载完成")
        #expect(alert.informativeText.contains("新版本 1.0.3"))
        #expect(alert.informativeText.contains("下次退出 CaCrQuickReply 时自动安装"))
        #expect(alert.buttons.map(\.title) == ["立即重新启动", "退出时安装"])
        #expect(UpdateInstallPrompt.decision(for: .alertFirstButtonReturn) == .restartNow)
        #expect(UpdateInstallPrompt.decision(for: .alertSecondButtonReturn) == .installOnQuit)
    }
}

@MainActor
final class TestUpdaterBackend: AppUpdaterBackend {
    var automaticallyDownloadsUpdates = false
    var onReadyToInstall: ((String, @escaping () -> Void) -> Bool)?
    private(set) var automaticDownloadsAtStart: Bool?
    private(set) var startCount = 0
    private(set) var checkCount = 0

    func start() {
        startCount += 1
        automaticDownloadsAtStart = automaticallyDownloadsUpdates
    }

    func checkForUpdates() {
        checkCount += 1
    }

    func readyToInstall(version: String, immediateInstall: @escaping () -> Void) -> Bool {
        onReadyToInstall?(version, immediateInstall) ?? false
    }
}
