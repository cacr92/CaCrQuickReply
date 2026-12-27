#if QUICKREPLY_UI_TEST
    import AppKit
    import ObjectiveC

    // Only the menu-bar item owned by this test app may defer its zero-to-nonzero frame transition.
    @MainActor
    func deferInitialStatusBarResize(_ window: NSWindow?) {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        guard version.majorVersion == 27, version.minorVersion == 3, version.patchVersion == 0,
            let window, window.frame.height == 0, NSStringFromClass(type(of: window)) == "NSStatusBarWindow"
        else { return }
        let selector = #selector(NSWindow.setFrame(_:display:))
        let statusWindow = type(of: window)
        guard let inherited = class_getInstanceMethod(NSWindow.self, selector),
            class_getInstanceMethod(statusWindow, selector) == inherited
        else { return }

        typealias SetFrame = @convention(c) (NSWindow, Selector, NSRect, Bool) -> Void
        let setFrame = unsafeBitCast(method_getImplementation(inherited), to: SetFrame.self)
        let resize: @convention(block) (NSWindow, NSRect, Bool) -> Void = { [weak window] target, rect, display in
            guard target === window, display, target.frame.height == 0, rect.height > 0,
                target.contentView?.frame.size == rect.size
            else {
                setFrame(target, selector, rect, display)
                return
            }
            // AppKit mirrors the first content frame synchronously inside its own layout pass.
            DispatchQueue.main.async { [weak target] in
                // A later system update normally installs the frame before this block runs.
                guard let target, target.frame.height == 0, target.contentView?.frame.size == rect.size else { return }
                setFrame(target, selector, NSRect(origin: target.frame.origin, size: rect.size), display)
            }
        }
        let implementation = imp_implementationWithBlock(resize)
        if !class_addMethod(statusWindow, selector, implementation, method_getTypeEncoding(inherited)) {
            imp_removeBlock(implementation)
        }
    }
#endif
