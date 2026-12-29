import AppKit
import Testing

@testable import QuickReply

/// The HUD floats over the target window while the user scrolls, so it must
/// never become key or swallow Return: key status would take the scroll keys
/// away from the page being captured.
@MainActor
struct ScrollCaptureHUDTests {
    @Test func hudBuildsWithoutTakingKeyboardFocus() {
        _ = NSApplication.shared
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let selection = ScreenshotSelection(
            rect: CGRect(x: 100, y: 100, width: 400, height: 300),
            displayID: 0,
            scale: 2,
            screenFrame: screen,
            screenVisibleFrame: screen
        )
        let hud = ScrollCaptureHUDController()
        hud.buildPanel(selection: selection)
        defer { hud.cancel() }

        let panel = hud.panel
        // Building must stay offscreen; real visibility is covered by XCUITest.
        #expect(panel?.isVisible == false)
        #expect(panel?.styleMask.contains(.nonactivatingPanel) == true)
        #expect(panel?.becomesKeyOnlyIfNeeded == true)
        #expect(hud.doneButton?.keyEquivalent.isEmpty == true)
    }

    @Test func hudWarnsAboutUnverifiedSeamsWithoutTakingFocus() throws {
        _ = NSApplication.shared
        let screen = NSRect(x: 0, y: 0, width: 1280, height: 800)
        for theme in [AppTheme.light, .dark] {
            let hud = ScrollCaptureHUDController()
            hud.buildPanel(
                selection: ScreenshotSelection(
                    rect: NSRect(x: 100, y: 100, width: 320, height: 240), displayID: 0,
                    scale: 1, screenFrame: screen, screenVisibleFrame: screen))
            defer { hud.cancel() }
            let panel = try #require(hud.panel)
            panel.appearance = theme.appearance
            let content = try #require(panel.contentView)
            let field = try #require(
                content.subviewsRecursively().first {
                    $0.accessibilityIdentifier() == "scrollCaptureProgress"
                } as? NSTextField)
            hud.update(
                .init(currentHeight: 240, maxHeight: 1000, frameCount: 1, reachedLimit: false, alignment: .searching))
            #expect(field.stringValue.contains("放慢"))
            hud.update(
                .init(currentHeight: 480, maxHeight: 1000, frameCount: 2, reachedLimit: false, alignment: .unverified))
            content.layoutSubtreeIfNeeded()
            let frame = try #require(content.superview)
            frame.layoutSubtreeIfNeeded()
            let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            Attachment.record(
                try #require(bitmap.representation(using: .png, properties: [:])), named: "HUD-\(theme.rawValue).png")
            #expect(field.stringValue.contains("接缝"))
            #expect(field.textColor == .labelColor)
            #expect(field.frame.width >= field.intrinsicContentSize.width)
            #expect(field.font?.pointSize ?? 0 >= 12)
            hud.update(
                .init(currentHeight: 480, maxHeight: 480, frameCount: 2, reachedLimit: true, alignment: .unverified))
            #expect(field.stringValue.contains("上限"))
            #expect(!panel.isVisible && !panel.isKeyWindow)
        }
    }

    @Test func hudKeepsDoneDisabledUntilFirstFrame() throws {
        _ = NSApplication.shared
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let selection = ScreenshotSelection(
            rect: CGRect(x: 100, y: 100, width: 400, height: 300),
            displayID: 0,
            scale: 2,
            screenFrame: screen,
            screenVisibleFrame: screen
        )
        let hud = ScrollCaptureHUDController()
        hud.buildPanel(selection: selection)
        defer { hud.cancel() }

        // Finishing with no captured frame would hand back an empty image.
        #expect(hud.doneButton?.isEnabled == false)
        let progress = try #require(
            hud.panel?.contentView?.subviewsRecursively().first {
                $0.accessibilityIdentifier() == "scrollCaptureProgress"
            } as? NSTextField
        )
        #expect(progress.stringValue == "准备中…")
    }
    /// The coordinator drops its HUD reference from the completion, which may
    /// release the HUD; cancel must clear the callback first and touch nothing
    /// afterwards.
    @Test func cancelClearsTheCompletionBeforeInvokingIt() {
        _ = NSApplication.shared
        let hud = ScrollCaptureHUDController()
        var cancelled = false
        var clearedBeforeCallback = false
        hud.onComplete = { image, failure, wasCancelled, reachedLimit in
            cancelled = wasCancelled
            clearedBeforeCallback = (hud.onComplete == nil)
            #expect(image == nil)
            #expect(failure == nil)
            #expect(!reachedLimit)
        }

        hud.cancel()

        #expect(cancelled)
        #expect(
            clearedBeforeCallback,
            "the completion must already be cleared when it runs, so it cannot be followed by a self access")
    }
}

extension NSView {
    fileprivate func subviewsRecursively() -> [NSView] {
        subviews + subviews.flatMap { $0.subviewsRecursively() }
    }
}
