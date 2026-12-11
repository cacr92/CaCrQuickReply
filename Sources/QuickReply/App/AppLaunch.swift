import QuickReplyCore

/// Defers UI wiring until the asynchronous store snapshot has been applied.
/// Without this barrier, a launch-time edit can be overwritten by the load
/// that was already in flight.
@MainActor
enum AppLaunch {
    static func start(store: PhraseStore, then start: @MainActor () -> Void) async {
        await store.waitForLoad()
        start()
    }
}
