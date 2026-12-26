// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import Vision

public struct ScrollCaptureConfig: Sendable {
    public let captureRect: CGRect
    public let displayID: CGDirectDisplayID
    public let maxHeight: Int
    /// Upper bound on merged RGBA pixels. A 6K-wide capture at 30k rows would
    /// otherwise need >700 MB for the body and as much again to composite it.
    public let maxPixelCount: Int
    public let hudWindowID: CGWindowID?

    public init(
        captureRect: CGRect,
        displayID: CGDirectDisplayID,
        maxHeight: Int = 30_000,
        maxPixelCount: Int = ImagePixelBudget.defaultLimit,
        hudWindowID: CGWindowID? = nil
    ) {
        self.captureRect = captureRect
        self.displayID = displayID
        self.maxHeight = maxHeight
        self.maxPixelCount = maxPixelCount
        self.hudWindowID = hudWindowID
    }

    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock", "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.Spotlight",
    ]

    func excludes(windowID: CGWindowID, bundleID: String?) -> Bool {
        if windowID == hudWindowID { return true }
        guard let bundleID else { return false }
        return Self.excludedBundleIDs.contains(bundleID)
    }
}

public struct ScrollCaptureProgress: Sendable {
    public let currentHeight: Int
    public let maxHeight: Int
    public let frameCount: Int
    /// True once the capture stopped because it reached the height/pixel cap.
    public let reachedLimit: Bool
}

/// Why a scrolling capture stopped without an image, so the UI can show the
/// real cause instead of always blaming the page for not scrolling.
public enum ScrollCaptureFailure: Error, Equatable, Sendable {
    case timedOut
    case permissionDenied
    case noDisplay
    case failed(String)
    case noContent
    case scrolledTooFast
    case fixedRegionsChanged
    case alignmentLost

    public init(_ error: Error) {
        switch error {
        case ScreenCaptureError.permissionDenied: self = .permissionDenied
        case ScreenCaptureError.noDisplay: self = .noDisplay
        case ScreenCaptureError.failed(let reason): self = .failed(reason)
        default: self = .failed(error.localizedDescription)
        }
    }

    public var message: String {
        switch self {
        case .timedOut: return "系统截图长时间没有响应，请重试。"
        case .permissionDenied: return "未获得“屏幕录制”权限，请在系统设置中允许后重启应用。"
        case .noDisplay: return "没有找到可截图的显示器。"
        case .failed(let reason): return "系统截图失败：\(reason)"
        case .noContent: return "未能拼接出有效长图，请确认截取区域内的页面可以滚动后重试。"
        case .scrolledTooFast:
            return "检测到页面滚动过快，部分屏幕未被捕获；已保留此前内容，请放慢滚动速度重试。"
        case .alignmentLost:
            return "最后的滚动内容未能对齐，已保留成功拼接的部分。请放慢滚动速度重试。"
        case .fixedRegionsChanged:
            return "页面固定区域在截取过程中发生变化，结果可能不完整，请重试。"
        }
    }
}

/// Counts consecutive capture errors so a broken ScreenCaptureKit stream
/// stops the loop instead of spinning forever with no user feedback.
struct CaptureFailureCounter {
    static let limit = 10
    private(set) var count = 0

    mutating func recordSuccess() {
        count = 0
    }

    /// Returns true once the caller should abort the scrolling capture.
    mutating func recordFailure() -> Bool {
        count += 1
        guard count >= Self.limit else { return false }
        count = 0
        return true
    }
}

/// Counts consecutive frames that could not be aligned.
struct AlignmentFailureCounter {
    static let limit = 3
    private(set) var count = 0

    mutating func recordSuccess() {
        count = 0
    }

    /// Returns true once the caller should rebase onto the newest frame.
    mutating func recordFailure() -> Bool {
        count += 1
        guard count >= Self.limit else { return false }
        count = 0
        return true
    }
}

