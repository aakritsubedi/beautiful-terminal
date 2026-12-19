import Foundation
import Darwin
import SwiftTerm

/// A running shell that a session writes keystrokes to: an SSH PTY channel or a local PTY.
protocol ShellChannel: AnyObject {
    func send(_ bytes: [UInt8])
    func resize(cols: Int, rows: Int)
    func finish()
}

extension ShellHandle: ShellChannel {}

/// The user's login shell running in a local pseudo-terminal (forkpty, so job
/// control, ^C and ^Z behave exactly as in Terminal.app).
final class LocalShell: ShellChannel, LocalProcessDelegate {
    /// Called on the main queue.
    var onOutput: (ArraySlice<UInt8>) -> Void = { _ in }
    /// Called on the main queue with the raw wait status.
    var onExit: (Int32?) -> Void = { _ in }

    private lazy var process = LocalProcess(delegate: self)
    private var size = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
    /// SwiftTerm stops watching the child when the PTY hits EOF, which usually happens
    /// before the exit event, so it never reports the exit (or reaps the zombie).
    /// We watch and reap it ourselves; `didReportExit` keeps the report to one.
    private var exitSource: DispatchSourceProcess?
    private var didReportExit = false

    var pid: pid_t { process.shellPid }
    var ptyFD: Int32 { process.childfd }
    var isRunning: Bool { process.running }

    func start(_ launch: LocalShellLaunch, cols: Int, rows: Int) {
        size = winsize(ws_row: UInt16(clamping: max(rows, 1)), ws_col: UInt16(clamping: max(cols, 1)), ws_xpixel: 0, ws_ypixel: 0)
        process.startProcess(executable: launch.executable, args: launch.args, environment: launch.environment,
                             execName: launch.execName, currentDirectory: launch.directory)
        guard process.running, process.shellPid > 0 else { return }
        let pid = process.shellPid
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in self?.reap(pid) }
        source.activate()
        exitSource = source
        // The shell may have died before the source was registered.
        reap(pid)
    }

    private func reap(_ pid: pid_t) {
        guard !didReportExit else { return }
        var status: Int32 = 0
        let r = waitpid(pid, &status, WNOHANG)
        if r == pid {
            reportExit(status)
        } else if r == -1, errno == ECHILD {
            // Already reaped by SwiftTerm, which reports through processTerminated.
        }
    }

    private func reportExit(_ status: Int32?) {
        guard !didReportExit else { return }
        didReportExit = true
        exitSource?.cancel()
        exitSource = nil
        onExit(status)
    }

    func send(_ bytes: [UInt8]) { process.send(data: bytes[...]) }

    func resize(cols: Int, rows: Int) {
        size = winsize(ws_row: UInt16(clamping: max(rows, 1)), ws_col: UInt16(clamping: max(cols, 1)), ws_xpixel: 0, ws_ypixel: 0)
        guard process.running, process.childfd >= 0 else { return }
        // TIOCSWINSZ also delivers SIGWINCH to the foreground job.
        _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: process.childfd, windowSize: &size)
    }

    /// Hangs up the shell the way closing a Terminal window does.
    func finish() {
        guard process.running else { return }
        let pid = process.shellPid
        if pid > 0 { kill(pid, SIGHUP) }
        process.terminate()
    }

    // MARK: LocalProcessDelegate

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) { reportExit(exitCode) }
    func dataReceived(slice: ArraySlice<UInt8>) { onOutput(slice) }
    func getWindowSize() -> winsize { size }

    /// Turns a raw `waitpid` status into a clean/unclean flag and a short message.
    static func describe(status: Int32?) -> (clean: Bool, message: String) {
        guard let status else { return (false, "Process ended") }
        let signal = status & 0x7f
        if signal == 0 {
            let code = (status >> 8) & 0xff
            return code == 0 ? (true, "Process completed") : (false, "Process exited with code \(code)")
        }
        let name: String = switch signal {
        case SIGHUP: "SIGHUP"
        case SIGINT: "SIGINT"
        case SIGKILL: "SIGKILL"
        case SIGTERM: "SIGTERM"
        case SIGSEGV: "SIGSEGV"
        default: "signal \(signal)"
        }
        return (false, "Process terminated by \(name)")
    }
}

/// Everything needed to exec the user's shell.
struct LocalShellLaunch: Equatable {
    var executable: String
    /// argv[0]; a leading "-" makes it a login shell, like Terminal.app.
    var execName: String
    var args: [String]
    var environment: [String]
    var directory: String

