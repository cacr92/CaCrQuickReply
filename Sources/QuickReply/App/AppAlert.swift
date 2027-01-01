import AppKit

/// One place for the alert boilerplate every prompt repeats. Callers keep
/// their own presentation (modal vs. `ModalAlertPresenter`) and accessory views.
@MainActor
enum AppAlert {
    static func make(
        message: String,
        informative: String? = nil,
        buttons: [String],
        destructive: Bool = false
    ) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        if let informative { alert.informativeText = informative }
        for title in buttons { alert.addButton(withTitle: title) }
        // Our two-button prompts end in Cancel or Later, which AppKit may not recognize in Chinese.
        if alert.buttons.count == 2 { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        if destructive, let action = alert.buttons.first {
            action.hasDestructiveAction = true
            action.keyEquivalent = ""
        }
        return alert
    }

    @discardableResult
    static func run(
        message: String,
        informative: String? = nil,
        buttons: [String],
        destructive: Bool = false
    ) -> NSApplication.ModalResponse {
        make(
            message: message, informative: informative, buttons: buttons,
            destructive: destructive
        ).runModal()
    }
}
