import Darwin
import Foundation

// The runner and test app must both refuse direct launches on a physical desktop.
enum UITestHost {
    static let root = "/tmp/CaCrQuickReply-UITests-\(getuid())"
    static let prefix = "QuickReplyUITest-"

    static var model: String {
        var bytes = [CChar](repeating: 0, count: 128)
        var size = bytes.count
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(cString: bytes)
    }

    static func allowsLaunch(model: String, support: String?) -> Bool {
        guard model.range(of: #"\AVirtualMac[0-9]+,[0-9]+\z"#, options: .regularExpression) != nil,
            let support, support.hasPrefix(root + "/" + prefix)
        else { return false }
        let suffix = support.dropFirst(root.count + 1 + prefix.count)
        guard let id = UUID(uuidString: String(suffix.prefix(36))) else { return false }
        // The lock-failure test deliberately uses the run's JSON file as its parent.
        return suffix == id.uuidString || suffix == id.uuidString + "/phrases.json"
    }
}
