import Foundation

extension TemplateEngine {
    /// Only opted-in templates interpret directives. Each response visits the same flat list without recursion.
    public struct Form {
        public static let prefix = "{#表单}"

        public struct Field: Identifiable, Equatable {
            public enum Kind: Equatable {
                case text, multiline
                case choice([String])
                case toggle, date, time, number
            }

            public let name: String
            public let kind: Kind
            public let initial: String
            public var id: String { name }

            public var dateFormat: String? {
                switch kind {
                case .date: return "yyyy-MM-dd"
                case .time: return "HH:mm"
                default: return nil
                }
            }

            public func date(from value: String) -> Date? {
                guard let dateFormat else { return nil }
                let formatter = Self.formatter(dateFormat)
                guard let parsed = formatter.date(from: value), formatter.string(from: parsed) == value else {
                    return nil
                }
                return parsed
            }

            public func value(for date: Date) -> String {
                guard let dateFormat else { return initial }
                return Self.formatter(dateFormat).string(from: date)
            }

            fileprivate static func formatter(_ format: String) -> DateFormatter {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = format
                return formatter
            }

            fileprivate func accepts(_ value: String) -> Bool {
                switch kind {
                case .text, .multiline: return true
                case .toggle: return value == "是" || value == "否"
                case .choice(let options): return options.contains(value)
                case .number:
                    return value.isEmpty
                        || value.range(of: #"^[+-]?[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil
                case .date, .time: return date(from: value) != nil
                }
            }
        }

        public enum Problem: Error, Equatable {
            case invalidSyntax, tooLarge, unavailableClipboard
            case invalidValue(String)
        }

        public struct State {
            public fileprivate(set) var text = ""
            public fileprivate(set) var fields: [Field] = []
            public fileprivate(set) var values: [String: String] = [:]
            public fileprivate(set) var problem: Problem?
            public fileprivate(set) var usesClipboard = false

            fileprivate mutating func append(_ part: String) {
                guard problem == nil else { return }
                guard part.utf8.count <= TemplateEngine.maximumFillBytes - text.utf8.count else {
                    problem = .tooLarge
                    return
                }
                text += part
            }
        }

        private enum Step {
            case literal(String)
            case clipboard
            case input(Field, output: Bool)
            case condition(String, equals: String, inverted: Bool)
            case end
        }

        private let steps: [Step]
        private let definitions: [String: Field]

        public init(
            _ source: String, date: Date = Date(), locale: Locale = Locale(identifier: "zh_CN"),
            allowPlainTemplate: Bool = false
        ) throws {
            let structured = source.hasPrefix(Self.prefix)
            guard structured || allowPlainTemplate else { throw Problem.invalidSyntax }
            // A legacy template can repeat a name and declare its default only on the last occurrence.
            let legacyDefaults = structured ? [:] : TemplateEngine.expandForFill(source, date: date)?.defaults ?? [:]
            var steps: [Step] = []
            var definitions: [String: Field] = [:]
            var depth = 0
            func add(_ field: Field, output: Bool = true) throws {
                guard TemplateEngine.isValidVariableName(field.name),
                    !TemplateEngine.builtins.contains(field.name),
                    field.accepts(field.initial),
                    definitions[field.name].map({ $0 == field }) ?? true
                else { throw Problem.invalidSyntax }
                definitions[field.name] = field
                steps.append(.input(field, output: output))
            }
            let body = structured ? String(source.dropFirst(Self.prefix.count)) : source
            try TemplateEngine.visit(body) { token in
                switch token {
                case .literal(let text): steps.append(.literal(text))
                case .builtin("clipboard", _): steps.append(.clipboard)
                case .builtin(let name, let format):
                    let value = TemplateEngine.builtinReplacement(
                        name, format: format, date: date, clipboard: nil, locale: locale)
                    steps.append(.literal(value ?? ""))
                case .placeholder("#结束") where structured:
                    guard depth > 0 else { throw Problem.invalidSyntax }
                    depth -= 1
                    steps.append(.end)
                case .placeholder(let raw) where structured && raw.hasPrefix("#"):
                    let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    guard parts.count == 2 else { throw Problem.invalidSyntax }
                    let argument = String(parts[1])
                    if parts[0] == "#如果" {
                        guard let separator = argument.firstIndex(of: "=") else { throw Problem.invalidSyntax }
                        let left = argument[..<separator]
                        let inverted = left.hasSuffix("!")
                        let name = String(inverted ? left.dropLast() : left)
                        guard definitions[name] != nil else { throw Problem.invalidSyntax }
                        let value = String(argument[argument.index(after: separator)...])
                        steps.append(.condition(name, equals: value, inverted: inverted))
                        depth += 1
                    } else if parts[0] == "#可选" {
                        try add(Field(name: argument, kind: .toggle, initial: "否"), output: false)
                        steps.append(.condition(argument, equals: "是", inverted: false))
                        depth += 1
                    } else {
                        try add(Self.field(type: parts[0], argument: argument, date: date))
                    }
                case .placeholder(let raw):
                    let variable = TemplateEngine.parseCustom(raw)
                    if !TemplateEngine.isValidVariableName(variable.name) {
                        steps.append(.literal("{" + raw + "}"))
                    } else if !structured {
                        try add(Field(name: variable.name, kind: .text, initial: legacyDefaults[variable.name] ?? ""))
                    } else if let field = definitions[variable.name], variable.defaultValue == nil {
                        try add(field)
                    } else {
                        try add(Field(name: variable.name, kind: .text, initial: variable.defaultValue ?? ""))
                    }
                }
            }
            guard depth == 0 else { throw Problem.invalidSyntax }
            self.steps = steps
            self.definitions = definitions
        }

