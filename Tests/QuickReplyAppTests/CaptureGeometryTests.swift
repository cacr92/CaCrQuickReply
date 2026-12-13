import CoreGraphics
import Testing

@testable import QuickReply

/// Selection geometry is the contract between the overlay and the capture
/// engine; these tests pin every branch of the pure functions.
struct CaptureGeometryTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let minSize = CGSize(width: 8, height: 8)

    // MARK: - Drag rect

    @Test func rectNormalizesReverseDrag() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 200, y: 300),
            to: CGPoint(x: 100, y: 100),
            in: bounds,
            minSize: minSize
        )
        #expect(rect == CGRect(x: 100, y: 100, width: 100, height: 200))
    }

    @Test func rectClampsToBounds() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: -50, y: -50),
            to: CGPoint(x: 2000, y: 2000),
            in: bounds,
            minSize: minSize
        )
        #expect(rect == bounds)
    }

    @Test func rectEnforcesMinimumSize() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 100, y: 100),
            in: bounds,
            minSize: minSize
        )
        #expect(rect.width == 8)
        #expect(rect.height == 8)
    }

    @Test func rectGrowsMinimumSizeTowardDragDirection() {
        let forward = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 102, y: 102),
            in: bounds,
            minSize: minSize
        )
        #expect(forward.origin == CGPoint(x: 100, y: 100))

        let backward = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 98, y: 98),
            in: bounds,
            minSize: minSize
        )
        #expect(backward.maxX == 100)
        #expect(backward.maxY == 100)
    }

    // MARK: - Aspect-ratio drag

    @Test func aspectRatioRectKeepsAnchorCorner() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 300, y: 200),
            in: bounds,
            minSize: minSize,
            aspectRatio: 1
        )
        #expect(rect == CGRect(x: 100, y: 100, width: 200, height: 200))
    }

    @Test func aspectRatioRectHandlesReverseDrag() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 300, y: 300),
            to: CGPoint(x: 100, y: 100),
            in: bounds,
            minSize: minSize,
            aspectRatio: 1
        )
        #expect(rect == CGRect(x: 100, y: 100, width: 200, height: 200))
    }

    @Test func aspectRatioRectHonorsWideRatio() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 300, y: 200),
            in: bounds,
            minSize: minSize,
            aspectRatio: 2
        )
        #expect(rect.width == 2 * rect.height)
        #expect(rect.origin == CGPoint(x: 100, y: 100))
    }

    @Test func centeredAspectRatioUsesPointerAsHalfExtent() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 500, y: 400),
            to: CGPoint(x: 600, y: 450),
            in: bounds,
            minSize: minSize,
            aspectRatio: 2,
            centered: true
        )
        #expect(rect == CGRect(x: 400, y: 350, width: 200, height: 100))
    }

    @Test func invalidAspectRatioFallsBackToFreeDrag() {
        let rect = CaptureSelectionGeometry.rect(
            from: CGPoint(x: 100, y: 100),
            to: CGPoint(x: 300, y: 200),
            in: bounds,
            minSize: minSize,
            aspectRatio: 0
        )
        #expect(rect == CGRect(x: 100, y: 100, width: 200, height: 100))
    }

    @Test func selectionAspectRatioPrefersSquareLock() {
        #expect(CaptureSelectionGeometry.selectionAspectRatio(presetRatio: nil, squareLock: false) == nil)
        #expect(CaptureSelectionGeometry.selectionAspectRatio(presetRatio: 2, squareLock: false) == 2)
        #expect(CaptureSelectionGeometry.selectionAspectRatio(presetRatio: 2, squareLock: true) == 1)
        #expect(CaptureSelectionGeometry.selectionAspectRatio(presetRatio: nil, squareLock: true) == 1)
    }

    // MARK: - Move

    @Test func moveTranslatesAndKeepsSize() {
        let moved = CaptureSelectionGeometry.move(
            CGRect(x: 100, y: 100, width: 200, height: 100),
            by: CGVector(dx: 50, dy: 30),
            in: bounds
        )
        #expect(moved == CGRect(x: 150, y: 130, width: 200, height: 100))
    }

    @Test func moveClampsToBounds() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 100)
        let topLeft = CaptureSelectionGeometry.move(
            selection, by: CGVector(dx: -500, dy: -500), in: bounds)
        #expect(topLeft.origin == .zero)

        let bottomRight = CaptureSelectionGeometry.move(
            selection, by: CGVector(dx: 2000, dy: 2000), in: bounds)
        #expect(bottomRight == CGRect(x: 800, y: 700, width: 200, height: 100))
    }

    // MARK: - Resize

    @Test func resizeRightAndLeftMoveHorizontalEdges() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 100)
        let right = CaptureSelectionGeometry.resize(
            selection, handle: .right, to: CGPoint(x: 400, y: 150),
            in: bounds, minSize: minSize)
        #expect(right == CGRect(x: 100, y: 100, width: 300, height: 100))

        let left = CaptureSelectionGeometry.resize(
            selection, handle: .left, to: CGPoint(x: 50, y: 150),
            in: bounds, minSize: minSize)
        #expect(left == CGRect(x: 50, y: 100, width: 250, height: 100))
    }

    @Test func resizeTopAndBottomMoveVerticalEdges() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 100)
        // The vendor names use a y-up convention: `.top` moves maxY, `.bottom` minY.
        let top = CaptureSelectionGeometry.resize(
            selection, handle: .top, to: CGPoint(x: 200, y: 300),
            in: bounds, minSize: minSize)
        #expect(top == CGRect(x: 100, y: 100, width: 200, height: 200))

        let bottom = CaptureSelectionGeometry.resize(
            selection, handle: .bottom, to: CGPoint(x: 200, y: 50),
            in: bounds, minSize: minSize)
        #expect(bottom == CGRect(x: 100, y: 50, width: 200, height: 150))
    }

    @Test func resizeCornersMoveBothEdges() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 100)
        let topLeft = CaptureSelectionGeometry.resize(
            selection, handle: .topLeft, to: CGPoint(x: 80, y: 250),
            in: bounds, minSize: minSize)
        #expect(topLeft == CGRect(x: 80, y: 100, width: 220, height: 150))

        let topRight = CaptureSelectionGeometry.resize(
            selection, handle: .topRight, to: CGPoint(x: 350, y: 250),
            in: bounds, minSize: minSize)
        #expect(topRight == CGRect(x: 100, y: 100, width: 250, height: 150))

        let bottomRight = CaptureSelectionGeometry.resize(
            selection, handle: .bottomRight, to: CGPoint(x: 350, y: 50),
            in: bounds, minSize: minSize)
        #expect(bottomRight == CGRect(x: 100, y: 50, width: 250, height: 150))

        let bottomLeft = CaptureSelectionGeometry.resize(
            selection, handle: .bottomLeft, to: CGPoint(x: 80, y: 50),
            in: bounds, minSize: minSize)
        #expect(bottomLeft == CGRect(x: 80, y: 50, width: 220, height: 150))
    }

    @Test func resizeEnforcesMinimumSize() {
        let resized = CaptureSelectionGeometry.resize(
            CGRect(x: 100, y: 100, width: 200, height: 100),
            handle: .right, to: CGPoint(x: 90, y: 150),
            in: bounds, minSize: minSize)
        #expect(resized.width == 8)
    }

    @Test func resizeClampsToBounds() {
        let resized = CaptureSelectionGeometry.resize(
            CGRect(x: 100, y: 100, width: 200, height: 100),
            handle: .right, to: CGPoint(x: 2000, y: 150),
            in: bounds, minSize: minSize)
        #expect(resized.maxX == bounds.maxX)
    }

    @Test func aspectRatioResizeKeepsRatio() {
        let resized = CaptureSelectionGeometry.resize(
            CGRect(x: 100, y: 100, width: 200, height: 100),
            handle: .right, to: CGPoint(x: 500, y: 150),
            in: bounds, minSize: minSize, aspectRatio: 2)
        #expect(abs(resized.width / resized.height - 2) < 0.001)
    }

    // MARK: - Hit testing

    @Test func hitTargetInsideIsMove() {
        let target = CaptureSelectionGeometry.hitTarget(
            at: CGPoint(x: 200, y: 150),
            selectionRect: CGRect(x: 100, y: 100, width: 200, height: 100),
            hitSlop: 6
        )
        #expect(target == .move)
    }

    @Test func hitTargetCornersAndEdges() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 100)
        let cases: [(CGPoint, CaptureSelectionHitTarget)] = [
            (CGPoint(x: 100, y: 200), .resize(.topLeft)),
            (CGPoint(x: 300, y: 200), .resize(.topRight)),
            (CGPoint(x: 300, y: 100), .resize(.bottomRight)),
            (CGPoint(x: 100, y: 100), .resize(.bottomLeft)),
            (CGPoint(x: 200, y: 100), .resize(.bottom)),
            (CGPoint(x: 200, y: 200), .resize(.top)),
            (CGPoint(x: 100, y: 150), .resize(.left)),
            (CGPoint(x: 300, y: 150), .resize(.right)),
        ]
        for (point, expected) in cases {
            #expect(
                CaptureSelectionGeometry.hitTarget(
                    at: point, selectionRect: selection, hitSlop: 6) == expected,
                "unexpected target at \(point)")
        }
    }

    @Test func hitTargetAcceptsPointsJustOutsideTheBorder() {
        let target = CaptureSelectionGeometry.hitTarget(
            at: CGPoint(x: 303, y: 150),
            selectionRect: CGRect(x: 100, y: 100, width: 200, height: 100),
            hitSlop: 6
        )
        #expect(target == .resize(.right))
    }

    @Test func hitTargetOutsideIsNil() {
        let target = CaptureSelectionGeometry.hitTarget(
            at: CGPoint(x: 500, y: 500),
            selectionRect: CGRect(x: 100, y: 100, width: 200, height: 100),
            hitSlop: 6
        )
        #expect(target == nil)
    }

    @Test func smallSelectionStillHasAMovableCenter() {
        // 8–12pt selections sit entirely inside the default 6pt inner slop.
        for side in [8.0, 10.0, 12.0] {
            let selection = CGRect(x: 100, y: 100, width: side, height: side)
            #expect(
                CaptureSelectionGeometry.hitTarget(
                    at: CGPoint(x: 100 + side / 2, y: 100 + side / 2),
                    selectionRect: selection, hitSlop: 6) == .move,
                "\(side)pt selection must keep a movable center")
            #expect(
                CaptureSelectionGeometry.hitTarget(
                    at: CGPoint(x: 100 + side / 2, y: 100),
                    selectionRect: selection, hitSlop: 6) == .resize(.bottom))
        }
    }

    @Test func hitTargetUsesAsymmetricInnerAndOuterSlop() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 100)

        // 3pt inside the right edge: beyond the thin inner slop, so it starts
        // an annotation (move) instead of resizing.
        #expect(
            CaptureSelectionGeometry.hitTarget(
                at: CGPoint(x: 297, y: 150),
                selectionRect: selection,
                innerSlop: 2,
                outerSlop: 10) == .move)

        // 3pt outside the same edge: within the outer slop, so it resizes.
        #expect(
            CaptureSelectionGeometry.hitTarget(
                at: CGPoint(x: 303, y: 150),
                selectionRect: selection,
                innerSlop: 2,
                outerSlop: 10) == .resize(.right))

        // Corners apply the split on both axes.
        #expect(
            CaptureSelectionGeometry.hitTarget(
                at: CGPoint(x: 299, y: 199),
                selectionRect: selection,
                innerSlop: 2,
                outerSlop: 10) == .resize(.topRight))
        #expect(
            CaptureSelectionGeometry.hitTarget(
                at: CGPoint(x: 303, y: 203),
                selectionRect: selection,
                innerSlop: 2,
                outerSlop: 10) == .resize(.topRight))
    }

    // MARK: - Fit and fixed size

    @Test func fitGrowsShorterDimensionAroundCenter() {
        let fitted = CaptureSelectionGeometry.fit(
            CGRect(x: 100, y: 100, width: 200, height: 100),
            aspectRatio: 1,
            in: bounds,
            minSize: minSize
        )
        #expect(fitted == CGRect(x: 100, y: 50, width: 200, height: 200))
    }

    @Test func fitKeepsRatioInsideBounds() {
        let fitted = CaptureSelectionGeometry.fit(
            CGRect(x: 900, y: 700, width: 100, height: 100),
            aspectRatio: 2,
            in: bounds,
            minSize: minSize
        )
        #expect(abs(fitted.width / fitted.height - 2) < 0.001)
        #expect(bounds.contains(fitted))
    }

    @Test func fixedSizeCentersAndClampsIntoBounds() {
        let fixed = CaptureSelectionGeometry.fixedSize(
            CGSize(width: 200, height: 100),
            centeredAt: CGPoint(x: 500, y: 400),
            in: bounds
        )
        #expect(fixed == CGRect(x: 400, y: 350, width: 200, height: 100))

        let oversized = CaptureSelectionGeometry.fixedSize(
            CGSize(width: 2000, height: 2000),
            centeredAt: CGPoint(x: 500, y: 400),
            in: bounds
        )
        #expect(oversized == bounds)
    }

    // MARK: - Repaint region

    @Test func repaintRectUnionsPreviousAndPaddedNext() {
        let previous = CGRect(x: 100, y: 100, width: 50, height: 50)
        let next = CGRect(x: 300, y: 300, width: 40, height: 40)
        let dirty = ScreenshotGeometry.repaintRect(
            previous: previous, next: next, padding: 10, bounds: bounds)
        #expect(dirty == CGRect(x: 100, y: 100, width: 250, height: 250))
    }

    @Test func repaintRectOnEmptyNextClearsPrevious() {
        let previous = CGRect(x: 100, y: 100, width: 50, height: 50)
        let dirty = ScreenshotGeometry.repaintRect(
            previous: previous, next: .zero, padding: 10, bounds: bounds)
        #expect(dirty == previous)
    }

    @Test func repaintRectPadsAndClipsNextToBounds() {
        let next = CGRect(x: -5, y: 760, width: 100, height: 100)
        let dirty = ScreenshotGeometry.repaintRect(
            previous: .zero, next: next, padding: 10, bounds: bounds)
        #expect(dirty == CGRect(x: 0, y: 750, width: 105, height: 50))
    }

    @Test func repaintRectWithNothingToPaintIsEmpty() {
        let dirty = ScreenshotGeometry.repaintRect(
            previous: .zero, next: .zero, padding: 10, bounds: bounds)
        #expect(dirty == .zero)
    }
}
