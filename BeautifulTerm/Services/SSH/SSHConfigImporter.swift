import Foundation

/// A host entry discovered in `~/.ssh/config`.
struct SSHConfigEntry: Equatable, Identifiable, Sendable {
    var alias: String
    var hostname: String
    var user: String?
    var port: Int?
    var identityFile: String?
    var proxyJump: String?

    var id: String { alias }
}

/// Minimal OpenSSH client config parser: handles `Host` blocks (skipping wildcard
/// patterns), `Match` blocks (skipped), `Include` (with globs, relative to ~/.ssh)
/// and both `Key value` and `Key=value` forms. Global `Host *` values act as defaults.
enum SSHConfigImporter {
    static var defaultPath: String { NSHomeDirectory() + "/.ssh/config" }

    static func load(path: String = defaultPath) -> [SSHConfigEntry] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return parse(text, baseDir: (path as NSString).deletingLastPathComponent, depth: 0)
    }

    static func parse(_ text: String, baseDir: String = NSHomeDirectory() + "/.ssh", depth: Int = 0) -> [SSHConfigEntry] {
        var entries: [SSHConfigEntry] = []
        var globals: [String: String] = [:]
        var currentAliases: [String] = []
        var current: [String: String] = [:]
        var inMatch = false
        var inGlobalHost = false

        func flush() {
            for alias in currentAliases {
                let hostname = current["hostname"] ?? alias
                entries.append(SSHConfigEntry(
                    alias: alias,
                    hostname: hostname,
                    user: current["user"],
                    port: current["port"].flatMap(Int.init),
                    identityFile: current["identityfile"].map(expandTilde),
                    proxyJump: current["proxyjump"]))
            }
            currentAliases = []
            current = [:]
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let (key, value) = splitKeyValue(line) else { continue }

            switch key {
            case "host":
                flush()
                inMatch = false
                let patterns = value.split(separator: " ").map(String.init)
                inGlobalHost = patterns.contains("*")
                currentAliases = patterns.filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") }
            case "match":
                flush()
                inMatch = true
                inGlobalHost = false
            case "include":
                guard depth < 8 else { continue }
                flush()
                for pattern in value.split(separator: " ") {
                    var p = expandTilde(String(pattern))
                    if !p.hasPrefix("/") { p = baseDir + "/" + p }
                    for file in glob(p) {
                        if let t = try? String(contentsOfFile: file, encoding: .utf8) {
                            entries.append(contentsOf: parse(t, baseDir: baseDir, depth: depth + 1))
                        }
                    }
                }
            default:
                if inMatch { continue }
                if inGlobalHost || currentAliases.isEmpty {
                    if globals[key] == nil { globals[key] = value }
                } else if current[key] == nil {
                    // First obtained value wins, like OpenSSH.
                    current[key] = value
                }
            }
        }
        flush()

        // Apply `Host *` / top-level defaults.
        return entries.map { e in
            var e = e
            if e.user == nil { e.user = globals["user"] }
            if e.port == nil { e.port = globals["port"].flatMap(Int.init) }
            if e.identityFile == nil { e.identityFile = globals["identityfile"].map(expandTilde) }
            return e
        }
    }

    private static func splitKeyValue(_ line: String) -> (String, String)? {
        let scalars = line.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" })
        guard let sep = scalars else { return nil }
        let key = line[..<sep].lowercased()
        var value = line[sep...].trimmingCharacters(in: CharacterSet(charactersIn: " \t="))
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value.isEmpty ? nil : (key, value)
    }

    static func expandTilde(_ p: String) -> String {
        p.hasPrefix("~") ? NSHomeDirectory() + p.dropFirst() : p
    }

    private static func glob(_ pattern: String) -> [String] {
        guard pattern.contains("*") || pattern.contains("?") else {
            return FileManager.default.fileExists(atPath: pattern) ? [pattern] : []
        }
        var gt = glob_t()
        defer { globfree(&gt) }
        guard Darwin.glob(pattern, 0, nil, &gt) == 0 else { return [] }
        return (0..<Int(gt.gl_matchc)).compactMap { gt.gl_pathv[$0].flatMap { String(cString: $0) } }
    }
}
