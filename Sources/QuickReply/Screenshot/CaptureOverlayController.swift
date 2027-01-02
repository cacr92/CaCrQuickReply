import AppKit
import Combine

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
    }
}

enum FrozenRegion {
    case ready(CGImage)
    case pending(Task<CGImage, Error>, displaySize: CGSize)

    func image(in rect: CGRect) async throws -> CGImage {
        switch self {
        case .ready(let image): return image
        case .pending(let task, let size):
            let snapshot = try await task.value
            try Task.checkCancellation()
            guard let image = ScreenshotGeometry.cropSnapshot(snapshot, to: rect, displaySize: size)
            else { throw ScreenshotError.missingFrozenImage }
            return image
        }
    }
}

/// What the overlay hands back to `ScreenshotCoordinator`.
enum CaptureOverlayResult {
    /// Region captured with the quick-bar annotations burned in, straight to the clipboard.
    case quickCopy(ScreenshotSelection, [any AnnotationObject], FrozenRegion?)
    case extractedText(Result<String, Error>, expectedVersion: Int, action: CaptureTextAction)
    /// Same as quickCopy, but hands the flattened image to the full editor.
    case edit(ScreenshotSelection, [any AnnotationObject], FrozenRegion?)
    /// Only a snapshot already displayed at confirmation is safe to reuse.
    case scrollCapture(ScreenshotSelection, initialFrame: CGImage?)
}

/// What the overlay is being shown for. The scrolling flow reuses the same
/// selection UI but has no annotations, and Return means "start stitching".
enum CaptureOverlayPurpose {
    case screenshot
    case scrollCapture
}

/// Keyboard shortcuts of the overlay, kept pure so the mapping is testable.
enum CaptureOverlayKey {
    enum Action {
        case cancel
        case confirm
        case scrollCapture
    }

    static func action(forKeyCode keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags = [])
        -> Action?
    {
        switch keyCode {
        case 53: return .cancel  // Escape
        case 36, 76: return .confirm  // Return / keypad Enter
        default:
            guard ScreenshotKey.modifiers(modifiers).isEmpty else { return nil }
            // Resolve L by character first: Dvorak types L on another key and
            // must keep working, while the ANSI L key there types "n" and must
            // not trigger. Non-Latin input sources cannot type "l" at all, so
            // fall back to the physical L key only when no ASCII letter came out.
            if characters?.lowercased() == "l" { return .scrollCapture }
            if keyCode == 37, !isASCIILetter(characters) { return .scrollCapture }
            return nil
        }
    }

    private static func isASCIILetter(_ characters: String?) -> Bool {
        guard let first = characters?.first else { return false }
        return first.isASCII && first.isLetter
    }
}

/// Dims every display and lets the user drag out a capture region, click a
/// highlighted window, or annotate the selection from a floating bar.
/// The confirmed rect is in the target display's local top-left point space.
@MainActor
final class CaptureOverlayController {
    /// Sole strong owner of the overlay windows; releasing the array releases
    /// them and AppKit takes them off screen on dealloc.
    private var windows: [CaptureOverlayWindow] = []
    private(set) var views: [CaptureOverlayView] = []
    struct DisplayGeometry: Equatable {
        var frame: CGRect
        var scale: CGFloat
        var rotation: Double = 0
    }
    typealias Layout = [CGDirectDisplayID: DisplayGeometry]
    var scheduleDeadline = ScreenshotCoordinator.scheduleDeadline
    var clipboardVersion: () -> Int = { UITestMode.pasteboard.changeCount }
    var recognize: ScreenshotText.Recognizer = { try await ScreenshotText.recognize($0) }
    var privacyMode: ScreenshotText.Mode = .automatic
    private(set) var extractionTask: Task<Void, Never>?
    private var initialLayout = Layout()
    private var screenObserver: AnyCancellable?
    var screenNotifications = NotificationCenter.default
    var currentLayout: () -> Layout = { CaptureOverlayController.screenLayout() }
    static func screenLayout() -> Layout {
        NSScreen.screens.reduce(into: Layout()) { result, screen in
            if let id = screen.displayID {
                result[id] = DisplayGeometry(
                    frame: screen.frame, scale: screen.backingScaleFactor, rotation: CGDisplayRotation(id))
            }
        }
    }
    private var completion: ((CaptureOverlayResult?) -> Void)?
    private var finished = false
    /// Test seam: `finish` clears the completion before invoking it, so a
    /// callback may release the controller without it touching freed state.
    var hasPendingCompletion: Bool { completion != nil }
    private let style: StrokeStyle
    private let onStyleChanged: ((StrokeStyle) -> Void)?
    private let prepareSnapshots: (@Sendable () async throws -> ScreenCaptureService.SnapshotProvider)?

    init(
        style: StrokeStyle = StrokeStyle(),
        onStyleChanged: ((StrokeStyle) -> Void)? = nil,
        prepareSnapshots: (@Sendable () async throws -> ScreenCaptureService.SnapshotProvider)? = nil
    ) {
        self.style = style
        self.onStyleChanged = onStyleChanged
        self.prepareSnapshots = prepareSnapshots
    }

    func start(
        purpose: CaptureOverlayPurpose = .screenshot,
        presentOnScreen: Bool = true,
        completion: @escaping (CaptureOverlayResult?) -> Void
    ) {
        guard windows.isEmpty else { return }
        self.completion = completion
        finished = false

        var snapshotSelections: [(CaptureOverlayView, ScreenshotSelection)] = []
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            let rotation = CGDisplayRotation(displayID)
            initialLayout[displayID] = DisplayGeometry(
                frame: screen.frame, scale: screen.backingScaleFactor, rotation: rotation)
            let window = CaptureOverlayWindow(screen: screen)
            window.setAccessibilityIdentifier("captureOverlay")
            var overlayFrame = screen.frame
            var controlInsets = screen.safeAreaInsets
            #if QUICKREPLY_UI_TEST
                if UITestMode.isActive(),
                    let value = ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_OVERLAY_WIDTH"],
                    let width = Int(value), [510, 600, 640].contains(width)
                {
                    overlayFrame.size.width = min(CGFloat(width), overlayFrame.width)
                    window.setFrame(overlayFrame, display: false)
                }
                if ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_DISPLAY_CUTOUT"] == "1" {
                    controlInsets = NSEdgeInsets(top: 32, left: 0, bottom: 0, right: 0)
                }
            #endif
            let view = CaptureOverlayView(
                screenFrame: overlayFrame,
                scale: screen.backingScaleFactor,
                style: style,
                controlInsets: controlInsets
            )
            view.purpose = purpose
            view.privacyMode = privacyMode
            view.privacySource = { [weak self, weak view] rect in
                self?.takeSnapshot(from: view, rect: rect, keepUntilClose: true)
            }
            view.hoverContext = { [weak self] in (self?.views ?? [], NSEvent.mouseLocation) }
            view.onStyleChanged = { [weak self] style in
                self?.onStyleChanged?(style)
            }

