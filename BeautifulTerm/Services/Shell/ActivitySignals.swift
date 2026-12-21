import Foundation

/// Progress a running program reported or that was read from its output.
struct CommandProgress: Equatable {
    enum Source: Equatable { case reported, inferred }
    /// 0...1, or nil while the amount is unknown (indeterminate).
    var fraction: Double?
    var source: Source
    var failed = false
    var paused = false
}

/// Watches the raw output stream for ConEmu-style progress reports
/// (`ESC ] 9 ; 4 ; state ; percent BEL|ST`), which cargo, winget, systemd and
/// others emit. SwiftTerm draws its own bar for them; this only reads along,
/// keeping sequences that are split between reads.
struct ProgressSequenceScanner {
    struct Report: Equatable {
        /// 0 remove, 1 set, 2 error, 3 indeterminate, 4 paused.
        var state: Int
        var percent: Int?
    }

    private var carry: [UInt8] = []
    private static let prefix: [UInt8] = [0x1B, 0x5D, 0x39, 0x3B, 0x34] // ESC ] 9 ; 4
    private static let maxBody = 16

    mutating func scan(_ bytes: ArraySlice<UInt8>) -> [Report] {
        // Fast path: nothing pending and no ESC in this read.
        if carry.isEmpty && !bytes.contains(0x1B) { return [] }
        let data = carry + bytes
        carry = []
        var reports: [Report] = []
        var i = data.startIndex
        while i < data.endIndex {
            guard data[i] == 0x1B else { i += 1; continue }
            let remaining = data.endIndex - i
            let prefixLength = min(remaining, Self.prefix.count)
            guard data[i ..< i + prefixLength].elementsEqual(Self.prefix[0 ..< prefixLength]) else { i += 1; continue }
            if remaining < Self.prefix.count { carry = Array(data[i...]); break }
            // Body runs to BEL or ESC \.
            var j = i + Self.prefix.count
            var end: Int?
            var terminatorLength = 1
            while j < data.endIndex, j - i <= Self.prefix.count + Self.maxBody {
                if data[j] == 0x07 { end = j; break }
                if data[j] == 0x1B {
                    if j + 1 < data.endIndex {
                        if data[j + 1] == 0x5C { end = j; terminatorLength = 2 }
                        break
                    }
                    break
                }
                j += 1
            }
            guard let end else {
                // Still arriving: keep it for the next read, unless it is clearly not a report.
                if j >= data.endIndex || (data[j] == 0x1B && j + 1 >= data.endIndex) {
                    carry = Array(data[i...])
                    break
                }
                i += 1
                continue
            }
            if let report = Self.parse(data[(i + Self.prefix.count) ..< end]) { reports.append(report) }
            i = end + terminatorLength
        }
        return reports
    }

    /// The part after `4`, e.g. `;1;45`.
    static func parse(_ body: ArraySlice<UInt8>) -> Report? {
        let text = String(decoding: body, as: UTF8.self)
        guard text.hasPrefix(";") else { return text.isEmpty ? Report(state: 0) : nil }
        let parts = text.dropFirst().split(separator: ";", omittingEmptySubsequences: false)
        guard let first = parts.first, let state = Int(first), (0 ... 4).contains(state) else { return nil }
        var percent: Int?
        if parts.count > 1, !parts[1].isEmpty {
            guard let value = Int(parts[1]) else { return nil }
            percent = max(0, min(100, value))
        }
        return Report(state: state, percent: percent)
    }
}

/// Reads what a running command is doing from the line it is printing.
enum OutputHeuristics {
    /// A percentage on a progress-looking line: `45%`, `[ 45%]`, `45.2%|████`,
    /// `Receiving objects:  45% (450/1000)`. Returns 0...1.
    static func percent(in line: String) -> Double? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 400 else { return nil }
        var best: Double?
        var index = text.startIndex
        while let sign = text[index...].firstIndex(of: "%") {
            var start = sign
            var sawDigit = false
            while start > text.startIndex {
                let before = text.index(before: start)
                let c = text[before]
                if c.isASCII && (c.isNumber || c == ".") { start = before; if c.isNumber { sawDigit = true } } else { break }
            }
            if sawDigit, let value = Double(text[start ..< sign]), value >= 0, value <= 100 {
                // Ignore things like "50%off" or a format string ("%d").
                let after = text.index(after: sign)
                let next = after < text.endIndex ? text[after] : " "
                let previous = start > text.startIndex ? text[text.index(before: start)] : " "
                if !next.isLetter && !previous.isLetter { best = value / 100 }
            }
            index = text.index(after: sign)
        }
        if let best { return best }
        // `[####------] 12/40` or `(450/1000)` counters after a bar.
        if text.contains("[") || text.contains("━") || text.contains("█") || text.contains("#") {
            let pattern = /(\d+)\s*\/\s*(\d+)/
            if let match = text.matches(of: pattern).last,
               let done = Double(match.1), let total = Double(match.2), total > 0, done <= total {
                return done / total
            }
        }
        return nil
    }

    /// True when the line at the cursor waits for an answer.
    static func asksForInput(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty, text.count <= 300 else { return false }
        let markers = ["[y/n]", "(y/n)", "[y/n]?", "[yes/no]", "(yes/no", "[y/n/", "(y/n/",
                       "password:", "password for", "passphrase", "verification code",
                       "press enter", "press return", "press any key", "continue?", "proceed?",
                       "overwrite?", "are you sure"]
        return markers.contains { text.contains($0) }
    }

    /// True when the cursor line looks like a password prompt.
    static func asksForSecret(_ line: String) -> Bool {
        let text = line.lowercased()
        return text.contains("password") || text.contains("passphrase") || text.contains("verification code")
    }

    /// A short name for a command line: `npm install`, `docker build`, `make`.
    /// Leaves out environment assignments, `sudo`, flags and arguments, so
    /// values typed on the command line are not shown.
    static func label(for line: String) -> String? {
        var words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let wrappers: Set<String> = ["sudo", "time", "nohup", "exec", "command", "builtin", "env", "doas", "caffeinate", "nice"]
        while let first = words.first,
              wrappers.contains(first) || first.hasPrefix("-") || (first.contains("=") && !first.hasPrefix("=")) {
            words.removeFirst()
        }
        guard var program = words.first else { return nil }
        program = (program as NSString).lastPathComponent
        guard !program.isEmpty, program.count <= 40,
              program.allSatisfy({ $0.isLetter || $0.isNumber || "._+-".contains($0) }) else { return nil }
        let takesSubcommand: Set<String> = ["npm", "pnpm", "yarn", "bun", "npx", "cargo", "go", "git", "docker", "kubectl",
                                            "brew", "apt", "apt-get", "dnf", "yum", "pip", "pip3", "uv", "poetry", "swift",
                                            "make", "gradle", "./gradlew", "mvn", "terraform", "helm", "systemctl", "xcodebuild",
                                            "rails", "bundle", "mix", "dotnet", "flutter", "composer", "deno", "podman", "gh", "aws"]
        if takesSubcommand.contains(program), words.count > 1 {
            let sub = words[1]
            if sub.count <= 24, !sub.hasPrefix("-"), sub.allSatisfy({ $0.isLetter || $0.isNumber || ":-_".contains($0) }) {
                return program + " " + sub
            }
        }
        return program
    }
}
