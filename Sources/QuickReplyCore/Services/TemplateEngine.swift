import Foundation

public struct TemplateResult: Equatable {
    public var text: String
    public var customVariables: [String]

    public init(text: String, customVariables: [String]) {
        self.text = text
        self.customVariables = customVariables
    }
}

public enum TemplateEngine {
    public static let builtins: Set<String> = ["date", "time", "datetime", "clipboard"]

    /// Expands {date}, {time}, {datetime}, {clipboard} and values supplied by the caller.
    /// Any other {name} is reported in `customVariables` and left untouched until a value is supplied.
    public static func expand(
        _ template: String,
        date: Date = Date(),
        clipboard: String? = nil,
        values: [String: String] = [:],
        locale: Locale = Locale(identifier: "zh_CN")
    ) -> TemplateResult {
        guard let regex = try? NSRegularExpression(pattern: "\\{([^{}]+)\\}") else {
            return TemplateResult(text: template, customVariables: [])
        }
        let nsTemplate = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: nsTemplate.length))

        let dateFormatter = DateFormatter()
        dateFormatter.locale = locale
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter()
        timeFormatter.locale = locale
        timeFormatter.dateFormat = "HH:mm"

        struct Item {
            let range: NSRange
            let name: String
            let replacement: String?
        }

        let items: [Item] = matches.map { match in
            let name = nsTemplate.substring(with: match.range(at: 1))
            let replacement: String?
            switch name {
            case "date": replacement = dateFormatter.string(from: date)
            case "time": replacement = timeFormatter.string(from: date)
            case "datetime": replacement = dateFormatter.string(from: date) + " " + timeFormatter.string(from: date)
            case "clipboard": replacement = clipboard ?? ""
            default: replacement = values[name]
            }
            return Item(range: match.range, name: name, replacement: replacement)
        }

        var custom: [String] = []
        for item in items where item.replacement == nil {
            if !custom.contains(item.name) { custom.append(item.name) }
        }

        var result = template
        for item in items.reversed() {
            guard let replacement = item.replacement,
                let range = Range(item.range, in: result)
            else { continue }
            result.replaceSubrange(range, with: replacement)
        }
        return TemplateResult(text: result, customVariables: custom)
    }
}
