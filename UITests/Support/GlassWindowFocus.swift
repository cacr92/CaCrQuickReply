#if QUICKREPLY_UI_TEST
    import AppKit
    import ObjectiveC

    // AppKit 27.3 orders a menu's decorative glass window with its owner and asks both to take focus.
    // Only this guest test target knows about the companion. Never replace NSWindow's implementation.
    @MainActor
    func protectGlassWindowFocus() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard version.majorVersion == 27, version.minorVersion == 3, version.patchVersion == 0 else { return }
        let selector = #selector(NSWindow.makeKey)
        guard
            let glass = (NSClassFromString("AppKit._NSGlassEffectWindow") ?? NSClassFromString("_NSGlassEffectWindow"))
                as? NSWindow.Type,
            let inherited = class_getInstanceMethod(NSWindow.self, selector),
            class_getInstanceMethod(glass, selector) == inherited
        else { return }

        // The public makeKey selector has no arguments or return value. Forward every eligible request unchanged.
        typealias MakeKey = @convention(c) (NSWindow, Selector) -> Void
        let makeKey = unsafeBitCast(method_getImplementation(inherited), to: MakeKey.self)
        let check: @convention(block) (NSWindow) -> Void = { window in
            if type(of: window) != glass || window.canBecomeKey {
                makeKey(window, selector)
            }
        }
        let implementation = imp_implementationWithBlock(check)
        if !class_addMethod(glass, selector, implementation, method_getTypeEncoding(inherited)) {
            imp_removeBlock(implementation)
        }
    }
#endif
