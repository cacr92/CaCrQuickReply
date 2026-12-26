import Foundation
import Sparkle

/// Thin Sparkle wrapper: the rest of the app never imports Sparkle.
@MainActor
final class AppUpdater {
    private let check: () -> Void

    /// `nil` when the bundle carries no feed URL (UI-test build), so no updater
    /// or network activity starts there.
    convenience init?(bundle: Bundle = .main) {
        self.init(feedURL: bundle.object(forInfoDictionaryKey: "SUFeedURL")) {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            return { controller.checkForUpdates(nil) }
        }
    }

    init?(feedURL: Any?, start: () -> () -> Void) {
        guard feedURL is String else { return nil }
        check = start()
    }

    func checkForUpdates() {
        check()
    }
}
