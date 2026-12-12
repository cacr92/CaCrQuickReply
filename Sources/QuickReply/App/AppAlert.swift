import AppKit

/// One place for the alert boilerplate every prompt repeats. Callers keep
/// their own presentation (modal vs. `ModalAlertPresenter`) and accessory views.
enum AppAlert {
    static func make(
        message: String,
        informative: String? = nil,
        buttons: [String],
        escapeCancels: Bool = false
    ) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        if let informative { alert.informativeText = informative }
        for title in buttons { alert.addButton(withTitle: title) }
        // AppKit assigns no shortcut to a second button, so bind Esc explicitly.
        if escapeCancels { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        return alert
    }

    @discardableResult
    static func run(
        message: String,
        informative: String? = nil,
        buttons: [String],
        escapeCancels: Bool = false
    ) -> NSApplication.ModalResponse {
        make(
            message: message, informative: informative, buttons: buttons,
            escapeCancels: escapeCancels
        ).runModal()
    }
}