            func selection(_ rect: CGRect) -> ScreenshotSelection {
                ScreenshotSelection(
                    rect: rect,
                    displayID: displayID,
                    scale: screen.backingScaleFactor,
                    screenFrame: screen.frame,
                    screenVisibleFrame: screen.visibleFrame, rotation: rotation
                )
            }

            view.onQuickCopy = { [weak self, weak view] rect, objects in
                guard let self, self.validateLayout() else { return }
                self.finish(
                    .quickCopy(
                        selection(rect), objects, self.takeSnapshot(from: view, rect: rect)))
            }
            view.onExtractText = { [weak self, weak view] rect, objects, action in
                guard let self, let view, self.validateLayout(), self.extractionTask == nil else { return }
                self.extractText(from: view, rect: rect, objects: objects, action: action)
            }
            view.onEdit = { [weak self, weak view] rect, objects in
                guard let self, self.validateLayout() else { return }
                self.finish(
                    .edit(
                        selection(rect), objects, self.takeSnapshot(from: view, rect: rect)))
            }
            view.onScrollCapture = { [weak self, weak view] rect in
                guard let self, let view, self.validateLayout() else { return }
                // A pending snapshot could complete after the scrolling controls appear.
                let first = view.frozenSnapshot.flatMap {
                    ScrollCaptureController.cropFrame($0, captureRect: rect, displaySize: view.bounds.size)
                }
                self.finish(.scrollCapture(selection(rect), initialFrame: first))
            }
            view.onCancel = { [weak self] in self?.finish(nil) }

            window.contentView = view
            windows.append(window)
            views.append(view)
            snapshotSelections.append((view, selection(CGRect(origin: .zero, size: screen.frame.size))))
        }

        guard !windows.isEmpty else {
            finish(nil)
            return
        }

        screenObserver = screenNotifications.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                _ = self?.validateLayout(allowTransientEmpty: true)
            }

        // Lifecycle tests only need the offscreen windows, never display or window discovery.
        guard presentOnScreen else { return }

        // The overlay panels become key by themselves, so Esc/Return work even
        // when a global hotkey starts the capture while the app is inactive.
        for window in windows {
            window.orderFrontRegardless()
        }
        // Put the keyboard focus on the display under the pointer so Esc and
        // Enter work where the user is looking.
        let pointer = NSEvent.mouseLocation
        let active = windows.first { $0.frame.contains(pointer) } ?? windows[0]
        active.makeKeyAndOrderFront(nil)
        if let view = active.contentView {
            active.makeFirstResponder(view)
        }

        // Freeze each display while the overlay is on screen; the snapshot is
        // later cropped for the preview and the final copy/edit output. UI-test
        // mode stubs capture with a flat synthetic frame, which would turn the
        // whole overlay grey if painted over the live desktop.
        if !UITestMode.isActive() {
            let overlayWindowIDs = Set(windows.map { CGWindowID($0.windowNumber) })
            beginSnapshots(snapshotSelections, excluding: overlayWindowIDs)
        }

        #if QUICKREPLY_UI_TEST
            if UITestMode.isActive(), ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_PRIVACY"] == "1",
                let frame = try? ScreenshotService.syntheticImage(size: CGSize(width: 2000, height: 1400))
            {
                let labels = ["user@example.net", "192.168.5.10", "Reply"].enumerated().map { index, text in
                    TextObject(
                        text: text, origin: CGPoint(x: 630, y: 440 + 84 * index), fontSize: 32,
                        style: StrokeStyle(color: .black))
                }
                if let rendered = AnnotationRenderer.render(sourceImage: frame, objects: labels) {
                    for view in views { view.setFrozenSnapshot(rendered) }
                }
            }
            if UITestMode.isActive(), ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_SCALED_FREEZE"] == "1" {
                for view in views {
                    let size = CGSize(width: view.bounds.width, height: view.bounds.height * 1.25)
                    if let frame = try? ScreenshotService.syntheticImage(size: size) {
                        view.setFrozenSnapshot(frame)
                    }
                }
            }
        #endif

        // Window suggestions arrive asynchronously; the overlay stays usable
        // with plain drag selection until then.
        Task { [weak self] in
            guard self?.finished == false else { return }
            let detected = await WindowDetector.windows()
            guard let self, !self.finished, !detected.isEmpty else { return }
            for view in self.views {
                view.detectedWindows = detected
            }
        }
    }

    // Dock and menu changes affect visibleFrame only. Frozen pixels depend on the full display geometry.
    private func validateLayout(allowTransientEmpty: Bool = false) -> Bool {
        guard !finished else { return false }
        let layout = currentLayout()
        if layout == initialLayout || (allowTransientEmpty && layout.isEmpty) { return true }
        finish(nil)
        return false
    }

    private var snapshots: [ObjectIdentifier: Task<CGImage, Error>] = [:]

    deinit {
        extractionTask?.cancel()
        screenObserver?.cancel()
        for task in snapshots.values { task.cancel() }
    }

    func beginSnapshots(_ targets: [(CaptureOverlayView, ScreenshotSelection)], excluding ids: Set<CGWindowID>) {
        guard !targets.isEmpty else { return }
        // One discovery per overlay. Closing a sibling must not cancel the confirmed display.
        let schedule = scheduleDeadline
        let discovery = Task { [weak self, prepareSnapshots] in
            if let prepareSnapshots { return try await prepareSnapshots() }
            return try await ScreenCaptureService.prepareSnapshots { @MainActor [weak self] in
                guard let self else { return [] }
                return ids.intersection(windows.map { CGWindowID($0.windowNumber) })
            }
        }
        for (view, selection) in targets {
            snapshots[ObjectIdentifier(view)] = Task { @MainActor [weak view] in
                try Task.checkCancellation()
                let request = Task {
                    let provider = try await discovery.value
                    try Task.checkCancellation()
                    return try await provider(selection, ids)
                }
                defer { request.cancel() }
                let image = try await withTaskCancellationHandler {
                    try await ScreenshotCoordinator.captureWithTimeout(15, scheduleTimeout: schedule) {
                        try await request.value
                    }
                } onCancel: {
                    request.cancel()
                }
                try Task.checkCancellation()
                view?.setFrozenSnapshot(image)
                return image
            }
        }
    }

    func takeSnapshot(from view: CaptureOverlayView?, rect: CGRect, keepUntilClose: Bool = false) -> FrozenRegion? {
        guard let view, !view.bounds.isEmpty else { return nil }
        let size = view.bounds.size
        // Copy/edit outlive the overlay. OCR stays in it, so closing must still cancel its pending frame.
        let key = ObjectIdentifier(view)
        let task = keepUntilClose ? snapshots[key] : snapshots.removeValue(forKey: key)
        if let snapshot = view.frozenSnapshot {
            return ScreenshotGeometry.cropSnapshot(snapshot, to: rect, displaySize: size).map(FrozenRegion.ready)
        }
        return task.map { .pending($0, displaySize: size) }
    }

    private func extractText(
        from view: CaptureOverlayView, rect: CGRect, objects: [any AnnotationObject], action: CaptureTextAction
    ) {
        let version = clipboardVersion()
        var region = takeSnapshot(from: view, rect: rect, keepUntilClose: true)
        #if QUICKREPLY_UI_TEST
            if UITestMode.isActive(), region == nil {
                region = UITestMode.textSample().map(FrozenRegion.ready)
            }
        #endif
        let annotationSize = view.annotationSize(for: rect)
        let frozen = region
        let annotations = objects.map { $0.copy() }
        for overlay in views { overlay.showExtractionProgress() }
        extractionTask = Task { @MainActor [weak self, recognize, scheduleDeadline] in
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) {
                try await ScreenshotText.extract(
                    frozen, rect: rect, objects: annotations, annotationSize: annotationSize, recognize: recognize)
            }
            defer { work.cancel() }
            let result: Result<String, Error>
            do {
                let text = try await withTaskCancellationHandler {
                    try await ScreenshotCoordinator.captureWithTimeout(45, scheduleTimeout: scheduleDeadline) {
                        try await work.value
                    }
                } onCancel: {
                    work.cancel()
                }
                result = .success(text)
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, self.validateLayout() else { return }
            self.finish(.extractedText(result, expectedVersion: version, action: action))
        }
    }

    /// Escape path shared with the overlay view; safe to call at any time.
    func cancel() {
        finish(nil)
    }

    private func finish(_ result: CaptureOverlayResult?) {
        guard !finished else { return }
        finished = true
        if case .scrollCapture = result {
            // A fading selection would blend the frozen page into the first live capture.
            for window in windows { window.animationBehavior = .none }
        }
        close()
        // The completion releases the owner's reference to this controller
        // (and may release the controller itself), so clear it first and make
        // the call the last thing that happens.
        let callback = completion
        completion = nil
        callback?(result)
    }

    private func close() {
        extractionTask?.cancel()
        extractionTask = nil
        screenObserver = nil
        initialLayout.removeAll()
        for task in snapshots.values { task.cancel() }
        snapshots.removeAll()
        // Restore any window level lowered for inline text editing; the view is
        // discarded next, so leaving it at .statusBar would leak into nothing.
        for view in views {
            view.finishPrivacy(.cancel)
            view.cancelTextEditing()
        }
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
        views.removeAll()
    }
}

