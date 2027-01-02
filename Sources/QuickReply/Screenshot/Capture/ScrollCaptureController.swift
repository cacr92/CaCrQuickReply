// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import Vision

public struct ScrollCaptureConfig: Sendable {
    public let captureRect: CGRect
    /// Point size of the full display `captureRect` is relative to.
    public let displaySize: CGSize?
    public let displayID: CGDirectDisplayID
    public let maxHeight: Int
    /// Upper bound on merged RGBA pixels. A 6K-wide capture at 30k rows would
    /// otherwise need >700 MB for the body and as much again to composite it.
    public let maxPixelCount: Int
    public let hudWindowID: CGWindowID?
    public let regionWindowID: CGWindowID?

    public init(
        captureRect: CGRect,
        displaySize: CGSize? = nil,
        displayID: CGDirectDisplayID,
        maxHeight: Int = 30_000,
        maxPixelCount: Int = ImagePixelBudget.defaultLimit,
        hudWindowID: CGWindowID? = nil,
        regionWindowID: CGWindowID? = nil
    ) {
        self.captureRect = captureRect
        self.displaySize = displaySize
        self.displayID = displayID
        self.maxHeight = maxHeight
        self.maxPixelCount = maxPixelCount
        self.hudWindowID = hudWindowID
        self.regionWindowID = regionWindowID
    }

    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock", "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.Spotlight",
    ]

    func contentForCapture<Content>(
        discover: (Bool) async throws -> Content,
        containsWindow: (Content, CGWindowID) -> Bool
    ) async throws -> Content {
        let required = Set([hudWindowID, regionWindowID].compactMap { $0 })
        return try await ScreenCaptureService.contentForCapture(
            visibleOnly: true, requiredIDs: { required }, discover: discover, containsWindow: containsWindow,
            missing: ScrollCaptureFailure.failed("未能排除长截图控制窗或选区边框，请重试。"))
    }

    func excludes(windowID: CGWindowID, bundleID: String?) -> Bool {
        if windowID == hudWindowID || windowID == regionWindowID { return true }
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
    enum Alignment: Sendable { case aligned, searching, unverified }
    var alignment: Alignment = .aligned
    var lastUnverifiedJoin: Int?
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
        }
    }
}

struct ConsecutiveFailures {
    static let capture = ConsecutiveFailures(limit: 10)
    static let alignment = ConsecutiveFailures(limit: 3)

    let limit: Int
    private(set) var count = 0

    mutating func recordSuccess() {
        count = 0
    }

    mutating func recordFailure() -> Bool {
        count += 1
        guard count >= limit else { return false }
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
    let displaySize: CGSize
}

private final class CaptureSessionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: CaptureSession?
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            cached = nil
        }
    }

    func cachedSession() -> CaptureSession? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    func store(_ session: CaptureSession) throws {
        try lock.withLock {
            guard !cancelled, !Task.isCancelled else { throw CancellationError() }
            cached = session
        }
    }
}

public final class ScrollCaptureController: @unchecked Sendable {
    private let config: ScrollCaptureConfig
    private let stitcher = ScrollStitcher()
    private let cancellationLock = NSLock()
    private let sessionStore = CaptureSessionStore()
    private var finishRequested = false
    private var fixedRegions: ScrollFixedRegions?

    private var alignmentFailures = ConsecutiveFailures.alignment
    private var captureFailures = ConsecutiveFailures.capture
    /// One blind append per stalled episode; repeating it every three frames
    /// would duplicate a whole screen each time alignment keeps failing.
    private var rebaseSuppressed = false
    // A later successful measurement cannot verify an earlier blind append.
    private var joins: [Int] = []
    var unverifiedJoins: [Int] { cancellationLock.withLock { joins } }
    var hasUnverifiedJoin: Bool { !unverifiedJoins.isEmpty }
    /// Written only from the single capture loop; timed-out operations no
    /// longer report into it, so it needs no lock.
    private var lastFailure: ScrollCaptureFailure?

    enum AlignmentDecision: Equatable {
        case stitch(Int)
        /// The frame changed but did not scroll (local animation, video, caret).
        case noMovement
        /// The jump skipped past a whole screen; appending would lose content.
        case scrolledTooFast
        case stalled
        case reversedScroll(Int)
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
        guard offset >= 0 else { return .reversedScroll(offset) }
        // A changed frame with no scroll is local animation, not a stalled
        // baseline; rebasing would append a duplicate screen.
        guard offset > 0 else { return .noMovement }
        let regions = ScrollFixedRegions(header: header, footer: footer)
        guard let rows = regions.scrollingRows(in: frameHeight) else { return .stalled }
        guard offset < rows.count else { return .scrolledTooFast }
        return .stitch(offset)
    }

