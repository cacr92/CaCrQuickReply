import AppKit

final class StatusBarController: NSObject {
    let statusItem: NSStatusItem

    var onToggle: (() -> Void)?
    var onManage: (() -> Void)?
    var onSettings: (() -> Void)?

    var button: NSStatusBarButton? { statusItem.button }

    private lazy var contextMenu: NSMenu = {
        let menu = NSMenu()
        menu.addItem(makeMenuItem("管理短语…", #selector(manageClicked)))
        menu.addItem(makeMenuItem("设置…", #selector(settingsClicked)))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("退出 QuickReply", #selector(quitClicked)))
        return menu
    }()

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "QuickReply")
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(buttonClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    deinit {
        // NSStatusBar keeps the item forever unless removed explicitly.
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func makeMenuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func buttonClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            if let button {
                contextMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
            }
        } else {
            onToggle?()
        }
    }

    @objc private func manageClicked() { onManage?() }
    @objc private func settingsClicked() { onSettings?() }
    @objc private func quitClicked() { NSApp.terminate(nil) }
}