        private static func field(type: Substring, argument: String, date: Date) throws -> Field {
            if type == "#选择" {
                let parts = argument.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                let options = Array(parts.dropFirst())
                guard let name = parts.first, options.count >= 2, !options.contains(""),
                    Set(options).count == options.count
                else { throw Problem.invalidSyntax }
                return Field(name: name, kind: .choice(options), initial: options[0])
            }
            let variable = TemplateEngine.parseCustom(argument)
            let kind: Field.Kind
            let value: String
            switch type {
            case "#单行":
                kind = .text
                value = ""
            case "#多行":
                kind = .multiline
                value = ""
            case "#勾选":
                kind = .toggle
                value = "否"
            case "#日期":
                kind = .date
                value = Field.formatter("yyyy-MM-dd").string(from: date)
            case "#时间":
                kind = .time
                value = Field.formatter("HH:mm").string(from: date)
            case "#数值":
                kind = .number
                value = ""
            default: throw Problem.invalidSyntax
            }
            return Field(name: variable.name, kind: kind, initial: variable.defaultValue ?? value)
        }

        public func defines(_ name: String) -> Bool {
            definitions[name] != nil
        }

        public func restoredValues(_ previous: [String: String]) -> [String: String] {
            previous.filter { definitions[$0.key]?.accepts($0.value) == true }
        }

        public func evaluate(_ values: [String: String], clipboard: () -> String? = { "" }) -> State {
            var result = State()
            var active = true
            var parents: [Bool] = []
            var copied: String?
            for step in steps {
                switch step {
                case .end: active = parents.removeLast()
                case .condition(let name, let expected, let inverted):
                    parents.append(active)
                    // A hidden control is absent, including in a negative comparison.
                    active = active && (result.values[name].map { ($0 == expected) != inverted } ?? false)
                case _ where !active: continue
                case .literal(let part): result.append(part)
                case .clipboard:
                    if !result.usesClipboard {
                        copied = clipboard()
                        result.usesClipboard = true
                        if copied == nil { result.problem = .unavailableClipboard }
                    }
                    result.append(copied ?? "")
                case .input(let field, let output):
                    let value = values[field.name] ?? field.initial
                    if result.values[field.name] == nil {
                        result.fields.append(field)
                        result.values[field.name] = value
                        if !field.accepts(value) { result.problem = .invalidValue(field.name) }
                    }
                    if output { result.append(value) }
                }
            }
            if result.problem != nil { result.text = "" }
            return result
        }

        func result(values: [String: String], clipboard: String?) -> TemplateResult? {
            let state = evaluate(values) { clipboard ?? "" }
            guard state.problem == nil else { return nil }
            let missing = state.fields.map(\.name).filter { values[$0] == nil }
            return TemplateResult(
                text: state.text, customVariables: missing, defaults: state.values.filter { values[$0.key] == nil })
        }
    }
}
