import AppKit

#if QUICKREPLY_UI_TEST
    guard Bundle.main.bundleIdentifier == "com.cacr92.quickreply.uitest",
        UITestHost.allowsLaunch(
            model: UITestHost.model, support: ProcessInfo.processInfo.environment["QUICKREPLY_SUPPORT_DIR"])
    else { exit(EXIT_FAILURE) }
    MainActor.assumeIsolated { protectGlassWindowFocus() }
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