/// A nonactivating panel can become key while the app stays in the background.
/// A plain window cannot: the system refuses the activation and the overlay
/// never receives Esc/Enter, leaving the screen covered with no way out.
final class CaptureOverlayWindow: NSPanel {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // The overlay covers other apps while our app stays inactive; without
        // these the first click is eaten by activation and a drag moves the
        // panel instead of drawing a selection.
        ignoresMouseEvents = false
        isMovable = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class CaptureOverlayView: NSView {
    var privacySource: ((CGRect) -> FrozenRegion?)?
    var privacyMode: ScreenshotText.Mode = .automatic
    private var privacyReview: NSView?
    var hoverContext: (() -> (views: [CaptureOverlayView], pointer: CGPoint))?
    var onExtractText: ((CGRect, [any AnnotationObject], CaptureTextAction) -> Void)?
    private var extractingText = false
    var onQuickCopy: ((CGRect, [any AnnotationObject]) -> Void)?
    var onEdit: ((CGRect, [any AnnotationObject]) -> Void)?
    var onScrollCapture: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var purpose: CaptureOverlayPurpose = .screenshot

    var isQuickBarVisible: Bool { !quickBar.isHidden }
    private let controlInsets: NSEdgeInsets
    var infoLabelFrame: CGRect { infoLabel().background }

    // Only controls avoid the cutout. A flipped overlay still maps the entire display to pixels.
    private var controlBounds: CGRect {
        let insets = controlInsets
        return CGRect(
            x: bounds.minX + insets.left, y: bounds.minY + insets.top,
            width: max(0, bounds.width - insets.left - insets.right),
            height: max(0, bounds.height - insets.top - insets.bottom))
    }
    var onStyleChanged: ((StrokeStyle) -> Void)?

    private var hasUsableSelection: Bool { CaptureSelectionGeometry.isSelectable(selection) }

    /// Windows under the pointer, in CG global space, front to back.
    var detectedWindows: [DetectedWindow] = [] {
        didSet {
            if let context = hoverContext?() {
                refreshHover(at: context.pointer, forceWindow: NSEvent.modifierFlags.contains(.option))
                return
            }
            updateHover(
                at: lastPointerPoint ?? localPointerPoint(),
                forceWindow: NSEvent.modifierFlags.contains(.option))
        }
    }

    private let screenFrame: CGRect
    private let scale: CGFloat
    private let regionProvider: any WindowRegionProviding
    private var regionLookup = WindowRegionLookup()
    let quickBarModel = CaptureQuickBarModel()
    private lazy var quickBar = CaptureQuickBarView(
        model: quickBarModel, availableWidth: controlBounds.width - 2 * CaptureQuickBarPlacement.margin)

    private enum DragMode {
        /// A suggested window was clicked; only a real drag turns this into a
        /// free selection, so pointer jitter keeps the window.
        case pendingWindow
        case creating
        case moving
        case resizing(CaptureSelectionResizeHandle)
        case annotating
    }

    private static let windowDragThreshold: CGFloat = 3

    private var dragMode: DragMode?
    private var isAnnotating: Bool {
        if case .annotating = dragMode { return true }
        return false
    }
    private var dragStart: CGPoint?
    /// Last pointer position seen by the overlay, so a modifier change can
    /// refresh the hover without waiting for the pointer to move again.
    private var lastPointerPoint: CGPoint?
    private var selectionAtDragStart: CGRect = .zero
    private var selection: CGRect = .zero
    private(set) var hoverRect: CGRect?
    private var hoverWindowID: CGWindowID?
    /// Full-display frame captured when the overlay opens, so the preview and
    /// the exported image stay on the same moment even if windows change.
    private(set) var frozenSnapshot: CGImage?
    private var frozenSnapshotImage: NSImage?
    /// Selection-sized crop of `frozenSnapshot` for live pixelation previews.
    /// Reusing one CGImage keeps `PixelateObject`'s redaction cache warm across
    /// redraws; a fresh crop each frame would rebuild every mosaic.
    private var selectionSnapshotCache: (selection: CGRect, snapshot: CGImage, image: CGImage)?
    private var draft: (any AnnotationObject)?
    private(set) var annotations: [any AnnotationObject] = []
    /// Cleared whenever the user creates or changes something new, matching the
    /// usual undo/redo contract.
    private var redoAnnotations: [any AnnotationObject] = []
    /// Region painted last frame, so the next repaint can clear the old one.
    private var lastPaintedRect: CGRect = .zero
    /// In-flight accessibility hover lookup; tests await it, and stale answers
    /// are dropped by the generation check.
    private(set) var hoverLookupTask: Task<Void, Never>?
    private var hoverGeneration = 0
    /// The AX round trip cannot be interrupted, so a second lookup only starts
    /// after the current one returns, using the last position seen meanwhile.
    private var hoverLookupInFlight = false
    private var pendingHoverQuery: (point: CGPoint, forceWindow: Bool)?

    /// Awaits the in-flight hover lookup plus any coalesced follow-up that its
    /// completion starts; tests otherwise race the second lookup.
    func waitForHoverLookup() async {
        while hoverLookupInFlight {
            guard let task = hoverLookupTask else { return }
            await task.value
        }
    }

    /// Inline text entry shown at the click point; see `AnnotationCanvasView`.
    private let inlineText = InlineTextEditingSession()
    /// The overlay normally sits at `.screenSaver` so it covers the menu bar and
    /// Dock. Input-method candidate windows live near level 101, so the overlay
    /// would hide them while typing; lower it only for the duration of editing.
    private var levelBeforeTextEditing: NSWindow.Level?

    var isEditingText: Bool { inlineText.isEditing }
    /// Test seam: the inline field, so tests can type and commit without events.
    var textEditorField: AnnotationInlineTextView? { inlineText.field }

    /// Freezes the overlay background on the given full-display snapshot.
    func setFrozenSnapshot(_ image: CGImage) {
        frozenSnapshot = image
        frozenSnapshotImage = NSImage(cgImage: image, size: bounds.size)
        selectionSnapshotCache = nil
        if !selection.isEmpty { repaintSelection() }
        needsDisplay = true
    }

    init(
        screenFrame: CGRect,
        scale: CGFloat,
        style: StrokeStyle = StrokeStyle(),
        controlInsets: NSEdgeInsets = NSEdgeInsetsZero,
        regionProvider: any WindowRegionProviding = AccessibilityWindowRegionProvider()
    ) {
        self.screenFrame = screenFrame
        self.scale = scale
        self.controlInsets = controlInsets
        self.regionProvider = regionProvider
        super.init(frame: NSRect(origin: .zero, size: screenFrame.size))
        quickBarModel.style = style
        quickBarModel.onStyleChanged = { [weak self] style in
            self?.inlineText.field?.updateColor(style.inlineTextColor)
            self?.onStyleChanged?(style)
        }
        setAccessibilityIdentifier("captureOverlay")
        addSubview(quickBar)
        quickBar.isHidden = true
        quickBar.onExtractText = { [weak self] action in
            guard let self, !self.extractingText, self.dragMode == nil, self.purpose == .screenshot,
                self.hasUsableSelection
            else { return }
            self.commitTextEditing()
            self.onExtractText?(self.selection, self.annotations, action)
        }
        quickBar.onCopy = { [weak self] in
            self?.commitTextEditing()
            self?.copyWithAnnotations()
        }
        quickBar.onClose = { [weak self] in self?.onCancel?() }
        quickBar.onEdit = { [weak self] in
            self?.commitTextEditing()
            self?.openEditor()
        }
        quickBar.onUndo = { [weak self] in self?.undoAnnotation() }
        quickBar.onRedo = { [weak self] in self?.redoAnnotation() }
        quickBar.onToolSelected = { [weak self] tool in
            guard let self else { return }
            self.commitTextEditing()
            if tool == .redact, self.quickBarModel.activeTool != .redact {
                self.showPrivacy()
                return
            }
            self.quickBarModel.select(tool)
            self.repaintSelection()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    // AppKit swallows the first click of an inactive app unless the view opts
    // in, and the capture overlay always runs while the app is in the background.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // The overlay covers whole displays; clip to the dirty region so a
        // mouse move repaints only what changed instead of the full screen.
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: dirtyRect)

        // Draw the frozen display whenever available; the dim layer sits on top
        // and the hover/selection areas redraw the snapshot at full brightness.
        if let frozenSnapshotImage {
            drawFrozenSnapshot(frozenSnapshotImage, in: ctx)
        }
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.fill(bounds)

        if selection.isEmpty, let hoverRect {
            if let frozenSnapshotImage {
                drawFrozenSnapshot(frozenSnapshotImage, in: ctx, clippedTo: hoverRect)
            } else {
                ctx.setBlendMode(.clear)
                ctx.fill(hoverRect)
                ctx.setBlendMode(.normal)
            }
            // Two-tone rim: a single hairline vanishes on matching content.
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
            ctx.setLineWidth(4)
            ctx.stroke(hoverRect.insetBy(dx: -1, dy: -1))
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(2)
            ctx.stroke(hoverRect.insetBy(dx: 1, dy: 1))
        }

        guard selection.width > 0, selection.height > 0 else { return }

        if let frozenSnapshotImage {
            drawFrozenSnapshot(frozenSnapshotImage, in: ctx, clippedTo: selection)
        } else {
            // Punch the selected region out of the dim layer.
            ctx.setBlendMode(.clear)
            ctx.fill(selection)
            ctx.setBlendMode(.normal)
        }

        // A dark rim outside a white inner line stays visible on any content.
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(3)
        ctx.stroke(selection.insetBy(dx: -1, dy: -1))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(2)
        ctx.stroke(selection.insetBy(dx: 1, dy: 1))

        drawAnnotations(in: ctx)
        drawHandles(in: ctx)
        drawInfoLabel(in: ctx)
    }

    private func drawFrozenSnapshot(
        _ image: NSImage,
        in ctx: CGContext,
        clippedTo clip: CGRect? = nil
    ) {
        ctx.saveGState()
        if let clip { ctx.clip(to: clip) }
        image.draw(
            in: bounds,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
        ctx.restoreGState()
    }

    func annotationSize(for rect: CGRect) -> CGSize {
        CGSize(width: rect.width * scale, height: rect.height * scale)
    }

    private func drawAnnotations(in ctx: CGContext) {
        guard !annotations.isEmpty || draft != nil else { return }
        ctx.saveGState()
        ctx.translateBy(x: selection.minX, y: selection.minY)
        ctx.scaleBy(x: 1 / scale, y: 1 / scale)
        let canvas = CGRect(
            origin: .zero,
            size: annotationSize(for: selection)
        )
        // Match the exported image: annotations never paint outside the capture.
        ctx.clip(to: canvas)
        // Pixelation previews need the frozen pixels, cropped exactly like the
        // exported image; without a snapshot the placeholder grid stays.
        let hasPixelation =
            draft is PixelateObject || annotations.contains { $0 is PixelateObject }
        _ = AnnotationRenderer.compose(
            annotations,
            draft: draft,
            sourceImage: hasPixelation ? selectionSourceImage() : nil,
            canvas: canvas,
            in: ctx
        )
        ctx.restoreGState()
    }

    /// The selection's pixels in the same crop the exporter uses, cached until
    /// the selection or snapshot changes.
    private func selectionSourceImage() -> CGImage? {
        guard let frozenSnapshot else { return nil }
        if let cached = selectionSnapshotCache, cached.selection == selection,
            cached.snapshot === frozenSnapshot
        {
            return cached.image
        }
        guard
            let cropped = ScreenshotGeometry.cropSnapshot(
                frozenSnapshot, to: selection, displaySize: bounds.size)
        else { return nil }
        selectionSnapshotCache = (selection, frozenSnapshot, cropped)
        return cropped
    }

    private func drawHandles(in ctx: CGContext) {
        for handle in AnnotationResizeHandle.allCases {
            let point = handle.point(in: selection)
            let rect = CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(rect)
        }
    }

    /// The info label's geometry, shared by drawing and the repaint region so a
    /// label that sticks out above the selection is cleared correctly.
    private struct InfoLabel {
        let text: NSString
        let attributes: [NSAttributedString.Key: Any]
        let textOrigin: CGPoint
        let background: CGRect
    }

    /// Scroll-capture mode reuses the overlay but Return starts stitching
    /// instead of copying, so the hint must not promise a copy.
    static func infoText(pixelSize: String, purpose: CaptureOverlayPurpose, hasAnnotations: Bool = false) -> String {
        switch purpose {
        case .scrollCapture:
            return "\(pixelSize) · ↵ 或 L 开始长截图 · Esc 取消"
        case .screenshot:
            let hint = hasAnnotations ? "撤销全部标注后可长截图" : "L 长截图"
            return "\(pixelSize) · ↵ 复制 · \(hint) · Esc 取消"
        }
    }

    private var selectionHint: String {
        if extractingText { return "正在提取文字 · Esc 取消" }
        let size =
            frozenSnapshot.flatMap {
                ScreenshotGeometry.snapshotRect($0, to: selection, displaySize: bounds.size)?.size
            } ?? annotationSize(for: selection)
        let pixelSize = "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
        return Self.infoText(pixelSize: pixelSize, purpose: purpose, hasAnnotations: !annotations.isEmpty)
    }

    private func infoLabel() -> InfoLabel {
        let palette = ScreenshotPalette.resolve(for: effectiveAppearance)
        let text = selectionHint as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: palette.infoText,
        ]
        let textSize = text.size(withAttributes: attributes)
        let safe = controlBounds
        // The quick bar owns the space under the selection, so the label sits above it.
        var origin = CGPoint(x: selection.minX, y: selection.minY - textSize.height - 8)
        if origin.y - 3 < safe.minY {
            origin.y = selection.minY + 4
        }
        origin.x = max(safe.minX + 6, min(origin.x, safe.maxX - textSize.width - 6))
        origin.y = max(safe.minY + 3, min(origin.y, safe.maxY - textSize.height - 3))
        let background = CGRect(
            x: origin.x - 6,
            y: origin.y - 3,
            width: textSize.width + 12,
            height: textSize.height + 6
        )
        return InfoLabel(text: text, attributes: attributes, textOrigin: origin, background: background)
    }

    private func drawInfoLabel(in ctx: CGContext) {
        let label = infoLabel()
        let palette = ScreenshotPalette.resolve(for: effectiveAppearance)
        ctx.setFillColor(palette.infoBackground.cgColor)
        ctx.fill(label.background)
        ctx.setStrokeColor(palette.barBorder.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(label.background.insetBy(dx: 0.5, dy: 0.5))
        label.text.draw(at: label.textOrigin, withAttributes: label.attributes)
    }

    /// Repaints only the affected region (plus last frame's), so hover and drag
    /// never repaint the whole display-sized overlay.
    private func repaint(_ rect: CGRect, padding: CGFloat = 8) {
        setNeedsDisplay(
            ScreenshotGeometry.repaintRect(
                previous: lastPaintedRect, next: rect, padding: padding, bounds: bounds))
        lastPaintedRect = rect.isEmpty ? .zero : rect.insetBy(dx: -padding, dy: -padding)
    }

    /// Repaints the selection with its handles, plus the info label which may
    /// stick out above it.
    private func repaintSelection() {
        guard selection.width > 0, selection.height > 0 else {
            window?.setAccessibilityTitle(nil)
            repaint(.zero)
            return
        }
        // Scrolling and recognition never show the bar, but still expose the painted hint.
        let label = infoLabel()
        window?.setAccessibilityTitle(label.text as String)
        repaint(selection.union(label.background), padding: 12)
    }

    private func repaintHover() {
        repaint(hoverRect ?? .zero, padding: 8)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - Hover

    private func updateHover(at point: CGPoint, forceWindow: Bool) {
        guard !extractingText, dragMode == nil, selection.isEmpty, !detectedWindows.isEmpty else {
            clearHover()
            return
        }
        let cgPoint = WindowDetector.appKitToCG(globalPoint(for: point))
        guard let window = WindowDetector.hitTest(detectedWindows, at: cgPoint) else {
            clearHover()
            return
        }

        // Even a synchronous cache hit supersedes any older AX work.
        hoverGeneration += 1
        pendingHoverQuery = nil
        if hoverWindowID != window.id || hoverRect?.contains(point) == false {
            hoverWindowID = window.id
            if hoverRect != nil {
                hoverRect = nil
                repaintHover()
            }
        }
        // Hold Option to keep the whole window, e.g. when the accessibility
        // tree only exposes tiny pieces of the content being captured.
        if let cgRect = regionLookup.cachedRegion(
            at: cgPoint, in: window, forceWindow: forceWindow)
        {
            applyHover(cgRect)
            return
        }

        // AX hit testing is a cross-process round trip that can take tens of
        // milliseconds; running it here would stall mouse-moved handling.
        // Cancellation cannot interrupt the blocking call, so only one lookup
        // runs at a time and positions arriving meanwhile collapse into the
        // latest one instead of spawning a task per mouse move.
        let generation = hoverGeneration
        if hoverLookupInFlight {
            pendingHoverQuery = (point: point, forceWindow: forceWindow)
            return
        }
        startHoverLookup(
            at: cgPoint, in: window, generation: generation)
    }

    private func startHoverLookup(
        at cgPoint: CGPoint,
        in window: DetectedWindow,
        generation: Int
    ) {
        hoverLookupInFlight = true
        let provider = regionProvider
        hoverLookupTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = provider.region(at: cgPoint, in: window)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.hoverLookupInFlight = false
                if self.hoverGeneration == generation, self.dragMode == nil,
                    self.selection.isEmpty
                {
                    self.applyHover(self.regionLookup.record(result, at: cgPoint, in: window))
                }
                self.runPendingHoverLookup()
            }
        }
    }

    /// Runs the last position seen while a lookup was in flight; `updateHover`
    /// re-validates state and consults the freshly filled cache.
    private func runPendingHoverLookup() {
        guard let pending = pendingHoverQuery else { return }
        pendingHoverQuery = nil
        updateHover(at: pending.point, forceWindow: pending.forceWindow)
    }

    private func applyHover(_ cgRect: CGRect) {
        let rect = WindowDetector.clippedLocalRect(
            cgRect: cgRect, screenFrame: screenFrame, bounds: bounds)
        if rect != hoverRect {
            hoverRect = rect
            repaintHover()
        }
    }

    private func clearHover() {
        hoverGeneration += 1
        hoverLookupTask?.cancel()
        hoverWindowID = nil
        pendingHoverQuery = nil
        guard hoverRect != nil else { return }
        hoverRect = nil
        repaintHover()
    }

    private func refreshHover(at global: CGPoint, forceWindow: Bool) {
        guard screenFrame.contains(global) else {
            lastPointerPoint = nil
            clearHover()
            return
        }
        // The frozen overlay covers exactly one screen and has a flipped local coordinate system.
        let local = CGPoint(x: global.x - screenFrame.minX, y: screenFrame.maxY - global.y)
        lastPointerPoint = local
        updateHover(at: local, forceWindow: forceWindow)
    }

    private func globalPoint(for viewPoint: CGPoint) -> CGPoint {
        CGPoint(x: screenFrame.minX + viewPoint.x, y: screenFrame.maxY - viewPoint.y)
    }

    /// Pointer in this view's coordinates, correct on any display.
    private func localPointerPoint() -> CGPoint {
        guard let window else { return convert(NSEvent.mouseLocation, from: nil) }
        return convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
    }

    // MARK: - Interaction

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseExited(with event: NSEvent) {
        lastPointerPoint = nil
        if dragMode == nil && selection.isEmpty { clearHover() }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        lastPointerPoint = point
        updateHover(at: point, forceWindow: event.modifierFlags.contains(.option))
        Self.pointerCursor(
            at: point,
            selection: selection,
            hasDrawingTool: quickBarModel.activeTool?.annotationTool != nil
        ).set()
    }

    /// The cursor promised for a pointer position. With a drawing tool active,
    /// drags inside the selection draw, so the move cursor would be wrong.
    static func pointerCursor(
        at point: CGPoint,
        selection: CGRect,
        hasDrawingTool: Bool
    ) -> NSCursor {
        guard CaptureSelectionGeometry.isSelectable(selection) else { return .crosshair }
        if hasDrawingTool, selection.contains(point) { return .crosshair }
        guard
            let target = CaptureSelectionGeometry.hitTarget(
                at: point, selectionRect: selection, hitSlop: 6)
        else { return .crosshair }
        switch target {
        case .move:
            return .openHand
        case .resize(let handle):
            switch handle {
            case .top, .bottom:
                return .resizeUpDown
            case .left, .right:
                return .resizeLeftRight
            case .topLeft, .topRight, .bottomLeft, .bottomRight:
                return .crosshair
            }
        }
    }

    /// Toggling Option while the pointer rests must switch between the window
    /// and its sub-region without waiting for another mouse move.
    override func flagsChanged(with event: NSEvent) {
        // AppKit sends flags to the key panel even when the pointer has crossed to another display.
        if let context = hoverContext?() {
            guard context.views.allSatisfy({ $0.dragMode == nil && $0.selection.isEmpty && !$0.isEditingText }) else {
                return
            }
            for view in context.views {
                view.refreshHover(at: context.pointer, forceWindow: event.modifierFlags.contains(.option))
            }
            return
        }
        updateHover(
            at: lastPointerPoint ?? localPointerPoint(),
            forceWindow: event.modifierFlags.contains(.option))
    }

    func showExtractionProgress() {
        extractingText = true
        clearHover()
        quickBar.isHidden = true
        repaintSelection()
    }

    override func mouseDown(with event: NSEvent) {
        guard !extractingText, privacyReview == nil else { return }
        // Every display has its own overlay window but only the one under the
        // pointer is key; otherwise Return/Esc and inline typing keep going to
        // the first display.
        window?.makeKey()
        window?.makeFirstResponder(self)
        // The click that finishes inline text is consumed. Otherwise it would
        // start another empty label, or clear the selection and every
        // annotation when it lands outside the selection.
        let wasEditingText = isEditingText
        commitTextEditing()
        guard !wasEditingText else { return }
        let point = convert(event.locationInWindow, from: nil)

        // Double-click inside an existing selection confirms it.
        if event.clickCount >= 2, hasUsableSelection,
            selection.contains(point)
        {
            if purpose == .scrollCapture {
                startScrollingIfReady()
                return
            }
            openEditor()
            return
        }

        // A drawing tool turns drags inside the selection into annotations.
        if let tool = quickBarModel.activeTool?.annotationTool,
            hasUsableSelection, selection.contains(point)
        {
            if tool == .text {
                beginTextEditing(at: point)
                return
            }
            dragMode = .annotating
            dragStart = point
            draft = quickBarModel.makeObject(from: pixelPoint(point), to: pixelPoint(point))
            repaintSelection()
            return
        }

        // A window suggested under the pointer becomes the selection; the quick
        // bar then decides whether to copy, annotate or open the editor.
        if selection.isEmpty, event.modifierFlags.contains(.option) {
            updateHover(at: point, forceWindow: true)
        }
        if let hoverRect, selection.isEmpty, hoverRect.contains(point),
            WindowDetector.hitTest(detectedWindows, at: WindowDetector.appKitToCG(globalPoint(for: point)))?.id
                == hoverWindowID
        {
            selection = hoverRect
            quickBar.resetPositioning()
            dragMode = .pendingWindow
            dragStart = point
            selectionAtDragStart = selection
            repaintSelection()
            return
        }

        if hasUsableSelection,
            let target = CaptureSelectionGeometry.hitTarget(
                at: point, selectionRect: selection, hitSlop: 6)
        {
            switch target {
            case .move: dragMode = .moving
            case .resize(let handle): dragMode = .resizing(handle)
            }
            selectionAtDragStart = selection
        } else {
            dragMode = .creating
            selection = .zero
            annotations.removeAll()
            redoAnnotations.removeAll()
            quickBar.resetPositioning()
            syncUndoState()
            quickBar.isHidden = true
        }
        dragStart = point
        repaintSelection()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !extractingText, let dragMode, let dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)

        switch dragMode {
        case .pendingWindow:
            let distance = hypot(current.x - dragStart.x, current.y - dragStart.y)
            guard distance > Self.windowDragThreshold else { return }
            self.dragMode = .creating
            fallthrough
        case .creating:
            if event.modifierFlags.contains(.shift) {
                selection = CaptureSelectionGeometry.rect(
                    from: dragStart,
                    to: current,
                    in: bounds,
                    minSize: CGSize(width: 1, height: 1),
                    aspectRatio: 1
                )
            } else {
                selection = CaptureSelectionGeometry.rect(
                    from: dragStart,
                    to: current,
                    in: bounds,
                    minSize: CGSize(width: 1, height: 1)
                )
            }
            annotations.removeAll()
            redoAnnotations.removeAll()
        case .moving:
            let moved = CaptureSelectionGeometry.move(
                selectionAtDragStart,
                by: CGVector(
                    dx: current.x - dragStart.x,
                    dy: current.y - dragStart.y
                ),
                in: bounds
            )
            moveAnnotations(from: selection, to: moved)
            selection = moved
        case .resizing(let handle):
            let resized = CaptureSelectionGeometry.resize(
                selectionAtDragStart,
                handle: handle,
                to: current,
                in: bounds,
                minSize: CaptureSelectionGeometry.minimumSize
            )
            moveAnnotations(from: selection, to: resized)
            selection = resized
        case .annotating:
            draft = quickBarModel.makeObject(from: pixelPoint(dragStart), to: pixelPoint(current))
        }
        // Keep the bar glued to the selection while it moves or resizes.
        if !quickBar.isHidden, hasUsableSelection {
            layoutQuickBar()
        }
        repaintSelection()
    }