    /// A hung ScreenCaptureKit call must not keep `stop()` waiting forever;
    /// the loop re-checks cancellation after this bounded wait.
    var frameCaptureTimeout: TimeInterval = 3
    var displayIsValid: @Sendable () async -> Bool = { true }
    /// Test seam; production captures through ScreenCaptureKit.
    var captureFrameOverride: (@Sendable () async -> CGImage?)?
    /// Test seam for the system image call inside the production path.
    var captureImageOverride: (@Sendable () async throws -> CGImage)?
    /// Test seam; production measures the offset with Vision.
    var verticalOffsetOverride: (@Sendable (CGImage, CGImage, ScrollFixedRegions) -> Int?)?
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
        initialFrame: CGImage? = nil,
        onProgress: @escaping @Sendable (ScrollCaptureProgress) -> Void,
        onComplete: @escaping @Sendable (CGImage?, ScrollCaptureFailure?, Bool) -> Void
    ) -> Task<Void, Never> {
        Task.detached(priority: .utility) { [self] in
            let result = await self.runCaptureLoop(initialFrame: initialFrame, onProgress: onProgress)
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
        sessionStore.cancel()
    }

    var isCancelled: Bool { sessionStore.isCancelled }

    // MARK: - Capture Loop

    private func runCaptureLoop(
        initialFrame: CGImage?,
        onProgress: @escaping @Sendable (ScrollCaptureProgress) -> Void
    ) async -> (CGImage?, ScrollCaptureFailure?, Bool) {
        // Capture initial frame
        guard !isCancelled else { return (nil, nil, false) }
        let changed = ScrollCaptureFailure.failed("目标显示器已更改，请重新框选截图区域。")
        guard await displayIsValid(), !isCancelled else { return (nil, isCancelled ? nil : changed, false) }
        let first = if let initialFrame { initialFrame } else { await captureFrame() }
        guard await displayIsValid() else { return (nil, isCancelled ? nil : changed, false) }
        guard let firstFrame = first, !isCancelled else {
            return (nil, lastFailure, false)
        }
        guard firstFrame.height <= config.maxHeight,
            ImagePixelBudget.allows(width: firstFrame.width, height: firstFrame.height, limit: config.maxPixelCount)
        else { return (nil, .failed("首帧超过高度或像素上限，请缩小截图区域。"), false) }
        stitcher.setInitialFrame(firstFrame)
        var shotA = firstFrame
        var overlap = ScrollOverlap()
        var baseline = ScrollOverlap.Sample(firstFrame)
        overlap.remember(baseline, bottom: firstFrame.height)
        let heightLimit = Self.heightLimit(
            width: firstFrame.width,
            maxHeight: config.maxHeight,
            maxPixels: config.maxPixelCount
        )

        var searching = false
        func reportProgress(reachedLimit: Bool = false) {
            onProgress(
                ScrollCaptureProgress(
                    currentHeight: stitcher.totalHeight,
                    maxHeight: heightLimit,
                    frameCount: stitcher.frameCount,
                    reachedLimit: reachedLimit,
                    alignment: searching ? .searching : (hasUnverifiedJoin ? .unverified : .aligned),
                    lastUnverifiedJoin: unverifiedJoins.last))
        }
        reportProgress()

        var reachedLimit = false
        /// Set when the capture stops with a merged image that cannot be
        /// trusted as complete; the UI warns the user instead of saving a
        /// silently missing part.
        var incompleteFailure: ScrollCaptureFailure?
        var unresolvedTail = false

        func clearSearch() {
            alignmentFailures.recordSuccess()
            if searching {
                searching = false
                reportProgress()
            }
        }

        func handleStall(_ frame: CGImage, regions: ScrollFixedRegions, sample: ScrollOverlap.Sample?) {
            let seam = stitcher.totalHeight - regions.footer
            switch rebaseIfStalled(to: frame, baseline: &shotA, regions: regions, heightLimit: heightLimit) {
            case .waiting:
                unresolvedTail = true
                if !rebaseSuppressed && !searching && alignmentFailures.count >= 2 {
                    searching = true
                    reportProgress()
                }
            case .appended:
                cancellationLock.withLock { joins.append(seam) }
                overlap = ScrollOverlap()
                baseline = sample
                overlap.remember(sample, bottom: stitcher.totalHeight)
                searching = false
                reportProgress()
            case .limitReached:
                reachedLimit = true
            }
        }

        var finalFrame = false
        captureLoop: while !isCancelled && !finalFrame && !reachedLimit {
            if stitcher.totalHeight >= heightLimit {
                reachedLimit = true
                break
            }

            if !isFinishing { await sleepBeforeFrame(.milliseconds(150)) }
            guard !isCancelled else { break }
            finalFrame = isFinishing

            guard await displayIsValid(), !isCancelled else {
                incompleteFailure = changed
                break
            }
            let candidate = await captureFrame()
            guard await displayIsValid() else {
                incompleteFailure = changed
                break
            }
            guard let shotB = candidate else {
                // A persistent capture failure would otherwise loop silently.
                if finalFrame || captureFailures.recordFailure() {
                    incompleteFailure = lastFailure ?? .failed("连续截图失败")
                    break captureLoop
                }
                continue
            }
            guard !isCancelled else { break }
            guard shotB.width == firstFrame.width, shotB.height == firstFrame.height else {
                incompleteFailure = .failed("截取区域的像素尺寸已改变，已保留此前内容，请重新框选。")
                break
            }
            captureFailures.recordSuccess()
            // A fresh frame can prove that alignment recovered or the page returned to the baseline.
            unresolvedTail = false

            // Skip if identical (user not scrolling). A deliberate pause is
            // not an alignment failure, so it must not push the next stray
            // frame into a blind rebase.
            if Self.framesLookIdentical(shotA, shotB) {
                clearSearch()
                continue
            }

            let regions = fixedRegions ?? ScrollFixedRegions.detect(frame1: shotA, frame2: shotB)
            let detectedOffset: Int?
            if let verticalOffsetOverride {
                detectedOffset = verticalOffsetOverride(shotA, shotB, regions)
            } else {
                detectedOffset = Self.verticalOffset(from: shotA, to: shotB, ignoring: regions)
            }
            var decision = Self.alignmentDecision(
                offset: detectedOffset,
                frameHeight: shotB.height,
                header: regions.header,
                footer: regions.footer
            )
            let sample = detectedOffset == 0 ? nil : ScrollOverlap.Sample(shotB)
            var replacingTail = 0
            if let sample, let rows = regions.scrollingRows(in: shotB.height) {
                if let baseline, let offset = detectedOffset, offset != 0 {
                    let check = baseline.check(sample, rows: rows, offset: offset)
                    if check.contradicts { decision = .stalled }
                    replacingTail = check.replacement
                }
                // Try older accepted viewports only when a blind append would otherwise be imminent.
                if decision == .stalled, alignmentFailures.count + 1 >= alignmentFailures.limit,
                    let recovered = overlap.recover(sample, bottom: stitcher.totalHeight, rows: rows)
                {
                    decision = Self.alignmentDecision(
                        offset: recovered, frameHeight: shotB.height, header: regions.header, footer: regions.footer)
                    replacingTail = baseline?.check(sample, rows: rows, offset: recovered).replacement ?? 0
                }
            }
            guard !isCancelled else { break }
            var nextBaseline = shotB
            switch decision {
            case .stitch(let offset):
                // Lock fixed bands once: later frames can contain blank margins or animated toolbars.
                if fixedRegions == nil {
                    setInitialFixedRegions(regions.excludingMovingBands(from: shotA, to: shotB, offset: offset))
                }
                guard Self.appendedHeightFits(current: stitcher.totalHeight, offset: offset, limit: heightLimit) else {
                    reachedLimit = true
                    break captureLoop
                }
                if let lastJoin = unverifiedJoins.last {
                    replacingTail = min(replacingTail, stitcher.totalHeight - regions.footer - lastJoin)
                }
                guard
                    case .stitched = stitcher.stitch(
                        newFrame: shotB, detectedOffset: offset, replacingTail: replacingTail)
                else {
                    handleStall(shotB, regions: regions, sample: sample)
                    continue
                }
            case .reversedScroll(let offset):
                guard stitcher.totalHeight > firstFrame.height else {
                    clearSearch()
                    continue
                }
                // Above the start, measure the next movement from the frozen first viewport to avoid duplicates.
                if stitcher.totalHeight + offset < firstFrame.height { nextBaseline = firstFrame }
                guard case .reversedScroll = stitcher.stitch(newFrame: nextBaseline, detectedOffset: offset) else {
                    incompleteFailure = .alignmentLost
                    break captureLoop
                }
                cancellationLock.withLock {
                    joins.removeAll { $0 >= stitcher.totalHeight - regions.footer }
                }
            case .noMovement:
                // The page did not scroll; keep the baseline and let the next
                // frame prove real scrolling before any rebase can happen.
                clearSearch()
                continue
            case .scrolledTooFast:
                // Blind appending would silently drop the skipped screens;
                // stop and hand back the partial image plus a warning.
                incompleteFailure = .scrolledTooFast
                break captureLoop
            case .stalled:
                handleStall(shotB, regions: regions, sample: sample)
                continue
            }

            alignmentFailures.recordSuccess()
            searching = false
            rebaseSuppressed = false
            shotA = nextBaseline
            baseline = nextBaseline === shotB ? sample : ScrollOverlap.Sample(nextBaseline)
            overlap.remember(baseline, bottom: stitcher.totalHeight)
            reportProgress()
        }

        if reachedLimit { reportProgress(reachedLimit: true) }

        // Cancellation drops all strips instead of allocating a full-size output bitmap.
        guard !isCancelled else { return (nil, nil, false) }
        let merged = stitcher.mergedImage
        let failure =
            incompleteFailure
            ?? (merged == nil ? (lastFailure ?? .noContent) : nil)
            ?? (unresolvedTail && !reachedLimit ? .alignmentLost : nil)
        return (merged, failure, reachedLimit)
    }

    private func setInitialFixedRegions(_ regions: ScrollFixedRegions) {
        guard fixedRegions == nil else { return }
        fixedRegions = regions
        stitcher.setFixedHeights(header: regions.header, footer: regions.footer)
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
        baseline: inout CGImage,
        regions: ScrollFixedRegions,
        heightLimit: Int
    ) -> RebaseOutcome {
        guard alignmentFailures.recordFailure() else { return .waiting }
        guard !rebaseSuppressed else { return .waiting }

        // Keep the detected header/footer: the stitcher accepted its footer once
        // and detection must ignore the same rows, or stitched offsets drift.
        setInitialFixedRegions(regions)
        guard let area = regions.scrollingArea(in: frame) else { return .waiting }
        guard
            Self.appendedHeightFits(
                current: stitcher.totalHeight, offset: Int(area.height), limit: heightLimit)
        else { return .limitReached }

        guard case .stitched = stitcher.appendFrame(frame, scrollingArea: area) else {
            return .waiting
        }
        baseline = frame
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

    static func framesLookIdentical(_ earlier: CGImage, _ later: CGImage) -> Bool {
        guard earlier.width == later.width, earlier.height == later.height, earlier.height > 0,
            earlier.bitsPerPixel == later.bitsPerPixel, earlier.bitmapInfo == later.bitmapInfo
        else { return false }
        if earlier === later { return true }

        func match(_ row: Int, count: Int) -> Bool {
            let strip = CGRect(x: 0, y: row, width: earlier.width, height: count)
            guard let a = earlier.cropping(to: strip)?.dataProvider?.data,
                let b = later.cropping(to: strip)?.dataProvider?.data
            else { return false }
            return CFEqual(a, b)
        }

        // Samples quickly rule out motion-free frames, but can all land in gaps between list rows.
        let samples = min(earlier.height, 16)
        for i in 0..<samples {
            let row = samples == 1 ? 0 : i * (earlier.height - 1) / (samples - 1)
            if !match(row, count: 1) { return false }
        }
        if samples == earlier.height { return true }

        // Verify equality in bounded strips instead of materializing two full frame buffers.
        for row in stride(from: 0, to: earlier.height, by: 64) {
            if !match(row, count: min(64, earlier.height - row)) { return false }
        }
        return true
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
        guard !Task.isCancelled, !store.isCancelled else { throw CancellationError() }
        do {
            // Partial `sourceRect` captures through SCScreenshotManager are
            // resampled and look soft; capture the full display natively and crop.
            let full = try await SCScreenshotManager.captureImage(
                contentFilter: session.filter,
                configuration: session.configuration
            )
            guard
                let frame = cropFrame(
                    full, captureRect: config.captureRect, displaySize: session.displaySize)
            else { throw ScrollCaptureFailure.failed("截取区域超出屏幕范围，请重新框选。") }
            return frame
        } catch let failure as ScrollCaptureFailure {
            throw failure
        } catch {
            throw ScrollCaptureFailure(ScreenCaptureService.classify(error))
        }
    }

    static func cropFrame(
        _ fullDisplay: CGImage,
        captureRect: CGRect,
        displaySize: CGSize
    ) -> CGImage? {
        guard
            let cropped = ScreenshotGeometry.cropSnapshot(
                fullDisplay, to: captureRect, displaySize: displaySize)
        else { return nil }
        return ScrollStitcher.snapshot(cropped) ?? cropped
    }

    private static func captureSession(
        for config: ScrollCaptureConfig,
        store: CaptureSessionStore
    ) async throws -> CaptureSession {
        if let cached = store.cachedSession() { return cached }

        let session: CaptureSession
        do {
            let content = try await config.contentForCapture(
                discover: { visibleOnly in
                    guard !store.isCancelled else { throw CancellationError() }
                    return try await ScreenCaptureService.discover(.capture, visibleOnly: visibleOnly)
                },
                containsWindow: { content, id in content.windows.contains { $0.windowID == id } }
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
            let displaySize =
                config.displaySize ?? CGSize(width: display.width, height: display.height)
            session = CaptureSession(
                filter: filter,
                configuration: ScreenCaptureService.fullDisplayConfiguration(
                    displaySize: displaySize, scale: CGFloat(filter.pointPixelScale)),
                displaySize: displaySize)
        } catch let failure as ScrollCaptureFailure {
            throw failure
        } catch {
            throw ScrollCaptureFailure(ScreenCaptureService.classify(error))
        }
        try store.store(session)
        return session
    }

    // MARK: - Vision Offset Detection

    /// How many pixel rows `later` is scrolled down relative to `earlier`
    /// (negative when scrolled up), measured only inside the scrolling area.
    static func verticalOffset(from earlier: CGImage, to later: CGImage, ignoring fixed: ScrollFixedRegions) -> Int? {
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

/// Rows that stay put while the page scrolls.
struct ScrollFixedRegions: Equatable {
    var header = 0
    var footer = 0

    static func detect(frame1: CGImage, frame2: CGImage) -> ScrollFixedRegions {
        ScrollFixedRegions(
            header: HeaderDetector.detectHeaderHeight(frame1: frame1, frame2: frame2),
            footer: HeaderDetector.detectFooterHeight(frame1: frame1, frame2: frame2)
        )
    }

    // A repeated gap can look fixed. Require both the band and textured adjacent
    // rows to follow the measured translation before discarding a candidate.
    func excludingMovingBands(from earlier: CGImage, to later: CGImage, offset: Int) -> ScrollFixedRegions {
        guard header > 0 || footer > 0, earlier.width == later.width, earlier.height == later.height,
            offset > 0, offset < earlier.height
        else { return self }

        func moves(_ rows: Int, atBottom: Bool) -> Bool {
            let context = 8
            let count = rows + context
            guard rows > 0, count <= earlier.height - offset else { return false }
            let start = atBottom ? earlier.height - offset - count : 0
            let area = CGRect(x: 0, y: start, width: earlier.width, height: count)
            let texture = CGRect(
                x: 0, y: atBottom ? start : start + rows,
                width: earlier.width, height: context - 1)
            guard let a = earlier.cropping(to: area.offsetBy(dx: 0, dy: CGFloat(offset))),
                let b = later.cropping(to: area),
                ScrollCaptureController.framesLookIdentical(a, b),
                let first = later.cropping(to: texture),
                let next = later.cropping(to: texture.offsetBy(dx: 0, dy: 1))
            else { return false }
            return !ScrollCaptureController.framesLookIdentical(first, next)
        }
        return ScrollFixedRegions(
            header: moves(header, atBottom: false) ? 0 : header,
            footer: moves(footer, atBottom: true) ? 0 : footer)
    }

    func scrollingRows(in height: Int) -> Range<Int>? {
        guard header >= 0, footer >= 0, footer < height, header < height - footer else { return nil }
        return header..<(height - footer)
    }

    func scrollingArea(in frame: CGImage) -> CGRect? {
        guard let rows = scrollingRows(in: frame.height) else { return nil }
        return CGRect(x: 0, y: rows.lowerBound, width: frame.width, height: rows.count)
    }
}
