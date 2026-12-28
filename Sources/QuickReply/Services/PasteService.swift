import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CombineSchedulers
import CoreGraphics
import QuickReplyCore

/// Fills text into whatever input has focus by clearing the clipboard, writing
/// the text and simulating ⌘V. The previous clipboard is neither backed up nor
/// restored, so an oversized clipboard can never block filling.
final class PasteService {
    var onPasteBlocked: (() -> Void)?
    // Installed only by the production delegate. Tests never inspect external applications.
    var focusedElement: (pid_t) -> CFTypeRef? = { _ in nil }
    enum Failure: String {
        case clipboard = "无法把要填入的内容写入剪贴板，剪贴板可能正被其他应用占用，请重试。"
        case pasteKey = "无法生成粘贴按键，内容已写入剪贴板，请手动粘贴。"
        case returnKey = "已发送粘贴按键，但无法生成回车按键，请先检查输入框。"
    }

    var onPasteFailed: ((Failure) -> Void)?
    /// Reports the change count of each pasteboard write we make, so clipboard
    /// history can skip exactly our own writes instead of a wall-clock window.
    var onPasteboardWrite: ((Int) -> Void)?

    private let pasteboard: NSPasteboard
    private let checkAccess: () -> Bool
    private let requestAccess: () -> Bool
    private let postKey: (CGKeyCode, CGEventFlags) -> Bool
    private let write: (NSPasteboard, [NSPasteboardItem]) -> Bool
    private let scheduler: AnySchedulerOf<DispatchQueue>

    var hasPostEventAccess: Bool { checkAccess() }

    /// Clipboard text for `{clipboard}` templates, read before the fill clears the board.
    var clipboardTemplate: (text: String?, markers: Set<NSPasteboard.PasteboardType>)? {
        let version = pasteboard.changeCount
        let text = pasteboard.string(forType: .string)
        let markers = PasteboardBackup.markerTypes.intersection(pasteboard.types ?? [])
        guard pasteboard.changeCount == version else { return nil }
        return (text, text?.isEmpty == false ? markers : [])
    }

