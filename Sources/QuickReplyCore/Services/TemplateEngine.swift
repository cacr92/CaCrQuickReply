import Foundation

public struct TemplateResult: Equatable {
    public var text: String
    public var customVariables: [String]
    /// Defaults declared as `{name=default}`, used to prefill the prompt.
    public var defaults: [String: String]

    public init(text: String, customVariables: [String], defaults: [String: String] = [:]) {
        self.text = text
        self.customVariables = customVariables
        self.defaults = defaults
    }
}

public enum TemplateEngine {
    public static let builtins: Set<String> = ["date", "time", "datetime", "clipboard"]

    /// Expands `{date}`, `{date:yyyy年M月d日}`, `{time}`, `{datetime}`,
    /// `{clipboard}` and values supplied by the caller. Any other `{name}` or
    /// `{name=默认值}` is reported in `customVariables` (with its default) and
    /// left untouched until a value is supplied.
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

        struct Item {
            let range: NSRange
            let name: String
            let replacement: String?
            let defaultValue: String?
        }

        let items: [Item] = matches.map { match in
            let rawName = nsTemplate.substring(with: match.range(at: 1))
            if let builtin = parseBuiltin(rawName) {
                return Item(
                    range: match.range,
                    name: builtin.name,
                    replacement: builtinReplacement(
                        builtin.name,
                        format: builtin.format,
                        date: date,
                        clipboard: clipboard,
                        locale: locale
                    ),
                    defaultValue: nil
                )
            }
            let custom = parseCustom(rawName)
            return Item(
                range: match.range,
                name: custom.name,
                replacement: values[custom.name],
                defaultValue: custom.defaultValue
            )
        }

        var custom: [String] = []
        var defaults: [String: String] = [:]
        for item in items where item.replacement == nil {
            if !custom.contains(item.name) { custom.append(item.name) }
            if let value = item.defaultValue { defaults[item.name] = value }
        }

        var result = template
        for item in items.reversed() {
            guard let replacement = item.replacement,
                let range = Range(item.range, in: result)
            else { continue }
            result.replaceSubrange(range, with: replacement)
        }
        return TemplateResult(text: result, customVariables: custom, defaults: defaults)
    }

    /// Cheap check so callers do not read the whole pasteboard for templates
    /// that never use `{clipboard}`. `{clipboard:…}` is accepted by `expand`,
    /// so it must count too or the placeholder silently expands to nothing.
    public static func usesClipboard(_ template: String) -> Bool {
        template.contains("{clipboard}") || template.contains("{clipboard:")
    }

    private static func parseBuiltin(_ raw: String) -> (name: String, format: String?)? {
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let name = String(parts[0])
        guard builtins.contains(name) else { return nil }
        guard name != "clipboard" else { return (name, nil) }
        let format = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
        return (name, format)
    }

    private static func parseCustom(_ raw: String) -> (name: String, defaultValue: String?) {
        let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let name = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultValue = parts.count > 1 ? String(parts[1]) : nil
        return (name.isEmpty ? raw : name, defaultValue)
    }

    private static func builtinReplacement(
        _ name: String,
        format: String?,
        date: Date,
        clipboard: String?,
        locale: Locale
    ) -> String? {
        switch name {
        case "date":
            return formatted(date, format: format ?? "yyyy-MM-dd", locale: locale)
        case "time":
            return formatted(date, format: format ?? "HH:mm", locale: locale)
        case "datetime":
            // A custom format describes the whole output; appending HH:mm
            // again duplicated the time in `{datetime:yyyy-MM-dd HH:mm}`.
            return formatted(date, format: format ?? "yyyy-MM-dd HH:mm", locale: locale)
        case "clipboard":
            return clipboard ?? ""
        default:
            return nil
        }
    }

    private static func formatted(_ date: Date, format: String, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
