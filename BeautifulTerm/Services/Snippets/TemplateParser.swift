import Foundation

/// A variable declared inside a snippet template.
///
/// Supported syntax inside `{{ … }}`:
/// - `{{name}}`                 plain text input
/// - `{{name:default value}}`   input with a default
/// - `{{name|a,b,c}}`           picker with fixed choices (first is default)
/// - `{{!name}}`                secret (secure field, masked in previews)
/// - `{{~name}}`                raw: value is inserted without shell quoting
/// - `{{host.ip}}`, `{{host.user}}`, `{{host.port}}`, `{{host.name}}`  built-ins filled from the host
/// Modifiers can be combined: `{{!~token}}`.
struct TemplateVariable: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        case text
        case choice([String])
        case builtin
    }

    var name: String
    var kind: Kind
    var defaultValue: String?
    var isSecret: Bool
    var isRaw: Bool

    var id: String { name }

    var isBuiltin: Bool { if case .builtin = kind { return true } else { return false } }

    var choices: [String] {
        if case .choice(let c) = kind { return c }
        return []
    }

    /// A humanised label: `db_name` → "Db name", `databaseName` → "Database name".
    var label: String {
        var out = ""
        for (i, ch) in name.enumerated() {
            if ch == "_" || ch == "-" || ch == "." { out.append(" "); continue }
            if i > 0, ch.isUppercase, let last = out.last, last != " " { out.append(" ") }
            out.append(i == 0 ? Character(ch.uppercased()) : Character(ch.lowercased()))
        }
        return out
    }
}

/// A parsed snippet template: an ordered list of literal and variable segments.
struct Template: Sendable, Equatable {
    enum Segment: Sendable, Equatable {
        case literal(String)
        case variable(TemplateVariable)
    }

    var segments: [Segment]

    /// Unique variables in order of first appearance. When the same name is used
    /// more than once, the first occurrence that carries a default/choices wins.
    var variables: [TemplateVariable] {
        var seen: [String: Int] = [:]
        var result: [TemplateVariable] = []
        for case .variable(let v) in segments {
            if let idx = seen[v.name] {
                var existing = result[idx]
                if existing.defaultValue == nil, v.defaultValue != nil { existing.defaultValue = v.defaultValue }
                if existing.choices.isEmpty, !v.choices.isEmpty { existing.kind = v.kind }
                existing.isSecret = existing.isSecret || v.isSecret
                result[idx] = existing
            } else {
                seen[v.name] = result.count
                result.append(v)
            }
        }
        return result
    }

    /// Variables the user must fill in (built-ins are resolved from the host).
    var inputVariables: [TemplateVariable] { variables.filter { !$0.isBuiltin } }
}

enum TemplateParser {
    static let builtinNames: Set<String> = ["host.ip", "host.user", "host.port", "host.name"]

    static func parse(_ source: String) -> Template {
        var segments: [Template.Segment] = []
        var literal = ""
        var i = source.startIndex

        func flushLiteral() {
            if !literal.isEmpty { segments.append(.literal(literal)); literal = "" }
        }

        while i < source.endIndex {
            if source[i...].hasPrefix("{{"),
               let close = source.range(of: "}}", range: source.index(i, offsetBy: 2)..<source.endIndex) {
                let inner = String(source[source.index(i, offsetBy: 2)..<close.lowerBound])
                if let variable = parseVariable(inner) {
                    flushLiteral()
                    segments.append(.variable(variable))
                    i = close.upperBound
                    continue
                }
            }
            literal.append(source[i])
            i = source.index(after: i)
        }
        flushLiteral()
        return Template(segments: segments)
    }

    /// Parses the inside of `{{ … }}`. Returns nil when it isn't a valid variable,
    /// in which case the braces are kept as literal text (e.g. docker's `{{json .}}`).
    static func parseVariable(_ rawInner: String) -> TemplateVariable? {
        var inner = Substring(rawInner.trimmingCharacters(in: .whitespaces))
        var isSecret = false
        var isRaw = false
        while let first = inner.first, first == "!" || first == "~" {
            if first == "!" { isSecret = true } else { isRaw = true }
            inner = inner.dropFirst()
        }

        var namePart = inner
        var kind: TemplateVariable.Kind = .text
        var defaultValue: String?

        if let pipe = inner.firstIndex(of: "|") {
            namePart = inner[..<pipe]
            let choices = inner[inner.index(after: pipe)...]
                .split(separator: ",", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !choices.isEmpty else { return nil }
            kind = .choice(choices)
            defaultValue = choices.first
        } else if let colon = inner.firstIndex(of: ":") {
            namePart = inner[..<colon]
            defaultValue = String(inner[inner.index(after: colon)...])
        }

        let name = namePart.trimmingCharacters(in: .whitespaces)
        guard isValidName(name) else { return nil }
        if builtinNames.contains(name) { kind = .builtin }
        return TemplateVariable(name: name, kind: kind, defaultValue: defaultValue, isSecret: isSecret, isRaw: isRaw)
    }

    private static func isValidName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first,
              CharacterSet.letters.contains(first) || first == "_" else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

enum SnippetRenderer {
    /// Context for resolving `host.*` built-ins.
    struct HostContext: Sendable {
        var name: String
        var hostname: String
        var user: String
        var port: Int
    }

    /// Renders the template with the given values.
    /// - Parameter maskSecrets: replace secret values with `••••` (for previews).
    static func render(
        _ template: Template,
        values: [String: String],
        host: HostContext? = nil,
        maskSecrets: Bool = false
    ) -> String {
        var out = ""
        for segment in template.segments {
            switch segment {
            case .literal(let s):
                out += s
            case .variable(let v):
                var value = resolve(v, values: values, host: host)
                if maskSecrets && v.isSecret && !value.isEmpty {
                    out += "••••••"
                    continue
                }
                if !v.isRaw && !v.isBuiltin { value = shellQuote(value) }
                out += value
            }
        }
        return out
    }

    static func resolve(_ v: TemplateVariable, values: [String: String], host: HostContext?) -> String {
        if v.isBuiltin, let host {
            switch v.name {
            case "host.ip": return host.hostname
            case "host.user": return host.user
            case "host.port": return String(host.port)
            case "host.name": return host.name
            default: break
            }
        }
        if let given = values[v.name], !given.isEmpty { return given }
        return v.defaultValue ?? ""
    }

    /// Names of required variables that still have no value.
    static func missing(_ template: Template, values: [String: String]) -> [String] {
        template.inputVariables
            .filter { (values[$0.name] ?? $0.defaultValue ?? "").isEmpty }
            .map(\.name)
    }

    /// POSIX shell quoting. Leaves "safe" words untouched for readability.
    static func shellQuote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./-_")
        if s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
