import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import CoreGraphics
import QuickReplyCore

/// Fills text into whatever input has focus by clearing the clipboard, writing
/// the text and simulating ⌘V. The previous clipboard is neither backed up nor
/// restored, so an oversized clipboard can never block filling.
final class PasteService {
    var onPasteBlocked: (() -> Void)?
    var describeTarget: (pid_t) -> FillReport.Target? = { _ in nil }
    private(set) var lastAttempt: FillReport?

    func record(_ outcome: FillReport.Outcome, target: pid_t?, focus: FillReport.Focus = .unknown) {
        lastAttempt = FillReport(target: target.flatMap(describeTarget), focus: focus, outcome: outcome)
    }

    // Installed only by the production delegate. Tests never inspect external applications.
    var focusedElement: (pid_t) -> CFTypeRef? = { _ in nil }
    enum Failure: String {
        case templateTooLarge = "模板展开后超过 1 MiB，未填入。请缩短变量、剪贴板内容或模板正文后重试。"
        case invalidForm = "表单无法展开。请检查字段类型、选项、条件引用和结束标记。"
        case changedTemplateInput = "填写期间剪贴板发生变化，已保留新内容。请重新打开短语。"
        case clipboard = "无法写入剪贴板。请稍后重新填入。"
        case pasteKey = "内容已复制到剪贴板。请回到原输入框，按 ⌘V 粘贴。"
        case returnKey = "已发送粘贴指令。请先检查输入框中的内容，再决定是否按回车。"

        var title: String { self == .returnKey ? "未能自动按回车" : "填入失败" }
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
    private let scheduler: AppScheduler

    var hasPostEventAccess: Bool { checkAccess() }

    /// Clipboard text for `{clipboard}` templates, read before the fill clears the board.
    struct TemplateInput {
        let text: String?
        let markers: Set<NSPasteboard.PasteboardType>
        let version: Int
    }

    func templateIsCurrent(_ version: Int) -> Bool { pasteboard.changeCount == version }

    func copyRecognizedText(_ text: String, expectedVersion: Int) {
        do {
            let version = try ScreenshotService.copyRecognizedText(
                text, to: pasteboard, expectedChangeCount: expectedVersion)
            onPasteboardWrite?(version)
        } catch ScreenshotError.clipboardChanged {
            onPasteFailed?(.changedTemplateInput)
        } catch {
            onPasteFailed?(.clipboard)
        }
    }

    var clipboardTemplate: TemplateInput? {
        let version = pasteboard.changeCount
        let text = pasteboard.string(forType: .string)
        let markers = ClipboardPrivacy.templateMarkers(for: pasteboard.types ?? [])
        guard pasteboard.changeCount == version else { return nil }
        return TemplateInput(text: text, markers: text?.isEmpty == false ? markers : [], version: version)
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
        scheduler: AppScheduler = .main
    ) {
        self.pasteboard = pasteboard
        self.checkAccess = checkAccess
        self.requestAccess = requestAccess
        self.postKey = postKey
        self.write = write
        self.scheduler = scheduler
    }

    /// Explicit copy never requests event access, evaluates a template or sends a key.
    func copy(_ text: String, rtfData: Data? = nil, imageData: Data? = nil) -> Bool {
        let version = pasteboard.changeCount
        guard let item = Self.makeItem(text, rtfData, imageData, markers: []),
            case .written(let written) = PasteboardTransaction.replace(
                pasteboard, with: [item], expectedChangeCount: version, write: write)
        else { return false }
        onPasteboardWrite?(written)
        return true
    }

    private static func makeItem(
        _ text: String, _ rtfData: Data?, _ imageData: Data?, markers: Set<NSPasteboard.PasteboardType>
    ) -> NSPasteboardItem? {
        guard !text.isEmpty || rtfData?.isEmpty == false || imageData?.isEmpty == false else { return nil }
        let item = NSPasteboardItem()
        // An empty string representation hides the other formats in some receiving apps.
        if !text.isEmpty, !item.setString(text, forType: .string) { return nil }
        if let rtfData, !rtfData.isEmpty, !item.setData(rtfData, forType: .rtf) { return nil }
        if let imageData, !imageData.isEmpty, !item.setData(imageData, forType: imagePasteboardType(for: imageData)) {
            return nil
        }
        for type in markers where !item.setData(Data(), forType: type) { return nil }
        return item
    }

