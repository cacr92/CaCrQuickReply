import AppKit
import Combine

final class ClipboardHistory: ObservableObject {
    @Published private(set) var items: [String] = []

    private let pasteboard: NSPasteboard
    private var timer: Timer?
    private var lastChangeCount: Int
    private var suppressUntil = Date.distantPast
    private let maxItems = 50

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        lastChangeCount = pasteboard.changeCount
    }

    deinit {
        // The block holds self weakly, but the repeating timer itself would
        // keep firing after release unless invalidated here.
        timer?.invalidate()
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        // Tolerance lets the system coalesce wakeups instead of polling exactly.
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Ignores pasteboard changes for a while (used while we paste a phrase,
    /// so our own writes don't end up in the history).
    func suppress(for seconds: TimeInterval) {
        suppressUntil = Date().addingTimeInterval(seconds)
    }

    func remove(_ text: String) {
        items.removeAll { $0 == text }
    }

    func clear() {
        items.removeAll()
    }

    /// Polls the pasteboard for new content. Internal so tests can drive it
    /// without a run loop.
    func refresh() {
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount
        guard Date() >= suppressUntil else { return }
        guard let string = pasteboard.string(forType: .string),
            !string.isEmpty,
            string != items.first
        else { return }
        items.removeAll { $0 == string }
        items.insert(string, at: 0)
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
    }
}
