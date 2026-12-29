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
    private static let tokenPattern = try? NSRegularExpression(pattern: #"\{\{|\{([^{}]+)\}|[{}]"#)
    public static let builtins: Set<String> = ["date", "time", "datetime", "clipboard"]

    /// Expands `{date}`, `{date:yyyy年M月d日}`, `{time}`, `{datetime}`,
    /// `{clipboard}` and values supplied by the caller. Any other `{name}` or
    /// `{name=默认值}` is reported in `customVariables` (with its default) and
    /// left untouched until a value is supplied. `{{` and `}}` produce literal
    /// braces, and brace groups that do not name a variable stay verbatim so
    /// JSON or code snippets survive.
    public static func expand(
        _ template: String,
        date: Date = Date(),
        clipboard: String? = nil,
        values: [String: String] = [:],
        locale: Locale = Locale(identifier: "zh_CN")
    ) -> TemplateResult {
        render(template, date: date, clipboard: clipboard, values: values, locale: locale) { _, _ in }
    }

    public static let maximumFillBytes = 1_048_576
    private enum ExpansionError: Error { case tooLarge }

    /// A nil result stops the entire fill. With no values, collect prompts without
    /// charging their placeholder syntax or prefill defaults to the final output.
    public static func expandForFill(
        _ template: String, clipboard: String? = nil, values: [String: String]? = nil
    ) -> TemplateResult? {
        var used = 0
        var hasSubstitution = false
        return try? render(
            template, date: Date(), clipboard: clipboard, values: values,
            locale: Locale(identifier: "zh_CN")
        ) { part, substitution in
            hasSubstitution = hasSubstitution || substitution
            let bytes = part.utf8.count
            if hasSubstitution && bytes > maximumFillBytes - used { throw ExpansionError.tooLarge }
            used += bytes
        }
    }

    private static func render(
        _ template: String, date: Date, clipboard: String?, values: [String: String]?, locale: Locale,
        check: (String, Bool) throws -> Void
    ) rethrows -> TemplateResult {
        guard let regex = tokenPattern else {
            return TemplateResult(text: template, customVariables: [])
        }
        let nsTemplate = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: nsTemplate.length))

        var text = ""
        func append(_ part: String, substitution: Bool = false) throws {
            try check(part, substitution)
            text += part
        }
        enum Brace { case literal, escaped }
        var openings: [Brace] = []
        var cursor = 0
        var custom: [String] = []
        var defaults: [String: String] = [:]
        for match in matches {
            guard match.range.location >= cursor else { continue }
            try append(
                nsTemplate.substring(
                    with: NSRange(location: cursor, length: match.range.location - cursor)))
            cursor = match.range.location + match.range.length
            let token = nsTemplate.substring(with: match.range)
            switch token {
            case "{{":
                openings.append(.escaped)
                try append("{")
            case "{":
                openings.append(.literal)
                try append("{")
            case "}":
                // Adjacent closers can belong to distinct nested objects, even around a placeholder.
                if openings.popLast() != .literal, cursor < nsTemplate.length, nsTemplate.character(at: cursor) == 125 {
                    cursor += 1
                }
                try append("}")
            default:
                let rawName = nsTemplate.substring(with: match.range(at: 1))
                if let builtin = parseBuiltin(rawName) {
                    try append(
                        builtinReplacement(
                            builtin.name,
                            format: builtin.format,
                            date: date,
                            clipboard: clipboard,
                            locale: locale
                        ) ?? "", substitution: true)
                    continue
                }
                let variable = parseCustom(rawName)
                // Not every `{...}` is a placeholder; `{"a": 1}` and
                // `{ return x; }` are literal text.
                guard isValidVariableName(variable.name) else {
                    try append(token)
                    continue
                }
                if let value = values?[variable.name] {
                    try append(value, substitution: true)
                } else {
                    if !custom.contains(variable.name) { custom.append(variable.name) }
                    if let defaultValue = variable.defaultValue {
                        defaults[variable.name] = defaultValue
                    }
                    try append(values == nil ? "" : token, substitution: true)
                }
            }
        }
        try append(nsTemplate.substring(from: cursor))
        return TemplateResult(text: text, customVariables: custom, defaults: defaults)
    }

    /// Cheap check so callers do not read the whole pasteboard for templates
    /// that never use `{clipboard}`. `{clipboard:…}` is accepted by `expand`,
    /// so it must count too or the placeholder silently expands to nothing.
    public static func usesClipboard(_ template: String) -> Bool {
        guard template.contains("{clipboard"), let regex = tokenPattern else { return false }
        let source = template as NSString
        return regex.matches(in: template, range: NSRange(location: 0, length: source.length)).contains { match in
            let name = match.range(at: 1)
            return name.location != NSNotFound && parseBuiltin(source.substring(with: name))?.name == "clipboard"
        }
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

    /// Only plain names can be placeholders; quotes, spaces, punctuation and
    /// path separators all indicate literal braces from JSON or code.
    private static func isValidVariableName(_ name: String) -> Bool {
        !name.isEmpty
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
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