    override func mouseUp(with event: NSEvent) {
        guard !extractingText else { return }
        defer {
            dragMode = nil
            dragStart = nil
        }

        if case .annotating = dragMode {
            if let draft, draft.isMeaningful {
                annotations.append(draft)
                redoAnnotations.removeAll()
                syncUndoState()
            }
            draft = nil
            repaintSelection()
            return
        }

        guard hasUsableSelection else {
            quickBar.isHidden = true
            // A stray click or tiny drag must not leave a phantom selection
            // behind: it would suppress the window suggestion until the next
            // click. Return to the initial hover state instead.
            selection = .zero
            annotations.removeAll()
            redoAnnotations.removeAll()
            syncUndoState()
            // `updateHover` ignores the pointer while a drag is in flight.
            dragMode = nil
            dragStart = nil
            updateHover(
                at: convert(event.locationInWindow, from: nil),
                forceWindow: event.modifierFlags.contains(.option))
            repaintSelection()
            return
        }

        // A click on a suggested window selects it like a dragged region does:
        // the quick bar appears instead of jumping into the annotation editor.
        if purpose == .screenshot {
            layoutQuickBar()
            quickBar.isHidden = false
        }
        repaintSelection()
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if privacyReview != nil {
            if event.keyCode == 53 { finishPrivacy(.cancel) }
            return
        }
        if extractingText {
            if event.keyCode == 53 { onCancel?() }
            return
        }
        // The inline field owns Return/Esc while the user is typing.
        guard !isEditingText else { return super.keyDown(with: event) }
        // A drawing drag only commits the draft on mouse-up; acting on Return,
        // Esc, L or ⌘Z now would copy/cancel/undo against an incomplete state.
        guard !isAnnotating else { return }
        if let delta = ScreenshotKey.nudge(forKeyCode: event.keyCode, modifiers: event.modifierFlags) {
            guard dragMode == nil, quickBarModel.activeTool == nil,
                hasUsableSelection
            else { return }
            let moved = CaptureSelectionGeometry.move(selection, by: delta, in: bounds)
            guard moved != selection else { return }
            moveAnnotations(from: selection, to: moved)
            selection = moved
            if !quickBar.isHidden { layoutQuickBar() }
            repaintSelection()
            return
        }
        switch CaptureOverlayKey.action(
            forKeyCode: event.keyCode,
            characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags
        ) {
        case .cancel:
            onCancel?()
        case .confirm:
            guard hasUsableSelection else { return }
            if purpose == .scrollCapture {
                startScrollingIfReady()
                return
            }
            // Return copies straight away, matching the label; the editor only
            // opens from the bar's explicit edit button (or a double click).
            copyWithAnnotations()
        case .scrollCapture:
            startScrollingIfReady()
        case nil:
            super.keyDown(with: event)
        }
    }

