import Foundation

/// Where an `ssh` command (or `user@host:port`) points.
struct SSHTarget: Equatable {
    var user: String?
    var host: String
    var port: Int?
    var identityFile: String?
}

/// Reads the destination out of what people paste: `ssh -i key -p 2222 ubuntu@1.2.3.4`,
/// `ubuntu@1.2.3.4:2222`, `ssh://ubuntu@host` or a bare host name.
enum SSHCommandParser {
    /// ssh options that take a value (`-p 22`, `-p22`).
    private static let optionsWithValue = Set("BbcDEeFIiJLlmOoPpQRSWw".map { $0 })

    static func parse(_ text: String) -> SSHTarget? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("ssh://") {
            guard let url = URL(string: trimmed), let link = SSHLink(url: url) else { return nil }
            return SSHTarget(user: link.user, host: link.host, port: link.port)
        }

        var tokens = tokenize(trimmed)
        if tokens.first == "ssh" { tokens.removeFirst() }
        var target = SSHTarget(host: "")
        var destination: String?
        var i = 0
        while i < tokens.count {
            let t = tokens[i]
            i += 1
            if t == "--" {
                if i < tokens.count, destination == nil { destination = tokens[i] }
                break
            }
            guard t.hasPrefix("-"), t.count > 1 else {
                if destination == nil { destination = t }
                // Anything after the destination is the remote command.
                break
            }
            // Flags can be grouped (`-tA`); the first one taking a value consumes the rest.
            let chars = Array(t.dropFirst())
            for (j, c) in chars.enumerated() where optionsWithValue.contains(c) {
                var value = String(chars[(j + 1)...])
                if value.isEmpty {
                    guard i < tokens.count else { return nil }
                    value = tokens[i]
                    i += 1
                }
                apply(option: c, value: value, to: &target)
                break
            }
        }
        guard let destination, var parsed = parseDestination(destination) else { return nil }
        // -l and -p win over user@ and :port only when those are absent (as in ssh).
        parsed.user = parsed.user ?? target.user
        parsed.port = parsed.port ?? target.port
        parsed.identityFile = target.identityFile
        return parsed
    }

    private static func apply(option: Character, value: String, to target: inout SSHTarget) {
        switch option {
        case "p": target.port = Int(value).flatMap { (1...65535).contains($0) ? $0 : nil }
        case "l": target.user = value
        case "i": target.identityFile = value
        case "o":
            let parts = value.split(maxSplits: 1, whereSeparator: { $0 == "=" || $0 == " " }).map(String.init)
            guard parts.count == 2 else { return }
            switch parts[0].lowercased() {
            case "port": target.port = Int(parts[1])
            case "user": target.user = parts[1]
            case "identityfile": target.identityFile = parts[1]
            default: break
            }
        default: break
        }
    }

    /// `user@host`, `user@host:port`, `[::1]:22`, `host`.
    static func parseDestination(_ text: String) -> SSHTarget? {
        var rest = Substring(text)
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
            if user?.isEmpty == true { return nil }
        }
        var host = String(rest)
        var port: Int?
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return nil }
            let after = host[host.index(after: close)...]
            if after.hasPrefix(":") { port = Int(after.dropFirst()) }
            host = String(host[host.index(after: host.startIndex)..<close])
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            port = Int(host[host.index(after: colon)...])
            host = String(host[..<colon])
        }
        guard !host.isEmpty, !host.hasPrefix("-"),
              host.range(of: #"^[A-Za-z0-9._:%-]+$"#, options: .regularExpression) != nil else { return nil }
        if let u = user, u.range(of: #"^[A-Za-z0-9._@-]+$"#, options: .regularExpression) == nil || u.hasPrefix("-") { return nil }
        if let p = port, !(1...65535).contains(p) { return nil }
        return SSHTarget(user: user, host: host, port: port)
    }

    /// Splits on spaces, honouring single and double quotes and backslashes.
    static func tokenize(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quote: Character?
        var escaped = false
        var inToken = false
        for c in text {
            if escaped { current.append(c); escaped = false; inToken = true; continue }
            if c == "\\" && quote != "'" { escaped = true; continue }
            if let q = quote {
                if c == q { quote = nil } else { current.append(c) }
                continue
            }
            if c == "'" || c == "\"" { quote = c; inToken = true; continue }
            if c == " " || c == "\t" {
                if inToken { out.append(current); current = ""; inToken = false }
                continue
            }
            current.append(c)
            inToken = true
        }
        if inToken { out.append(current) }
        return out
    }

    /// Whether text typed into a search box looks like an address rather than a search.
    static func looksLikeAddress(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("ssh ") || t.lowercased().hasPrefix("ssh://") || (t.contains("@") && parse(t) != nil)
    }
}

/// Private keys in ~/.ssh, found by their header line only.
enum SSHKeyFinder {
    static func privateKeys(in dir: String = NSHomeDirectory() + "/.ssh") -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        let preferred = ["id_ed25519", "id_ecdsa", "id_rsa"]
        let keys = names.filter { name in
            guard !name.hasSuffix(".pub"), !name.hasPrefix("."), !["config", "known_hosts", "authorized_keys"].contains(name)
            else { return false }
            return isPrivateKey(atPath: dir + "/" + name)
        }
        return keys.sorted { a, b in
            let ia = preferred.firstIndex(of: a) ?? preferred.count, ib = preferred.firstIndex(of: b) ?? preferred.count
            return ia != ib ? ia < ib : a < b
        }
        .map { "~/.ssh/" + $0 }
    }

    /// Reads at most the first 64 bytes: enough for `-----BEGIN … PRIVATE KEY-----`.
    static func isPrivateKey(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 64)) ?? Data()
        let text = String(decoding: head, as: UTF8.self)
        return text.hasPrefix("-----BEGIN") && text.contains("PRIVATE KEY")
    }
}
