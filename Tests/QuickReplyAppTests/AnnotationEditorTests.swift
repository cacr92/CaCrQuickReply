import AppKit
import Testing

@testable import QuickReply

/// The editor toolbar must restyle the annotation the user has selected, not
/// only the ones drawn afterwards, and mirror that style back into the controls.
@MainActor
struct AnnotationEditorTests {
    @Test func privacyRedactionFitsTheMinimumEditor() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 150, height: 100))
        defer { editor.close() }
        editor.window.setFrame(NSRect(x: 0, y: 0, width: 800, height: 400), display: false)
        let content = try #require(editor.window.contentView)
        content.layoutSubtreeIfNeeded()
        let controls = content.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        let entry = try #require(controls.first { $0.accessibilityIdentifier() == "redact" })
        #expect(entry.toolTip == "隐私遮挡")
        for button in controls {
            let rect = button.convert(button.bounds, to: content)
            #expect(!button.isHiddenOrHasHiddenAncestor && !rect.isEmpty && content.bounds.contains(rect))
        }
        TestSupport.click(entry)
        #expect(editor.canvas.isLocked)
        var copied = false
        editor.copyAction = { _ in
            copied = true
            return .success(())
        }
        editor.copyToPasteboard()
        editor.save()
        #expect(!copied && editor.exportTask == nil)
        editor.finishPrivacy(.manual(.white))
        #expect(!editor.canvas.isLocked)
        #expect(editor.canvas.tool == .redact)
        let object = try #require(editor.canvas.makeObject(from: .zero, to: CGPoint(x: 86, y: 84)) as? PixelateObject)
        #expect(object.solidColor == .white)
        editor.canvas.document.addObject(object)
        editor.refreshStyleControls()
        #expect(editor.pixelateBlockSlider?.isEnabled == false)
        editor.applyPixelateBlock(40)
        #expect(object.blockSize == 12 && editor.canvas.document.undoDepth == 1)
        let detail = try #require(editor.seamDetail(at: 50))
        let scroll = try #require(detail.subviews.flatMap(\.subviews).compactMap { $0 as? NSScrollView }.first)
        let image = try #require((scroll.documentView as? NSImageView)?.image)
        let pixels = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let sample = try #require(TestSupport.color(of: pixels, x: 15, y: 20))
        #expect(min(sample.redComponent, sample.greenComponent, sample.blueComponent) > 0.99)
        #expect(!editor.window.isVisible && !editor.window.isKeyWindow)
    }

    @Test(arguments: [AppTheme.light, .dark]) func reviewUsesTheUnmarkedSourceInBothAppearances(_ theme: AppTheme)
        async throws
    {
        _ = NSApplication.shared
        let source = TestSupport.makeRowIndexedImage(width: 800, height: 1200)
        let editor = AnnotationEditorController(image: source, unverifiedJoins: [-1, 0, 210, 870, 1200])
        defer { editor.close() }
        editor.window.appearance = theme.appearance
        editor.window.setFrame(NSRect(x: 0, y: 0, width: 800, height: 400), display: false)
        let content = try #require(editor.window.contentView)
        content.layoutSubtreeIfNeeded()
        let button = try #require(
            content.subviews.first {
                $0.accessibilityIdentifier() == "reviewScrollSeam"
            } as? NSButton)
        #expect(button.title.contains("1/2") && button.title.contains("210 px"))
        #expect(!button.frame.intersects(editor.canvas.frame))
        #expect(button.frame.width >= button.intrinsicContentSize.width)
        #expect(editor.canvas.unverifiedJoins == [210, 870])
        #expect(editor.seamDetail(at: 0) == nil && editor.seamDetail(at: source.height) == nil)
        let detail = try #require(editor.seamDetail(at: 870))
        let scroll = try #require(detail.subviews.flatMap(\.subviews).compactMap { $0 as? NSScrollView }.first)
        #expect(scroll.hasHorizontalScroller)
        #expect(scroll.frame.width == 420)
        let image = try #require((scroll.documentView as? NSImageView)?.image)
        #expect(image.size == NSSize(width: 800, height: 240))
        for (name, view) in [("Review", content), ("Detail", detail)] {
            view.appearance = theme.appearance
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            Attachment.record(
                try #require(bitmap.representation(using: .png, properties: [:])),
                named: "\(name)-\(theme.rawValue).png")
        }
        #expect(editor.canvas.document.objects.isEmpty)
        let result = try #require(await editor.exportAction(source, editor.canvas.document.objects))
        let decoded = try #require(NSBitmapImageRep(data: result))
        let clean = try #require(ScreenshotService.pngData(from: source))
        let reference = try #require(NSBitmapImageRep(data: clean)?.cgImage)
        #expect(ScrollCaptureController.framesLookIdentical(try #require(decoded.cgImage), reference))
        try #require(decoded.samplesPerPixel == 4 && decoded.bitsPerSample == 8)
        for y in [209, 210, 211, 869, 870, 871] {
            // Read PNG components directly so a display color profile cannot change the expected RGB.
            var components = [Int](repeating: 0, count: decoded.samplesPerPixel)
            decoded.getPixel(&components, atX: 2, y: y)
            #expect(components == [y % 256, 0, 0, 255])
        }
        #expect(!editor.window.isVisible && !editor.window.isKeyWindow)
    }

    @Test func closingAnEditedWindowRequiresConfirmationUntilUndo() async {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 1200, height: 800))
        defer { editor.close() }
        let canvas = editor.canvas
        editor.window.contentView?.layoutSubtreeIfNeeded()
        #expect(editor.windowShouldClose(editor.window))
        #expect(await editor.allowsTermination())
        canvas.beginTextEditing(at: CGPoint(x: 80, y: 60))
        canvas.setTextEditingValue("  ")
        #expect(editor.windowShouldClose(editor.window))
        #expect(await editor.allowsTermination())
        canvas.setTextEditingValue("请保留标注")
        #expect(!editor.windowShouldClose(editor.window))
        #expect(await editor.allowsTermination() == false)
        #expect(canvas.isEditingText)
        canvas.commitTextEditing()
        #expect(canvas.document.objects.count == 1)
        #expect(!editor.windowShouldClose(editor.window))
        #expect(await editor.allowsTermination() == false)
        canvas.document.undo()
        #expect(editor.windowShouldClose(editor.window))
        #expect(await editor.allowsTermination())
        #expect(!editor.window.isVisible && !editor.window.isKeyWindow)
    }

    @Test func styleControlsNameTheirPurposeAndAlignInBothAppearances() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let controls: [(NSControl?, String)] = [
            (editor.patternPopUp, "线型"), (editor.arrowHeadPopUp, "箭头"), (editor.textSizeSlider, "字号"),
            (editor.cornerRadiusSlider, "圆角"), (editor.pixelateBlockSlider, "马赛克"),
            (editor.spotlightDimSlider, "聚光强度"), (editor.spotlightRadiusSlider, "聚光圆角"),
        ]
        let stack = try #require(editor.patternPopUp?.superview?.superview as? NSStackView)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: stack.fittingSize),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = stack
        defer { window.contentView = nil }
        for theme in [AppTheme.light, .dark] {
            window.appearance = theme.appearance
            stack.layoutSubtreeIfNeeded()
            let bitmap = try #require(stack.bitmapImageRepForCachingDisplay(in: stack.bounds))
            stack.cacheDisplay(in: stack.bounds, to: bitmap)
            Attachment.record(
                try #require(bitmap.representation(using: .png, properties: [:])),
                named: "Properties-\(theme.rawValue).png")
            for (item, title) in controls {
                let control = try #require(item)
                #expect(control.accessibilityLabel() == title)
                #expect(stack.bounds.contains(control.convert(control.bounds, to: stack)))
            }
        }
        #expect(editor.colorWell?.accessibilityLabel() == "标注颜色")
        #expect(editor.lineWidthSlider?.accessibilityLabel() == "线宽")
        #expect(!window.isVisible && !editor.window.isVisible)
    }

    @Test func editorContentSizeUsesTheCapturedDisplayScale() {
        let retina = AnnotationEditorController.editorContentSize(
            imageWidth: 1_600, imageHeight: 900, scale: 2)
        #expect(retina.width == 800)
        #expect(retina.height == 494)

        let standard = AnnotationEditorController.editorContentSize(
            imageWidth: 1_600, imageHeight: 900, scale: 1)
        #expect(standard.width == 1_280)
        #expect(standard.height == 900)

        let fallback = AnnotationEditorController.editorContentSize(
            imageWidth: 1_600, imageHeight: 900, scale: 0)
        #expect(fallback == retina)
    }

    /// A capture larger than the display must not open a window that overflows
    /// the visible frame; a smaller one stays centered.
    @Test func initialEditorFrameFitsTheVisibleScreen() {
        let visible = NSRect(x: 0, y: 25, width: 1_000, height: 700)
        let overflowing = AnnotationEditorController.initialEditorFrame(
            contentSize: NSSize(width: 1_280, height: 944),
            visibleFrame: visible,
            titleBarHeight: 32)
        #expect(overflowing.size == visible.size)
        #expect(overflowing.origin == visible.origin)

        let centered = AnnotationEditorController.initialEditorFrame(
            contentSize: NSSize(width: 800, height: 400),
            visibleFrame: NSRect(x: 100, y: 50, width: 1_440, height: 900),
            titleBarHeight: 32)
        #expect(centered.size == NSSize(width: 800, height: 432))
        #expect(centered.midX == 820)
        #expect(centered.midY == 500)
    }

    @Test func editorMinSizeShrinksToTheVisibleScreen() {
        let normal = NSRect(x: 0, y: 0, width: 1_440, height: 900)
        #expect(
            AnnotationEditorController.editorMinSize(visibleFrame: normal)
                == NSSize(width: 800, height: 400))
        let small = NSRect(x: 0, y: 0, width: 640, height: 300)
        #expect(
            AnnotationEditorController.editorMinSize(visibleFrame: small)
                == NSSize(width: 640, height: 300))
    }

    @Test func editorWindowStartsInsideTheVisibleScreen() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let visible = try #require(NSScreen.main?.visibleFrame)
        #expect(editor.window.frame.minX >= visible.minX)
        #expect(editor.window.frame.maxX <= visible.maxX)
        #expect(editor.window.frame.minY >= visible.minY)
        #expect(editor.window.frame.maxY <= visible.maxY)
    }

    @Test func editsAreLockedWhileExportSnapshotIsInFlight() async throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 120, height: 80))
        defer { editor.close() }
        editor.copyAction = { _ in .success(()) }
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        editor.exportAction = { _, _ in
            startedContinuation.yield()
            var iterator = release.makeAsyncIterator()
            _ = await iterator.next()
            return Data([1])
        }

        editor.copyToPasteboard()
        var startedIterator = started.makeAsyncIterator()
        _ = await startedIterator.next()
        #expect(editor.canvas.isLocked)
        #expect(editor.window.ignoresMouseEvents)
        #expect(await editor.allowsTermination() == false)

        // A delete key during the export must not change the frozen snapshot.
        editor.canvas.document.addObject(
            RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)))
        let delete = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: editor.window.windowNumber,
                context: nil,
                characters: "\u{7f}",
                charactersIgnoringModifiers: "\u{7f}",
                isARepeat: false,
                keyCode: 51
            ))
        editor.canvas.keyDown(with: delete)
        #expect(editor.canvas.document.objects.count == 1)

        releaseContinuation.yield()
        await editor.exportTask?.value
        #expect(!editor.canvas.isLocked)
        #expect(!editor.window.ignoresMouseEvents)
    }

    /// Closing the editor while the snapshot is still encoding would release
    /// the completion before it can copy or save; the window must stay open.
    @Test func closingDuringExportKeepsTheEditorForTheCompletion() async {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 120, height: 80))
        var copied = false
        editor.copyAction = { _ in
            copied = true
            return .success(())
        }
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        editor.exportAction = { _, _ in
            startedContinuation.yield()
            var iterator = release.makeAsyncIterator()
            _ = await iterator.next()
            return Data([1])
        }

        editor.copyToPasteboard()
        var startedIterator = started.makeAsyncIterator()
        _ = await startedIterator.next()

        editor.close()
        #expect(
            editor.window.contentView != nil,
            "closing mid-export would drop the clipboard write")

        releaseContinuation.yield()
        await editor.exportTask?.value
        #expect(copied, "the copy completion must still run")
        #expect(editor.window.contentView == nil, "the editor closes after the copy lands")
    }

    /// The save panel already returned a URL, so closing now would abandon the
    /// file write that is still running in the background.
    @Test func backgroundWriteFreezesToolbarAndPendingActions() async throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        let rectangle = RectangleObject(rect: CGRect(x: 1, y: 1, width: 10, height: 10))
        editor.canvas.document.addObject(rectangle)
        let original = rectangle.style
        let size = editor.canvas.textPointSize
        let toolbar = try #require(editor.window.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
        let controls = toolbar.arrangedSubviews.compactMap { $0 as? NSControl }
        try #require(!controls.isEmpty)
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("shot.png")
        let task = editor.writePNG(Data([1]), to: url)
        #expect(controls.allSatisfy { !$0.isEnabled })
        editor.applyColor(.blue)
        editor.applyLineWidth(11)
        editor.applyCornerRadius(9)
        editor.applyTextSize(size + 7)
        #expect(rectangle.style == original)
        #expect(rectangle.cornerRadius == 0)
        #expect(editor.canvas.textPointSize == size)
        #expect(editor.canvas.document.objects.count == 1)
        await task.value
        #expect(!editor.canvas.isLocked)
        #expect(try Data(contentsOf: url) == Data([1]))
    }

    @Test func closingWhileThePNGIsBeingWrittenIsRefused() async throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickreply-editor-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }

        let task = editor.writePNG(Data([1, 2, 3]), to: url)
        #expect(await editor.allowsTermination() == false)
        editor.close()
        #expect(editor.window.contentView != nil, "the write completion owns the close")

        await task.value
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        #expect(editor.window.contentView == nil, "the editor closes once the PNG is written")
    }

    @Test func pendingPixelationBlocksExportAndUndoUntilMouseUp() async throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 640, height: 480))
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let canvas = editor.canvas
        let start = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let end = CGPoint(x: start.x + 30, y: start.y + 20)
        canvas.document.addObject(RectangleObject(rect: CGRect(x: 1, y: 1, width: 5, height: 5)))
        editor.copyAction = { _ in .success(()) }
        editor.exportAction = { _, objects in
            #expect(objects.last is PixelateObject)
            return Data([1])
        }
        canvas.tool = .pixelate
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: canvas))
        #expect(canvas.performKeyEquivalent(with: keyEvent(6, characters: "z", modifiers: [.command])))
        #expect(canvas.document.objects.count == 1)
        #expect(canvas.performKeyEquivalent(with: keyEvent(8, characters: "c", modifiers: [.command])))
        editor.copyToPasteboard()
        #expect(editor.exportTask == nil)
        #expect(canvas.performKeyEquivalent(with: keyEvent(1, characters: "s", modifiers: [.command])))
        editor.save()
        #expect(editor.exportTask == nil)
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: canvas))
        #expect(canvas.document.objects.last is PixelateObject)
        editor.copyToPasteboard()
        let task = try #require(editor.exportTask)
        await task.value
    }

    @Test func canvasReservesOnlyExactCommandCombinations() {
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage())
        let first = RectangleObject(rect: CGRect(x: 1, y: 1, width: 5, height: 5))
        canvas.document.addObject(first)
        canvas.document.addObject(RectangleObject(rect: CGRect(x: 10, y: 1, width: 5, height: 5)))
        var exports = 0
        canvas.onCopy = { exports += 1 }
        canvas.onSave = { exports += 1 }
        for locked in [true, false] {
            canvas.isLocked = locked
            for flags: NSEvent.ModifierFlags in [[.command, .option], [.command, .control], [.command, .function]] {
                for (code, text): (UInt16, String) in [(6, "z"), (8, "c"), (1, "s"), (33, "["), (30, "]")] {
                    #expect(!canvas.performKeyEquivalent(with: keyEvent(code, characters: text, modifiers: flags)))
                }
            }
            #expect(!canvas.performKeyEquivalent(with: keyEvent(8, characters: "C", modifiers: [.command, .shift])))
            #expect(!canvas.performKeyEquivalent(with: keyEvent(1, characters: "S", modifiers: [.command, .shift])))
        }
        #expect(exports == 0)
        #expect(canvas.document.objects.count == 2 && canvas.document.objects.first === first)
        #expect(canvas.performKeyEquivalent(with: keyEvent(8, characters: "C", modifiers: [.command, .capsLock])))
        #expect(exports == 1)
        #expect(canvas.performKeyEquivalent(with: keyEvent(6, characters: "z", modifiers: .command)))
        #expect(canvas.document.objects.count == 1)
        #expect(canvas.performKeyEquivalent(with: keyEvent(6, characters: "Z", modifiers: [.command, .shift])))
        #expect(canvas.document.objects.count == 2)
    }

    /// The export snapshot is already taken; undo/export shortcuts must not
    /// change the document or start a second export while the canvas is locked.
    @Test func lockedCanvasIgnoresEditAndExportShortcuts() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 64, height: 48),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage())
        window.contentView = canvas
        canvas.frame = NSRect(x: 0, y: 0, width: 64, height: 48)
        canvas.document.addObject(RectangleObject(rect: CGRect(x: 1, y: 1, width: 5, height: 5)))
        canvas.document.addObject(RectangleObject(rect: CGRect(x: 10, y: 1, width: 5, height: 5)))
        var copied = 0
        var saved = 0
        canvas.onCopy = { copied += 1 }
        canvas.onSave = { saved += 1 }

        canvas.isLocked = true
        #expect(canvas.performKeyEquivalent(with: keyEvent(6, characters: "z", modifiers: [.command])))
        #expect(canvas.document.objects.count == 2, "locked undo must not mutate the document")
        #expect(canvas.performKeyEquivalent(with: keyEvent(8, characters: "c", modifiers: [.command])))
        #expect(copied == 0)
        #expect(canvas.performKeyEquivalent(with: keyEvent(1, characters: "s", modifiers: [.command])))
        #expect(saved == 0)

        canvas.isLocked = false
        #expect(canvas.performKeyEquivalent(with: keyEvent(8, characters: "c", modifiers: [.command])))
        #expect(copied == 1)
        window.contentView = nil
    }

    /// The close callback drops the coordinator's editor reference, which may
    /// release the editor; focus must be handed back through locals so nothing
    /// touches the editor after the callback.
    @Test func closeCallbackRunsAfterActivationStateIsCleared() {
        _ = NSApplication.shared
        weak var releasedEditor: AnnotationEditorController?
        autoreleasepool {
            let editor = AnnotationEditorController(image: TestSupport.makeImage())
            releasedEditor = editor
            let previous = NSRunningApplication.current
            var checkedAfterCallback = false
            var clearedBeforeCallback = false
            editor.frontmostApplication = {
                checkedAfterCallback = clearedBeforeCallback
                return nil
            }
            editor.activateApplication = { _ in
                Issue.record("Unknown frontmost application must not trigger activation")
            }
            editor.previousApplication = previous
            editor.onClose = { [weak editor] in
                guard let editor else { return }
                clearedBeforeCallback = editor.previousApplication == nil
            }

            editor.windowWillClose(
                Notification(name: NSWindow.willCloseNotification, object: editor.window))

            #expect(
                clearedBeforeCallback,
                "activation state must be cleared before the owner drops its reference")
            #expect(checkedAfterCallback)
            editor.close()
        }
        #expect(releasedEditor == nil)
    }

    @Test(arguments: [AnnotationTool.rectangle, .ellipse])
    func highlighterStyleDoesNotLeakIntoTheNextShape(tool: AnnotationTool) throws {
        _ = NSApplication.shared
        var saved: StrokeStyle?
        let initial = StrokeStyle(color: .blue, lineWidth: 5)
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(), style: initial, onStyleChange: { saved = $0 })
        defer { editor.close() }
        let canvas = editor.canvas
        let end = CGPoint(x: 30, y: 20)
        canvas.tool = .highlighter
        let highlight = try #require(canvas.makeObject(from: .zero, to: end))
        canvas.document.addObject(highlight)
        editor.refreshStyleControls()
        #expect(canvas.currentStyle.filled)
        #expect(editor.lineWidthSlider?.doubleValue == 12)
        editor.applyColor(.green)
        #expect(highlight.style.color == .green)
        var expected = initial
        expected.color = .green
        #expect(saved == expected)
        canvas.tool = tool
        editor.refreshStyleControls()
        let next = try #require(canvas.makeObject(from: .zero, to: end))
        #expect(next.style == expected)
        #expect(editor.lineWidthSlider?.doubleValue == 5)
        editor.applyLineWidth(8)
        #expect(highlight.style.lineWidth == 12)
        canvas.tool = .select
        editor.refreshStyleControls()
        #expect(canvas.document.selectedObject === highlight)
        #expect(editor.lineWidthSlider?.doubleValue == 12)
        #expect(highlight.style.opacity == 0.35)
        #expect(highlight.style.filled)
    }

    @Test(arguments: [
        AnnotationTool.rectangle, .ellipse, .line, .arrow, .freehand, .text, .pixelate, .spotlight, .highlighter,
    ])
    func selectedStyleControlsOnlyEditVisibleProperties(tool: AnnotationTool) throws {
        _ = NSApplication.shared
        var reported: [StrokeStyle] = []
        let editor = AnnotationEditorController(image: TestSupport.makeImage(), onStyleChange: { reported.append($0) })
        defer { editor.close() }
        let canvas = editor.canvas
        let initial = canvas.drawingStyle
        let object: any AnnotationObject
        if tool == .text {
            object = TextObject(text: "文字", origin: .zero)
        } else {
            object = try #require(
                AnnotationObjectFactory.make(tool: tool, from: .zero, to: CGPoint(x: 36, y: 28), style: initial))
        }
        canvas.document.addObject(object)
        editor.refreshStyleControls()
        let style = object.style
        let color = try #require(editor.colorWell)
        let width = try #require(editor.lineWidthSlider)
        let pattern = try #require(editor.patternPopUp)
        let usesColor = tool != .pixelate && tool != .spotlight
        let usesStroke = usesColor && tool != .text && tool != .highlighter
        #expect(color.isEnabled == usesColor)
        #expect(width.isEnabled == usesStroke)
        #expect(pattern.isEnabled == usesStroke)
        // Deliver a delayed action even if the control has since become disabled.
        if !usesColor {
            color.color = .blue
            #expect(NSApp.sendAction(try #require(color.action), to: color.target, from: color))
        }
        if !usesStroke {
            width.doubleValue = 8
            #expect(NSApp.sendAction(try #require(width.action), to: width.target, from: width))
            pattern.selectItem(at: try #require(StrokePattern.allCases.firstIndex(of: .dashed)))
            #expect(NSApp.sendAction(try #require(pattern.action), to: pattern.target, from: pattern))
        }
        #expect(object.style == style)
        #expect(canvas.document.undoDepth == 1)
        #expect(reported.isEmpty)
        canvas.tool = .rectangle
        editor.refreshStyleControls()
        #expect(color.isEnabled && width.isEnabled && pattern.isEnabled)
        #expect(canvas.makeObject(from: .zero, to: CGPoint(x: 30, y: 20))?.style == initial)
        #expect(!editor.window.isVisible && !editor.window.isKeyWindow)
    }

    @Test(arguments: AnnotationTool.allCases)
    func drawingToolIgnoresUnavailableStyleActionsBeforeDrawing(tool: AnnotationTool) throws {
        _ = NSApplication.shared
        var saved: [StrokeStyle] = []
        let initial = StrokeStyle(color: .red, lineWidth: 3)
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(), style: initial, onStyleChange: { saved.append($0) })
        defer { editor.close() }
        let canvas = editor.canvas
        canvas.tool = tool
        editor.refreshStyleControls()
        let color = try #require(editor.colorWell)
        let width = try #require(editor.lineWidthSlider)
        let pattern = try #require(editor.patternPopUp)
        let allowsColor = ![.pixelate, .spotlight, .highlighter, .redact].contains(tool)
        let allowsWidth = allowsColor && tool != .text
        #expect(color.isEnabled == allowsColor)
        #expect(width.isEnabled == allowsWidth)
        #expect(pattern.isEnabled == (allowsWidth && tool != .select))
        if !allowsColor { editor.applyColor(.blue) }
        if !allowsWidth {
            editor.applyLineWidth(8)
            editor.applyPattern(.dotted)
        }
        #expect(saved.isEmpty)
        #expect(canvas.drawingStyle == initial)
        #expect(canvas.document.undoDepth == 0)
        canvas.tool = .rectangle
        editor.refreshStyleControls()
        #expect(color.isEnabled && width.isEnabled && pattern.isEnabled)
        #expect(canvas.makeObject(from: .zero, to: CGPoint(x: 32, y: 24))?.style == initial)
        #expect(!editor.window.isKeyWindow && !editor.window.isVisible)
    }

    @Test func failedExportRestoresOnlyApplicableStyleControls() async {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let mask = PixelateObject(rect: CGRect(x: 1, y: 1, width: 30, height: 30), blockSize: 8)
        editor.canvas.document.addObject(mask)
        editor.refreshStyleControls()
        var failed = false
        editor.copyAction = { _ in .failure(CocoaError(.fileWriteUnknown)) }
        editor.onCopyFailure = { failed = true }
        editor.copyToPasteboard()
        await editor.exportTask?.value
        #expect(failed && !editor.canvas.isLocked)
        #expect(editor.canvas.document.selectedObject === mask)
        #expect(editor.colorWell?.isEnabled == false)
        #expect(editor.lineWidthSlider?.isEnabled == false)
        #expect(editor.pixelateBlockSlider?.isEnabled == true)
    }

    @Test func nativeColorWellAppliesTheChosenColorAndSupportsUndo() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document
        let rect = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        let original = rect.style.color
        document.addObject(rect)
        let well = try #require(editor.colorWell)
        let source = NSColorWell()
        source.color = .blue
        #expect(well.isContinuous)
        well.takeColorFrom(source)
        let action = try #require(well.action)
        #expect(well.sendAction(action, to: well.target))
        let blue = AnnotationColor(nsColor: source.color)
        #expect(AnnotationColor(nsColor: well.color) == blue)
        #expect(rect.style.color == blue)
        #expect(editor.canvas.drawingStyle.color == blue)
        #expect(document.undoDepth == 2)
        document.undo()
        #expect(document.objects.first?.style.color == original)
        #expect(!editor.window.isVisible)
    }

    @Test func toolbarChangesRestyleTheSelection() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document
        #expect(editor.lineWidthSlider?.isContinuous == false)
        let object = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(object)

        editor.applyColor(.blue)
        editor.applyLineWidth(9)
        #expect(object.style.color == .blue)
        #expect(object.style.lineWidth == 9)
        editor.refreshStyleControls()
        #expect(editor.lineWidthSlider?.doubleValue == 9)

        // Selecting a different object pushes its own style into the controls.
        let other = RectangleObject(
            rect: CGRect(x: 40, y: 10, width: 20, height: 20),
            style: StrokeStyle(color: .green, lineWidth: 6)
        )
        document.addObject(other)
        editor.refreshStyleControls()
        #expect(editor.lineWidthSlider?.doubleValue == 6)
        #expect(editor.canvas.currentStyle.color == .green)

        // Toolbar edits stay undoable like drawing does.
        document.undo()
        #expect(document.objects.count == 1)
        #expect((document.objects.first as? RectangleObject)?.style.lineWidth == 9)
    }

    @Test func toolbarChangesWithoutSelectionOnlyAffectTheNextObject() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document
        document.addObject(RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)))
        document.clearSelection()
        let depth = document.undoDepth

        editor.applyColor(.green)
        editor.applyLineWidth(8)
        editor.applyPattern(.dotted)
        editor.applyArrowHead(.double)
        #expect(editor.canvas.currentStyle.color == .green)
        #expect(editor.canvas.currentStyle.lineWidth == 8)
        #expect(editor.canvas.currentStyle.pattern == .dotted)
        #expect(editor.canvas.currentStyle.arrowHead == .double)
        #expect(document.undoDepth == depth, "no selection means no annotation to restyle")
    }

    @Test func patternAndArrowChangesAreReportedForPersistence() {
        _ = NSApplication.shared
        var reported: [StrokeStyle] = []
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(),
            onStyleChange: { reported.append($0) }
        )
        defer { editor.close() }

        editor.applyPattern(.dotted)
        editor.applyArrowHead(.tapered)

        #expect(reported.last?.pattern == .dotted)
        #expect(reported.last?.arrowHead == .tapered)
    }

    @Test func inlineEditorReflectsLiveStyleWithoutCommittingOrLosingSelection() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 1200, height: 800))
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let canvas = editor.canvas
        canvas.tool = .text
        canvas.beginTextEditing(at: CGPoint(x: 80, y: 60))
        canvas.setTextEditingValue("第一行\n第二行\n第三行")
        let field = try #require(canvas.textEditorField)
        let range = NSRange(location: 1, length: 2)
        field.setSelectedRange(range)
        let oldHeight = field.frame.height
        editor.applyColor(.blue)
        editor.applyTextSize(44)
        #expect(field.textColor == AnnotationColor.blue.nsColor)
        #expect(field.insertionPointColor == field.textColor)
        #expect(field.font?.pointSize == 44)
        #expect((field.typingAttributes[.font] as? NSFont)?.pointSize == 44)
        #expect(field.typingAttributes[.foregroundColor] as? NSColor == AnnotationColor.blue.nsColor)
        #expect(field.frame.height > oldHeight)
        #expect(canvas.imageRect.contains(field.frame))
        #expect(field.selectedRange() == range)
        #expect(canvas.document.objects.isEmpty)
        #expect(!canvas.document.canUndo)
        canvas.commitTextEditing()
        let text = try #require(canvas.document.objects.first as? TextObject)
        #expect(text.text == "第一行\n第二行\n第三行")
        #expect(text.style.color == .blue)
        #expect(abs(text.fontSize * canvas.displayScale - 44) < 0.001)
        #expect(!editor.window.isVisible && !editor.window.isKeyWindow)
    }

    @Test(arguments: [320, 384, 640], [false, true])
    func inlineGlyphsStayAtTheirPreviewPosition(width: Int, nearEdge: Bool) throws {
        _ = NSApplication.shared
        let source = TestSupport.makeImage(width: width, height: width / 2, color: .white)
        let canvas = AnnotationCanvasView(sourceImage: source)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 160),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = canvas
        defer { window.contentView = nil }
        canvas.tool = .text
        canvas.beginTextEditing(
            at: nearEdge ? CGPoint(x: source.width - 1, y: source.height - 1) : CGPoint(x: 25, y: 20))
        canvas.setTextEditingValue("标注")
        let field = try #require(canvas.textEditorField)
        #expect(canvas.imageRect.contains(field.frame))

        let sample = CGRect(origin: field.frame.origin, size: CGSize(width: 72, height: 48))
            .integral.intersection(canvas.bounds)
        func inkBounds() throws -> CGRect {
            canvas.layoutSubtreeIfNeeded()
            let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: sample))
            canvas.cacheDisplay(in: sample, to: bitmap)
            var rect = CGRect.null
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    if let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                        pixel.redComponent - pixel.blueComponent > 0.3
                    {
                        rect = rect.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            try #require(!rect.isNull)
            return rect
        }

        let preview = try inkBounds()
        canvas.commitTextEditing()
        let committed = try inkBounds()
        #expect(abs(preview.minX - committed.minX) <= 1)
        #expect(abs(preview.minY - committed.minY) <= 1)
        let text = try #require(canvas.document.objects.first as? TextObject)
        #expect(CGRect(origin: .zero, size: canvas.imageSize).contains(text.pathBounds))
        let exported = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: [text], expandsCanvas: true))
        #expect(exported.width == source.width && exported.height == source.height)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func largerInlineFontClampsFirstLineAndCommitsAtVisibleOrigin() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 1200, height: 800))
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let canvas = editor.canvas
        canvas.tool = .text
        canvas.beginTextEditing(at: CGPoint(x: 25, y: 798))
        let field = try #require(canvas.textEditorField)
        let initial = field.frame.minY
        editor.applyTextSize(60)
        #expect(field.frame.minY < initial)
        #expect(canvas.imageRect.contains(field.frame))
        canvas.setTextEditingValue("字")
        let point = field.frame.origin
        canvas.commitTextEditing()
        let text = try #require(canvas.document.objects.first as? TextObject)
        #expect(abs(text.origin.y * canvas.displayScale + canvas.imageRect.minY - point.y) < 0.001)
    }

    @Test func inlineTextEditingClearsSelectionBeforeToolbarRestyling() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let document = editor.canvas.document
        let rectangle = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(rectangle)
        #expect(document.selectedObject === rectangle)

        editor.canvas.tool = .text
        editor.canvas.beginTextEditing(at: CGPoint(x: 40, y: 40))
        #expect(document.selectedObject == nil, "the pending text, not the old object, owns the edit")

        editor.applyColor(.blue)
        editor.applyLineWidth(9)
        #expect(rectangle.style.color == .red)
        #expect(rectangle.style.lineWidth == 3)
        #expect(editor.canvas.currentStyle.color == .blue)
        #expect(editor.canvas.currentStyle.lineWidth == 3, "text has no line width to persist")
    }

    @Test func escapeWhileComposingStaysWithTheInputMethod() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()
        editor.canvas.tool = .text
        editor.canvas.beginTextEditing(at: CGPoint(x: 40, y: 40))
        guard let field = editor.window.firstResponder as? AnnotationInlineTextView else {
            Issue.record("inline text view should own the edit")
            return
        }
        field.setMarkedText(
            "ni",
            selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: 0, length: 0))
        #expect(field.hasMarkedText())

        let handled = editor.window.performKeyEquivalent(
            with: keyEvent(53, characters: "\u{1b}"))
        #expect(!handled, "Esc must let the input method dismiss its candidates")
        #expect(editor.canvas.isEditingText)
    }

    @Test func plainEscapeCancelsTheEditInsteadOfClosingTheEditor() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        editor.window.contentView?.layoutSubtreeIfNeeded()
        editor.canvas.tool = .text
        editor.canvas.beginTextEditing(at: CGPoint(x: 40, y: 40))
        #expect(editor.canvas.isEditingText)

        let handled = editor.window.performKeyEquivalent(
            with: keyEvent(53, characters: "\u{1b}"))
        #expect(handled)
        #expect(!editor.canvas.isEditingText)
        #expect(editor.window.contentView != nil, "plain Esc must not close the editor")
    }

    @Test func escapeRoutingOnlyCancelsPlainEscapeWithoutComposition() {
        #expect(
            AnnotationEditorKeyRouting.shouldCancelTextEditing(
                keyCode: 53, flags: [], hasMarkedText: false))
        #expect(
            !AnnotationEditorKeyRouting.shouldCancelTextEditing(
                keyCode: 53, flags: [], hasMarkedText: true))
        #expect(
            !AnnotationEditorKeyRouting.shouldCancelTextEditing(
                keyCode: 53, flags: .command, hasMarkedText: false))
        #expect(
            !AnnotationEditorKeyRouting.shouldCancelTextEditing(
                keyCode: 36, flags: [], hasMarkedText: false))
    }

    @Test func editorStartsWithAndPersistsTheSavedStyle() {
        _ = NSApplication.shared
        var saved: StrokeStyle?
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(),
            style: StrokeStyle(color: .blue, lineWidth: 8),
            onStyleChange: { saved = $0 }
        )
        defer { editor.close() }

        #expect(editor.canvas.currentStyle.color == .blue)
        #expect(editor.canvas.currentStyle.lineWidth == 8)
        #expect(editor.lineWidthSlider?.doubleValue == 8)

        editor.applyColor(.green)
        editor.applyLineWidth(6)
        #expect(saved?.color == .green)
        #expect(saved?.lineWidth == 6)
    }

    @Test func quickBarPersistsColorChanges() {
        let model = CaptureQuickBarModel()
        var saved: StrokeStyle?
        model.style = StrokeStyle(color: .red, lineWidth: 3)
        model.onStyleChanged = { saved = $0 }

        model.selectColor(.purple)
        #expect(model.style.color == .purple)
        #expect(saved?.color == .purple)
    }

    @Test func quickBarPersistsLineWidthChanges() {
        let model = CaptureQuickBarModel()
        var saved: StrokeStyle?
        model.style = StrokeStyle(color: .red, lineWidth: 3)
        model.onStyleChanged = { saved = $0 }

        model.selectLineWidth(6)
        #expect(model.style.lineWidth == 6)
        #expect(saved?.lineWidth == 6)

        saved = nil
        model.selectLineWidth(6)
        #expect(saved == nil, "re-selecting the same width must not persist again")
    }

    @Test func quickBarLineWidthPresetsCoverTheDefaultAndEditorRange() {
        let widths = CaptureQuickBarModel.lineWidthPresets.map(\.width)
        #expect(widths.contains(StrokeStyle().lineWidth), "the default width must be a quick choice")
        #expect(widths == widths.sorted())
        #expect(widths.allSatisfy { (1...12).contains($0) })
        #expect(widths.first == 1 && widths.last == 12)
    }

    @Test func propertiesPopoverRestylesTheSelectionAndStaysUndoable() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document
        #expect(editor.patternPopUp?.numberOfItems == StrokePattern.allCases.count)
        #expect(editor.arrowHeadPopUp?.numberOfItems == ArrowHeadStyle.allCases.count)
        #expect(editor.cornerRadiusSlider?.isContinuous == false)
        #expect(editor.spotlightDimSlider?.isContinuous == false)

        let rectangle = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(rectangle)
        editor.applyPattern(.dashed)
        editor.applyArrowHead(.tapered)
        editor.applyCornerRadius(7)
        #expect(rectangle.style.pattern == .dashed)
        #expect(rectangle.style.arrowHead == .tapered)
        #expect(rectangle.cornerRadius == 7)

        editor.refreshStyleControls()
        #expect(editor.patternPopUp?.indexOfSelectedItem == StrokePattern.allCases.firstIndex(of: .dashed))
        #expect(
            editor.arrowHeadPopUp?.indexOfSelectedItem == ArrowHeadStyle.allCases.firstIndex(of: .tapered))
        #expect(editor.cornerRadiusSlider?.doubleValue == 7)
        #expect(editor.cornerRadiusSlider?.isEnabled == true)
        #expect(editor.arrowHeadPopUp?.isEnabled == false)
        #expect(editor.patternPopUp?.isEnabled == true)
        #expect(editor.spotlightDimSlider?.isEnabled == false)
        #expect(editor.textSizeSlider?.isEnabled == false)
        #expect(document.undoDepth == 4, "add + three property changes")

        document.undo()
        let restored = document.objects.first as? RectangleObject
        #expect(restored?.cornerRadius == 0)
        #expect(restored?.style.pattern == .dashed)
    }

    @Test func editorIsRegularWhileOpenAndRestoresAccessory() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        var policy = NSApplication.ActivationPolicy.accessory
        var applied: [NSApplication.ActivationPolicy] = []
        editor.activationPolicy = { policy }
        editor.setActivationPolicy = {
            applied.append($0)
            policy = $0
            return true
        }

        editor.enterEditorActivationPolicy()
        #expect(applied == [.regular])
        editor.enterEditorActivationPolicy()
        #expect(applied.count == 1, "showing again must not overwrite the saved policy")

        editor.restoreEditorActivationPolicy()
        #expect(applied == [.regular, .accessory])
        #expect(policy == .accessory)
        editor.restoreEditorActivationPolicy()
        #expect(applied.count == 2)
        editor.close()
    }

    @Test(arguments: [true, false])
    func arrowChangeImmediatelyUpdatesPattern(selection: Bool) throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        if selection {
            editor.canvas.document.addObject(ArrowObject(start: .zero, end: CGPoint(x: 40, y: 10)))
        } else {
            editor.canvas.tool = .arrow
        }
        editor.refreshStyleControls()
        let pattern = try #require(editor.patternPopUp)
        let head = try #require(editor.arrowHeadPopUp)
        #expect(pattern.isEnabled)
        for style in [ArrowHeadStyle.tapered, .standard] {
            head.selectItem(at: try #require(ArrowHeadStyle.allCases.firstIndex(of: style)))
            #expect(NSApp.sendAction(try #require(head.action), to: head.target, from: head))
            #expect(pattern.isEnabled == (style != .tapered))
        }
    }

    @Test func taperedArrowDisablesTheLinePatternControl() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let tapered = ArrowObject(
            start: CGPoint(x: 10, y: 10),
            end: CGPoint(x: 40, y: 10),
            style: StrokeStyle(arrowHead: .tapered)
        )
        editor.canvas.document.addObject(tapered)
        editor.refreshStyleControls()
        #expect(editor.patternPopUp?.isEnabled == false)

        let open = ArrowObject(
            start: CGPoint(x: 10, y: 30),
            end: CGPoint(x: 40, y: 30),
            style: StrokeStyle(arrowHead: .standard)
        )
        editor.canvas.document.addObject(open)
        editor.refreshStyleControls()
        #expect(editor.patternPopUp?.isEnabled == true)
    }

    @Test func propertiesCoverSpotlightPixelateAndText() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document

        let spotlight = SpotlightObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(spotlight)
        editor.applySpotlightDim(0.65)
        editor.applySpotlightCornerRadius(18)
        #expect(spotlight.dimOpacity == 0.65)
        #expect(spotlight.cornerRadius == 18)
        editor.refreshStyleControls()
        #expect(editor.spotlightDimSlider?.isEnabled == true)
        #expect(editor.spotlightDimSlider?.doubleValue == 0.65)
        #expect(editor.spotlightRadiusSlider?.doubleValue == 18)
        #expect(editor.cornerRadiusSlider?.isEnabled == false)
        #expect(editor.patternPopUp?.isEnabled == false)

        let pixelate = PixelateObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(pixelate)
        editor.applyPixelateBlock(20)
        #expect(pixelate.blockSize == 20)
        editor.refreshStyleControls()
        #expect(editor.pixelateBlockSlider?.isEnabled == true)
        #expect(editor.pixelateBlockSlider?.doubleValue == 20)
        #expect(editor.spotlightDimSlider?.isEnabled == false)

        let text = TextObject(text: "hi", origin: .zero, fontSize: 20)
        document.addObject(text)
        editor.window.contentView?.layoutSubtreeIfNeeded()
        let scale = editor.canvas.displayScale > 0 ? editor.canvas.displayScale : 1
        // Stay clear of both the slider range and the 6px minimum font clamp.
        let pointSize = min(60, max(20, 8 * scale))
        editor.applyTextSize(pointSize)
        #expect(abs(text.fontSize - pointSize / scale) < 0.001)
        editor.refreshStyleControls()
        #expect(editor.textSizeSlider?.isEnabled == true)
        #expect(abs((editor.textSizeSlider?.doubleValue ?? 0) - Double(pointSize)) < 0.001)
        #expect(editor.patternPopUp?.isEnabled == false)
    }

    @Test func unchangedPropertiesDoNotPushUndoSteps() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document

        let rectangle = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(rectangle)
        editor.applyCornerRadius(8)
        let afterFirst = document.undoDepth
        editor.applyCornerRadius(8)
        #expect(document.undoDepth == afterFirst)

        let pixelate = PixelateObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(pixelate)
        editor.applyPixelateBlock(20)
        let afterBlock = document.undoDepth
        editor.applyPixelateBlock(20)
        #expect(document.undoDepth == afterBlock)

        let spotlight = SpotlightObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(spotlight)
        editor.applySpotlightDim(0.65)
        editor.applySpotlightCornerRadius(18)
        let afterSpotlight = document.undoDepth
        editor.applySpotlightDim(0.65)
        editor.applySpotlightCornerRadius(18)
        #expect(document.undoDepth == afterSpotlight)
    }

    @Test func everyCanvasGripResizesTheCorrespondingImageEdges() {
        let pairs: [(AnnotationResizeHandle, CaptureSelectionResizeHandle)] = [
            (.topLeft, .bottomLeft), (.top, .bottom), (.topRight, .bottomRight), (.right, .right),
            (.bottomRight, .topRight), (.bottom, .top), (.bottomLeft, .topLeft), (.left, .left),
        ]
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        let rect = CGRect(x: 90, y: 65, width: 160, height: 120)
        for (grip, edge) in pairs {
            for point in [CGPoint(x: 123, y: 93), CGPoint(x: -90, y: -30), CGPoint(x: 430, y: 250)] {
                let canvas = AnnotationCanvasView.resizedRect(rect, handle: grip, to: point, within: bounds, minSize: 1)
                let overlay = CaptureSelectionGeometry.resize(
                    rect, handle: edge, to: point, in: bounds, minSize: CGSize(width: 1, height: 1))
                #expect(canvas == overlay)
            }
        }
    }

    @Test func canvasClipsStationaryEdgesButSelectionOnlyClampsTheDraggedEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        let rect = CGRect(x: -10, y: -20, width: 100, height: 300)
        let point = CGPoint(x: 110, y: 100)
        #expect(
            AnnotationCanvasView.resizedRect(rect, handle: .right, to: point, within: bounds, minSize: 1)
                == CGRect(x: 0, y: 0, width: 110, height: 240))
        #expect(
            CaptureSelectionGeometry.resize(
                rect, handle: .right, to: point, in: bounds, minSize: CaptureSelectionGeometry.minimumSize)
                == CGRect(x: -10, y: -20, width: 120, height: 300))
        let outside = CGRect(x: 340, y: 12, width: 80, height: 0)
        #expect(
            AnnotationCanvasView.resizedRect(outside, handle: .right, to: point, within: bounds, minSize: 1)
                == CGRect(x: 320, y: 12, width: 0, height: 1))
        #expect(
            AnnotationCanvasView.resizedRect(outside, handle: .left, to: point, within: bounds, minSize: 1)
                == CGRect(x: 110, y: 12, width: 210, height: 1))
    }

    @Test func smallAnnotationsKeepDistinctGripsAndAMovableCenter() {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage())
        canvas.frame = NSRect(x: 0, y: 0, width: 64, height: 48)
        let object = RectangleObject(rect: CGRect(x: 10, y: 10, width: 6, height: 6))
        canvas.document.addObject(object)
        for grip in AnnotationResizeHandle.allCases {
            #expect(canvas.resizeHandle(atViewPoint: grip.point(in: object.rect)) == grip)
        }
        #expect(canvas.resizeHandle(atViewPoint: CGPoint(x: 13, y: 13)) == nil)
        #expect(canvas.resizeHandle(atViewPoint: CGPoint(x: 18, y: 18)) == .bottomRight)
    }

    @Test(arguments: [false, true])
    func shrinkingTextToMinimumAndBackPreservesSize(separateDrags: Bool) throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let image = TestSupport.makeImage(width: 320, height: 240, color: .white)
        let canvas = AnnotationCanvasView(sourceImage: image)
        window.contentView = canvas
        defer { window.contentView = nil }
        let box = CGRect(x: 30, y: 35, width: 115, height: 41)
        let label = TextObject(text: "Review", origin: box.origin, boxSize: box.size, fontSize: 28)
        canvas.document.addObject(label)
        let reference = try #require(AnnotationRenderer.render(sourceImage: image, objects: [label]))
        let grip = CGPoint(x: box.midX, y: box.maxY)
        let minimum = CGPoint(x: grip.x, y: box.minY + 1)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: grip, in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: minimum, in: canvas))
        #expect(label.fontSize == 6)
        if separateDrags {
            canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: minimum, in: canvas))
            canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: minimum, in: canvas))
        }
        let middle = CGPoint(x: grip.x, y: box.minY + 18)
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: middle, in: canvas))
        #expect(abs(label.fontSize - 28 * 18 / 41.0) < 0.001)
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: grip, in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: grip, in: canvas))
        #expect(label.pathBounds == box)
        #expect(abs(label.fontSize - 28) < 0.001)
        let rendered = try #require(AnnotationRenderer.render(sourceImage: image, objects: [label]))
        #expect(ScrollCaptureController.framesLookIdentical(reference, rendered))
        #expect(canvas.document.undoDepth == (separateDrags ? 3 : 2))
        canvas.document.undo()
        let previous = try #require(canvas.document.objects.first as? TextObject)
        #expect(previous.fontSize == (separateDrags ? 6 : 28))
        let duplicate = try #require(previous.copy() as? TextObject)
        duplicate.resize(to: box)
        #expect(abs(duplicate.fontSize - 28) < 0.001)
        canvas.document.redo()
        let restored = try #require(canvas.document.objects.first as? TextObject)
        #expect(abs(restored.fontSize - 28) < 0.001)
        canvas.document.selectObject(id: restored.id)
        canvas.document.updateSelectedTextSize(18)
        var resized = restored.pathBounds
        resized.size.height *= 2
        restored.resize(to: resized)
        #expect(restored.fontSize == 36)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func verticalTextResizeKeepsAllLinesInTheRenderedImage() throws {
        _ = NSApplication.shared
        let image = TestSupport.makeImage(width: 320, height: 240, color: .white)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: .borderless, backing: .buffered, defer: false)
        let canvas = AnnotationCanvasView(sourceImage: image)
        window.contentView = canvas
        defer { window.contentView = nil }
        canvas.beginTextEditing(at: CGPoint(x: 20, y: 20))
        canvas.setTextEditingValue("安全检查验收编号")
        canvas.commitTextEditing()
        let label = try #require(canvas.document.selectedObject as? TextObject)
        let start = label.pathBounds
        let font = label.fontSize
        let grip = CGPoint(x: start.midX, y: start.maxY)
        let end = CGPoint(x: grip.x, y: grip.y + start.height)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: grip, in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: canvas))
        #expect(label.fontSize == 2 * font)
        #expect(label.pathBounds.width == start.width)
        #expect(label.pathBounds.height > 2 * start.height)
        let reference = TextObject(
            text: "安全检查验收编号", origin: start.origin, boxSize: CGSize(width: start.width, height: 210),
            fontSize: 2 * font, fontName: label.fontName, style: label.style)
        let expected = try #require(AnnotationRenderer.render(sourceImage: image, objects: [reference]))
        let output = try #require(AnnotationRenderer.render(sourceImage: image, objects: canvas.document.objects))
        let expectedPNG = try #require(ScreenshotService.pngData(from: expected))
        #expect(ScreenshotService.pngData(from: output) == expectedPNG)
        canvas.document.undo()
        #expect(canvas.document.objects.first?.pathBounds == start)
        canvas.document.redo()
        #expect(canvas.document.objects.first?.pathBounds == label.pathBounds)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func horizontalTextResizeWrapsOnReleaseAndUndoesInOneStep() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage(width: 320, height: 240))
        window.contentView = canvas
        defer { window.contentView = nil }
        canvas.beginTextEditing(at: CGPoint(x: 20, y: 20))
        canvas.setTextEditingValue("安全检查验收编号")
        canvas.commitTextEditing()
        let label = try #require(canvas.document.selectedObject as? TextObject)
        let initial = label.pathBounds
        let font = label.fontSize
        let grip = CGPoint(x: initial.maxX, y: initial.midY)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: grip, in: canvas))
        let end = CGPoint(x: initial.minX + 96, y: initial.midY)
        for x in [150, 85, end.x] {
            canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: x, y: end.y), in: canvas))
        }
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: canvas))
        #expect(label.pathBounds.height > initial.height * 2)
        #expect(label.pathBounds.width == 96)
        #expect(label.fontSize == font)
        #expect(label.text == "安全检查验收编号")
        #expect(canvas.document.undoDepth == 2)
        let wrapped = label.pathBounds
        canvas.document.undo()
        #expect(canvas.document.objects.first?.pathBounds == initial)
        canvas.document.redo()
        #expect(canvas.document.objects.first?.pathBounds == wrapped)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func freehandFirstDragDoesNotExtendBehindItsStart() throws {
        _ = NSApplication.shared
        let source = TestSupport.makeImage(width: 320, height: 160, color: .white)
        let canvas = AnnotationCanvasView(sourceImage: source)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: canvas.imageSize),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = canvas
        defer { window.contentView = nil }
        canvas.tool = .freehand
        canvas.drawingStyle = StrokeStyle(color: .red, lineWidth: 3)
        let start = CGPoint(x: 6, y: 80)
        let end = CGPoint(x: 106, y: 80)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: start, in: canvas))
        #expect(canvas.document.objects.isEmpty)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: canvas))
        let stroke = try #require(canvas.document.objects.first as? FreehandObject)
        #expect(stroke.points == [start, end])
        #expect(!stroke.hitTest(point: CGPoint(x: 1, y: 80), threshold: 0))
        let preview = try #require(AnnotationRenderer.render(sourceImage: source, objects: [stroke]))
        let margin = try #require(TestSupport.color(of: preview, x: 1, y: 80))
        let ink = try #require(TestSupport.color(of: preview, x: 60, y: 80))
        #expect(margin.greenComponent > 0.9)
        #expect(ink.greenComponent < 0.5)
        let exported = try #require(
            AnnotationRenderer.render(sourceImage: source, objects: [stroke], expandsCanvas: true))
        #expect(exported.width == source.width)
        #expect(exported.height == source.height)
        #expect(canvas.document.undoDepth == 1)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func clampedResizeKeepsRedoUntilTheObjectChanges() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless,
            backing: .buffered, defer: false)
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage(width: 200, height: 120))
        window.contentView = canvas
        defer { window.contentView = nil }
        let first = CGRect(x: 130, y: 20, width: 70, height: 40)
        let document = canvas.document
        document.addObject(RectangleObject(rect: first))
        document.addObject(RectangleObject(rect: CGRect(x: 20, y: 20, width: 30, height: 30)))
        canvas.performHistoryAction(.undo)
        document.selectObject(id: try #require(document.objects.first?.id))
        let grip = CGPoint(x: canvas.imageRect.maxX, y: canvas.imageRect.minY + 40)
        try #require(canvas.resizeHandle(atViewPoint: grip) == .right)
        let stroke = CGPoint(x: grip.x - 20, y: grip.y - 20)
        try #require(canvas.resizeHandle(atViewPoint: stroke) == nil)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: stroke, in: canvas))
        try #require(canvas.isInteractionInProgress)
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: stroke, in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: stroke, in: canvas))
        #expect(document.canRedo)
        try #require(document.selectedObject != nil)
        let outside = CGPoint(x: grip.x + 20, y: grip.y)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: grip, in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: outside, in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: outside, in: canvas))
        #expect(document.selectedObject?.pathBounds == first)
        #expect(document.undoDepth == 1)
        #expect(document.canRedo)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: grip, in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: outside, in: canvas))
        #expect(document.canRedo)
        let inside = CGPoint(x: grip.x - 20, y: grip.y)
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: inside, in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: inside, in: canvas))
        #expect(document.selectedObject?.pathBounds.width == 50)
        #expect(document.undoDepth == 2)
        #expect(!document.canRedo)
        canvas.performHistoryAction(.undo)
        #expect(document.objects.first?.pathBounds == first)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func canvasResizeGripDragsTheSelectedObject() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 64, height: 48),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage())
        window.contentView = canvas
        canvas.frame = NSRect(x: 0, y: 0, width: 64, height: 48)

        let object = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        canvas.document.addObject(object)
        #expect(canvas.resizeHandle(atViewPoint: CGPoint(x: 20, y: 10)) == .top)
        #expect(canvas.resizeHandle(atViewPoint: CGPoint(x: 55, y: 40)) == nil)

        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 20, y: 10), in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 20, y: 2), in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 20, y: 2), in: canvas))

        #expect(object.rect == CGRect(x: 10, y: 2, width: 20, height: 28))
        #expect(canvas.document.undoDepth == 2, "add + one resize gesture")
        window.contentView = nil
    }

    @Test func changingToolsProtectsThePreviousRedactionFromObjectKeys() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 320, height: 240))
        defer { editor.close() }
        let canvas = editor.canvas
        let doc = canvas.document
        let rect = CGRect(x: 20, y: 20, width: 60, height: 30)
        doc.addObject(RectangleObject(rect: rect))
        canvas.tool = .pixelate
        let mask = PixelateObject(rect: rect)
        doc.addObject(mask)
        canvas.tool = .rectangle
        try #require(canvas.styleSelection == nil)
        let original = doc.objects.map(\.id)
        let depth = doc.undoDepth
        canvas.keyDown(with: keyEvent(124, modifiers: .shift))
        #expect(mask.rect == rect)
        for (code, text, shift) in [(33, "[", false), (30, "]", false), (33, "{", true), (30, "}", true)] {
            _ = canvas.performKeyEquivalent(
                with: keyEvent(UInt16(code), characters: text, modifiers: shift ? [.command, .shift] : .command))
            #expect(doc.objects.map(\.id) == original)
        }
        for code: UInt16 in [51, 117] { canvas.keyDown(with: keyEvent(code)) }
        #expect(doc.objects.map(\.id) == original)
        #expect(doc.undoDepth == depth)
        canvas.tool = .select
        #expect(canvas.styleSelection?.id == mask.id)
        canvas.keyDown(with: keyEvent(51))
        #expect(doc.objects.count == 1)
        #expect(canvas.performKeyEquivalent(with: keyEvent(6, characters: "z", modifiers: .command)))
        try #require(doc.objects.count == 2)
        #expect(doc.objects[0] is RectangleObject)
        #expect((doc.objects[1] as? PixelateObject)?.rect == rect)
        #expect(!editor.window.isVisible && !editor.window.isKeyWindow)
    }

    @Test func canvasNudgesAndReordersTheSelectedObject() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let canvas = editor.canvas
        let first = RectangleObject(rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let second = RectangleObject(rect: CGRect(x: 20, y: 0, width: 10, height: 10))
        canvas.document.addObject(first)
        canvas.document.addObject(second)

        canvas.keyDown(with: keyEvent(124))  // right arrow
        #expect(second.rect.origin.x == 21)
        canvas.keyDown(with: keyEvent(126))  // up arrow
        #expect(second.rect.origin.y == -1)

        #expect(canvas.performKeyEquivalent(with: keyEvent(33, characters: "[", modifiers: [.command])))
        #expect(canvas.document.objects.first === second)
        // Undo restores copies; the restored order is what matters.
        canvas.document.undo()
        #expect((canvas.document.objects.first as? RectangleObject)?.rect.origin.x == first.rect.origin.x)
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at point: CGPoint, in view: NSView
    ) -> NSEvent {
        TestSupport.mouseEvent(type, location: view.convert(point, to: nil), window: view.window)
    }

    private func keyEvent(
        _ keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        TestSupport.keyEvent(keyCode, characters: characters, modifiers: modifiers)
    }
}
