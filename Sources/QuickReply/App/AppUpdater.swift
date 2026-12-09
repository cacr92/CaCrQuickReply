import Foundation
import Sparkle

/// Thin Sparkle wrapper: the rest of the app never imports Sparkle.
@MainActor
final class AppUpdater {
    private let controller: SPUStandardUpdaterController

    /// `nil` when the bundle carries no feed URL (UI-test build), so no updater
    /// or network activity starts there.
    init?(bundle: Bundle = .main) {
        guard bundle.object(forInfoDictionaryKey: "SUFeedURL") is String else { return nil }
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
