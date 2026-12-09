import Foundation
import Testing

@testable import QuickReply

@MainActor
struct AppUpdaterTests {
    /// Sparkle only starts when the bundle declares a feed URL; the test
    /// runner's bundle has none, so no updater (and no network) is created.
    @Test func updaterIsSkippedWithoutFeedURL() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil)
        #expect(AppUpdater() == nil)
    }
}
