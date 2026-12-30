import AppKit
import CoreGraphics
import ScreenCaptureKit

/// A window the capture overlay can suggest under the pointer.
/// `frame` is in CG global display space (top-left origin).
struct DetectedWindow: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
    let title: String?
    let appName: String?
    /// The owning process, used to ask its accessibility tree for sub-regions.
    let ownerPID: pid_t?
}

/// Window list used for "click a window to capture it", adapted from
/// snapper's WindowSelectorController (MIT).
enum WindowDetector {
    /// The primary display's height anchors the AppKit <-> CG y flip.
    static var primaryMaxY: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? 0
    }

    /// Normal and floating app windows (layers 0 up to, not including, the
    /// Dock level) of a usable size, excluding our own overlay windows.
    static func isSelectable(layer: Int, size: CGSize, ownerPID: pid_t?, ownPID: pid_t) -> Bool {
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        guard layer >= 0, layer < dockLevel else { return false }
        guard size.width > 50, size.height > 50 else { return false }
        return ownerPID != ownPID
    }

    /// Stable-sorts front to back; windows missing from `zOrder` go last.
    static func sortedFrontToBack<T>(
        _ items: [T],
        id: (T) -> CGWindowID,
        zOrder: [CGWindowID]
    ) -> [T] {
        var rank: [CGWindowID: Int] = [:]
        for (index, windowID) in zOrder.enumerated() where rank[windowID] == nil {
            rank[windowID] = index
        }
        return items.enumerated()
            .sorted { lhs, rhs in
                let lhsRank = rank[id(lhs.element)] ?? Int.max
                let rhsRank = rank[id(rhs.element)] ?? Int.max
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// `windows` must be sorted front to back.
    static func hitTest(_ windows: [DetectedWindow], at point: CGPoint) -> DetectedWindow? {
        windows.first { $0.frame.contains(point) }
    }

    /// CG global (top-left origin) -> AppKit global (bottom-left origin).
    static func cgToAppKit(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryMaxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// AppKit global (bottom-left origin) -> CG global (top-left origin).
    static func appKitToCG(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryMaxY - point.y)
    }

    /// CG global rect -> the overlay view's local flipped space.
    static func localRect(cgRect: CGRect, screenFrame: CGRect) -> CGRect {
        let appKit = cgToAppKit(cgRect)
        return CGRect(
            x: appKit.minX - screenFrame.minX,
            y: screenFrame.maxY - appKit.maxY,
            width: appKit.width,
            height: appKit.height
        )
    }

    /// A hovered window clipped to this overlay, so a window straddling or
    /// hanging off the display never produces an off-screen capture rect.
    static func clippedLocalRect(
        cgRect: CGRect,
        screenFrame: CGRect,
        bounds: CGRect
    ) -> CGRect? {
        let clipped = localRect(cgRect: cgRect, screenFrame: screenFrame)
            .intersection(bounds)
        guard CaptureSelectionGeometry.isSelectable(clipped) else { return nil }
        return clipped
    }

    static func suggestions(_ candidates: [DetectedWindow], zOrder: [CGWindowID]) -> [DetectedWindow] {
        // A window can leave this Space between ScreenCaptureKit discovery and the live z-order query.
        let visible = Set(zOrder)
        return sortedFrontToBack(candidates.filter { visible.contains($0.id) }, id: \.id, zOrder: zOrder)
    }

    static func windows() async -> [DetectedWindow] {
        #if QUICKREPLY_UI_TEST
            if UITestMode.isActive(), ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_EDGE_WINDOWS"] == "1" {
                return suggestions(
                    [
                        DetectedWindow(
                            id: 1, frame: CGRect(x: -96, y: 100, width: 100, height: 120), title: nil, appName: nil,
                            ownerPID: nil),
                        DetectedWindow(
                            id: 3, frame: CGRect(x: -88, y: 240, width: 100, height: 90), title: nil, appName: nil,
                            ownerPID: nil),
                        DetectedWindow(
                            id: 2, frame: CGRect(x: -92, y: 350, width: 100, height: 200), title: nil, appName: nil,
                            ownerPID: nil),
                    ], zOrder: [1, 2])
            }
        #endif
        // SCShareableContent raises the system screen-recording prompt when the
        // grant is missing; UI tests run without TCC, so they skip suggestions.
        guard !UITestMode.isActive() else { return [] }
        guard
            let content = try? await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: true)
        else { return [] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidates = content.windows.compactMap { window -> DetectedWindow? in
            guard
                isSelectable(
                    layer: window.windowLayer,
                    size: window.frame.size,
                    ownerPID: window.owningApplication?.processID,
                    ownPID: ownPID
                )
            else { return nil }
            return DetectedWindow(
                id: window.windowID,
                frame: window.frame,
                title: window.title,
                appName: window.owningApplication?.applicationName,
                ownerPID: window.owningApplication?.processID
            )
        }
        return suggestions(candidates, zOrder: frontToBackWindowIDs())
    }

    /// On-screen window IDs, front to back. SCShareableContent does not
    /// guarantee z-order; CGWindowList does.
    static func frontToBackWindowIDs() -> [CGWindowID] {
        guard
            let info = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]]
        else { return [] }
        return info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    }
}

/// Places the quick annotation bar under the selection, or on the selection
/// itself when the screen has no room below. The bar is draggable, so covering
/// part of the region is recoverable.
enum CaptureQuickBarPlacement {
    static func frame(barSize: CGSize, selection: CGRect, bounds: CGRect) -> CGRect {
        let gap: CGFloat = 8
        let margin: CGFloat = 4
        var x = selection.midX - barSize.width / 2
        x = min(max(x, bounds.minX + margin), max(bounds.minX + margin, bounds.maxX - barSize.width - margin))

        var y = selection.maxY + gap
        if y + barSize.height > bounds.maxY - margin {
            y = selection.maxY - barSize.height - gap
        }
        y = min(max(y, bounds.minY + margin), max(bounds.minY + margin, bounds.maxY - barSize.height - margin))
        return CGRect(x: x, y: y, width: barSize.width, height: barSize.height)
    }

    /// Moves the bar by `delta`, keeping it fully on screen.
    static func moved(frame: CGRect, by delta: CGVector, in bounds: CGRect) -> CGRect {
        let margin: CGFloat = 4
        let maxX = max(bounds.minX + margin, bounds.maxX - frame.width - margin)
        let maxY = max(bounds.minY + margin, bounds.maxY - frame.height - margin)
        let x = min(max(frame.minX + delta.dx, bounds.minX + margin), maxX)
        let y = min(max(frame.minY + delta.dy, bounds.minY + margin), maxY)
        return CGRect(x: x, y: y, width: frame.width, height: frame.height)
    }
}
