import AppKit
import Foundation

final class StatusBarController: NSObject {
    let statusItem: NSStatusItem

    var onToggle: (() -> Void)?
    var onManage: (() -> Void)?
    var onSettings: (() -> Void)?
    var onOpenDataFolder: (() -> Void)?
    var onAbout: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onCaptureArea: (() -> Void)?
    var onCaptureScrolling: (() -> Void)?
    var onQuickFill: ((UUID) -> Void)?
    /// Favorites/recent phrases shown as a direct-fill submenu.
    var quickPhrases: [(title: String, id: UUID)] = []
    /// Menu title hint for the current trigger; the menu is rebuilt on each right click.
    var triggerDescription: () -> String = { "搜索浮层" }

    var button: NSStatusBarButton? { statusItem.button }

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: AppInfo.displayName)
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(buttonClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "\(AppInfo.displayName)：左键搜索短语，右键更多"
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

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let showTitle = triggerDescription()

        menu.addItem(menuItem(showTitle, #selector(toggleClicked), symbol: "magnifyingglass"))
        if !quickPhrases.isEmpty {
            let quickItem = NSMenuItem(title: "常用短语", action: nil, keyEquivalent: "")
            quickItem.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
            let submenu = NSMenu()
            for phrase in quickPhrases {
                let item = NSMenuItem(
                    title: phrase.title, action: #selector(quickFillClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = phrase.id.uuidString
                submenu.addItem(item)
            }
            quickItem.submenu = submenu
            menu.addItem(quickItem)
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("截图…", #selector(captureAreaClicked), symbol: "camera.viewfinder"))
        menu.addItem(menuItem("长截图…", #selector(captureScrollingClicked), symbol: "arrow.down.to.line"))
        menu.addItem(.separator())
        menu.addItem(menuItem("管理短语…", #selector(manageClicked), symbol: "list.bullet.rectangle"))
        menu.addItem(menuItem("设置…", #selector(settingsClicked), symbol: "gearshape"))
        menu.addItem(.separator())
        menu.addItem(menuItem("打开数据文件夹", #selector(openDataFolderClicked), symbol: "folder"))
        menu.addItem(menuItem("关于 \(AppInfo.displayName)", #selector(aboutClicked), symbol: "info.circle"))
        if onCheckForUpdates != nil {
            menu.addItem(
                menuItem("检查更新…", #selector(checkForUpdatesClicked), symbol: "arrow.triangle.2.circlepath"))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("退出 \(AppInfo.displayName)", #selector(quitClicked), symbol: "power"))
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
