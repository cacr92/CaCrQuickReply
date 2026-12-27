import AppKit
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
    private func renderOffscreen(_ view: some View, size: NSSize) -> NSBitmapImageRep? {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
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

    @Test func sharedEmptyStateIconRenders() {
        renderOffscreen(EmptyStateIcon(systemName: "tray"), size: NSSize(width: 56, height: 56))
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

    @Test func oversizedChipIsClampedToTheAvailableWidth() {
        let sizes = [CGSize(width: 100, height: 20), CGSize(width: 900, height: 20)]
        let fitted = ChipFlowLayout.fittedSizes(sizes, maxWidth: 300)
        #expect(fitted == [CGSize(width: 100, height: 20), CGSize(width: 300, height: 20)])
        #expect(ChipFlowLayout.rows(for: fitted, width: 300, spacing: 6) == [[0], [1]])
        #expect(ChipFlowLayout.fittedSizes(sizes, maxWidth: .infinity) == sizes)
    }

    @Test func peekGroupsHaveBoundedHeight() throws {
        let store = try TestSupport.makeStore()
        let vm = PeekViewModel(store: store, history: pasteboards.makeHistory(), settings: TestSupport.makeSettings())
        let normal = NSHostingView(rootView: PeekView(viewModel: vm).filterBar.frame(width: 400))
        #expect(normal.fittingSize.height < 100)
        store.importUnique((0..<45).map { Phrase(content: "内容\($0)", group: "测试分组\($0)") })
        let many = NSHostingView(rootView: PeekView(viewModel: vm).filterBar.frame(width: 400))
        #expect(many.fittingSize.height <= 120)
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
            OnboardingView(hotKeyDescription: "搜索浮层（⌃⌥Space）", onFinish: {}),
            size: NSSize(width: 520, height: 440)
        )
    }
}
