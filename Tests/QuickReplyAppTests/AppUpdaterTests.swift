import Foundation
import Testing

@testable import QuickReply

@MainActor
struct AppUpdaterTests {
    @Test func configuredUpdaterStartsOnceAndForwardsManualChecks() throws {
        var starts = 0
        var checks = 0
        let start = {
            starts += 1
            return { checks += 1 }
        }
        #expect(AppUpdater(feedURL: nil, start: start) == nil)
        #expect(AppUpdater(feedURL: 1, start: start) == nil)
        #expect(starts == 0)

        let updater = try #require(AppUpdater(feedURL: "https://example.invalid/appcast.xml", start: start))
        #expect(starts == 1)
        #expect(checks == 0)
        updater.checkForUpdates()
        updater.checkForUpdates()
        #expect(checks == 2)
        #expect(starts == 1)
    }

    /// Sparkle only starts when the bundle declares a feed URL; the test
    /// runner's bundle has none, so no updater (and no network) is created.
    @Test func updaterIsSkippedWithoutFeedURL() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil)
        #expect(AppUpdater() == nil)
    }
}
