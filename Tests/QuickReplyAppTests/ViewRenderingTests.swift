import AppKit
import CombineSchedulers
import QuickReplyCore
import SwiftUI
import Testing

@testable import QuickReply

/// Offscreen rendering of every window's root view with injected temp data,
/// per the project rule for UI verification without touching the production app.
@MainActor
struct ViewRenderingTests {
    private let pasteboards = TestPasteboards()

    /// Renders the view offscreen with a real bitmap pass and returns the
    /// result, so callers can compare states instead of trusting their input.
    @discardableResult
    private func renderOffscreen(
        _ view: some View, size: NSSize, appearance: NSAppearance? = nil
    ) -> NSBitmapImageRep? {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            Issue.record("NSHostingView could not provide a bitmap representation")
            return nil
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
        #expect(representation.pixelsWide >= Int(size.width))
        #expect(representation.pixelsHigh >= Int(size.height))
        #expect(hasVisiblePixels(representation), "the view must draw visible pixels")
        // Drop the SwiftUI tree the same way the app does when a window closes.
        window.contentView = nil
        return representation
    }

    /// A bitmap that exists but stayed fully transparent is still a failed
    /// render; sample a grid because a 920×600 view is too large to scan whole.
    private func hasVisiblePixels(_ representation: NSBitmapImageRep) -> Bool {
        let step = max(1, min(representation.pixelsWide, representation.pixelsHigh) / 32)
        for x in stride(from: 0, to: representation.pixelsWide, by: step) {
            for y in stride(from: 0, to: representation.pixelsHigh, by: step) {
                if let color = representation.colorAt(x: x, y: y), color.alphaComponent > 0.01 {
                    return true
                }
            }
        }
        return false
    }

