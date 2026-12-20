import Foundation

struct Suggestion: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case command, subcommand, option, argument, file, folder, history, snippet

        var symbol: String {
            switch self {
            case .command: "terminal"
            case .subcommand: "arrow.turn.down.right"
            case .option: "flag"
            case .argument: "text.cursor"
            case .file: "doc"
            case .folder: "folder"
            case .history: "clock.arrow.circlepath"
            case .snippet: "curlybraces"
            }
        }

        var label: String {
            switch self {
            case .command: "cmd"
            case .subcommand: "sub"
            case .option: "opt"
            case .argument: "arg"
            case .file: "file"
            case .folder: "dir"
            case .history: "hist"
            case .snippet: "snip"
            }
        }

        var basePriority: Double {
            switch self {
            case .history: 90
            case .snippet: 85
            case .subcommand: 80
            case .argument: 75
            case .folder: 70
            case .file: 65
            case .command: 60
            case .option: 50
            }
        }
    }

    var kind: Kind
    /// The text that replaces the token being completed (or the whole line for history).
    var insertText: String
    /// Shown in the list (defaults to insertText).
    var display: String
    var detail: String?
    /// What the suggestion expects next, e.g. `<branch>`, shown dimmed after its name.
    var argHint: String?
    /// Append a space after accepting (false for folders and options expecting `=`).
    var appendSpace: Bool = true
    /// History suggestions replace the entire line rather than the current token.
    var replacesLine: Bool = false
    /// For snippets: the snippet's persistent id.
    var snippetID: UUID?
    var score: Double = 0

    var id: String { "\(kind.rawValue)|\(display)|\(insertText)" }
}

/// What the cursor is completing.
struct CompletionContext: Equatable, Sendable {
    /// Completed tokens of the current command (after pipes/`&&`/`sudo`).
    var tokens: [String]
    /// The partial token under the cursor ("" right after a space).
    var current: String
    /// The whole line before the cursor (used for history matching).
    var lineBeforeCursor: String

    var isCommandPosition: Bool { tokens.isEmpty }
}

/// Supplies remote data (path listings, generator output) to the engine.
protocol RemoteCompletionSource: Sendable {
    func run(_ command: String) async -> String?
}

struct SnippetRef: Sendable, Hashable {
    var id: UUID
    var name: String
    var command: String
    var detail: String?
}

