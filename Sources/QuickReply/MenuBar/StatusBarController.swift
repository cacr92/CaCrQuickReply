import AppKit
import Foundation
import QuickReplyCore

/// One group in the status menu's direct-fill submenu, mirroring the groups
/// and order shown in the manager sidebar.
struct QuickPhraseGroup {
    typealias Entry = (title: String, id: UUID, isFavorite: Bool)
    let title: String
    let phrases: [Entry]
}

@MainActor
final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem?

    var onToggle: (() -> Void)?
    var onManage: (() -> Void)?
    var onSettings: (() -> Void)?
    weak var clipboardSettings: SettingsStore?
    var onClipboardRules: (() -> Void)?
    var onOpenDataFolder: (() -> Void)?
    var onAbout: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onCaptureArea: (() -> Void)?
    var onCaptureScrolling: (() -> Void)?
    var onQuickFill: ((UUID) -> Void)?
    /// Groups with their phrases, shown as a direct-fill submenu.
    var quickGroups: [QuickPhraseGroup] = []
    /// Read on each opening. These are global triggers, not local key equivalents.
    var shortcutHints: () -> (search: String?, capture: String?) = { (nil, nil) }

    var button: NSStatusBarButton? { statusItem?.button }

    func install() {
        guard statusItem == nil else { return }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button { configureButton(button) }
        #if QUICKREPLY_UI_TEST
            deferInitialStatusBarResize(button?.window)
        #endif
    }

    func configureButton(_ button: NSButton) {
        let image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: AppInfo.displayName)
        image?.isTemplate = true
        button.image = image
        button.target = self
        button.action = #selector(buttonClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "\(AppInfo.displayName)：左键搜索短语，右键更多"
    }

    isolated deinit {
        // NSStatusBar keeps the item forever unless removed explicitly.
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    private func menuItem(_ title: String, _ action: Selector? = nil, symbol: String, tint: NSColor? = nil)
        -> NSMenuItem
    {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        if action != nil { item.target = self }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        if let tint {
            item.image = image?.withSymbolConfiguration(.init(paletteColors: [tint]))
        } else {
            item.image = image
        }
        if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
        return item
    }

    private func menuItem(_ command: AppMenuCommand, _ action: Selector) -> NSMenuItem {
        menuItem(command.title, action, symbol: command.symbol)
    }

    private func quickPhrasesItem() -> NSMenuItem {
        let quick = menuItem("常用短语", symbol: "text.bubble")
        // AppKit includes the current badge count in the accessible title.
        quick.setAccessibilityIdentifier("quickPhrases")
        quick.badge = NSMenuItemBadge(count: quickGroups.reduce(0) { $0 + $1.phrases.count })
        let groups = NSMenu()
        groups.minimumWidth = 156
        for group in quickGroups {
            let folder = menuItem(TextPreview.singleLine(group.title, limit: 26), symbol: "folder")
            folder.setAccessibilityIdentifier("quickGroup_\(group.title)")
            if folder.title != group.title { folder.toolTip = group.title }
            folder.badge = NSMenuItemBadge(count: group.phrases.count)
            let phrases = NSMenu()
            phrases.minimumWidth = 176
            for phrase in group.phrases {
                let item = menuItem(
                    TextPreview.singleLine(phrase.title, limit: 36), #selector(quickFillClicked(_:)),
                    symbol: phrase.isFavorite ? "star.fill" : "text.bubble",
                    tint: phrase.isFavorite ? .systemOrange : nil)
                item.representedObject = phrase.id.uuidString
                if item.title != phrase.title { item.toolTip = phrase.title }
                phrases.addItem(item)
            }
            folder.submenu = phrases
            groups.addItem(folder)
        }
        quick.submenu = groups
        return quick
    }

    private func clipboardItem(_ settings: SettingsStore) -> NSMenuItem {
        let item = menuItem("剪贴板隐私", symbol: "hand.raised")
        item.setAccessibilityIdentifier("clipboardPrivacy")
        if settings.clipboardHistoryPaused || settings.ignoreNextCopy {
            item.badge = NSMenuItemBadge(string: settings.clipboardStatus)
        }
        let menu = NSMenu()
        for (index, commands) in settings.clipboardCommands.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for command in commands {
                let entry = NSMenuItem(
                    title: command.rawValue, action: #selector(clipboardClicked(_:)), keyEquivalent: "")
                entry.target = self
                if settings.clipboardCheckmark(command) == true { entry.state = .on }
                entry.representedObject = command.rawValue
                menu.addItem(entry)
            }
        }
        item.submenu = menu
        return item
    }

    @objc private func clipboardClicked(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let command = ClipboardCommand(rawValue: name) else {
            return
        }
        if command == .applications { onClipboardRules?() }
        clipboardSettings?.performClipboardCommand(command)
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.minimumWidth = 244
        let hints = shortcutHints()
        menu.addItem(.sectionHeader(title: "快捷短语"))
        let search = menuItem("搜索短语", #selector(toggleClicked), symbol: "magnifyingglass")
        search.badge = hints.search.map(NSMenuItemBadge.init(string:))
        menu.addItem(search)
        if !quickGroups.isEmpty { menu.addItem(quickPhrasesItem()) }
        menu.addItem(menuItem(.manage, #selector(manageClicked)))
        if let clipboardSettings { menu.addItem(clipboardItem(clipboardSettings)) }

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "截图工具"))
        let capture = menuItem(.captureArea, #selector(captureAreaClicked))
        capture.badge = hints.capture.map(NSMenuItemBadge.init(string:))
        menu.addItem(capture)
        menu.addItem(menuItem(.captureScrolling, #selector(captureScrollingClicked)))

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "应用"))
        menu.addItem(menuItem(.settings, #selector(settingsClicked)))
        menu.addItem(menuItem("打开数据文件夹", #selector(openDataFolderClicked), symbol: "folder"))
        menu.addItem(menuItem(.about, #selector(aboutClicked)))
        if onCheckForUpdates != nil {
            menu.addItem(menuItem(.checkForUpdates, #selector(checkForUpdatesClicked)))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(.quit, #selector(quitClicked)))
        return menu
    }

    @objc private func buttonClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp, let button {
            makeContextMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
        } else {
            onToggle?()
        }
    }

    @objc private func toggleClicked() { onToggle?() }
    @objc private func captureAreaClicked() { onCaptureArea?() }
    @objc private func captureScrollingClicked() { onCaptureScrolling?() }
    @objc private func manageClicked() { onManage?() }
    @objc private func settingsClicked() { onSettings?() }
    @objc private func openDataFolderClicked() { onOpenDataFolder?() }
    @objc private func aboutClicked() { onAbout?() }
    @objc private func checkForUpdatesClicked() { onCheckForUpdates?() }
    @objc private func quitClicked() { NSApp.terminate(nil) }

    @objc private func quickFillClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        onQuickFill?(id)
    }
}