    init(
        pasteboard: NSPasteboard = UITestMode.pasteboard,
        checkAccess: @escaping () -> Bool = { AccessibilityPermission.hasAccess() },
        requestAccess: @escaping () -> Bool = { AccessibilityPermission.requestIfNeeded() },
        postKey: @escaping (CGKeyCode, CGEventFlags) -> Bool = { keyCode, flags in
            // A pinned UI-test grant exercises the fill pipeline; never type
            // into whatever app happens to be frontmost during an automated run.
            guard !UITestMode.isActive() else { return true }
            return PasteService.postKeyToSystem(keyCode, flags)
        },
        write: @escaping (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) },
        scheduler: AnySchedulerOf<DispatchQueue> = .main
    ) {
        self.pasteboard = pasteboard
        self.checkAccess = checkAccess
        self.requestAccess = requestAccess
        self.postKey = postKey
        self.write = write
        self.scheduler = scheduler
    }

    @discardableResult
    func fill(
        _ text: String,
        rtfData: Data? = nil,
        imageData: Data? = nil,
        markers: Set<NSPasteboard.PasteboardType> = [],
        pressEnter: Bool,
        targetPID: pid_t? = nil,
        expectedFocus: CFTypeRef? = nil,
        targetIsCurrent: @escaping () -> Bool = { true },
        returnIsCurrent: @escaping () -> Bool = { true }
    ) -> Bool {
        // Empty template output must never submit an existing draft.
        guard !text.isEmpty || rtfData?.isEmpty == false || imageData?.isEmpty == false else {
            return false
        }
        // Preflight can report false even though the grant is in place, so a
        // granted request must let the fill continue instead of showing the guide.
        if !AccessibilityPermission.ensure(hasAccess: checkAccess, requestAccess: requestAccess) {
            onPasteBlocked?()
            return false
        }

        let item = NSPasteboardItem()
        var itemBuilt = true
        // Attachment-only phrases must not put an empty string in front of the
        // payload, or apps that ignore RTF/image paste nothing.
        if !text.isEmpty {
            itemBuilt = item.setString(text, forType: .string) && itemBuilt
        }
        if let rtfData, !rtfData.isEmpty {
            itemBuilt = item.setData(rtfData, forType: .rtf) && itemBuilt
        }
        if let imageData, !imageData.isEmpty {
            itemBuilt =
                item.setData(imageData, forType: Self.imagePasteboardType(for: imageData))
                && itemBuilt
        }
        for type in markers {
            itemBuilt = item.setData(Data(), forType: type) && itemBuilt
        }
        guard itemBuilt else {
            onPasteFailed?(.clipboard)
            return false
        }

        // Discard the old clipboard outright instead of snapshotting it: a
        // snapshot over 256 MB used to refuse every fill until the user
        // manually cleared the clipboard.
        guard targetIsCurrent() else { return false }
        if let expectedFocus, let targetPID {
            let version = pasteboard.changeCount
            if let current = focusedElement(targetPID), !CFEqual(current, expectedFocus) { return false }
            guard targetIsCurrent(), pasteboard.changeCount == version else { return false }
        }
        let writtenVersion = pasteboard.clearContents()
        guard pasteboard.changeCount == writtenVersion else { return false }
        guard write(pasteboard, [item]) else {
            onPasteFailed?(.clipboard)
            return false
        }
        guard pasteboard.changeCount == writtenVersion else { return false }
        onPasteboardWrite?(writtenVersion)

        let key = Self.commandVKeyCode
        guard targetIsCurrent(), pasteboard.changeCount == writtenVersion else { return false }
        let observed = pressEnter || expectedFocus != nil ? targetPID.flatMap(focusedElement) : nil
        if let expectedFocus, let observed, !CFEqual(expectedFocus, observed) { return false }
        if pressEnter || expectedFocus != nil, !targetIsCurrent() || pasteboard.changeCount != writtenVersion {
            return false
        }
        let originalFocus = expectedFocus ?? observed
        guard postKey(key, .maskCommand) else {
            onPasteFailed?(.pasteKey)
            return false
        }
        if pressEnter {
            scheduler.schedule(after: scheduler.now.advanced(by: .seconds(0.06))) { [weak self] in
                guard let self, returnIsCurrent(), targetIsCurrent(),
                    self.pasteboard.changeCount == writtenVersion
                else { return }
                if let originalFocus, let targetPID {
                    // Missing AX support is inconclusive. Suppress Return only for a confirmed change.
                    if let current = self.focusedElement(targetPID), !CFEqual(originalFocus, current) { return }
                    guard returnIsCurrent(), targetIsCurrent(), self.pasteboard.changeCount == writtenVersion else {
                        return
                    }
                }
                if !self.postKey(36, []) { self.onPasteFailed?(.returnKey) }
            }
        }
        return true
    }

    static func currentFocus(in pid: pid_t) -> CFTypeRef? {
        guard pid > 0, !UITestMode.isActive(), AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(app, 0.03) == .success else { return nil }
        var element: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &element) == .success,
            let element, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return nil }
        return element
    }

    /// New phrases store PNG; older saves may still carry TIFF bytes.
    static func imagePasteboardType(for data: Data) -> NSPasteboard.PasteboardType {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        return data.starts(with: pngSignature) ? .png : .tiff
    }

    /// ⌘V's key resolved from the active layout; ANSI 9 is the last resort.
    /// Resolved per call so a layout switch while running still sends the
    /// current V key, and tests read the same value the fill path posts.
    static var commandVKeyCode: CGKeyCode { keyCode(for: "v") ?? 9 }

    /// Dvorak–QWERTY ⌘ changes its key map when Command is held.
    static func keyCode(
        for character: Character,
        source: TISInputSource? = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
    ) -> CGKeyCode? {
        guard
            let source,
            let layoutPointer = TISGetInputSourceProperty(
                source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        defer { withExtendedLifetime(source) {} }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }
        let layout = UnsafePointer<UCKeyboardLayout>(OpaquePointer(bytes))
        let target = String(character).lowercased()

        for code in 0..<128 {
            var deadKeyState: UInt32 = 0
            var characters = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(
                layout,
                UInt16(code),
                UInt16(kUCKeyActionDown),
                UInt32(cmdKey >> 8),
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
            guard status == noErr, length > 0 else { continue }
            let typed = String(utf16CodeUnits: characters, count: length).lowercased()
            if typed == target { return CGKeyCode(code) }
        }
        return nil
    }

    static func postKeyToSystem(
        _ keyCode: CGKeyCode, _ flags: CGEventFlags,
        make: (CGEventSource?, CGKeyCode, Bool) -> CGEvent? = {
            CGEvent(keyboardEventSource: $0, virtualKey: $1, keyDown: $2)
        },
        post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }
    ) -> Bool {
        // Create both halves before posting either. CGEvent.post has no delivery receipt.
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = make(source, keyCode, true), let up = make(source, keyCode, false) else {
            return false
        }
        down.flags = flags
        up.flags = flags
        post(down)
        post(up)
        return true
    }
}

/// `CGPreflightPostEventAccess()` can report false while the grant is already
/// in place, so the request's answer is authoritative for explicit checks.
enum AccessibilityPermission {
    static var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    /// A pinned UI-test answer wins; production falls back to preflight.
    static func hasAccess(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        UITestMode.postEventAccessOverride(environment: environment) ?? CGPreflightPostEventAccess()
    }

    /// Never raises a TCC dialog during an automated run; the guide still shows.
    static func requestIfNeeded(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard !UITestMode.isActive(environment: environment) else { return false }
        return CGRequestPostEventAccess()
    }

    static func openSettings() {
        guard !UITestMode.isActive(), let settingsURL else { return }
        NSWorkspace.shared.open(settingsURL)
    }

    static func ensure(hasAccess: () -> Bool, requestAccess: () -> Bool) -> Bool {
        hasAccess() || requestAccess()
    }
}
