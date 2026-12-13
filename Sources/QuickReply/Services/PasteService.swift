import AppKit
import Carbon.HIToolbox
import CombineSchedulers
import CoreGraphics
import QuickReplyCore

/// Fills text into whatever input has focus by temporarily replacing the
/// clipboard with the text and simulating ⌘V, then restoring the clipboard.
final class PasteService {
    var onPasteBlocked: (() -> Void)?
    var onPasteFailed: (() -> Void)?
    /// The clipboard could not be snapshotted, so filling would risk losing it.
    var onClipboardUnavailable: (() -> Void)?
    /// Writing the phrase failed and restoring the snapshot failed too, so the
    /// original clipboard is gone.
    var onPasteRollbackFailed: (() -> Void)?
    /// The paste succeeded but the original clipboard could not be restored.
    var onClipboardRestoreFailed: (() -> Void)?
    /// Reports the change count of each pasteboard write we make, so clipboard
    /// history can skip exactly our own writes instead of a wall-clock window.
    var onPasteboardWrite: ((Int) -> Void)?

    private let pasteboard: NSPasteboard
    private let checkAccess: () -> Bool
    private let requestAccess: () -> Bool
    private let postKey: (CGKeyCode, CGEventFlags) -> Void
    private let write: (NSPasteboard, [NSPasteboardItem]) -> Bool
    private let captureBackup: (NSPasteboard) -> PasteboardBackup?
    private let restoreBackup: (PasteboardBackup, NSPasteboard) -> Bool
    private let scheduler: AnySchedulerOf<DispatchQueue>
    /// Snapshot from the last fill whose restore is still pending. A second
    /// fill within that window must reuse it instead of snapshotting our own
    /// pasted text, or the user's original clipboard is lost for good.
    private var pendingRestore: (changeCount: Int, backup: PasteboardBackup)?

    var hasPostEventAccess: Bool { checkAccess() }

    /// Current clipboard text through the injected pasteboard (tests use a private one).
    var pasteboardString: String? { pasteboard.string(forType: .string) }

    /// Clipboard text as the user left it. While our own paste is pending
    /// restore the live pasteboard holds that phrase, so `{clipboard}` must
    /// expand from the snapshot instead of feeding the previous fill back.
    var clipboardTemplateString: String? {
        if let pending = pendingRestore, pasteboard.changeCount == pending.changeCount {
            return pending.backup.string
        }
        return pasteboard.string(forType: .string)
    }

