import AppKit
import KeyboardShortcuts

final class StatusBarController: NSObject {
    let statusItem: NSStatusItem

    var onToggle: (() -> Void)?
    var onManage: (() -> Void)?
    var onSettings: (() -> Void)?
    var onOpenDataFolder: (() -> Void)?
    var onAbout: (() -> Void)?

    var button: NSStatusBarButton? { statusItem.button }

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "QuickReply")
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(buttonClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "QuickReply：左键搜索短语，右键更多"
        }
    }

    deinit {
        // NSStatusBar keeps the item forever unless removed explicitly.
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func menuItem(_ title: String, _ action: Selector, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        // Shortcut.description is main-actor isolated; status menus are built on main.
        let shortcutHint = MainActor.assumeIsolated {
            KeyboardShortcuts.getShortcut(for: .togglePeek)?.description
        }
        let showTitle = shortcutHint.map { "搜索浮层（\($0)）" } ?? "搜索浮层"

        menu.addItem(menuItem(showTitle, #selector(toggleClicked), symbol: "magnifyingglass"))
        menu.addItem(.separator())
        menu.addItem(menuItem("管理短语…", #selector(manageClicked), symbol: "list.bullet.rectangle"))
        menu.addItem(menuItem("设置…", #selector(settingsClicked), symbol: "gearshape"))
        menu.addItem(.separator())
        menu.addItem(menuItem("打开数据文件夹", #selector(openDataFolderClicked), symbol: "folder"))
        menu.addItem(menuItem("关于 QuickReply", #selector(aboutClicked), symbol: "info.circle"))
        menu.addItem(.separator())
        menu.addItem(menuItem("退出 QuickReply", #selector(quitClicked), symbol: "power"))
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
    @objc private func manageClicked() { onManage?() }
    @objc private func settingsClicked() { onSettings?() }
    @objc private func openDataFolderClicked() { onOpenDataFolder?() }
    @objc private func aboutClicked() { onAbout?() }
    @objc private func quitClicked() { NSApp.terminate(nil) }
}
