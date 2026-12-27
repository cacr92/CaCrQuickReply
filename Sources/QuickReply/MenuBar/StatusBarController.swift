import AppKit
import Foundation

/// One group in the status menu's direct-fill submenu, mirroring the groups
/// and order shown in the manager sidebar.
struct QuickPhraseGroup {
    let title: String
    let phrases: [(title: String, id: UUID)]
}

final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem?

    var onToggle: (() -> Void)?
    var onManage: (() -> Void)?
    var onSettings: (() -> Void)?
    var onOpenDataFolder: (() -> Void)?
    var onAbout: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onCaptureArea: (() -> Void)?
    var onCaptureScrolling: (() -> Void)?
    var onQuickFill: ((UUID) -> Void)?
    /// Groups with their phrases, shown as a direct-fill submenu.
    var quickGroups: [QuickPhraseGroup] = []
    /// Menu title hint for the current trigger; the menu is rebuilt on each right click.
    var triggerDescription: () -> String = { "搜索浮层" }

    var button: NSStatusBarButton? { statusItem?.button }

    func install() {
        guard statusItem == nil else { return }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button { configureButton(button) }
        #if QUICKREPLY_UI_TEST
            MainActor.assumeIsolated { deferInitialStatusBarResize(button?.window) }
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

    deinit {
        // NSStatusBar keeps the item forever unless removed explicitly.
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    private func menuItem(_ title: String, _ action: Selector, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    private func menuItem(_ command: AppMenuCommand, _ action: Selector) -> NSMenuItem {
        menuItem(command.title, action, symbol: command.symbol)
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let showTitle = triggerDescription()

        menu.addItem(menuItem(showTitle, #selector(toggleClicked), symbol: "magnifyingglass"))
        if !quickGroups.isEmpty {
            let quickItem = NSMenuItem(title: "常用短语", action: nil, keyEquivalent: "")
            quickItem.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
            let submenu = NSMenu()
            for group in quickGroups {
                let groupItem = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
                groupItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                let groupMenu = NSMenu()
                for phrase in group.phrases {
                    let item = NSMenuItem(
                        title: phrase.title, action: #selector(quickFillClicked(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = phrase.id.uuidString
                    groupMenu.addItem(item)
                }
                groupItem.submenu = groupMenu
                submenu.addItem(groupItem)
            }
            quickItem.submenu = submenu
            menu.addItem(quickItem)
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(.captureArea, #selector(captureAreaClicked)))
        menu.addItem(menuItem(.captureScrolling, #selector(captureScrollingClicked)))
        menu.addItem(.separator())
        menu.addItem(menuItem(.manage, #selector(manageClicked)))
        menu.addItem(menuItem(.settings, #selector(settingsClicked)))
        menu.addItem(.separator())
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