    // MARK: - Quick bar

    private func showPrivacy() {
        guard !extractingText, privacyReview == nil, dragMode == nil, hasUsableSelection, purpose == .screenshot
        else { return }
        let source = privacySource?(selection) ?? selectionSourceImage().map(FrozenRegion.ready)
        let review = PrivacyReview(
            source: source, selection: selection, size: annotationSize(for: selection),
            objects: annotations, mode: privacyMode, preset: quickBarModel.style.color
        ) { [weak self] decision in self?.finishPrivacy(decision) }
        quickBar.isHidden = true
        if let window {
            levelBeforeTextEditing = window.level
            window.level = .statusBar
        }
        privacyReview = review.install(in: self)
    }

    func finishPrivacy(_ decision: PrivacyReview.Decision) {
        guard let review = privacyReview else { return }
        privacyReview = nil
        review.removeFromSuperview()
        restoreWindowLevelAfterTextEditing()
        window?.makeFirstResponder(self)
        switch decision {
        case .cancel: break
        case .manual(let color):
            quickBarModel.redactionColor = color
            quickBarModel.select(.redact)
        case .apply(let masks):
            if !masks.isEmpty {
                annotations.append(contentsOf: masks)
                redoAnnotations.removeAll()
            }
        }
        quickBar.isHidden = extractingText
        syncUndoState()
        repaintSelection()
    }