    init(
        pasteboard: NSPasteboard = .general,
        checkAccess: @escaping () -> Bool = { AccessibilityPermission.hasAccess() },
        requestAccess: @escaping () -> Bool = { AccessibilityPermission.requestIfNeeded() },
        postKey: @escaping (CGKeyCode, CGEventFlags) -> Void = { keyCode, flags in
            // A pinned UI-test grant exercises the fill pipeline; never type
            // into whatever app happens to be frontmost during an automated run.
            guard UITestMode.postEventAccessOverride() == nil else { return }
            PasteService.postKeyToSystem(keyCode, flags)
        },
        write: @escaping (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) },
        captureBackup: @escaping (NSPasteboard) -> PasteboardBackup? = {
            PasteboardBackup.capture(from: $0)
        },
        restoreBackup: @escaping (PasteboardBackup, NSPasteboard) -> Bool = {
            $0.restore(to: $1)
        },
        scheduler: AnySchedulerOf<DispatchQueue> = .main
    ) {
        self.pasteboard = pasteboard
        self.checkAccess = checkAccess
        self.requestAccess = requestAccess
        self.postKey = postKey
        self.write = write
        self.captureBackup = captureBackup
        self.restoreBackup = restoreBackup
        self.scheduler = scheduler
    }

    @discardableResult
    func fill(
        _ text: String,
        rtfData: Data? = nil,
        imageData: Data? = nil,
        pressEnter: Bool,
        restoreClipboard: Bool,
        restoreDelay: TimeInterval
    ) -> Bool {
        // Preflight can report false even though the grant is in place, so a
        // granted request must let the fill continue instead of showing the guide.
        if !AccessibilityPermission.ensure(hasAccess: checkAccess, requestAccess: requestAccess) {
            onPasteBlocked?()
            return false
        }

        // Capture even when the user disabled automatic restore: a failed write
        // must still put the original clipboard back instead of leaving it empty.
        // Without a complete snapshot, replacing the clipboard could lose the
        // original for good, so refuse instead of clearing it first.
        let rollback: PasteboardBackup?
        let expectedChangeCount: Int?
        if let pending = pendingRestore, pasteboard.changeCount == pending.changeCount {
            rollback = pending.backup
            // The reused snapshot predates our first write; the board version
            // that makes it valid is the one the pending restore recorded.
            expectedChangeCount = pending.changeCount
        } else {
            rollback = captureBackup(pasteboard)
            expectedChangeCount = rollback?.changeCount
        }
        guard let rollback else {
            onClipboardUnavailable?()
            return false
        }
        let backup = restoreClipboard ? rollback : nil

        let item = NSPasteboardItem()
        var itemBuilt = true
        // Attachment-only phrases must not put an empty string in front of the
        // payload, or apps that ignore RTF/image paste nothing.
        if !text.isEmpty || (rtfData == nil && imageData == nil) {
            itemBuilt = item.setString(text, forType: .string) && itemBuilt
        }
        if let rtfData {
            itemBuilt = item.setData(rtfData, forType: .rtf) && itemBuilt
        }
        if let imageData {
            itemBuilt =
                item.setData(imageData, forType: Self.imagePasteboardType(for: imageData))
                && itemBuilt
        }
        guard itemBuilt else {
            onPasteFailed?()
            return false
        }
        let writtenChangeCount: Int
        switch PasteboardTransaction.replace(
            pasteboard, with: [item], backup: rollback, expectedChangeCount: expectedChangeCount,
            write: write, restore: restoreBackup)
        {
        case .writeFailedRolledBack:
            // Put the user's clipboard back rather than leaving it cleared.
            onPasteboardWrite?(pasteboard.changeCount)
            onPasteFailed?()
            return false
        case .writeFailedAndLostBackup:
            // Both writes failed: report the lost clipboard, not the fill.
            onPasteRollbackFailed?()
            return false
        case .clipboardChanged:
            // Another app wrote the clipboard after our snapshot; overwriting
            // it would lose that newer content, so abort the fill.
            onPasteFailed?()
            return false
        case .written(let changeCount):
            writtenChangeCount = changeCount
        }
        // Remember our write so a later external change (screenshot copy, etc.)
        // wins over the scheduled restore instead of being clobbered.
        onPasteboardWrite?(writtenChangeCount)
        // Track this snapshot until its restore runs. When restore is off the
        // text is meant to stay, so any older pending snapshot is obsolete.
        if let backup {
            pendingRestore = (writtenChangeCount, backup)
        } else {
            pendingRestore = nil
        }

        postKey(Self.commandVKeyCode, .maskCommand)  // ⌘V

        var totalDelay = max(restoreDelay, 0.15)
        if pressEnter {
            scheduler.schedule(after: scheduler.now.advanced(by: .seconds(0.06))) { [weak self] in
                self?.postKey(36, [])  // Return
            }
            totalDelay += 0.06
        }
        if let backup {
            let pasteboard = pasteboard
            scheduler.schedule(after: scheduler.now.advanced(by: .seconds(totalDelay))) {
                [weak self] in
                // Someone else replaced the clipboard while we waited; keep it.
                guard let self else { return }
                guard pasteboard.changeCount == writtenChangeCount else {
                    self.clearPendingRestore(matching: writtenChangeCount)
                    return
                }
                if self.restoreBackup(backup, pasteboard) {
                    self.onPasteboardWrite?(pasteboard.changeCount)
                } else {
                    self.onClipboardRestoreFailed?()
                }
                self.clearPendingRestore(matching: writtenChangeCount)
            }
        }
        return true
    }

    private func clearPendingRestore(matching changeCount: Int) {
        if pendingRestore?.changeCount == changeCount {
            pendingRestore = nil
        }
    }

    /// Best-effort restore for app termination, where the scheduled block will
    /// never fire. Returns false when there is nothing to restore or the
    /// clipboard changed since our write (that newer content must survive).
    @discardableResult
    func restorePendingClipboardIfNeeded() -> Bool {
        guard let pending = pendingRestore else { return false }
        pendingRestore = nil
        guard pasteboard.changeCount == pending.changeCount else { return false }
        let restored = restoreBackup(pending.backup, pasteboard)
        if restored {
            onPasteboardWrite?(pasteboard.changeCount)
        }
        return restored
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

    /// Virtual key codes are layout-dependent: code 9 is only V on a US
    /// layout. Resolve the character through the active keyboard layout, with
    /// the ANSI code as a last-resort fallback.
    static func keyCode(for character: Character) -> CGKeyCode? {
        guard
            let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let layoutPointer = TISGetInputSourceProperty(
                source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = unsafeBitCast(layoutPointer, to: CFData.self)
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
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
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

    static func postKeyToSystem(_ keyCode: CGKeyCode, _ flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        down?.flags = flags
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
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
        guard let settingsURL else { return }
        NSWorkspace.shared.open(settingsURL)
    }

    static func ensure(hasAccess: () -> Bool, requestAccess: () -> Bool) -> Bool {
        hasAccess() || requestAccess()
    }
}