    @discardableResult
    func fill(
        _ text: String,
        rtfData: Data? = nil,
        imageData: Data? = nil,
        markers: Set<NSPasteboard.PasteboardType> = [],
        pressEnter: Bool,
        requireVerifiedFocus: Bool = false,
        targetPID: pid_t? = nil,
        expectedFocus: CFTypeRef? = nil,
        templateVersion: Int? = nil,
        targetIsCurrent: @escaping () -> Bool = { true },
        returnIsCurrent: @escaping () -> Bool = { true }
    ) -> Bool {
        // Empty template output must never submit an existing draft.
        guard !text.isEmpty || rtfData?.isEmpty == false || imageData?.isEmpty == false else {
            return false
        }
        func stop(
            _ outcome: FillReport.Outcome, focus: FillReport.Focus = .unknown, failure: Failure? = nil
        ) -> Bool {
            record(outcome, target: targetPID, focus: focus)
            if let failure { onPasteFailed?(failure) }
            return false
        }
        // Preflight can report false even though the grant is in place, so a
        // granted request must let the fill continue instead of showing the guide.
        if !AccessibilityPermission.ensure(hasAccess: checkAccess, requestAccess: requestAccess) {
            guard targetIsCurrent() else { return stop(.cancelled) }
            record(.blocked, target: targetPID)
            onPasteBlocked?()
            return false
        }

        guard let item = Self.makeItem(text, rtfData, imageData, markers: markers) else {
            return stop(.writeFailed, failure: .clipboard)
        }

        guard targetIsCurrent() else { return stop(.cancelled) }
        var confirmedFocus = expectedFocus != nil
        if let expectedFocus, let targetPID {
            let version = pasteboard.changeCount
            let current = focusedElement(targetPID)
            if let current, !CFEqual(current, expectedFocus) { return stop(.focusChanged, focus: .changed) }
            if current == nil { confirmedFocus = false }
            guard targetIsCurrent() else { return stop(.cancelled) }
            guard pasteboard.changeCount == version else { return stop(.clipboardChanged) }
        }
        if let templateVersion, !templateIsCurrent(templateVersion) {
            return stop(.clipboardChanged, failure: .changedTemplateInput)
        }
        let writtenVersion: Int
        switch PasteboardTransaction.replace(
            pasteboard, with: [item], expectedChangeCount: templateVersion, write: write)
        {
        case .written(let version):
            writtenVersion = version
        case .clipboardChanged:
            return stop(.clipboardChanged)
        case .writeFailed:
            return stop(.writeFailed, failure: .clipboard)
        }
        onPasteboardWrite?(writtenVersion)

        let key = Self.commandVKeyCode
        guard targetIsCurrent() else { return stop(.copied) }
        guard pasteboard.changeCount == writtenVersion else { return stop(.clipboardChanged) }
        let observed = pressEnter || expectedFocus != nil ? targetPID.flatMap(focusedElement) : nil
        if let expectedFocus, let observed, !CFEqual(expectedFocus, observed) {
            return stop(.copied, focus: .changed)
        }
        if pressEnter || expectedFocus != nil {
            guard targetIsCurrent() else { return stop(.copied) }
            guard pasteboard.changeCount == writtenVersion else { return stop(.clipboardChanged) }
        }
        let originalFocus = expectedFocus ?? observed
        let focus: FillReport.Focus = confirmedFocus && observed != nil ? .same : .unknown
        guard postKey(key, .maskCommand) else {
            return stop(.copied, focus: focus, failure: .pasteKey)
        }
        if pressEnter && (!requireVerifiedFocus || (confirmedFocus && observed != nil)) {
            scheduler.schedule(after: scheduler.now.advanced(by: .seconds(0.06))) { [weak self] in
                guard let self, returnIsCurrent(), targetIsCurrent(),
                    self.pasteboard.changeCount == writtenVersion
                else { return }
                if let originalFocus, let targetPID {
                    let current = self.focusedElement(targetPID)
                    if requireVerifiedFocus && current == nil { return }
                    if let current, !CFEqual(originalFocus, current) { return }
                    guard returnIsCurrent(), targetIsCurrent(), self.pasteboard.changeCount == writtenVersion else {
                        return
                    }
                }
                if !self.postKey(36, []) { self.onPasteFailed?(.returnKey) }
            }
        }
        record(.sent, target: targetPID, focus: focus)
        return true
    }

    static func currentFocus(in pid: pid_t) -> CFTypeRef? {
        TargetAccess.read(in: pid) { pid in
            let app = AXUIElementCreateApplication(pid)
            guard AXUIElementSetMessagingTimeout(app, 0.03) == .success else { return nil }
            var element: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &element) == .success,
                let element, CFGetTypeID(element) == AXUIElementGetTypeID()
            else { return nil }
            return element
        }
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