    static let shellNames: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "elvish", "xonsh"]

    static func make(shellOverride: String?, directory: String?, environment base: [String: String],
                     home: String = NSHomeDirectory(), version: String = Bundle.main.shortVersion) -> LocalShellLaunch {
        let shell = resolveShell(override: shellOverride, environment: base)
        let name = (shell as NSString).lastPathComponent
        let dir = resolveDirectory(directory, home: home)
        return LocalShellLaunch(executable: shell, execName: "-" + name, args: [],
                                environment: environment(from: base, shell: shell, home: home, version: version),
                                directory: dir)
    }

    static func resolveShell(override: String?, environment: [String: String]) -> String {
        let fm = FileManager.default
        if let o = override?.trimmingCharacters(in: .whitespaces), !o.isEmpty {
            let expanded = (o as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) { return expanded }
        }
        if let pw = getpwuid(getuid()), let cstr = pw.pointee.pw_shell {
            let s = String(cString: cstr)
            if fm.isExecutableFile(atPath: s) { return s }
        }
        if let s = environment["SHELL"], fm.isExecutableFile(atPath: s) { return s }
        return "/bin/zsh"
    }

    static func resolveDirectory(_ dir: String?, home: String) -> String {
        guard let dir, !dir.isEmpty else { return home }
        let expanded = (dir as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir) && isDir.boolValue ? expanded : home
    }

    /// The app's own environment, minus launch/debugger noise, plus what terminals set.
    static func environment(from base: [String: String], shell: String, home: String, version: String) -> [String] {
        let droppedKeys: Set<String> = ["TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "ITERM_SESSION_ID",
                                        "ITERM_PROFILE", "LC_TERMINAL", "LC_TERMINAL_VERSION", "__CFBundleIdentifier",
                                        "XPC_SERVICE_NAME", "XPC_FLAGS", "NSUnbufferedIO", "OS_ACTIVITY_DT_MODE",
                                        "PWD", "OLDPWD", "SHLVL", "_", "COLUMNS", "LINES", "INSIDE_EMACS", "TMUX", "TMUX_PANE",
                                        "STY", "CFFIXED_USER_HOME", "MallocNanoZone"]
        let droppedPrefixes = ["DYLD_", "__XCODE", "__XPC_", "XCODE_", "VSCODE_", "CLAUDE", "__CF_USER_TEXT_ENCODING_OVERRIDE"]
        var env = base.filter { key, _ in
            !droppedKeys.contains(key) && !droppedPrefixes.contains { key.hasPrefix($0) }
        }
        let user = NSUserName()
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "BeautifulTerm"
        env["TERM_PROGRAM_VERSION"] = version
        env["TERM_SESSION_ID"] = UUID().uuidString
        env["SHELL"] = shell
        env["HOME"] = home
        env["USER"] = env["USER"] ?? user
        env["LOGNAME"] = env["LOGNAME"] ?? user
        if (env["PATH"] ?? "").isEmpty { env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin" }
        if (env["LANG"] ?? "").isEmpty && (env["LC_ALL"] ?? "").isEmpty { env["LANG"] = defaultLang() }
        return env.map { "\($0.key)=\($0.value)" }.sorted()
    }

    static func defaultLang(locale: Locale = .current) -> String {
        let id = locale.identifier.replacingOccurrences(of: "-", with: "_")
        let candidate = id.split(separator: "@").first.map(String.init) ?? id
        if FileManager.default.fileExists(atPath: "/usr/share/locale/\(candidate).UTF-8") { return candidate + ".UTF-8" }
        return "en_US.UTF-8"
    }
}

/// Reads live facts about processes on the local PTY.
enum LocalProcessInfo {
    static func currentDirectory(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    static func name(of pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let name = String(cString: buf)
        return name.isEmpty ? nil : name
    }

    /// Process group in the foreground of the terminal (the shell itself at a prompt).
    static func foregroundGroup(ptyFD: Int32) -> pid_t? {
        guard ptyFD >= 0 else { return nil }
        let g = tcgetpgrp(ptyFD)
        return g > 0 ? g : nil
    }

    /// `/Users/me/src/app` → `~/src/app`.
    static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Short tab label for a directory: `~`, `/`, or its last component.
    static func shortName(_ path: String?, home: String = NSHomeDirectory()) -> String {
        guard let path, !path.isEmpty else { return "~" }
        if path == home || path == "~" { return "~" }
        if path == "/" { return "/" }
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }
}

/// Runs completion helpers (`ls`, `git branch`, …) on this Mac.
struct LocalCommandRunner: RemoteCompletionSource {
    let environment: [String: String]

    init(environment base: [String: String] = ProcessInfo.processInfo.environment) {
        var env = base
        // Apps launched from Finder get a minimal PATH; add the usual tool locations.
        let extra = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]
        let path = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        env["PATH"] = (extra.filter { !path.contains($0) } + path).joined(separator: ":")
        env["HOME"] = env["HOME"] ?? NSHomeDirectory()
        env["LC_ALL"] = env["LC_ALL"] ?? "en_US.UTF-8"
        self.environment = env
    }

    func run(_ command: String) async -> String? {
        let env = environment
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", command]
                p.environment = env
                p.currentDirectoryURL = URL(fileURLWithPath: env["HOME"] ?? "/")
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: killer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                killer.cancel()
                cont.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }
}