/// Produces ranked suggestions for a line. Stateless apart from a small TTL cache.
actor CompletionEngine {
    private let library: SpecLibrary
    private let remote: RemoteCompletionSource?
    private var cache: [String: (date: Date, lines: [String])] = [:]
    private let cacheTTL: TimeInterval = 8

    init(library: SpecLibrary = .shared, remote: RemoteCompletionSource?) {
        self.library = library
        self.remote = remote
    }

    func invalidateCache() { cache.removeAll() }

    // MARK: - Tokenising

    nonisolated static let separators: Set<String> = ["|", "||", "&&", ";", "&"]
    nonisolated static let wrappers: Set<String> = ["sudo", "time", "nohup", "watch", "exec", "env", "xargs", "nice"]

    /// Splits the text before the cursor into the context of the *last* simple command.
    nonisolated static func context(for lineBeforeCursor: String) -> CompletionContext {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false

        func push() {
            if !current.isEmpty { tokens.append(current) }
            current = ""
        }

        for ch in lineBeforeCursor {
            if escaping { current.append(ch); escaping = false; continue }
            if ch == "\\" && quote != "'" { escaping = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
                continue
            }
            switch ch {
            case "'", "\"": quote = ch
            case " ", "\t": push()
            case "|", ";", "&":
                push()
                tokens.append(String(ch))
            default: current.append(ch)
            }
        }

        // Collapse "&" "&" → "&&", "|" "|" → "||" and cut at the last separator.
        var merged: [String] = []
        for t in tokens {
            if let last = merged.last, (last == "&" && t == "&") || (last == "|" && t == "|") {
                merged[merged.count - 1] = last + t
            } else { merged.append(t) }
        }
        if let lastSep = merged.lastIndex(where: { separators.contains($0) }) {
            merged = Array(merged[(lastSep + 1)...])
        }
        // Drop wrappers like `sudo` (and their leading flags, e.g. `sudo -u root`).
        while let first = merged.first, wrappers.contains(first) {
            merged.removeFirst()
            while let f = merged.first, f.hasPrefix("-") {
                merged.removeFirst()
                if f == "-u" || f == "-g", !merged.isEmpty { merged.removeFirst() }
            }
        }
        // If the cursor is right after a wrapper (`sudo |`), we're in command position.
        if merged.isEmpty, wrappers.contains(current) == false {
            return CompletionContext(tokens: [], current: current, lineBeforeCursor: lineBeforeCursor)
        }
        return CompletionContext(tokens: merged, current: current, lineBeforeCursor: lineBeforeCursor)
    }

    // MARK: - Suggestions

    func suggestions(
        lineBeforeCursor: String,
        cwd: String?,
        history: [String],
        snippets: [SnippetRef],
        aliases: [String] = [],
        limit: Int = 40
    ) async -> [Suggestion] {
        let ctx = Self.context(for: lineBeforeCursor)
        var results: [Suggestion] = []

        // Whole-line history matches (Fig's "history" suggestions).
        let trimmedLine = lineBeforeCursor.trimmingCharacters(in: .whitespaces)
        if trimmedLine.count >= 2 {
            var seen = Set<String>()
            for (rank, cmd) in history.enumerated() where cmd.hasPrefix(lineBeforeCursor) && cmd != lineBeforeCursor {
                guard seen.insert(cmd).inserted else { continue }
                var s = Suggestion(kind: .history, insertText: cmd, display: cmd, detail: nil, appendSpace: false, replacesLine: true)
                let frequency = history.lazy.filter { $0 == cmd }.prefix(12).count
                s.score = Suggestion.Kind.history.basePriority + 20 + Double(frequency) - Double(min(rank, 20))
                results.append(s)
                if seen.count >= 5 { break }
            }
        }

        if ctx.isCommandPosition {
            results += commandSuggestions(prefix: ctx.current, history: history, snippets: snippets)
        } else if let spec = library.spec(for: ctx.tokens[0]) {
            results += await specSuggestions(spec: spec, ctx: ctx, cwd: cwd)
        } else {
            // Unknown command: fall back to paths, like most shells.
            results += await pathSuggestions(for: ctx.current, cwd: cwd, foldersOnly: false)
        }

        if ctx.isCommandPosition {
            results += aliases.map { Suggestion(kind: .command, insertText: $0, display: $0, detail: "Shell alias") }
        }
        if ctx.current.hasPrefix("$") {
            let names = await runCached("env | cut -d= -f1", cwd: nil)
            results += names.filter { $0.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil }.map { Suggestion(kind: .command, insertText: "$" + $0, display: "$" + $0, detail: "Environment") }
        }
        if let command = ctx.tokens.first {
            var candidates: [String] = []
            var source = "Project"
            switch command {
            case "npm", "pnpm", "yarn", "bun":
                let lines = await runCached("head -c 131072 package.json 2>/dev/null", cwd: cwd)
                if let json = try? JSONSerialization.jsonObject(with: Data(lines.joined(separator: "\n").utf8)) as? [String: Any], let scripts = json["scripts"] as? [String: Any] {
                    candidates = Array(scripts.keys)
                    source = "Package script"
                }
            case "make", "gmake":
                candidates = await runCached("for f in GNUmakefile makefile Makefile; do if [ -f \"$f\" ]; then awk -F: '/^[[:alnum:]_.-]+:/ { print $1 }' \"$f\" | head -200; break; fi; done", cwd: cwd)
                source = "Make target"
            case "source", ".":
                candidates = await runCached("for f in .venv/bin/activate venv/bin/activate */bin/activate; do [ -f \"$f\" ] && echo \"$f\"; done", cwd: cwd)
                source = "Virtual environment"
            case "kubectl", "k":
                let previous = ctx.tokens.last ?? ""
                if ["--context", "use-context"].contains(previous) {
                    candidates = await runCached("kubectl config get-contexts -o name", cwd: cwd)
                    source = "Kubernetes context"
                } else if ["-n", "--namespace"].contains(previous) {
                    candidates = await runCached("kubectl get namespaces -o custom-columns=NAME:.metadata.name --no-headers --request-timeout=2s", cwd: cwd)
                    source = "Namespace"
                } else if ["logs", "pods", "pod", "exec", "port-forward"].contains(previous) {
                    candidates = await runCached("kubectl get pods -o custom-columns=NAME:.metadata.name --no-headers --request-timeout=2s", cwd: cwd)
                    source = "Pod"
                }
            default: break
            }
            results += Set(candidates).map { Suggestion(kind: .argument, insertText: $0, display: $0, detail: source, score: 105) }
        }
        return Self.rank(results.filter { !$0.insertText.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }, query: ctx.current, limit: limit)
    }

    private func commandSuggestions(prefix: String, history: [String], snippets: [SnippetRef]) -> [Suggestion] {
        var out: [Suggestion] = []
        var seen = Set<String>()
        // Commands used before on this host rank above generic specs.
        var frequency: [String: Int] = [:]
        for cmd in history {
            if let first = cmd.split(separator: " ").first { frequency[String(first), default: 0] += 1 }
        }
        for (name, count) in frequency where seen.insert(name).inserted {
            var s = Suggestion(kind: .command, insertText: name, display: name,
                               detail: library.spec(for: name)?.description)
            s.score = Suggestion.Kind.command.basePriority + min(Double(count), 25)
            out.append(s)
        }
        for (name, spec) in library.specs where spec.names.first == name && seen.insert(name).inserted {
            out.append(Suggestion(kind: .command, insertText: name, display: name, detail: spec.description))
        }
        for snip in snippets where !prefix.isEmpty {
            var s = Suggestion(kind: .snippet, insertText: snip.command, display: snip.name,
                               detail: snip.detail ?? snip.command, appendSpace: false, replacesLine: true)
            s.snippetID = snip.id
            out.append(s)
        }
        return out
    }

    /// `<branch>`, `<path>`, `[files…]`: a short placeholder for an argument.
    static func hint(_ arg: CompletionSpec.Arg) -> String {
        var name = arg.name
        if name == nil {
            switch arg.template {
            case .filepaths: name = "path"
            case .folders: name = "folder"
            case nil: name = arg.generator.flatMap { $0.split(separator: "-").last.map(String.init) }
            }
        }
        if let n = name, n.count > 3, n.hasSuffix("s"), arg.name == nil { name = String(n.dropLast()) }
        let n = name ?? "arg"
        return arg.isVariadic ? "<\(n)…>" : "<\(n)>"
    }

    private func specSuggestions(spec root: CompletionSpec, ctx: CompletionContext, cwd: String?) async -> [Suggestion] {
        // Walk tokens to find the deepest subcommand and whether we're completing an option's argument.
        var node = root
        var inherited: [CompletionSpec.Option] = root.persistentOptions
        var pendingOptionArg: CompletionSpec.Arg?
        var positionalCount = 0

        for token in ctx.tokens.dropFirst() {
            if pendingOptionArg != nil { pendingOptionArg = nil; continue }
            if token.hasPrefix("-") {
                let name = token.split(separator: "=", maxSplits: 1).first.map(String.init) ?? token
                let all = node.options + inherited
                if let opt = all.first(where: { $0.names.contains(name) }), let arg = opt.args, !token.contains("=") {
                    pendingOptionArg = arg
                }
                continue
            }
            if positionalCount == 0, let sub = node.subcommand(named: token) {
                inherited += sub.persistentOptions
                node = sub
                continue
            }
            positionalCount += 1
        }

        if let arg = pendingOptionArg {
            return await argSuggestions(arg, current: ctx.current, cwd: cwd)
        }

        var out: [Suggestion] = []
        if ctx.current.hasPrefix("-") {
            var seen = Set<String>()
            for opt in node.options + inherited {
                for name in opt.names where seen.insert(name).inserted {
                    // Hide flags already present unless they're repeatable.
                    if ctx.tokens.contains(name) { continue }
                    var s = Suggestion(kind: .option, insertText: name, display: name,
                                       detail: opt.description, appendSpace: !name.hasSuffix("="))
                    s.argHint = opt.args.map(Self.hint)
                    out.append(s)
                }
            }
            return out
        }

        if positionalCount == 0 {
            for sub in node.subcommands {
                for name in sub.names.prefix(1) {
                    var s = Suggestion(kind: .subcommand, insertText: name, display: name, detail: sub.description)
                    s.argHint = sub.args.map(Self.hint)
                    out.append(s)
                }
            }
        }
        if let arg = node.args, positionalCount == 0 || arg.isVariadic {
            out += await argSuggestions(arg, current: ctx.current, cwd: cwd)
        } else if node.args == nil && node.subcommands.isEmpty {
            out += await pathSuggestions(for: ctx.current, cwd: cwd, foldersOnly: false)
        }
        return out
    }

    private func argSuggestions(_ arg: CompletionSpec.Arg, current: String, cwd: String?) async -> [Suggestion] {
        var out = arg.suggestions.map {
            Suggestion(kind: .argument, insertText: $0, display: $0, detail: arg.name)
        }
        if let gen = arg.generator, let cmd = CompletionGenerators.commands[gen] {
            let lines = await runCached(cmd, cwd: cwd)
            out += lines.prefix(300).map { Suggestion(kind: .argument, insertText: $0, display: $0, detail: arg.name ?? gen) }
        }
        if let template = arg.template {
            out += await pathSuggestions(for: current, cwd: cwd, foldersOnly: template == .folders)
        }
        return out
    }

    // MARK: - Paths

    /// Splits `src/ma` into (`src/`, `ma`).
    nonisolated static func splitPath(_ token: String) -> (dir: String, base: String) {
        guard let slash = token.lastIndex(of: "/") else { return ("", token) }
        return (String(token[...slash]), String(token[token.index(after: slash)...]))
    }

    /// Builds a shell-safe path expression that preserves a leading `~`.
    nonisolated static func shellPath(_ dir: String) -> String {
        if dir.isEmpty { return "." }
        if dir == "~" || dir == "~/" { return "~/" }
        if dir.hasPrefix("~/") { return "~/" + SnippetRenderer.shellQuote(String(dir.dropFirst(2))) }
        return SnippetRenderer.shellQuote(dir)
    }

    private func pathSuggestions(for token: String, cwd: String?, foldersOnly: Bool) async -> [Suggestion] {
        let (dir, base) = Self.splitPath(token)
        let listing = await runCached("ls -1pA -- \(Self.shellPath(dir)) 2>/dev/null | head -500", cwd: cwd)
        let showHidden = base.hasPrefix(".")
        return listing.compactMap { entry in
            let isDir = entry.hasSuffix("/")
            if foldersOnly && !isDir { return nil }
            if !showHidden && entry.hasPrefix(".") { return nil }
            let name = isDir ? String(entry.dropLast()) : entry
            return Suggestion(kind: isDir ? .folder : .file, insertText: dir + name + (isDir ? "/" : ""),
                              display: name + (isDir ? "/" : ""), detail: nil, appendSpace: !isDir)
        }
    }

    private func runCached(_ command: String, cwd: String?) async -> [String] {
        let full: String
        if let cwd, !cwd.isEmpty {
            full = "cd \(Self.shellPath(cwd)) 2>/dev/null; \(command)"
        } else {
            full = command
        }
        if let hit = cache[full], Date().timeIntervalSince(hit.date) < cacheTTL { return hit.lines }
        guard let remote, let output = await remote.run(full) else { return [] }
        let lines = output.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        cache[full] = (Date(), lines)
        return lines
    }

    // MARK: - Ranking

    /// Fuzzy score of `query` against `candidate`; nil when it doesn't match.
    nonisolated static func fuzzyScore(_ query: String, _ candidate: String) -> Double? {
        if query.isEmpty { return 0 }
        if candidate.hasPrefix(query) { return 100 - Double(candidate.count - query.count) * 0.1 }
        let q = query.lowercased(), c = candidate.lowercased()
        if c.hasPrefix(q) { return 80 - Double(c.count - q.count) * 0.1 }
        // Match the final path component, so `ng` matches `/etc/ng` style inserts.
        let (_, base) = splitPath(c)
        let (_, qBase) = splitPath(q)
        if !qBase.isEmpty, base.hasPrefix(qBase), c.hasPrefix(String(q.dropLast(qBase.count))) { return 75 }
        if c.contains(q) { return 50 }
        // Subsequence match.
        var it = c.makeIterator()
        var matched = 0
        for qc in q {
            var found = false
            while let cc = it.next() { if cc == qc { found = true; break } }
            if !found { return nil }
            matched += 1
        }
        return 20 + Double(matched) / Double(max(c.count, 1)) * 10
    }

    nonisolated static func rank(_ items: [Suggestion], query: String, limit: Int) -> [Suggestion] {
        var best: [String: Suggestion] = [:]
        for var s in items {
            let target = s.insertText
            let match: Double?
            if s.kind == .history {
                match = 100
            } else if s.kind == .snippet {
                match = max(fuzzyScore(query, s.display) ?? -1, fuzzyScore(query, s.insertText) ?? -1)
                    .nonNegativeOrNil
            } else {
                match = fuzzyScore(query, target) ?? fuzzyScore(query, s.display)
            }
            guard let match else { continue }
            // Don't suggest exactly what's already typed.
            if !s.replacesLine && s.insertText == query { continue }
            s.score = match * 2 + max(s.score, s.kind.basePriority)
            if let existing = best[s.id], existing.score >= s.score { continue }
            best[s.id] = s
        }
        return best.values
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.display < $1.display }
            .prefix(limit)
            .map { $0 }
    }
}

private extension Double {
    var nonNegativeOrNil: Double? { self < 0 ? nil : self }
}
