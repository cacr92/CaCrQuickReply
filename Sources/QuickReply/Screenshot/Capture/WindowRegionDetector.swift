import ApplicationServices
import CoreGraphics

/// The region under the pointer, or why a smaller region is unavailable.
enum WindowRegionResult: Equatable {
    /// `rect` is in CG global display space (top-left origin).
    case region(CGRect)
    /// AX could not resolve this position; another pointer position may work.
    case noElement
    /// AX is disabled, unsupported, or timed out for this app this capture.
    case unavailable
}

/// Resolves the region under the pointer inside a hovered window, so hovering
/// offers the pane, list or control being pointed at instead of always the
/// whole window.
protocol WindowRegionProviding: Sendable {
    func region(at point: CGPoint, in window: DetectedWindow) -> WindowRegionResult
}

/// Decides between the region under the pointer and the whole window, and
/// remembers only confirmed unavailable cases until this overlay closes.
struct WindowRegionLookup {
    /// AX hit testing is a synchronous cross-process round trip; mouse-moved
    /// events arrive far faster than the answer can plausibly change.
    static let minimumQueryDistance: CGFloat = 4

    private var unavailableWindowIDs: Set<CGWindowID> = []
    private var lastQuery: (windowID: CGWindowID, point: CGPoint, rect: CGRect)?

    mutating func region(
        at point: CGPoint,
        in window: DetectedWindow,
        forceWindow: Bool,
        provider: any WindowRegionProviding
    ) -> CGRect {
        if let cached = cachedRegion(at: point, in: window, forceWindow: forceWindow) {
            return cached
        }
        return record(provider.region(at: point, in: window), at: point, in: window)
    }

    /// Answers that need no accessibility round trip: the forced whole window,
    /// a recent answer nearby, or a window already known to be unavailable.
    /// Returns nil when the caller must query the provider.
    func cachedRegion(at point: CGPoint, in window: DetectedWindow, forceWindow: Bool) -> CGRect? {
        guard !forceWindow else { return window.frame }
        if let last = lastQuery, last.windowID == window.id, last.rect.contains(point),
            hypot(point.x - last.point.x, point.y - last.point.y) < Self.minimumQueryDistance
        {
            return last.rect
        }
        guard !unavailableWindowIDs.contains(window.id) else { return window.frame }
        return nil
    }

    /// Stores an answer that arrived asynchronously (the AX round trip runs off
    /// the main thread) and maps it to the region to highlight.
    mutating func record(
        _ result: WindowRegionResult, at point: CGPoint, in window: DetectedWindow
    ) -> CGRect {
        let rect: CGRect
        switch result {
        case .region(let region):
            rect = region
        case .noElement:
            rect = window.frame
        case .unavailable:
            unavailableWindowIDs.insert(window.id)
            rect = window.frame
        }
        lastQuery = (window.id, point, rect)
        return rect
    }
}

/// Accessibility is the system source of UI element frames. Apps without an
/// accessibility tree or grant fall back to the whole window; screenshots still
/// work without the accessibility permission.
struct AccessibilityWindowRegionProvider: WindowRegionProviding {
    /// Tiny elements (glyphs, icons, labels) climb to a container worth capturing.
    static let minimumRegionSize = CGSize(width: 24, height: 24)
    /// Enough for label -> cell -> pane -> window without an unbounded AX walk.
    static let maximumDepth = 6
    /// Healthy apps answer in well under a millisecond; bound each AX round trip.
    static let messagingTimeout: Float = 0.05

    static func failureResult(for error: AXError) -> WindowRegionResult {
        switch error {
        case .notImplemented, .apiDisabled, .cannotComplete:
            return .unavailable
        default:
            return .noElement
        }
    }

    func region(at point: CGPoint, in window: DetectedWindow) -> WindowRegionResult {
        guard !UITestMode.isActive(), AXIsProcessTrusted(), let ownerPID = window.ownerPID else {
            return .unavailable
        }
        let application = AXUIElementCreateApplication(ownerPID)
        AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
        var hit: AXUIElement?
        // App-scoped hit testing ignores our full-screen overlay above the
        // window, which a system-wide hit test would return instead.
        let error = AXUIElementCopyElementAtPosition(
            application, Float(point.x), Float(point.y), &hit)
        guard error == .success, let hit else {
            return Self.failureResult(for: error)
        }
        return .region(Self.suggestedRect(startingAt: hit, windowRect: window.frame))
    }

    /// The deepest element is often a glyph or label; climb until the region is
    /// large enough to be a useful capture, ending at the window itself.
    static func suggestedRect(startingAt element: AXUIElement, windowRect: CGRect) -> CGRect {
        var node: AXUIElement? = element
        for _ in 0..<maximumDepth {
            guard let current = node else { break }
            if let elementRect = frame(of: current),
                let clipped = clippedRegion(elementRect, in: windowRect)
            {
                return clipped
            }
            node = parent(of: current)
        }
        return windowRect
    }

    /// An element region clipped to its window, or nil when it is too small or
    /// lies mostly outside the window (e.g. another window of the same app).
    static func clippedRegion(_ rect: CGRect, in windowRect: CGRect) -> CGRect? {
        let clipped = rect.intersection(windowRect)
        guard !clipped.isNull,
            clipped.width >= minimumRegionSize.width,
            clipped.height >= minimumRegionSize.height,
            clipped.width * clipped.height >= rect.width * rect.height / 2
        else { return nil }
        return clipped
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        guard let position = copyAttribute(element, kAXPositionAttribute),
            let size = copyAttribute(element, kAXSizeAttribute),
            let positionValue = asAXValue(position),
            let sizeValue = asAXValue(size)
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard
            AXValueGetValue(positionValue, .cgPoint, &origin),
            AXValueGetValue(sizeValue, .cgSize, &extent)
        else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    static func parent(of element: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return copyAttribute(element, kAXParentAttribute).flatMap(asAXElement)
    }

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value
    }

    // AX values arrive untyped from the C API; an app may return a different
    // CF type than the attribute promises, so check before reinterpreting.
    static func asAXValue(_ value: CFTypeRef) -> AXValue? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXValue.self)
    }

    static func asAXElement(_ value: CFTypeRef) -> AXUIElement? {
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }
}