    @Test func attachmentLabelsKeepOriginalGroupAndSearchValues() throws {
        let store = try TestSupport.makeStore()
        let settings = TestSupport.makeSettings()
        let raw = "\u{FFFC}\u{FFFC}"
        let phrase = store.addNew(title: "订单确认", content: "我已收到您的订单。", group: raw)
        store.addNew(title: "售后咨询", content: "请提供订单编号。", group: "售后\(raw)服务")
        let manager = ManagerViewModel(store: store, settings: settings)
        manager.select(id: phrase.id)
        let peek = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: settings)
        for theme in [AppTheme.light, .dark] {
            func capture(_ view: some View, _ size: NSSize, _ name: String) throws {
                let bitmap = try #require(renderOffscreen(view, size: size, appearance: theme.appearance))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                Attachment.record(png, named: "\(name)-\(theme.rawValue).png")
            }
            peek.searchText = ""
            try capture(PeekView(viewModel: peek), PeekView.panelSize, "Groups")
            try capture(ManagerView(viewModel: manager), ManagerView.minimumContentSize, "GroupsManager")
            peek.searchText = "咨询\(raw)进度"
            try capture(PeekView(viewModel: peek), PeekView.panelSize, "Search")
        }
        var created = ""
        peek.onCreatePhrase = { created = $0 }
        peek.createPhraseFromSearch()
        #expect(created == "咨询\(raw)进度")
        #expect(peek.filterChips.contains { $0.filter == .group(raw) && $0.title == "附件" })
    }

    @Test func sharedEmptyStateIconRenders() {
        renderOffscreen(EmptyStateIcon(systemName: "tray"), size: NSSize(width: 56, height: 56))
    }

    @Test func clipboardHistoryGuidanceTracksRecordingAndDoesNotReplaceSearchFeedback() throws {
        let settings = TestSupport.makeSettings()
        let peek = PeekViewModel(
            store: try TestSupport.makeStore(), history: pasteboards.makeHistory(), settings: settings)
        peek.filter = .clipboard
        func snapshot() throws -> Data {
            let bitmap = try #require(renderOffscreen(PeekView(viewModel: peek), size: PeekView.panelSize))
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        let recording = try snapshot()
        settings.clipboardHistoryPaused = true
        let paused = try snapshot()
        #expect(recording != paused)
        peek.searchText = "报价"
        let search = try snapshot()
        #expect(search != paused)
        settings.clipboardHistoryPaused = false
        #expect(try snapshot() == search)
    }

    @Test func formFieldButtonsReceiveTheirOwnClickInsideTheAlert() throws {
        _ = NSApplication.shared
        let source = "{#表单}{#选择:状态|待处理|已发货}{#如果:状态=已发货}{单号=AX2}{#结束}{#可选:提醒}查收{#结束}"
        let model = TemplateFormViewModel(
            form: try TemplateEngine.Form(source), previous: [:], excluded: [], readClipboard: { nil })
        let alert = AppAlert.make(message: "填写回复表单", informative: "请确认", buttons: ["填入", "取消"])
        let host = NSHostingView(rootView: TemplateFormView(model: model).frame(width: 440, height: 400))
        host.frame.size = NSSize(width: 440, height: 400)
        alert.accessoryView = host
        alert.layout()
        let root = try #require(alert.window.contentView)
        root.layoutSubtreeIfNeeded()
        var buttons: [NSButton] = []
        var picker: NSPopUpButton?
        func walk(_ view: NSView) {
            if let choice = view as? NSPopUpButton { picker = choice }
            if let button = view as? NSButton, button.title == "不记忆" { buttons.append(button) }
            view.subviews.forEach(walk)
        }
        walk(host)
        #expect(buttons.count == 2)
        let choice = try #require(picker)
        #expect(choice.itemTitles == ["待处理", "已发货"])
        #expect(choice.titleOfSelectedItem == "待处理")
        choice.selectItem(at: 1)
        TestSupport.click(choice)
        #expect(model.state.values["状态"] == "已发货")
        host.layoutSubtreeIfNeeded()
        buttons.removeAll()
        walk(host)
        #expect(buttons.count == 3)
        for button in buttons {
            let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
            let point = button.convert(center, to: root.superview)
            let hit = root.hitTest(point)
            #expect(hit === button || hit?.isDescendant(of: button) == true, "\(point) \(String(describing: hit))")
            #expect(button.target != nil)
        }
        let tracking = try #require(buttons.first { $0.accessibilityLabel() == "单号 不记忆" })
        tracking.state = .on
        TestSupport.click(tracking)
        #expect(model.submittedExclusions == ["单号"])
        model.update("是", for: "提醒")
        host.layoutSubtreeIfNeeded()
        #expect(tracking.state == .on)
        #expect(model.submittedExclusions == ["单号"])
        #expect(!alert.window.isVisible && !alert.window.isKeyWindow && !alert.window.isMainWindow)
    }

    @Test func screenshotReplyRendersSourceFieldsAndPreview() throws {
        let phrase = Phrase(title: "核对订单", content: "您好，正在核对订单 {单号}，请稍候。")
        let model = ScreenshotReplyModel(text: "订单编号 5827\n应付金额 128.50 元", phrases: [phrase], date: Date())
        for editing in [false, true] {
            if editing {
                model.choose(phrase.id)
                model.selection = TextSelection(range: try #require(model.source.range(of: "5827")))
                model.editor?.update(model.excerpt, for: "单号")
                #expect(model.reply == "您好，正在核对订单 5827，请稍候。")
            }
            for theme in [AppTheme.light, .dark] {
                let bitmap = try #require(
                    renderOffscreen(
                        ScreenshotReplyView(model: model, finish: { _ in Issue.record("Unexpected action") })
                            .background(Color(nsColor: .windowBackgroundColor)),
                        size: NSSize(width: 490, height: 420), appearance: theme.appearance))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                let name = editing ? "OCRReply" : "OCRDirect"
                Attachment.record(png, named: "\(name)-\(theme.rawValue).png")
            }
        }
    }

    @Test func formRendersEachOrderBranchWithTheFinalPreview() throws {
        let source = TemplateEngine.Form.prefix + FormInsertion.order.source
        let form = try TemplateEngine.Form(source, date: Date(timeIntervalSince1970: 1_700_000_000))
        let model = TemplateFormViewModel(
            form: form, previous: ["金额": "18.50", "快递公司": "示例快递", "单号": "AX2"], excluded: [],
            readClipboard: {
                Issue.record("No clipboard token")
                return nil
            })
        for (index, status) in ["未发货", "已发货", "已退款"].enumerated() {
            model.update(status, for: "状态")
            #expect(model.state.text.contains(status))
            #expect(TemplateFormViewModel.feedback(model.state) == nil)
            for theme in [AppTheme.light, .dark] {
                let bitmap = try #require(
                    renderOffscreen(
                        TemplateFormView(model: model).background(Color(nsColor: .windowBackgroundColor)),
                        size: NSSize(width: 440, height: 400),
                        appearance: theme.appearance))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                Attachment.record(png, named: "Order\(index)-\(theme.rawValue).png")
            }
        }
        model.update("错误", for: "金额")
        #expect(TemplateFormViewModel.feedback(model.state)?.contains("金额") == true)
        model.update("已发货", for: "状态")
        #expect(TemplateFormViewModel.feedback(model.state) == nil)
    }

    @Test func deepSearchContextInBothLists() throws {
        let settings = TestSupport.makeSettings()
        let store = try TestSupport.makeStore()
        let order = store.addNew(
            title: "售后进度", content: String(repeating: "请核对订单信息。", count: 34) + "退款预计三天内到账，请留意通知。",
            group: "客服")
        let manager = ManagerViewModel(store: store, settings: settings)
        manager.select(id: order.id)
        let peek = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: settings)
        manager.searchText = "三天"
        peek.searchText = "三天"
        #expect(manager.visiblePhrases.first?.id == order.id)
        #expect(peek.entries.first?.phraseValue?.id == order.id)
        for match in [manager.searchMatch(for: order.id), peek.searchMatch(for: order.id)] {
            let preview = try #require(match?.preview(.content, fallback: order.content))
            #expect(preview.hasPrefix("…退款预计三天"))
            #expect(preview.contains("退款预计三天内到账"))
            #expect(SearchHighlight.ranges(of: "三天", in: preview, match: match).count == 1)
        }
        for theme in [AppTheme.light, .dark] {
            func capture(_ view: some View, _ size: NSSize, _ name: String) throws {
                let bitmap = try #require(renderOffscreen(view, size: size, appearance: theme.appearance))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                Attachment.record(png, named: "\(name)-\(theme.rawValue).png")
            }
            try capture(PeekView(viewModel: peek), PeekView.panelSize, "Context")
            try capture(ManagerView(viewModel: manager), ManagerView.minimumContentSize, "ContextManager")
        }
        manager.aliasesBinding.wrappedValue = "/tk，退款查询"
        peek.searchText = "tk 三天"
        #expect(peek.searchMatch(for: order.id)?.hits.first?.field == .alias)
        for theme in [AppTheme.light, .dark] {
            let bitmap = try #require(
                renderOffscreen(PeekView(viewModel: peek), size: PeekView.panelSize, appearance: theme.appearance))
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            Attachment.record(png, named: "Alias-\(theme.rawValue).png")
        }
    }

    @Test func actionPreviewFitsOnEitherSideAndInTheOriginalPanel() throws {
        let store = try TestSupport.makeStore()
        let content = (1...65).map { "第 \($0) 行　请核对预计到达时间。" }.joined(separator: "\n")
        let phrase = store.addNew(title: "确认到货", content: content, pressEnterAfter: true)
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        for placement in [PeekPreviewPlacement.left, .right, .inline] {
            vm.previewPlacement = { placement }
            vm.toggleActions()
            vm.perform(.preview, for: .phrase(phrase))
            #expect(vm.preview == placement)
            #expect(vm.actionEntry?.originalText == content)
            let size = CGSize(width: placement == .inline ? 400 : 800, height: 392)
            let hosting = NSHostingView(rootView: PeekView(viewModel: vm))
            #expect(hosting.fittingSize == size)
            for theme in [AppTheme.light, .dark] {
                let bitmap = try #require(
                    renderOffscreen(PeekView(viewModel: vm), size: size, appearance: theme.appearance))
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                Attachment.record(png, named: "Actions-\(placement)-\(theme.rawValue).png")
                if placement != .inline {
                    let x = bitmap.pixelsWide * (placement == .left ? 7 : 15) / 16
                    let middle = bitmap.pixelsHigh / 2
                    func red(_ x: Int, _ y: Int) throws -> CGFloat {
                        try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).redComponent
                    }
                    // A horizontal Divider in the overlay strikes through the middle of the preview.
                    let reference = try red(x, middle - 8)
                    let stripe = try (-2...2).map { abs(try red(x, middle + $0) - reference) }
                    #expect(stripe.allSatisfy { $0 < 0.03 })
                    let edge = try (-2...2).map { abs(try red(bitmap.pixelsWide / 2 + $0, middle) - reference) }
                    #expect(edge.contains { $0 > 0.05 })
                }
            }
            vm.closeActions()
        }
    }

    @Test func previewsDecodeOnlyBoundedImagesAndRenderRTFWithoutActiveLinks() async throws {
        let source = TestSupport.makeImage(width: 2400, height: 1200, color: .blue)
        let png = try #require(NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:]))
        let thumbnail = try #require(await PeekPreviewContent.thumbnail(png))
        #expect(thumbnail.width == 1200 && thumbnail.height == 600)
        #expect(await PeekPreviewContent.thumbnail(Data("broken".utf8)) == nil)
        #expect(await PeekPreviewContent.thumbnail(nil) == nil)
        let attributed = NSAttributedString(
            string: "见附件",
            attributes: [
                .link: "https://example.org", .font: NSFont.boldSystemFont(ofSize: 18),
            ])
        let rich = try #require(
            attributed.rtf(from: NSRange(location: 0, length: attributed.length), documentAttributes: [:]))
        let preview = try #require(await PeekPreviewContent.formatted(rich))
        #expect(String(preview.characters) == "见附件")
        #expect(preview.runs.allSatisfy { $0.link == nil })
        #expect(NSAttributedString(preview).attribute(.font, at: 0, effectiveRange: nil) != nil)
        #expect(await PeekPreviewContent.formatted(nil) == nil)
        #expect(await PeekPreviewContent.formatted(Data()) == nil)
    }

    @Test func windowRootsFollowTheHostAppearance() throws {
        let settings = TestSupport.makeSettings()
        let store = try TestSupport.makeStore()
        let greeting = store.addNew(title: "问候开场", content: "您好，请问有什么可以帮您？", group: "常用")
        store.toggleFavorite(id: greeting.id)
        store.addNew(title: "稍后回复", content: "收到，我稍后回复您。", group: "常用")
        store.addNew(title: "确认时间", content: "我们约在 {时间=明天下午} 见。", group: "工作")
        store.addNew(title: "邮件落款", content: "感谢您的来信，祝工作顺利！", group: "工作")
        let manager = ManagerViewModel(store: store, settings: settings)
        manager.select(id: greeting.id)
        let peek = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: settings)

        func check(_ view: some View, _ name: String, _ size: NSSize) throws {
            let images = try [AppTheme.light, .dark].map { theme in
                let bitmap = try #require(renderOffscreen(view, size: size, appearance: theme.appearance))
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                Attachment.record(data, named: "\(name)-\(theme.rawValue).png")
                return data
            }
            #expect(images.first != images.last, "\(name) must reflect the window appearance")
        }

        try check(PeekView(viewModel: peek), "Peek", PeekView.panelSize)
        var rule = ApplicationRule()
        rule.preferredGroup = "工作"
        rule.preferredPhraseID = greeting.id
        rule.returnPolicy = .verifiedFocus
        rule.blockShortcuts = true
        rule.excludeFromHistory = true
        settings.setRule(rule, for: "com.apple.Terminal")
        let applications = ApplicationRulesView.applications(for: settings, includeRunning: false)
        try check(
            ApplicationRulesView(settings: settings, phrases: store.phrases, applications: applications),
            "ApplicationRules", NSSize(width: 470, height: 564))
        settings.setRule(ApplicationRule(), for: "com.apple.Terminal")
        peek.filter = .favorites
        try check(PeekView(viewModel: peek), "Peek-Favorite", PeekView.panelSize)
        peek.filter = .clipboard
        try check(PeekView(viewModel: peek), "Clipboard", PeekView.panelSize)
        settings.clipboardHistoryPaused = true
        try check(PeekView(viewModel: peek), "Paused", PeekView.panelSize)
        settings.clipboardHistoryPaused = false
        peek.filter = .all
        try check(ManagerView(viewModel: manager), "Manager", ManagerView.minimumContentSize)
        manager.isBatchMode = true
        manager.selectAllVisible()
        try check(ManagerView(viewModel: manager), "Batch", ManagerView.minimumContentSize)
        manager.isBatchMode = false
        manager.searchText = "没有这条短语"
        manager.switchFilter(.all)
        try check(ManagerView(viewModel: manager), "Empty", ManagerView.minimumContentSize)
        manager.newPhrase()
        try check(ManagerView(viewModel: manager), "New", NSSize(width: 920, height: 600))
        store.importUnique((0..<10).map { Phrase(title: "样例\($0)", content: "感谢您的耐心等待", group: "客服") })
        try check(PeekView(viewModel: peek), "Peek-Seven", PeekView.panelSize)
        store.importUnique((0..<45).map { Phrase(content: "内容\($0)", group: "测试分组\($0)") })
        try check(PeekView(viewModel: peek), "Peek-Many", PeekView.panelSize)
        try check(SettingsView(settings: settings, loginStatus: { nil }), "Settings", NSSize(width: 480, height: 620))
        let diagnostic = PermissionDiagnostics(
            report: FillReport(
                target: .init(name: "邮件", bundleID: "test.mail"), focus: .unknown, outcome: .sent),
            access: .notGranted, screenRecording: true, doubleTapEnabled: true)
        try check(
            PermissionDetailsView(details: diagnostic, canPost: true)
                .padding().background(Color(nsColor: .windowBackgroundColor)),
            "PermissionDetails", NSSize(width: 440, height: 260))
        try check(
            OnboardingView(hotKeyDescription: "搜索浮层（⌃⌥Space）", accessibilityGranted: true, onFinish: {}), "Welcome",
            NSSize(width: 520, height: 440))
        try check(
            OnboardingView(hotKeyDescription: "搜索浮层（⌃⌥Space）", accessibilityGranted: false, onFinish: {}),
            "Welcome-First",
            NSSize(width: 520, height: 440))
    }

    @Test func shortcutRecorderCanUseTheAppLanguageInBothBuilds() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for path in ["Resources/Info.plist", "UITests/UITestApp-Info.plist"] {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            #expect(plist["CFBundleDevelopmentRegion"] as? String == "zh-Hans")
            #expect((plist["CFBundleLocalizations"] as? [String])?.contains("zh-Hans") == true)
        }
    }

    @Test func selectedPhraseSymbolStandsOutAgainstTheHighlight() throws {
        let view = ReplySymbol(name: "text.bubble.fill", color: .blue)
            .environment(\.backgroundProminence, .increased)
            .background(Color.blue)
        let bitmap = try #require(renderOffscreen(view, size: NSSize(width: 32, height: 32)))
        let pixels = (0..<bitmap.pixelsWide).compactMap { x in
            bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        }
        #expect(pixels.contains { $0.redComponent > 0.85 && $0.greenComponent > 0.85 && $0.blueComponent > 0.85 })
    }

    @Test func searchMatchesRetainTheForegroundOnSelectedRows() throws {
        let labels = PhraseRowLabels(phrase: Phrase(title: "问候开场", content: "你好"), query: "问候开场", layout: .manager)
        let view = labels.title
            .environment(\.backgroundProminence, .increased)
            .foregroundStyle(.white)
            .background(Color.accentColor)
        let bitmap = try #require(renderOffscreen(view, size: NSSize(width: 100, height: 30)))
        let pixels = (0..<bitmap.pixelsWide).compactMap { x in
            bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        }
        #expect(pixels.contains { $0.redComponent > 0.85 && $0.greenComponent > 0.85 && $0.blueComponent > 0.85 })
    }

    @Test func phraseSymbolsDistinguishFavoritesAndAttachments() throws {
        let variants = [
            Phrase(content: "回复"), Phrase(content: "回复", isFavorite: true),
            Phrase(content: "回复", rtfData: Data([1])), Phrase(content: "", imageData: Data([1])),
        ]
        let icons = try variants.map { phrase in
            let labels = PhraseRowLabels(phrase: phrase, query: "", layout: .peek)
            let bitmap = try #require(renderOffscreen(labels.symbol, size: CGSize(width: 36, height: 36)))
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        #expect(Set(icons).count == variants.count)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func opaqueSurfaceBlocksBackdropButKeepsRoundedCorners(_ scheme: ColorScheme) throws {
        let size = NSSize(width: 100, height: 64)
        let view = Color.clear
            .frame(width: size.width, height: size.height)
            .modifier(ReplySurface(cornerRadius: 20, opaque: true))
            .environment(\.colorScheme, scheme)
        let bitmap = try #require(renderOffscreen(view, size: size))
        let center = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        let corner = try #require(bitmap.colorAt(x: 0, y: 0))
        #expect(center.alphaComponent == 1)
        #expect(corner.alphaComponent == 0)
        let color = try #require(center.usingColorSpace(.sRGB))
        #expect((color.redComponent > 0.5) == (scheme == .light))
    }

    @Test func managerViewRendersWithPhrases() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "问候", content: "您好，请问有什么可以帮您？", group: "常用")
        store.addNew(title: "邮箱", content: "hi@example.com", group: "工作", pressEnterAfter: true)
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())
        viewModel.selectionChanged(to: store.sortedPhrases().first?.id)

        renderOffscreen(ManagerView(viewModel: viewModel), size: NSSize(width: 920, height: 600))
    }

    @Test func emptyManagerRendersFailureWithoutSelectingAPhrase() throws {
        let vm = ManagerViewModel(store: try TestSupport.makeStore(), settings: TestSupport.makeSettings())
        let size = NSSize(width: 920, height: 600)
        let empty = try #require(renderOffscreen(ManagerView(viewModel: vm), size: size))
        vm.showStatus("导入失败，请检查文件", isError: true)
        let failed = try #require(renderOffscreen(ManagerView(viewModel: vm), size: size))
        #expect(vm.editing == nil)
        let before = try #require(empty.representation(using: .png, properties: [:]))
        let after = try #require(failed.representation(using: .png, properties: [:]))
        #expect(before != after)
    }

    @Test func managerViewRendersEmptyAndSearchStates() throws {
        let viewModel = ManagerViewModel(store: try TestSupport.makeStore(), settings: TestSupport.makeSettings())
        let size = NSSize(width: 920, height: 600)
        let empty = try #require(renderOffscreen(ManagerView(viewModel: viewModel), size: size))

        viewModel.searchText = "找不到"
        let noResults = try #require(renderOffscreen(ManagerView(viewModel: viewModel), size: size))

        viewModel.searchText = ""
        viewModel.filter = .favorites
        let favorites = try #require(renderOffscreen(ManagerView(viewModel: viewModel), size: size))

        let pngs = try [empty, noResults, favorites].map {
            try #require($0.representation(using: .png, properties: [:]))
        }
        #expect(Set(pngs).count == 3, "each list state must render its own content")
    }

    /// `.onMove` is handled inside SwiftUI's private list coordinator, so a
    /// view-model test cannot notice the modifier being dropped from the view;
    /// ask the rendered phrase list for a drag writer the way AppKit would.
    @Test func managerListExposesDragReorderSource() throws {
        _ = NSApplication.shared
        let store = try TestSupport.makeStore()
        for index in 1...4 {
            store.addNew(title: "短语 \(index)", content: "内容 \(index)")
        }
        let viewModel = ManagerViewModel(store: store, settings: TestSupport.makeSettings())

        let hosting = NSHostingView(rootView: ManagerView(viewModel: viewModel))
        hosting.frame = NSRect(x: 0, y: 0, width: 920, height: 600)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }

        var outlines: [NSOutlineView] = []
        func walk(_ view: NSView) {
            if let outline = view as? NSOutlineView { outlines.append(outline) }
            view.subviews.forEach(walk)
        }
        walk(hosting)
        let selector = NSSelectorFromString("outlineView:pasteboardWriterForItem:")
        // Section headers count as rows, so the sidebar can match the phrase
        // count; pick the list that actually offers drag writers.
        let phraseList = try #require(
            outlines.first { outline in
                guard outline.numberOfRows == viewModel.visiblePhrases.count,
                    let source = outline.dataSource as? NSObject,
                    source.responds(to: selector)
                else { return false }
                return source.perform(selector, with: outline, with: outline.item(atRow: 0) as Any) != nil
            })
        let dataSource = try #require(phraseList.dataSource as? NSObject)
        let item = try #require(phraseList.item(atRow: 0))
        #expect(dataSource.responds(to: selector))
        #expect(dataSource.perform(selector, with: phraseList, with: item) != nil)
    }

    @Test func peekViewRendersAllFilterStates() throws {
        let store = try TestSupport.makeStore()
        let favorite = store.addNew(title: "问候", content: "您好")
        store.toggleFavorite(id: favorite.id)
        store.touch(id: favorite.id)
        store.addNew(title: "邮箱", content: "hi@example.com", group: "工作")

        let pasteboard = pasteboards.make()
        let history = ClipboardHistory(pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("剪贴板内容", forType: .string)
        history.refresh()
        let viewModel = PeekViewModel(store: store, history: history, settings: TestSupport.makeSettings())

        let size = NSSize(width: 400, height: 440)
        renderOffscreen(PeekView(viewModel: viewModel), size: size)

        viewModel.filter = .clipboard
        let clipboard = try #require(viewModel.entries.first)
        guard case .clipboard(let text) = clipboard else {
            Issue.record("expected a clipboard entry")
            return
        }
        #expect(text == "剪贴板内容")
        renderOffscreen(PeekView(viewModel: viewModel), size: size)

        viewModel.filter = .favorites
        renderOffscreen(PeekView(viewModel: viewModel), size: size)

        viewModel.filter = .recent
        renderOffscreen(PeekView(viewModel: viewModel), size: size)

        viewModel.filter = .all
        viewModel.searchText = "zzz"
        renderOffscreen(PeekView(viewModel: viewModel), size: size)
    }

    @Test func chipFlowLayoutWrapsAtTheAvailableWidth() {
        let sizes = Array(repeating: CGSize(width: 100, height: 20), count: 5)
        // Three 100pt chips plus 10pt gaps exactly fill 320pt.
        #expect(ChipFlowLayout.rows(for: sizes, width: 320, spacing: 10) == [[0, 1, 2], [3, 4]])
        // A chip wider than the row still occupies a row of its own.
        #expect(
            ChipFlowLayout.rows(
                for: [CGSize(width: 400, height: 20), CGSize(width: 50, height: 20)],
                width: 300, spacing: 6) == [[0], [1]])
    }

    @Test func lastFilterDoesNotSitAloneWhenBothLinesCanShareTheSpace() {
        let chips = Array(repeating: CGSize(width: 50, height: 28), count: 7)
        #expect(ChipFlowLayout.rows(for: chips, width: 330, spacing: 4) == [[0, 1, 2, 3], [4, 5, 6]])
        let long = CGSize(width: 320, height: 28)
        #expect(ChipFlowLayout.rows(for: [chips[0], chips[1], long], width: 330, spacing: 4) == [[0, 1], [2]])
    }

    @Test func oversizedChipIsClampedToTheAvailableWidth() {
        let sizes = [CGSize(width: 100, height: 20), CGSize(width: 900, height: 20)]
        let fitted = ChipFlowLayout.fittedSizes(sizes, maxWidth: 300)
        #expect(fitted == [CGSize(width: 100, height: 20), CGSize(width: 300, height: 20)])
        #expect(ChipFlowLayout.rows(for: fitted, width: 300, spacing: 6) == [[0], [1]])
        #expect(ChipFlowLayout.fittedSizes(sizes, maxWidth: .infinity) == sizes)
    }

    @Test func compactFiltersYieldUnusedSpaceToResults() throws {
        let store = try TestSupport.makeStore()
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let panel = VStack(spacing: 0) {
            PeekView(viewModel: vm).filterBar
            Color.green
        }
        .frame(width: 400, height: 320)
        let bitmap = try #require(renderOffscreen(panel, size: NSSize(width: 400, height: 320)))
        // A one-line filter bar leaves the area below the first 60 points to the results list.
        let pixel = try #require(
            bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 5)?.usingColorSpace(.sRGB))
        #expect(pixel.greenComponent > pixel.redComponent && pixel.greenComponent > pixel.blueComponent)
    }

    @Test func twoShortGroupsFitAlongsideTheBuiltInFilters() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "问候", content: "您好", group: "常用")
        store.addNew(title: "回复", content: "收到", group: "工作")
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let panel = NSHostingView(rootView: PeekView(viewModel: vm).filterBar.frame(width: PeekView.panelSize.width))
        #expect(vm.filterChips.count == 6)
        #expect(panel.fittingSize.height <= 44, "a second short group should not cost an entire line of results")
    }

    @Test func peekDoesNotResizeItsWindowDuringLayout() throws {
        let store = try TestSupport.makeStore()
        store.addNew(title: "问候", content: "您好", group: "常用")
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let scheduler = DispatchQueue.test
        let controller = PanelController(
            contentSize: PeekView.panelSize, rootView: PeekView(viewModel: vm),
            presentation: TestSupport.offscreenPresentation(), layoutScheduler: scheduler.eraseToAnyScheduler())
        let panel = controller.panel
        let content = try #require(panel.contentView)
        content.layoutSubtreeIfNeeded()
        scheduler.advance()
        #expect(content.fittingSize.height < PeekView.panelSize.height)
        #expect(panel.frame.size == PeekView.panelSize)
        controller.show(relativeTo: nil)
        #expect(panel.frame.size == content.fittingSize)
        let original = panel.frame
        vm.filter = .recent
        content.layoutSubtreeIfNeeded()
        #expect(content.fittingSize != original.size)
        #expect(panel.frame == original)
        vm.filter = .all
        content.layoutSubtreeIfNeeded()
        scheduler.advance()
        #expect(panel.frame == original)
        vm.filter = .recent
        content.layoutSubtreeIfNeeded()
        controller.hide()
        scheduler.advance()
        #expect(panel.frame == original)
        #expect(!panel.isVisible && !panel.isKeyWindow)
    }

    @Test func peekRemeasuresAfterMountingBeforeTheFirstActionRoundTrip() throws {
        let store = try TestSupport.makeStore()
        let first = store.addNew(title: "问候", content: "您好", group: "常用")
        store.toggleFavorite(id: first.id)
        store.addNew(title: "确认", content: "收到", group: "常用")
        store.addNew(title: "时间", content: "明天", group: "常用")
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let scheduler = DispatchQueue.test
        var presentation = TestSupport.offscreenPresentation()
        let show = presentation.show
        presentation.show = { window in
            // Simulate the first mounted layout changing intrinsic size before AppKit reports visibility.
            vm.filter = .favorites
            window.contentView?.layoutSubtreeIfNeeded()
            show(window)
        }
        let controller = PanelController(
            contentSize: PeekView.panelSize, rootView: PeekView(viewModel: vm),
            presentation: presentation, layoutScheduler: scheduler.eraseToAnyScheduler())
        let panel = controller.panel
        let content = try #require(panel.contentView)
        content.layoutSubtreeIfNeeded()
        let initial = content.fittingSize
        let screen = try #require(NSScreen.main?.visibleFrame)
        let pointer = CGPoint(x: screen.midX, y: screen.maxY - 20)
        controller.show(relativeTo: nil, at: pointer)
        scheduler.advance()
        let mounted = panel.frame
        #expect(mounted.maxY == pointer.y - 10)
        #expect(mounted.size == content.fittingSize)
        #expect(mounted.height < initial.height)
        vm.toggleActions()
        content.layoutSubtreeIfNeeded()
        scheduler.advance()
        #expect(panel.frame.height == 392)
        vm.goBack()
        content.layoutSubtreeIfNeeded()
        scheduler.advance()
        #expect(panel.frame == mounted)
        #expect(!panel.isVisible && !panel.isKeyWindow && !panel.isMainWindow)
    }

    @Test func peekFitsItsResultsAndCapsLongLists() throws {
        let store = try TestSupport.makeStore()
        for index in 0..<15 {
            let phrase = store.addNew(title: "问候\(index)", content: "您好", group: index < 3 ? "常用" : "工作")
            if index == 0 { store.toggleFavorite(id: phrase.id) }
        }
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let scheduler = DispatchQueue.test
        let controller = PanelController(
            contentSize: PeekView.panelSize, rootView: PeekView(viewModel: vm),
            presentation: TestSupport.offscreenPresentation(), layoutScheduler: scheduler.eraseToAnyScheduler())
        let window = controller.panel
        let hosting = try #require(window.contentView)
        let visible = try #require(NSScreen.main?.visibleFrame)
        let pointer = CGPoint(x: visible.midX, y: visible.maxY - 12)
        controller.show(relativeTo: nil, at: pointer)
        let top = window.frame.maxY
        func size(for filter: PeekFilter) -> CGSize {
            vm.filter = filter
            hosting.layoutSubtreeIfNeeded()
            scheduler.advance()
            window.layoutIfNeeded()
            #expect(window.frame.size == hosting.fittingSize)
            #expect(window.frame.maxY == top)
            return hosting.fittingSize
        }

        let three = size(for: .group("常用"))
        let one = size(for: .favorites)
        let empty = size(for: .recent)
        #expect(three.width == 400 && one.width == 400)
        #expect((300...355).contains(three.height))
        #expect((190...237).contains(one.height))
        #expect((260...360).contains(empty.height))
        #expect(size(for: .all) == PeekView.panelSize)
        #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
    }

    @Test func peekGroupsHaveBoundedHeight() throws {
        let store = try TestSupport.makeStore()
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let normal = NSHostingView(rootView: PeekView(viewModel: vm).filterBar.frame(width: 400))
        #expect(normal.fittingSize.height < 100)
        store.importUnique((0..<45).map { Phrase(content: "内容\($0)", group: "测试分组\($0)") })
        let many = NSHostingView(rootView: PeekView(viewModel: vm).filterBar.frame(width: 400))
        let threeRowsWithInset: CGFloat = 3 * 28 + 2 * 4 + 10
        #expect(many.fittingSize.height == threeRowsWithInset, "Only three complete rows and their bottom inset")
        #expect(vm.filterChips.count == 49)
        renderOffscreen(PeekView(viewModel: vm), size: NSSize(width: 400, height: 440))
    }

    @Test func peekFilterBarTruncatesAnOverlongGroupName() throws {
        let store = try TestSupport.makeStore()
        store.addNew(
            title: "短语", content: "内容", group: String(repeating: "超长分组", count: 40))
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        renderOffscreen(PeekView(viewModel: viewModel), size: NSSize(width: 400, height: 440))
    }

    /// Many groups must wrap onto extra rows instead of hiding behind a
    /// horizontal scroll view; the render also catches a broken flow layout.
    @Test func peekFilterBarWrapsManyGroups() throws {
        let store = try TestSupport.makeStore()
        for index in 1...12 {
            store.addNew(title: "短语 \(index)", content: "内容 \(index)", group: "分组\(index)")
        }
        let viewModel = PeekViewModel(
            store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        renderOffscreen(PeekView(viewModel: viewModel), size: NSSize(width: 400, height: 440))
    }

    @Test func settingsViewRenders() {
        renderOffscreen(SettingsView(settings: TestSupport.makeSettings()), size: NSSize(width: 480, height: 620))
    }

    @Test func onboardingViewRenders() {
        renderOffscreen(
            OnboardingView(hotKeyDescription: "搜索浮层（⌃⌥Space）", accessibilityGranted: false, onFinish: {}),
            size: NSSize(width: 520, height: 440)
        )
    }
}
