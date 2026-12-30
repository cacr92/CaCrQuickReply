import AppKit

extension UITestMode {
    /// The manager's real list scrolls under the outline. Only its position drives the synthetic pixels.
    static func scrollingPageProvider() -> @Sendable () async -> CGImage? {
        let lines = [
            "01   早上好，今天的安排已发出。",
            "02   资料已收到，谢谢！",
            "03   我会在午休前核对清单。",
            "04   会议改到下午两点半。",
            "05   请把最新版本发给我。",
            "06   已确认，稍后回复。",
            "07   明天见！",
            "08   回滚后选定的终点",
            "09   滚过头的内容",
        ]
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 432)
        let background = RectangleObject(rect: bounds, style: StrokeStyle(color: .white, filled: true))
        let labels = lines.enumerated().map { index, text in
            TextObject(
                text: text, origin: CGPoint(x: 20, y: index * 48 + 11), fontSize: 20,
                style: StrokeStyle(color: index == 8 ? .red : index == 7 ? .blue : .black))
        }
        guard let source = try? ScreenshotService.syntheticImage(size: bounds.size),
            let page = AnnotationRenderer.render(sourceImage: source, objects: [background] + labels)
        else { return { nil } }
        return {
            let position = await MainActor.run { listPosition(in: NSApp.mainWindow?.contentView) }
            // Snap 90-point wheel steps to complete lines so animation timing cannot change the endpoint.
            let row = min(2, max(0, Int((position / 90).rounded())))
            return page.cropping(to: CGRect(x: 0, y: row * 48, width: 400, height: 336))
        }
    }

    @MainActor private static func listPosition(in view: NSView?) -> CGFloat {
        guard let view else { return 0 }
        if let list = view as? NSTableView { return list.visibleRect.minY }
        return view.subviews.map { listPosition(in: $0) }.max() ?? 0
    }
}