/// ScreenCaptureKit objects are expensive to build and reused across frames.
/// They live outside the controller so a capture task that outlives a timeout
/// (the system API cannot be cancelled) does not retain the controller.
private struct CaptureSession {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration
}

private final class CaptureSessionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: CaptureSession?

    func cachedSession() -> CaptureSession? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    func store(_ session: CaptureSession) {
        lock.lock()
        cached = session
        lock.unlock()
    }
}

public final class ScrollCaptureController: @unchecked Sendable {
    private let config: ScrollCaptureConfig
    private let stitcher = ScrollStitcher()
    private let cancellationLock = NSLock()
    private let sessionStore = CaptureSessionStore()
    private var cancelled = false
    private var finishRequested = false
    private var frameCount = 0

    /// A/B frame model. `shotA` is the last frame that was stitched.
    private var shotA: CGImage?
    private var fixedRegions: FixedRegions?
    /// One-shot detection can mistake static content for a sticky band; check
    /// the next few frame pairs before trusting the accepted regions.
    private var fixedRegionChecksRemaining = 0

    private var alignmentFailures = AlignmentFailureCounter()
    private var captureFailures = CaptureFailureCounter()
    /// One blind append per stalled episode; repeating it every three frames
    /// would duplicate a whole screen each time alignment keeps failing.
    private var rebaseSuppressed = false
    /// Written only from the single capture loop; timed-out operations no
    /// longer report into it, so it needs no lock.
    private var lastFailure: ScrollCaptureFailure?

    /// A reverse scroll is a deliberate move, not a stalled baseline: rebasing
    /// would make the next downward scroll append rows already in the result.
    enum AlignmentDecision: Equatable {
        case stitch(Int)
        /// The frame changed but did not scroll (local animation, video, caret).
        case noMovement
        /// The jump skipped past a whole screen; appending would lose content.
        case scrolledTooFast
        case stalled
        case reversedScroll
    }

    enum RebaseOutcome {
        case waiting
        case appended
        case limitReached
    }

    static func alignmentDecision(
        offset: Int?, frameHeight: Int, header: Int = 0, footer: Int = 0
    ) -> AlignmentDecision {
        guard let offset else { return .stalled }
        guard offset >= 0 else { return .reversedScroll }
        // A changed frame with no scroll is local animation, not a stalled
        // baseline; rebasing would append a duplicate screen.
        guard offset > 0 else { return .noMovement }
        // A sticky header shrinks the scrolling area, so its height must be
        // subtracted too; otherwise a jump crops rows out of the header.
        let scrollingHeight = frameHeight - header - footer
        guard scrollingHeight > 0 else { return .stalled }
        guard offset < scrollingHeight else { return .scrolledTooFast }
        return .stitch(offset)
    }