    private func startScrollingIfReady() {
        // Scrolling takes new frames and cannot carry the overlay’s redactions forward.
        guard annotations.isEmpty, dragMode == nil, !isEditingText, !extractingText,
            hasUsableSelection
        else { return }
        onScrollCapture?(selection)
    }

    private func layoutQuickBar() {
        let safe = controlBounds
        quickBar.dragBounds = safe
        // Once dragged, the bar stays where the user put it so it cannot cover
        // the selection handle being adjusted.
        guard !quickBar.isUserPositioned else {
            syncUndoState()
            return
        }
        let size = quickBar.fittingSize
        var frame = CaptureQuickBarPlacement.frame(
            barSize: size, selection: selection, bounds: safe)
        let label = infoLabelFrame
        if frame.intersects(label), label.maxY + 4 + size.height <= safe.maxY - 4 {
            frame.origin.y = label.maxY + 4
        }
        quickBar.frame = frame
        syncUndoState()
    }

    private func syncUndoState() {
        quickBarModel.canUndo = !annotations.isEmpty
        quickBarModel.canRedo = !redoAnnotations.isEmpty
        quickBar.refresh()
    }

    /// ⌘Z while the overlay is key; the inline text field keeps its own undo.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard privacyReview == nil, !isEditingText, ScreenshotKey.commandKey(event) == "z" else {
            return super.performKeyEquivalent(with: event)
        }
        // Swallow ⌘Z/⇧⌘Z while the draft is still being drawn.
        guard !extractingText, !isAnnotating else { return true }
        if event.modifierFlags.contains(.shift) {
            redoAnnotation()
        } else {
            undoAnnotation()
        }
        return true
    }

    private func undoAnnotation() {
        commitTextEditing()
        Self.transferLast(from: &annotations, to: &redoAnnotations)
        syncUndoState()
        repaintSelection()
    }

    private func redoAnnotation() {
        commitTextEditing()
        Self.transferLast(from: &redoAnnotations, to: &annotations)
        syncUndoState()
        repaintSelection()
    }

    private static func transferLast(from source: inout [any AnnotationObject], to target: inout [any AnnotationObject])
    {
        guard let last = source.popLast() else { return }
        target.append(last)
        guard let batch = (last as? PixelateObject)?.batch else { return }
        while (source.last as? PixelateObject)?.batch == batch {
            target.append(source.removeLast())
        }
    }

    private func copyWithAnnotations() {
        guard hasUsableSelection else { return }
        onQuickCopy?(selection, annotations)
    }

    private func openEditor() {
        guard hasUsableSelection else { return }
        onEdit?(selection, annotations)
    }

    /// View point -> pixel coordinates of the captured image.
    private func pixelPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: (point.x - selection.minX) * scale,
            y: (point.y - selection.minY) * scale
        )
    }

    /// Annotations are stored relative to the selection origin, so when that
    /// origin moves they must shift the other way to keep covering the same
    /// screen content (e.g. a mosaic over sensitive text).
    private func moveAnnotations(from oldSelection: CGRect, to newSelection: CGRect) {
        // A click or a drag clamped at the display edge leaves the redo coordinates valid.
        guard oldSelection != newSelection else { return }
        redoAnnotations.removeAll()
        let delta = CGSize(
            width: (oldSelection.minX - newSelection.minX) * scale,
            height: (oldSelection.minY - newSelection.minY) * scale
        )
        guard delta != .zero else { return }
        for annotation in annotations {
            annotation.move(by: delta)
        }
    }

    /// Shows an editable field at the clicked spot in the final style, so the
    /// text is typed directly on the image. A modal alert at this window level
    /// sat under the screen-saver overlay and ignored mouse clicks.
    func beginTextEditing(at point: CGPoint) {
        commitTextEditing()
        guard hasUsableSelection else { return }
        // .statusBar (25) is below the IME candidate window (~101) but still
        // above the Dock (20) and menu bar (24), so the overlay keeps covering them.
        if let window, levelBeforeTextEditing == nil {
            levelBeforeTextEditing = window.level
            window.level = .statusBar
        }

        let field = AnnotationInlineText.makeField(
            at: point,
            within: selection,
            pointSize: 28,
            displayScale: 1 / scale,
            textColor: quickBarModel.style.inlineTextColor,
            onCommit: { [weak self] in self?.commitTextEditing() },
            onCancel: { [weak self] in self?.cancelTextEditing() }
        )
        addSubview(field)

        inlineText.begin(field: field, origin: field.frame.origin)
        window?.makeKey()
        window?.makeFirstResponder(field)
    }

    /// Commits the inline text as an annotation; empty input is discarded.
    func commitTextEditing() {
        guard let finished = inlineText.finish(in: self) else { return }
        restoreWindowLevelAfterTextEditing()

        let text = finished.text
        guard !text.isEmpty, hasUsableSelection else { return }
        guard
            let object = AnnotationInlineText.makeTextObject(
                text: text,
                fieldWidth: finished.width,
                pointSize: 28,
                pixelsPerPoint: scale,
                origin: pixelPoint(finished.origin),
                style: quickBarModel.style
            )
        else { return }
        annotations.append(object)
        redoAnnotations.removeAll()
        syncUndoState()
        repaintSelection()
    }

    /// Drops the inline text, leaving the annotations untouched.
    func cancelTextEditing() {
        guard inlineText.finish(in: self) != nil else { return }
        restoreWindowLevelAfterTextEditing()
    }

    private func restoreWindowLevelAfterTextEditing() {
        guard let window, let level = levelBeforeTextEditing else { return }
        window.level = level
        levelBeforeTextEditing = nil
    }

    /// Test seam: types into the inline field, as the field editor would.
    func setTextEditingValue(_ text: String) {
        inlineText.setText(text)
    }
}