/// Reads the user's existing shell history so local autocomplete knows it from day one.
enum ShellHistoryImporter {
    /// Most recent first, de-duplicated.
    static func load(home: String = NSHomeDirectory(), limit: Int = 3000) -> [String] {
        let candidates = [(".zsh_history", Format.zsh), (".bash_history", .bash), (".local/share/fish/fish_history", .fish)]
        var merged: [(Date, [String])] = []
        for (rel, format) in candidates {
            let url = URL(fileURLWithPath: home).appendingPathComponent(rel)
            guard let data = tail(of: url, maxBytes: 768 * 1024) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            merged.append((modified, parse(data, format: format)))
        }
        // The most recently used shell's history goes first.
        var seen = Set<String>()
        var out: [String] = []
        for (_, commands) in merged.sorted(by: { $0.0 > $1.0 }) {
            for c in commands.reversed() where seen.insert(c).inserted {
                out.append(c)
                if out.count >= limit { return out }
            }
        }
        return out
    }

    enum Format { case zsh, bash, fish }

    /// Oldest first.
    static func parse(_ data: Data, format: Format) -> [String] {
        switch format {
        case .zsh: return parseZsh(String(decoding: unmetafy(data), as: UTF8.self))
        case .bash: return parseBash(String(decoding: data, as: UTF8.self))
        case .fish: return parseFish(String(decoding: data, as: UTF8.self))
        }
    }

    static func parseZsh(_ text: String) -> [String] {
        var out: [String] = []
        var pending: String?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if pending == nil, line.hasPrefix(": "), let semi = line.firstIndex(of: ";") {
                // Extended format: `: 1700000000:0;command`
                line = String(line[line.index(after: semi)...])
            }
            if line.hasSuffix("\\") {
                pending = (pending.map { $0 + "\n" } ?? "") + line.dropLast()
                continue
            }
            let command = (pending.map { $0 + "\n" } ?? "") + line
            pending = nil
            append(command, to: &out)
        }
        return out
    }

    static func parseBash(_ text: String) -> [String] {
        var out: [String] = []
        for line in text.split(separator: "\n") where !line.hasPrefix("#") || Int(line.dropFirst()) == nil {
            append(String(line), to: &out)
        }
        return out
    }

    static func parseFish(_ text: String) -> [String] {
        var out: [String] = []
        for line in text.split(separator: "\n") where line.hasPrefix("- cmd: ") {
            let cmd = String(line.dropFirst(7)).replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\\", with: "\\")
            append(cmd, to: &out)
        }
        return out
    }

    private static func append(_ command: String, to out: inout [String]) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        // Single-line commands only: multi-line ones make poor suggestions.
        guard !trimmed.isEmpty, !trimmed.contains("\n"), trimmed.count <= 500 else { return }
        out.append(trimmed)
    }

    /// zsh stores bytes 0x83–0xA2 as 0x83 followed by the byte XOR 0x20.
    static func unmetafy(_ data: Data) -> Data {
        guard data.contains(0x83) else { return data }
        var out = Data(capacity: data.count)
        var meta = false
        for b in data {
            if meta { out.append(b ^ 0x20); meta = false }
            else if b == 0x83 { meta = true }
            else { out.append(b) }
        }
        return out
    }

    private static func tail(of url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        // Drop the partial first line when we started mid-file.
        if start > 0, let nl = data.firstIndex(of: 0x0A) { data = data.suffix(from: data.index(after: nl)) }
        return data
    }
}

/// Parses `ssh://[user@]host[:port]` links safely.
struct SSHLink: Equatable {
    var user: String?
    var host: String
    var port: Int?

    init?(url: URL) {
        guard url.scheme?.lowercased() == "ssh",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var host = comps.host, !host.isEmpty else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        // Never let a link smuggle ssh options (`ssh://-oProxyCommand=…`).
        let hostOK = host.range(of: #"^[A-Za-z0-9._:%-]+$"#, options: .regularExpression) != nil && !host.hasPrefix("-")
        guard hostOK else { return nil }
        if let u = comps.user, !u.isEmpty {
            guard u.range(of: #"^[A-Za-z0-9._@-]+$"#, options: .regularExpression) != nil, !u.hasPrefix("-") else { return nil }
            user = u
        }
        if let p = comps.port { guard (1...65535).contains(p) else { return nil }; port = p }
        self.host = host
    }

    /// The `ssh` command line for the system client (honours ~/.ssh/config and the agent).
    var command: String {
        var parts = ["ssh"]
        if let port { parts += ["-p", String(port)] }
        parts.append("--")
        parts.append(SnippetRenderer.shellQuote(user.map { "\($0)@\(host)" } ?? host))
        return parts.joined(separator: " ")
    }
}

extension Bundle {
    var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
}