    /// A hung ScreenCaptureKit call must not keep `stop()` waiting forever;
    /// the loop re-checks cancellation after this bounded wait.
    var frameCaptureTimeout: TimeInterval = 3
    /// Test seam; production captures through ScreenCaptureKit.
    var captureFrameOverride: (@Sendable () async -> CGImage?)?
    /// Test seam for the system image call inside the production path.
    var captureImageOverride: (@Sendable () async throws -> CGImage)?
    /// Test seam; production measures the offset with Vision.
    var verticalOffsetOverride: (@Sendable (CGImage, CGImage, FixedRegions) -> Int?)?
    /// Test seam; the loop's frame pacing can be skipped instead of slept.
    var sleepBeforeFrame: @Sendable (Duration) async -> Void = { duration in
        try? await Task.sleep(for: duration)
    }
    /// Test seam; fires the per-frame timeout without a real dispatch delay.
    var frameCaptureScheduleTimeout: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = {
        delay, action in
        DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: action)
    }

    public init(config: ScrollCaptureConfig) {
        self.config = config
    }

    /// The task is returned so tests can await the loop's end (and the release
    /// of the controller it holds) instead of polling.
    @discardableResult
    public func start(
        onProgress: @escaping @Sendable (ScrollCaptureProgress) -> Void,
        onComplete: @escaping @Sendable (CGImage?, ScrollCaptureFailure?, Bool) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .utility) { [self] in
            let result = await self.runCaptureLoop(onProgress: onProgress)
            onComplete(result.0, result.1, result.2)
        }
    }

    /// Done keeps one bounded sample after the click. Cancel must not start a new capture.
    func finish() {
        cancellationLock.lock()
        finishRequested = true
        cancellationLock.unlock()
    }

    var isFinishing: Bool {
        cancellationLock.lock()
        defer { cancellationLock.unlock() }
        return finishRequested
    }

    public func stop() {
        cancellationLock.lock()
        cancelled = true
        cancellationLock.unlock()
    }

    /// `stop()` runs on the main actor while the capture loop runs detached,
    /// so the flag needs a lock rather than a plain Bool.
    var isCancelled: Bool {
        cancellationLock.lock()
        defer { cancellationLock.unlock() }
        return cancelled
    }

    // MARK: - Capture Loop

    private func runCaptureLoop(
        onProgress: @escaping @Sendable (ScrollCaptureProgress) -> Void
    ) async -> (CGImage?, ScrollCaptureFailure?, Bool) {
        // Capture initial frame
        guard !isCancelled else { return (nil, nil, false) }
        guard let firstFrame = await captureFrame(), !isCancelled else {
            return (nil, lastFailure, false)
        }
        guard firstFrame.height <= config.maxHeight,
            ImagePixelBudget.allows(width: firstFrame.width, height: firstFrame.height, limit: config.maxPixelCount)
        else { return (nil, .failed("首帧超过高度或像素上限，请缩小截图区域。"), false) }
        stitcher.setInitialFrame(firstFrame)
        shotA = firstFrame
        frameCount = 1
        let heightLimit = Self.heightLimit(
            width: firstFrame.width,
            maxHeight: config.maxHeight,
            maxPixels: config.maxPixelCount
        )

        onProgress(
            ScrollCaptureProgress(
                currentHeight: stitcher.totalHeight,
                maxHeight: heightLimit,
                frameCount: frameCount,
                reachedLimit: false
            ))

        var reachedLimit = false
        /// Set when the capture stops with a merged image that cannot be
        /// trusted as complete; the UI warns the user instead of saving a
        /// silently missing part.
        var incompleteFailure: ScrollCaptureFailure?
        var unresolvedTail = false

        /// Returns false when appending the rebased frame would exceed the
        /// pixel budget, so the loop must stop instead of silently dropping it.
        func handleStall(_ frame: CGImage, regions: FixedRegions) -> Bool {
            switch rebaseIfStalled(to: frame, regions: regions, heightLimit: heightLimit) {
            case .waiting:
                unresolvedTail = true
                return true
            case .appended:
                frameCount += 1
                onProgress(
                    ScrollCaptureProgress(
                        currentHeight: stitcher.totalHeight,
                        maxHeight: heightLimit,
                        frameCount: frameCount,
                        reachedLimit: false
                    ))
                return true
            case .limitReached:
                return false
            }
        }

        var finalFrame = false
        captureLoop: while !isCancelled && !finalFrame {
            if stitcher.totalHeight >= heightLimit {
                reachedLimit = true
                break
            }

            if !isFinishing { await sleepBeforeFrame(.milliseconds(150)) }
            guard !isCancelled else { break }
            finalFrame = isFinishing

            guard let shotB = await captureFrame() else {
                // A persistent capture failure would otherwise loop silently.
                if finalFrame || captureFailures.recordFailure() {
                    incompleteFailure = lastFailure ?? .failed("连续截图失败")
                    break captureLoop
                }
                continue
            }
            guard !isCancelled else { break }
            captureFailures.recordSuccess()
            // A fresh frame can prove that alignment recovered or the page returned to the baseline.
            unresolvedTail = false

            // Skip if identical (user not scrolling). A deliberate pause is
            // not an alignment failure, so it must not push the next stray
            // frame into a blind rebase.
            if let shotA, Self.framesLookIdentical(shotA, shotB) {
                alignmentFailures.recordSuccess()
                continue
            }

            let regions = fixedRegions ?? FixedRegions.detect(frame1: shotA!, frame2: shotB)
            let detectedOffset: Int?
            if let verticalOffsetOverride {
                detectedOffset = verticalOffsetOverride(shotA!, shotB, regions)
            } else {
                detectedOffset = Self.verticalOffset(from: shotA!, to: shotB, ignoring: regions)
            }
            let offset: Int
            switch Self.alignmentDecision(
                offset: detectedOffset,
                frameHeight: shotB.height,
                header: regions.header,
                footer: regions.footer
            ) {
            case .stitch(let detected):
                offset = detected
            case .noMovement:
                // The page did not scroll; keep the baseline and let the next
                // frame prove real scrolling before any rebase can happen.
                alignmentFailures.recordSuccess()
                continue
            case .scrolledTooFast:
                // Blind appending would silently drop the skipped screens;
                // stop and hand back the partial image plus a warning.
                incompleteFailure = .scrolledTooFast
                break captureLoop
            case .stalled:
                guard handleStall(shotB, regions: regions) else {
                    reachedLimit = true
                    break captureLoop
                }
                continue
            case .reversedScroll:
                // Keep the last stitched frame as the baseline. Adopting the
                // reverse frame would make the next downward scroll append
                // rows already present in the merged image.
                alignmentFailures.recordSuccess()
                continue
            }

            // Only forward motion distinguishes sticky bands from stationary content.
            if fixedRegions != nil, fixedRegionChecksRemaining > 0, let shotA {
                let rechecked = FixedRegions.detect(frame1: shotA, frame2: shotB)
                fixedRegionChecksRemaining -= 1
                guard rechecked == fixedRegions else {
                    // Once the stitcher trims a band, a changed band cannot be
                    // repaired; stop rather than deliver a silently broken image.
                    incompleteFailure = .fixedRegionsChanged
                    break captureLoop
                }
            }

            if fixedRegions == nil {
                fixedRegions = regions
                fixedRegionChecksRemaining = 2
                stitcher.setFixedHeights(header: regions.header, footer: regions.footer)
            }

            // Stop before a full frame would push the merged image past the
            // pixel budget; a partial crop would silently drop content.
            guard
                Self.appendedHeightFits(
                    current: stitcher.totalHeight, offset: offset, limit: heightLimit)
            else {
                reachedLimit = true
                break
            }

            if case .stitched = stitcher.stitch(newFrame: shotB, detectedOffset: offset) {
                alignmentFailures.recordSuccess()
                rebaseSuppressed = false
                shotA = shotB
                frameCount += 1
                onProgress(
                    ScrollCaptureProgress(
                        currentHeight: stitcher.totalHeight,
                        maxHeight: heightLimit,
                        frameCount: frameCount,
                        reachedLimit: false
                    ))
            } else {
                guard handleStall(shotB, regions: regions) else {
                    reachedLimit = true
                    break captureLoop
                }
            }
        }

        if reachedLimit {
            // The final progress tells the HUD why the image may be cut off.
            onProgress(
                ScrollCaptureProgress(
                    currentHeight: stitcher.totalHeight,
                    maxHeight: heightLimit,
                    frameCount: frameCount,
                    reachedLimit: true
                ))
        }

        // Cancellation drops all strips instead of allocating a full-size output bitmap.
        guard !isCancelled else { return (nil, nil, false) }
        let merged = stitcher.mergedImage
        let failure =
            incompleteFailure
            ?? (merged == nil ? (lastFailure ?? .noContent) : nil)
            ?? (unresolvedTail && !reachedLimit ? .alignmentLost : nil)
        return (merged, failure, reachedLimit)
    }

    /// Fast scrolling can leave `shotA` hundreds of rows behind, so Vision
    /// and the stitcher both keep failing against a stale baseline. After a
    /// few misses, adopt the newest frame and append its whole scrolling area.
    /// The overlap is unknown, so the result may show a seam, but skipping the
    /// frame instead would silently drop content the user already captured.
    /// A blind append duplicates the overlap, so at most one is allowed until
    /// a real alignment succeeds; otherwise continuous fast scrolling appends
    /// (and duplicates) a whole screen every few frames.
    private func rebaseIfStalled(
        to frame: CGImage,
        regions: FixedRegions,
        heightLimit: Int
    ) -> RebaseOutcome {
        guard !rebaseSuppressed else { return .waiting }
        guard alignmentFailures.recordFailure() else { return .waiting }

        // Keep the detected header/footer: the stitcher accepted its footer once
        // and detection must ignore the same rows, or stitched offsets drift.
        if fixedRegions == nil {
            fixedRegions = regions
            fixedRegionChecksRemaining = 2
            stitcher.setFixedHeights(header: regions.header, footer: regions.footer)
        }
        guard let area = regions.scrollingArea(in: frame) else {
            shotA = frame
            return .waiting
        }
        guard
            Self.appendedHeightFits(
                current: stitcher.totalHeight, offset: Int(area.height), limit: heightLimit)
        else { return .limitReached }

        guard case .stitched = stitcher.appendFrame(frame, scrollingArea: area) else {
            shotA = frame
            return .waiting
        }
        shotA = frame
        rebaseSuppressed = true
        return .appended
    }

    /// Rows the stitched image may reach without exceeding the pixel budget.
    static func heightLimit(width: Int, maxHeight: Int, maxPixels: Int) -> Int {
        guard width > 0 else { return maxHeight }
        return max(1, min(maxHeight, maxPixels / width))
    }

    /// The whole frame is appended or skipped; a partial stitch would leave a
    /// gap. Subtracting avoids `current + offset` overflowing.
    static func appendedHeightFits(current: Int, offset: Int, limit: Int) -> Bool {
        guard current >= 0, offset > 0, limit >= current else { return false }
        return offset <= limit - current
    }

    /// The unchanged-frame check used to copy and compare both full buffers on
    /// every 150 ms tick. A scroll moves nearly every row, so comparing a
    /// spread of rows is enough to tell "still" from "scrolling"; a one-row
    /// crop carries its own provider, so each sampled row is materialized
    /// without copying the rest of the frame. shortcut: a change confined to
    /// unsampled rows reads as unchanged, only possible for tiny movements no
    /// scroll capture relies on.
    static func framesLookIdentical(_ earlier: CGImage, _ later: CGImage) -> Bool {
        guard earlier.width == later.width, earlier.height == later.height,
            earlier.height > 0
        else { return false }
        let sampleCount = min(earlier.height, 16)
        for sample in 0..<sampleCount {
            let row =
                sampleCount == 1
                ? 0 : sample * (earlier.height - 1) / (sampleCount - 1)
            guard let rowA = sampledRow(earlier, row: row),
                let rowB = sampledRow(later, row: row),
                CFDataGetLength(rowA) == CFDataGetLength(rowB),
                let bytesA = CFDataGetBytePtr(rowA),
                let bytesB = CFDataGetBytePtr(rowB)
            else { return false }
            if memcmp(bytesA, bytesB, CFDataGetLength(rowA)) != 0 {
                return false
            }
        }
        return true
    }

    /// Reading a cropped image's provider materializes only that row; reading
    /// the full image's provider would copy the whole frame.
    private static func sampledRow(_ image: CGImage, row: Int) -> CFData? {
        guard
            let cropped = image.cropping(
                to: CGRect(x: 0, y: row, width: image.width, height: 1)
            )
        else { return nil }
        return cropped.dataProvider?.data
    }

    /// Never fall back to another display: stitching frames from the wrong
    /// screen would produce a long image of content the user never selected.
    static func displayID(
        _ requested: CGDirectDisplayID,
        from available: [CGDirectDisplayID]
    ) -> CGDirectDisplayID? {
        available.contains(requested) ? requested : nil
    }

    // MARK: - Frame Capture

    private func captureFrame() async -> CGImage? {
        // The operation closure runs in a task the timeout cannot kill, so it
        // only captures values and the session store, never `self`.
        let config = config
        let store = sessionStore
        let imageOverride = captureImageOverride
        let frameOverride = captureFrameOverride
        do {
            let frame = try await ScreenshotCoordinator.captureWithTimeout(
                frameCaptureTimeout, scheduleTimeout: frameCaptureScheduleTimeout
            ) {
                if let frameOverride {
                    guard let image = await frameOverride() else { throw ScreenshotError.timedOut }
                    return image
                }
                if let imageOverride { return try await imageOverride() }
                return try await Self.captureImage(config: config, store: store)
            }
            lastFailure = nil
            return frame
        } catch let failure as ScrollCaptureFailure {
            lastFailure = failure
            return nil
        } catch {
            // Keep a specific system cause only within the same run of failed frames.
            if lastFailure == nil { lastFailure = .timedOut }
            return nil
        }
    }

    private static func captureImage(
        config: ScrollCaptureConfig,
        store: CaptureSessionStore
    ) async throws -> CGImage {
        let session = try await captureSession(for: config, store: store)
        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: session.filter,
                configuration: session.configuration
            )
        } catch {
            throw ScrollCaptureFailure(ScreenCaptureService.classify(error))
        }
    }

    private static func captureSession(
        for config: ScrollCaptureConfig,
        store: CaptureSessionStore
    ) async throws -> CaptureSession {
        if let cached = store.cachedSession() { return cached }

        let session: CaptureSession
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true
            )
            guard
                let selectedID = displayID(
                    config.displayID, from: content.displays.map(\.displayID)),
                let display = content.displays.first(where: { $0.displayID == selectedID })
            else { throw ScrollCaptureFailure.noDisplay }

            let excludedWindows = content.windows.filter {
                config.excludes(windowID: $0.windowID, bundleID: $0.owningApplication?.bundleIdentifier)
            }

            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
            session = CaptureSession(
                filter: filter,
                configuration: ScreenCaptureService.configuration(
                    rect: config.captureRect, filter: filter))
        } catch let failure as ScrollCaptureFailure {
            throw failure
        } catch {
            throw ScrollCaptureFailure(ScreenCaptureService.classify(error))
        }
        store.store(session)
        return session
    }

    // MARK: - Vision Offset Detection

    /// Rows that stay put while the page scrolls.
    struct FixedRegions: Equatable {
        var header = 0
        var footer = 0

        static func detect(frame1: CGImage, frame2: CGImage) -> FixedRegions {
            FixedRegions(
                header: HeaderDetector.detectHeaderHeight(frame1: frame1, frame2: frame2),
                footer: HeaderDetector.detectFooterHeight(frame1: frame1, frame2: frame2)
            )
        }

        func scrollingArea(in frame: CGImage) -> CGRect? {
            // CGRect.height is non-negative even when constructed with a
            // negative size, so validate the raw difference instead.
            let height = frame.height - header - footer
            guard height > 0 else { return nil }
            return CGRect(x: 0, y: header, width: frame.width, height: height)
        }
    }

    /// How many pixel rows `later` is scrolled down relative to `earlier`
    /// (negative when scrolled up), measured only inside the scrolling area.
    static func verticalOffset(from earlier: CGImage, to later: CGImage, ignoring fixed: FixedRegions) -> Int? {
        guard let area = fixed.scrollingArea(in: earlier),
            let a = earlier.cropping(to: area),
            let b = later.cropping(to: area)
        else { return nil }

        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: a)
        do {
            try VNImageRequestHandler(cgImage: b, options: [:]).perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first as? VNImageTranslationAlignmentObservation else {
            return nil
        }
        return Int(observation.alignmentTransform.ty.rounded())
    }
}
