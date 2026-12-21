import Foundation
import AppKit
import Observation
import SwiftTerm
import NIOCore

/// Popup state for Fig-style autocomplete.
@MainActor
@Observable
final class CompletionState {
    var suggestions: [Suggestion] = []
    var selected = 0
    var isVisible = false
    /// True once the user moved the selection with the arrow keys (then Enter accepts).
    var userNavigated = false
    /// Caret rect in top-left-origin coordinates of the terminal view.
    var caretRect: CGRect = .zero
    var query = ""

    var selectedSuggestion: Suggestion? {
        suggestions.indices.contains(selected) ? suggestions[selected] : nil
    }

    func hide() {
        isVisible = false
        suggestions = []
        selected = 0
        userNavigated = false
    }

    func move(_ delta: Int) {
        guard !suggestions.isEmpty else { return }
        selected = (selected + delta + suggestions.count) % suggestions.count
        userNavigated = true
    }
}

/// How a local tab starts.
struct LocalLaunchOptions {
    var directory: String?
    /// Typed into the shell once it starts (e.g. a script opened from Finder).
    var command: String?
    /// Keep the tab after the shell exits, even cleanly (so script output stays readable).
    var keepOpenOnExit = false
}

/// One terminal tab: either an SSH connection or a local shell, rendered by
/// SwiftTerm, with autocomplete and (for SSH) a stats collector for the dashboard.
@MainActor
@Observable
final class TerminalSession: Identifiable {
    enum State: Equatable {
        case connecting
        case needsSecret(kind: SecretKind, message: String?)
        case connected
        case closed(String?)
        case failed(String)

        var isConnected: Bool { self == .connected }
        var isBusy: Bool { self == .connecting }
    }

    enum SecretKind: Equatable { case password, passphrase }
    enum Kind: Equatable { case ssh, local }

    var nativeSSH: Bool { !isLocal && systemArguments == nil && host.authMethod != .openSSH }
    var systemArguments: [String]?
    var tunnelID: UUID?
    var filesVisible = false
    @ObservationIgnored private var keepAlive: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    private var skipStartup = false
    var restoreDirectory: String?
    var isPrivate = false
    var unread = false
    var awaitingInput: Bool {
        if case .needsSecret = state { return true }
        return hostKeyPrompt != nil || snippetForm != nil
    }
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var unexpectedDrop = false

    func checkTransport() {
        guard !isLocal, state.isConnected, let connection, probeTask == nil else { return }
        probeTask = Task { [weak self] in
            defer { self?.probeTask = nil }
            do { _ = try await connection.execute(":", timeout: .seconds(12)) }
            catch {
                guard !Task.isCancelled, self?.connection === connection else { return }
                self?.unexpectedDrop = true
                await connection.close()
            }
        }
    }
    func deferConnection() { cwd = restoreDirectory; skipStartup = true; state = .closed("Restored layout · reconnect to start a new shell") }
    let id = UUID()
    let kind: Kind
    var isLocal: Bool { kind == .local }
    /// Local tabs: the program running in the foreground, nil while at the shell prompt.
    private(set) var foregroundProcess: String?
    private(set) var host: HostSnapshot
    private(set) var state: State = .connecting
    /// Set when the server refuses this user and names the one to use instead
    /// (e.g. AWS: `Please login as the user "ec2-user" rather than the user "root".`).
    private(set) var suggestedUsername: String?
    private(set) var title: String
    private(set) var cwd: String? {
        didSet { if cwd != oldValue, !isPrivate, owner?.window != nil { Desktop.shared.scheduleSave() } }
    }
    /// The last command run at the prompt, as reported by shell integration.
    private(set) var lastCommand: CommandResult?
    /// True once shell integration is installed in the remote shell.
    private(set) var integrationActive = false
    /// Local tabs: the shell's name (zsh, bash…).
    private(set) var shellName: String?
    private(set) var gridCols = 0
    private(set) var gridRows = 0
    var hostKeyPrompt: HostKeyPrompt?
    /// A snippet's variables being filled in inline, below the prompt.
    var snippetForm: SnippetForm?
    /// Terminal font size, so inline panels can match it.
    private(set) var fontSize: CGFloat = 13
    let stats = StatsCollector()
    let completion = CompletionState()
    var autocompleteEnabled = true

    @ObservationIgnored let terminalView: TerminalView
    @ObservationIgnored private var bridge: TerminalBridge?
    @ObservationIgnored private(set) var connection: SSHConnection?
    @ObservationIgnored private var shell: ShellChannel?
    @ObservationIgnored private var localShell: LocalShell?
    @ObservationIgnored private(set) var localOptions = LocalLaunchOptions()
    @ObservationIgnored private var infoRefreshPending = false
    /// Local tabs: called when the shell exits on its own, with whether it exited cleanly.
    @ObservationIgnored var onLocalExit: ((Bool) -> Void)?
    @ObservationIgnored private var shellTask: Task<Void, Never>?
    @ObservationIgnored private var outputTask: Task<Void, Never>?
    @ObservationIgnored private var completionTask: Task<Void, Never>?
    @ObservationIgnored private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var tracker = LineTracker()
    @ObservationIgnored private var engine: CompletionEngine?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var password: String?
    /// Login password, used to answer sudo for dashboard actions.
    var sudoPassword: String? { password }

    /// Most recent first.
    @ObservationIgnored var history: [String] = []
    @ObservationIgnored var snippetRefs: [SnippetRef] = []
    @ObservationIgnored var onCommandSubmitted: ((String, String?, CommandResult) -> Void)?
    @ObservationIgnored weak var owner: AppState?
    @ObservationIgnored private var integrationDir: URL?
    @ObservationIgnored private var pendingCommand: (String, String?)?
    @ObservationIgnored private var sensitive = false
    @ObservationIgnored private var atPrompt = false
    @ObservationIgnored private var marks: [Int] = []
    @ObservationIgnored private var lastLine: String?
    @ObservationIgnored private var outputRange: Range<Int>?
    @ObservationIgnored private var startRow: Int?
    @ObservationIgnored private var projectHistory: [String: [String]] = [:]
    var branch: String?
    @ObservationIgnored private var aliases: [String] = []
    @ObservationIgnored private var branchTask: Task<Void, Never>?
    var ghost = ""
    var scrollback = 0
    @ObservationIgnored var onSnippetRequested: ((UUID) -> Void)?
    /// Persists a username change to the saved host.
    @ObservationIgnored var onUsernameChange: ((String) -> Void)?
    /// The first few KB of each connection's output, scanned for login refusals.
    @ObservationIgnored private var greeting = ""
    @ObservationIgnored private var installerFilter = InstallerOutputFilter()
    @ObservationIgnored private var integrationTask: Task<Void, Never>?
    @ObservationIgnored private(set) var lastOutputAt: Date?
    /// Short name of the running command (`npm install`), nil for secret input.
    private(set) var runningLabel: String?
    /// Progress the running command reported (OSC 9;4) or printed (`45%`).
    private(set) var progress: CommandProgress?
    /// The running command is waiting for an answer (`[y/N]`, a password).
    private(set) var needsInput = false
    /// The last command that ran long enough to be worth announcing.
    private(set) var lastFinish: FinishedCommand?
    @ObservationIgnored private var progressScanner = ProgressSequenceScanner()
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    /// Keys typed while the integration installer runs; sent once it finishes.
    @ObservationIgnored private var heldInput: [UInt8]?
    private(set) var commandStartedAt: Date?
    let find = ScrollbackFind()
    var zoom = 0
    var awayFromBottom = false
    var flashing = false
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    @ObservationIgnored private var lastBell = Date.distantPast
    func ring() {
        guard Date().timeIntervalSince(lastBell) > 0.2 else { return }
        lastBell = Date()
        let mode = UserDefaults.standard.string(forKey: "bell") ?? "off"
        if mode == "sound" || mode == "both" { NSSound.beep() }
        if mode == "visual" || mode == "both" {
            flashTask?.cancel()
            flashing = true
            flashTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { self?.flashing = false }
            }
        }
    }
    func latest() {
        if terminalView.canScroll { terminalView.scroll(toPosition: 1) }
        awayFromBottom = false
    }
    func syncScroll() {
        let away = terminalView.canScroll && terminalView.scrollPosition < 1
        if away != awayFromBottom { awayFromBottom = away }
        if find.visible { find.top = terminalView.getTerminal().buffer.yDisp }
    }
    func rememberDirectory() {
        guard isLocal, systemArguments == nil,!isPrivate, owner != nil,!Desktop.shared.testing, let cwd else { return }
        RecentFolders.shared.remember(cwd)
    }

    convenience init(local options: LocalLaunchOptions, theme: TerminalTheme, fontSize: CGFloat) {
        self.init(host: .local, theme: theme, fontSize: fontSize, kind: .local)
        localOptions = options
        cwd = LocalShellLaunch.resolveDirectory(options.directory, home: NSHomeDirectory())
    }

    init(host: HostSnapshot, theme: TerminalTheme, fontSize: CGFloat, kind: Kind = .ssh) {
        self.host = host
        self.kind = kind
        self.title = host.name
        self.terminalView = DeveloperTerminal(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let bridge = TerminalBridge(session: self)
        self.bridge = bridge
        (terminalView as? DeveloperTerminal)?.session = self
        terminalView.terminalDelegate = bridge
        apply(theme: theme, fontSize: fontSize)
        installKeyMonitor()
        registerShellReports()
    }

    struct CommandResult: Equatable {
        var exitCode: Int
        var duration: TimeInterval
        var succeeded: Bool { exitCode == 0 }
    }

    struct FinishedCommand: Equatable {
        let id = UUID()
        var label: String?
        var result: CommandResult
    }

    /// Commands shorter than this finish without an announcement.
    static let announceAfter: TimeInterval = 2

    /// OSC 133 (command finished) and OSC 7 (working directory) from shell integration.
    private func registerShellReports() {
        let term = terminalView.getTerminal()
        term.registerOscHandler(code: 133) { [weak self] data in
            let text = String(decoding: data, as: UTF8.self)
            MainActor.assumeIsolated { self?.shellMark(text) }
        }
        term.registerOscHandler(code: 7) { [weak self] data in
            let text = String(decoding: data, as: UTF8.self)
            MainActor.assumeIsolated { self?.setDirectory(text) }
        }
        term.registerOscHandler(code: 7778) { [weak self] data in
            let names = String(decoding: data.prefix(8192), as: UTF8.self).split(separator: " ").map(String.init)
            MainActor.assumeIsolated {
                self?.aliases = names.filter { $0.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) } }
            }
        }
        term.registerOscHandler(code: 7777) { _ in }
    }

    private func shellMark(_ text: String) {
        let parts = text.split(separator: ";", omittingEmptySubsequences: false)
        guard systemArguments == nil else { return }
        if parts.first == "C" { atPrompt = false; commandStartedAt = Date(); return }
        guard parts.first == "D" else { return }
        atPrompt = true
        if isLocal, systemArguments == nil, !isPrivate {
            refreshLocalInfo()
            branchTask?.cancel()
            if let cwd {
                branchTask = Task { [weak self] in
                    let cmd = "cd " + CompletionEngine.shellPath(cwd) + " && GIT_OPTIONAL_LOCKS=0 git status --porcelain=v1 --branch | head -2"
                    let lines = await LocalCommandRunner().run(cmd)?.split(separator: "\n") ?? []
                    guard !Task.isCancelled else { return }
                    self?.branch = lines.first.map { String($0.dropFirst(3)).components(separatedBy: "...")[0] + (lines.count > 1 ? "*" : "") }
                }
            }
        }
        integrationActive = true
        let end = absoluteCursorRow
        marks.append(end)
        if marks.count > 1000 { marks.removeFirst(100) }
        if let startRow, startRow < end { outputRange = (startRow + 1) ..< end } else { outputRange = nil }
        startRow = nil
        tracker.reset()
        sensitive = false
        let label = runningLabel ?? foregroundProcess
        clearActivity()
        guard let started = commandStartedAt else { pendingCommand = nil; return }
        commandStartedAt = nil
        let code = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        let result = CommandResult(exitCode: code, duration: Date().timeIntervalSince(started))
        lastCommand = result
        if result.duration >= Self.announceAfter { lastFinish = FinishedCommand(label: label, result: result) }
        lastLine = pendingCommand?.0
        if let (line, dir) = pendingCommand, !isPrivate {
            onCommandSubmitted?(line, dir, result)
            if let dir { projectHistory[dir] = Array(([line] + (projectHistory[dir] ?? [])).prefix(50)) }
            commandSubmitted(line)
        }
        pendingCommand = nil
    }

    func seedHistory(_ entries: [HistoryEntry], imported: [String]) {
        forgetHistory()
        guard !isPrivate else { return }
        history = entries.map(\.command) + imported
        for item in entries {
            guard let path = item.directory, (projectHistory[path]?.count ?? 0) < 50 else { continue }
            projectHistory[path, default: []].append(item.command)
        }
    }
    var rankedHistory: [String] {
        guard !isPrivate, !UserDefaults.standard.bool(forKey: "hide.history") else { return [] }
        return (projectHistory[cwd ?? ""] ?? []) + history
    }

    func forgetHistory() {
        history.removeAll()
        projectHistory.removeAll()
        lastLine = nil
        outputRange = nil
        completionTask?.cancel()
        completion.hide()
    }

    // SwiftTerm numbers invariant rows monotonically, even when old lines
    // roll out of the ring buffer. Locate its upper bound with a bounded search.
    @ObservationIgnored private var lastEnd = 0
    private var absoluteCursorRow: Int {
        let term = terminalView.getTerminal()
        let start = term.buffer.yDisp + term.buffer.y
        var lo = max(start, lastEnd)
        if term.getScrollInvariantLine(row: lo) == nil {
            if term.getScrollInvariantLine(row: start) != nil { lo = start }
            else if let update = term.getScrollInvariantUpdateRange() { lo = update.endY }
        }
        guard term.getScrollInvariantLine(row: lo) != nil else { return start }
        var step = 1
        while term.getScrollInvariantLine(row: lo + step) != nil { step *= 2 }
        var hi = lo + step
        while hi - lo > 1 {
            let mid = (hi + lo) / 2
            if term.getScrollInvariantLine(row: mid) == nil { hi = mid } else { lo = mid }
        }
        lastEnd = lo
        return max(start, hi - term.rows + term.buffer.y)
    }

    func jump(_ delta: Int) {
        let term = terminalView.getTerminal()
        let y = term.buffer.yDisp + max(0, lastEnd + 1 - term.rows - scrollback)
        let current = marks.last ?? y
        if delta < 0 {
            let previous = marks.last { $0 < (terminalView.scrollPosition >= 1 ? current : y) } ?? 0
            if previous < y { terminalView.scrollUp(lines: y - previous) }
        }
        else if let next = marks.first(where: {$0 > y}) { terminalView.scrollDown(lines: next - y) }
        else { terminalView.scroll(toPosition: 1) }
    }

    func copyLast(_ output: Bool) {
        guard let lastLine else { NSSound.beep(); return }
        if !output { copyString(lastLine); return }
        guard let outputRange else { return }
        let term = terminalView.getTerminal()
        copyString(outputRange.compactMap { term.getScrollInvariantLine(row: $0)?.translateToString(trimRight: true) }.joined(separator: "\n"))
    }

    // MARK: - Appearance

    func apply(theme: TerminalTheme, fontSize: CGFloat) {
        let override = UserDefaults.standard.integer(forKey: "size." + host.id.uuidString)
        let base = override > 0 ? CGFloat(min(28, max(9, override))) : fontSize
        let fontSize = min(48, max(9, base + CGFloat(zoom) + (owner?.presenting == true ? 6 : 0)))
        self.fontSize = fontSize
        let d = UserDefaults.standard
        let font = TerminalOptionsUI.font(fontSize)
        let historySize = d.object(forKey: "scrollback") as? Int ?? 10000
        if scrollback != historySize { terminalView.getTerminal().changeHistorySize(historySize); scrollback = historySize }
        let cursor = (d.bool(forKey: "blink") ? "blink" : "steady") + (d.string(forKey: "cursor") ?? "Block")
        terminalView.getTerminal().setCursorStyle(CursorStyle.from(string: cursor) ?? .steadyBlock)
        for bar in terminalView.subviews.compactMap({$0 as? NSScroller}) { bar.isHidden = d.bool(forKey: "hideScroll") || !bar.isEnabled }
        if terminalView.font != font {
            terminalView.font = font
            // SwiftTerm's font setter measures the full width. Its frame setter
            // subtracts the scrollbar gutter before notifying the PTY.
            terminalView.setFrameSize(terminalView.frame.size)
        }
        terminalView.installColors(theme.swiftTermColors)
        terminalView.nativeBackgroundColor = TerminalOptionsUI.color("backgroundColor") ?? theme.background
        terminalView.nativeForegroundColor = TerminalOptionsUI.foreground(theme)
        terminalView.caretColor = theme.cursor
        terminalView.selectedTextBackgroundColor = TerminalOptionsUI.color("selectionColor") ?? theme.selection
        terminalView.optionAsMetaKey = true
    }

    // MARK: - Connection lifecycle

    /// Label for the tab: the host for SSH; the running program or folder for local shells.
    var tabTitle: String {
        guard isLocal else { return host.name }
        if let alias = systemArguments?.last { return (tunnelID == nil ? "SSH · " : "Tunnel · ") + alias }
        return foregroundProcess ?? LocalProcessInfo.shortName(cwd)
    }

    /// Secondary line (sidebar, tooltips).
    var locationDescription: String {
        guard isLocal else { return host.address }
        return cwd.map { LocalProcessInfo.abbreviate($0) } ?? "~"
    }

    func connect() {
        if isLocal { startLocal(); return }
        #if DEBUG
            if DebugDemo.askSecret { state = .needsSecret(kind: .password, message: nil); return }
        #endif
        systemArguments = nil
        switch host.authMethod {
        case .openSSH:
            guard let args = OpenSSHLaunch.arguments(host) else {
                state = .failed("Check the SSH hostname, username and port.")
                return
            }
            systemArguments = args
            modesForSystemSSH()
            startLocal()
        case .password:
            let saved = KeychainStore.get(KeychainStore.Account.password(host: host.id))
            guard let saved, !saved.isEmpty else {
                state = .needsSecret(kind: .password, message: nil)
                return
            }
            connect(password: saved, passphrase: nil)
        case .key:
            connect(password: nil, passphrase: KeychainStore.get(KeychainStore.Account.passphrase(host: host.id)))
        }
    }

    private func modesForSystemSSH() {
        owner?.modes[id] = .terminal
        filesVisible = false
        forgetHistory()
    }

    /// Called from the inline password/passphrase prompt.
    func submitSecret(_ secret: String, remember: Bool) {
        guard case .needsSecret(let kind, _) = state else { return }
        switch kind {
        case .password:
            if remember { KeychainStore.set(secret, for: KeychainStore.Account.password(host: host.id)) }
            connect(password: secret, passphrase: nil)
        case .passphrase:
            if remember { KeychainStore.set(secret, for: KeychainStore.Account.passphrase(host: host.id)) }
            connect(password: nil, passphrase: secret)
        }
    }

    private func connect(password: String?, passphrase: String?) {
        state = .connecting
        suggestedUsername = nil
        greeting = ""
        self.password = password
        let host = self.host
        if host.authMethod == .key {
            // Key auth: the login password (for sudo) may still be saved.
            self.password = KeychainStore.get(KeychainStore.Account.password(host: host.id))
        }
        terminalView.feed(text: "\u{1b}[2m Connecting to \(host.address)…\u{1b}[0m\r\n")
        shellTask = Task { [weak self] in
            do {
                let conn = try await SSHConnection.connect(
                    host: host, password: password, passphrase: passphrase,
                    decideHostKey: { [weak self] prompt in
                        await self?.askHostKey(prompt) ?? false
                    })
                guard let self, !Task.isCancelled else { await conn.close(); return }
                await self.didConnect(conn)
            } catch {
                if Task.isCancelled { return }
                self?.didFail(error, usedPassword: password != nil)
            }
        }
    }

    private func didConnect(_ conn: SSHConnection) async {
        connection = conn
        unexpectedDrop = false
        engine = CompletionEngine(remote: conn)
        state = .connected
        tracker.reset()
        lastCommand = nil
        commandStartedAt = nil
        clearActivity()
        integrationActive = false
        stats.start(connection: conn)
        let seconds = UserDefaults.standard.object(forKey: "keepalive") as? Int ?? 30
        if seconds > 0 {
            keepAlive = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(seconds))
                    guard !Task.isCancelled, self?.connection === conn else { return }
                    self?.checkTransport()
                }
            }
        }
        conn.onDisconnect { [weak self, weak conn] in
            Task { @MainActor in if let conn, self?.connection === conn { self?.didClose("Transport ended") } }
        }

        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
        outputTask = Task { [weak self] in
            for await bytes in stream {
                self?.receive(bytes)
            }
        }

        let term = terminalView.getTerminal()
        let cols = term.cols, rows = term.rows
        do {
            try await conn.runShell(
                cols: cols, rows: rows,
                onReady: { [weak self] handle in
                    Task { @MainActor in if self?.connection === conn { self?.shellReady(handle) } }
                },
                onOutput: { buffer in
                    continuation.yield(Array(buffer.readableBytesView))
                })
            continuation.finish()
            if connection === conn { didClose(unexpectedDrop || !conn.isConnected ? "Transport ended" : nil) }
        } catch {
            continuation.finish()
            if connection === conn { didClose(error.localizedDescription) }
        }
    }

    private func shellReady(_ handle: ShellHandle) {
        shell = handle
        let term = terminalView.getTerminal()
        handle.resize(cols: term.cols, rows: term.rows)
        focusTerminal()
        let mode = Preferences.current.serverIntegration
        guard mode != .off, let conn = connection else {
            runStartupActions(handle)
            return
        }
        heldInput = []
        integrationTask = Task { [weak self] in
            await self?.installIntegration(mode: mode, connection: conn, handle: handle)
        }
    }

    private func runStartupActions(_ handle: ShellHandle) {
        if let dir = restoreDirectory ?? host.defaultDirectory, !dir.isEmpty, !dir.contains(where: \.isNewline) {
            handle.send("cd \(CompletionEngine.shellPath(dir))\n")
            if !integrationActive { cwd = dir }
        }
        if !skipStartup, let cmd = host.startupCommand, !cmd.isEmpty {
            handle.send(cmd + "\n")
        }
    }

    /// Waits for the login banner and first prompt, then types the installer
    /// (bash and zsh only). Its echo is hidden by `installerFilter`.
    private func installIntegration(mode: ShellIntegration.Mode, connection: SSHConnection, handle: ShellHandle) async {
        async let loginShell = connection.run("printf %s \"$SHELL\"")
        let start = Date()
        while !Task.isCancelled, Date().timeIntervalSince(start) < 3 {
            if let last = lastOutputAt, Date().timeIntervalSince(last) > 0.35 { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let path = await loginShell
        guard !Task.isCancelled, state == .connected, shell === handle else { return }
        guard suggestedUsername == nil, let kind = ShellIntegration.supportedShell(path ?? ""),
              !terminalView.getTerminal().isCurrentBufferAlternate else {
            integrationFinished(handle, active: false)
            return
        }
        installerFilter.begin()
        handle.send(Array(ShellIntegration.installCommand(for: kind, modernPrompt: mode == .modernPrompt).utf8))
        try? await Task.sleep(for: .seconds(4))
        guard installerFilter.isActive, shell === handle else { return }
        let held = installerFilter.abandon()
        if !held.isEmpty { terminalView.feed(byteArray: held[...]) }
        integrationFinished(handle, active: false)
    }

    private func integrationFinished(_ handle: ShellHandle, active: Bool) {
        integrationActive = active
        let pending = heldInput ?? []
        heldInput = nil
        runStartupActions(handle)
        if !pending.isEmpty { handleUserInput(pending) }
    }

    // MARK: - Local shell

    var promptCount: Int { marks.count }
    func startLocal(_ override: LocalShellLaunch? = nil) {
        var launch = override ?? LocalShellLaunch.make(shellOverride: Preferences.current.shellPath,
                                                       directory: cwd ?? localOptions.directory,
                                                       environment: ProcessInfo.processInfo.environment)
        if let systemArguments {
            launch.directory = NSHomeDirectory()
            launch.executable = "/usr/bin/ssh"
            launch.execName = "ssh"
            launch.args = systemArguments
        } else { integrationDir = try? LocalIntegration.prepare(&launch, enabled: override != nil || !UserDefaults.standard.bool(forKey: "disableHooks")) }
        let shell = LocalShell()
        shell.onOutput = { [weak self] bytes in
            MainActor.assumeIsolated { self?.receive(bytes) }
        }
        shell.onExit = { [weak self, weak shell] status in
            MainActor.assumeIsolated {
                guard let self, let shell, self.localShell === shell else { return }
                self.localExited(status)
            }
        }
        let term = terminalView.getTerminal()
        shell.start(launch, cols: term.cols, rows: term.rows)
        guard shell.isRunning else {
            let message = "Couldn't start \(launch.executable)."
            terminalView.feed(text: "\u{1b}[31m ✕ \(message)\u{1b}[0m\r\n")
            state = .failed(message)
            return
        }
        localShell = shell
        self.shell = shell
        shellName = (launch.executable as NSString).lastPathComponent
        cwd = systemArguments == nil ? launch.directory : nil
        rememberDirectory()
        foregroundProcess = nil
        engine = systemArguments == nil ? CompletionEngine(remote: LocalCommandRunner()) : nil
        tracker.reset()
        state = .connected
        if let command = localOptions.command, !command.isEmpty {
            localOptions.command = nil
            shell.send(Array((command + "\n").utf8))
        }
        focusTerminal()
    }

    private func localExited(_ status: Int32?) {
        if let integrationDir { try? FileManager.default.removeItem(at: integrationDir); self.integrationDir = nil }
        localShell = nil
        shell = nil
        foregroundProcess = nil
        completion.hide()
        clearActivity()
        guard state == .connected else { return }
        let (clean, message) = LocalShell.describe(status: status)
        state = .closed(clean ? nil : message)
        terminalView.feed(text: "\r\n\u{1b}[2m[\(message)]\u{1b}[0m\r\n")
        if isLocal { onLocalExit?(clean && !localOptions.keepOpenOnExit) }
    }

    /// Re-reads the shell's working directory and foreground program from the kernel.
    func refreshLocalInfo() {
        guard systemArguments == nil, let shell = localShell, shell.isRunning else { return }
        var dirPID = shell.pid
        var running: String?
        if let fg = LocalProcessInfo.foregroundGroup(ptyFD: shell.ptyFD), fg != shell.pid {
            let name = LocalProcessInfo.name(of: fg)
            if let name, LocalShellLaunch.shellNames.contains(name) {
                dirPID = fg // a nested shell: follow its directory
            } else {
                running = name
            }
        }
        if let dir = LocalProcessInfo.currentDirectory(of: dirPID), dir != cwd { cwd = dir; rememberDirectory() }
        if running != foregroundProcess { foregroundProcess = running }
    }

    private func scheduleLocalInfoRefresh() {
        guard isLocal, !infoRefreshPending else { return }
        infoRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            MainActor.assumeIsolated {
                self?.infoRefreshPending = false
                self?.refreshLocalInfo()
            }
        }
    }

    private func didFail(_ error: Error, usedPassword: Bool) {
        connection = nil
        if let e = error as? SSHConnectionError {
            switch e {
            case .passphraseRequired:
                state = .needsSecret(kind: .passphrase, message: nil)
                return
            case .wrongPassphrase:
                KeychainStore.delete(KeychainStore.Account.passphrase(host: host.id))
                state = .needsSecret(kind: .passphrase, message: e.errorDescription)
                return
            case .passwordRequired:
                state = .needsSecret(kind: .password, message: nil)
                return
            default: break
            }
        }
        let message = Self.describe(error)
        if usedPassword, message.localizedCaseInsensitiveContains("auth") {
            state = .needsSecret(kind: .password, message: "Authentication failed. Check the password.")
            return
        }
        terminalView.feed(text: "\u{1b}[31m ✕ \(message)\u{1b}[0m\r\n")
        state = .failed(message)
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? LocalizedError, let d = e.errorDescription { return d }
        let raw = String(describing: error)
        if raw.contains("allAuthenticationOptionsFailed") || raw.contains("authentication") {
            return "Authentication failed: the server rejected the credentials."
        }
        if raw.contains("connectTimeout") || raw.contains("timeout") { return "Connection timed out." }
        if raw.contains("connectionRefused") || raw.contains("Connection refused") { return "Connection refused." }
        if raw.contains("NXDOMAIN") || raw.contains("unknownHost") || raw.contains("resolve") { return "Couldn't resolve the hostname." }
        return raw
    }

    private func didClose(_ reason: String?) {
        guard state == .connected else { return }
        stats.stop()
        shell?.finish()
        shell = nil
        completion.hide()
        keepAlive?.cancel()
        probeTask?.cancel()
        clearActivity()
        state = .closed(reason)
        if reason != nil && UserDefaults.standard.bool(forKey: "autoRetry") && suggestedUsername == nil {
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, case .closed = self.state else { return }
                self.skipStartup = true
                self.restoreDirectory = self.cwd
                self.reconnect()
            }
        }
        terminalView.feed(text: "\r\n\u{1b}[2m Connection closed\(reason.map { ": \($0)" } ?? "").\u{1b}[0m\r\n")
    }

    func reconnect() {
        disconnect()
        terminalView.feed(text: isLocal ? "\r\n" : "\r\n── New SSH session ──\r\n")
        connect()
    }

    /// Picks up edits made to the saved host; they apply from the next (re)connect.
    func update(host: HostSnapshot) {
        guard host.id == self.host.id else { return }
        self.host = host
        if case .closed = state { title = host.name } else if case .failed = state { title = host.name }
    }

    func reconnect(as username: String) {
        var updated = host
        updated.username = username
        host = updated
        onUsernameChange?(username)
        terminalView.feed(text: "\r\n")
        reconnect()
    }

    /// Matches the refusal that cloud images put in root's authorized_keys, e.g.
    /// `Please login as the user "ec2-user" rather than the user "root".`
    static func refusedLoginSuggestion(in text: String) -> String? {
        let pattern = #"(?i)please log ?in as the user ["“']?([a-z_][a-z0-9_.-]{0,31})["”']? rather than the user"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    func disconnect() {
        probeTask?.cancel()
        probeTask = nil
        branchTask?.cancel()
        completionTask?.cancel()
        retry?.cancel()
        keepAlive?.cancel()
        if hostKeyContinuation != nil { resolveHostKey(false) }
        shellTask?.cancel()
        outputTask?.cancel()
        integrationTask?.cancel()
        integrationTask = nil
        if installerFilter.isActive { _ = installerFilter.abandon() }
        heldInput = nil
        integrationActive = false
        atPrompt = false
        pendingCommand = nil
        tracker.reset()
        commandStartedAt = nil
        clearActivity()
        stats.stop()
        let shell = self.shell
        self.shell = nil
        if let integrationDir { try? FileManager.default.removeItem(at: integrationDir); self.integrationDir = nil }
        localShell = nil
        foregroundProcess = nil
        shell?.finish()
        if let connection { Task { await connection.close() } }
        connection = nil
        completion.hide()
        if state == .connected { state = .closed(nil) }
    }

    func tearDown() {
        if find.visible { find.close() }
        disconnect()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - Host keys

    private func askHostKey(_ prompt: HostKeyPrompt) async -> Bool {
        #if DEBUG
            if DebugDemo.autoTrustHostKeys && prompt.previousFingerprint == nil { return true }
        #endif
        return await withCheckedContinuation { cont in
            hostKeyContinuation?.resume(returning: false)
            hostKeyContinuation = cont
            hostKeyPrompt = prompt
        }
    }

    func resolveHostKey(_ accept: Bool) {
        hostKeyPrompt = nil
        hostKeyContinuation?.resume(returning: accept)
        hostKeyContinuation = nil
    }

    // MARK: - Activity

    private func clearActivity() {
        activityTask?.cancel()
        activityTask = nil
        runningLabel = nil
        progress = nil
        needsInput = false
    }

    /// Reads progress reports from the stream and, while a command runs, looks
    /// at what it prints a few times a second (never more often).
    private func noteActivity(_ bytes: ArraySlice<UInt8>) {
        for report in progressScanner.scan(bytes) { apply(report) }
        guard commandStartedAt != nil, activityTask == nil else { return }
        activityTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                self.readActivity()
                if Date().timeIntervalSince(self.lastOutputAt ?? .distantPast) > 0.35 { break }
            }
            if !Task.isCancelled { self?.activityTask = nil }
        }
    }

    private func apply(_ report: ProgressSequenceScanner.Report) {
        let fraction = report.percent.map { Double($0) / 100 }
        switch report.state {
        case 0: progress = nil
        case 1: progress = CommandProgress(fraction: fraction ?? 0, source: .reported)
        case 2: progress = CommandProgress(fraction: fraction ?? progress?.fraction, source: .reported, failed: true)
        case 3: progress = CommandProgress(fraction: nil, source: .reported)
        default: progress = CommandProgress(fraction: fraction ?? progress?.fraction, source: .reported, paused: true)
        }
    }

    private func readActivity() {
        guard commandStartedAt != nil, state.isConnected else { return }
        if isInFullScreenApp {
            if needsInput { needsInput = false }
            return
        }
        let term = terminalView.getTerminal()
        let cursorLine = term.getLine(row: term.getCursorLocation().y)?.translateToString(trimRight: true) ?? ""
        let quiet = Date().timeIntervalSince(lastOutputAt ?? .distantPast) > 0.3
        let asks = quiet && OutputHeuristics.asksForInput(cursorLine)
        if asks != needsInput { needsInput = asks }
        guard progress?.source != .reported else { return }
        let inferred = peekLines(1).last.flatMap(OutputHeuristics.percent(in:))
        if let inferred {
            if progress == nil || abs((progress?.fraction ?? -1) - inferred) >= 0.005 {
                progress = CommandProgress(fraction: inferred, source: .inferred)
            }
        } else if progress != nil {
            progress = nil
        }
    }

    /// The last non-empty lines at or above the cursor, oldest first.
    func peekLines(_ count: Int) -> [String] {
        let term = terminalView.getTerminal()
        let cursorY = term.getCursorLocation().y
        var lines: [String] = []
        var y = cursorY
        while y >= 0, lines.count < count, cursorY - y < 12 {
            if let text = term.getLine(row: y)?.translateToString(trimRight: true),
               !text.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.insert(text, at: 0)
            }
            y -= 1
        }
        return lines
    }

    // MARK: - I/O

    private func receive(_ bytes: [UInt8]) { receive(bytes[...]) }

    // Only recover a recalled/edit-completed line when the prompt prefix and
    // cursor agree and the entire input is visible on one line.
    @ObservationIgnored private var inputPrefix: String?
    private func visibleInput() -> String? {
        let term = terminalView.getTerminal()
        let cursor = term.getCursorLocation()
        guard cursor.x > 0, cursor.x < term.cols,
              let row = term.getLine(row: cursor.y) else { return nil }
        let text = row.translateToString(endCol: cursor.x, skipNullCellsFollowingWide: true)
        guard row.translateToString(trimRight: true, startCol: cursor.x).isEmpty else { return nil }
        return text
    }

    private func receive(_ bytes: ArraySlice<UInt8>) {
        lastOutputAt = Date()
        if owner?.activeSession !== self && !unread { unread = true }
        if installerFilter.isActive {
            let (show, finished) = installerFilter.process(bytes)
            if !show.isEmpty { terminalView.feed(byteArray: show[...]) }
            if finished, let handle = shell as? ShellHandle {
                integrationTask?.cancel()
                integrationTask = nil
                integrationFinished(handle, active: true)
            }
            return
        }
        terminalView.feed(byteArray: bytes)
        if systemArguments == nil { noteActivity(bytes) }
        if atPrompt, !tracker.isReliable, !sensitive, !isInFullScreenApp, let inputPrefix, !inputPrefix.isEmpty,
           let line = visibleInput(), line.hasPrefix(inputPrefix), !cursorLineLooksLikeSecretPrompt {
            let recalled = String(line.dropFirst(inputPrefix.count))
            if !recalled.isEmpty && history.contains(recalled) {
                tracker.reset()
                tracker.feed(recalled.utf8)
                scheduleCompletion()
            }
        }
        if systemArguments != nil { return }
        if isLocal {
            scheduleLocalInfoRefresh()
        } else if suggestedUsername == nil, greeting.utf8.count < 4096 {
            greeting += String(decoding: bytes, as: UTF8.self)
            if let user = Self.refusedLoginSuggestion(in: greeting), user != host.username {
                suggestedUsername = user
                stats.stop()
            }
        }
        if completion.isVisible { updateCaret() }
    }

    /// All user input (keys, paste, accepted suggestions, snippets) flows through here.
    func handleUserInput(_ bytes: [UInt8]) {
        // Once the user resumes typing, Return must submit their line, never a pending preview.
        if snippetForm?.fields.isEmpty == true, !bytes.isEmpty { snippetForm = nil }
        guard let shell else { return }
        if needsInput, !bytes.isEmpty { needsInput = false }
        if heldInput != nil {
            heldInput! += bytes
            return
        }
        if systemArguments != nil || isInFullScreenApp || (integrationActive && !atPrompt) {
            completion.hide()
            ghost = ""
            shell.send(bytes)
            return
        }
        if atPrompt, tracker.isReliable, tracker.isEmpty { inputPrefix = visibleInput() }
        if cursorLineLooksLikeSecretPrompt { sensitive = true }
        if sensitive {
            completionTask?.cancel()
            completion.hide()
            ghost = ""
            tracker.reset()
            if bytes.contains(13) || bytes.contains(10) || bytes.contains(3) {
                sensitive = false
                if atPrompt { runningLabel = nil; progress = nil }
                atPrompt = false
                pendingCommand = nil
                commandStartedAt = Date()
            }
            shell.send(bytes)
            return
        }
        for event in tracker.feed(bytes) {
            switch event {
            case .submitted(let line):
                completion.hide()
                if line.map({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? true {
                    commandStartedAt = Date()
                    if atPrompt || !integrationActive {
                        runningLabel = line.flatMap(OutputHeuristics.label(for:))
                        progress = nil
                        needsInput = false
                    }
                }
                startRow = absoluteCursorRow
                if atPrompt, !sensitive, !isPrivate, let line, HistoryPolicy.allows(line, exclusions: UserDefaults.standard.string(forKey: "exclude") ?? "") {
                    pendingCommand = (line, cwd)
                } else { pendingCommand = nil }
                if !integrationActive, !isLocal, let line { trackDirectoryChange(line) }
                atPrompt = false
                sensitive = false
            case .interrupted:
                sensitive = false
                completion.hide()
            }
        }
        shell.send(bytes)
        scheduleCompletion()
    }

    func sendText(_ text: String) { handleUserInput(Array(text.utf8)) }

    /// Inserts a command at the prompt (optionally executing it). Clears the
    /// current line first so snippets never get appended to half-typed text.
    func insertCommand(_ command: String, execute: Bool, sensitive: Bool = false) {
        guard state == .connected else { return }
        if !tracker.isEmpty {
            handleUserInput([0x05]) // ^E: go to end
            handleUserInput(Array(repeating: 0x7F, count: tracker.line.count))
        }
        if sensitive { self.sensitive = true }
        sendText(command + (execute ? "\r" : ""))
        focusTerminal()
    }

    func resized(cols: Int, rows: Int) {
        gridCols = cols
        gridRows = rows
        shell?.resize(cols: cols, rows: rows)
        if completion.isVisible { updateCaret() }
    }

    func setTitle(_ t: String) { if !t.isEmpty { title = t } }

    func setDirectory(_ dir: String?) {
        guard nativeSSH, let dir, let path = WorkingDirectoryReport.path(from: dir), path != cwd else { return }
        cwd = path
    }

    private func commandSubmitted(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        // Repeated commands contribute to ranking.
        history.insert(trimmed, at: 0)
        if owner != nil {
            for peer in Desktop.shared.all.flatMap(\.sessions) where peer !== self && peer.host.id == host.id && !peer.isPrivate && peer.systemArguments == nil {
                peer.history = Array(([trimmed] + peer.history).prefix(1000))
                if let dir = pendingCommand?.1 { peer.projectHistory[dir] = Array(([trimmed] + (peer.projectHistory[dir] ?? [])).prefix(50)) }
            }
        }
        if history.count > 1000 { history.removeLast(history.count - 1000) }


        Task { await engine?.invalidateCache() }
    }

    /// Best-effort cwd tracking from `cd` commands (OSC 7 overrides when the shell emits it).
    private func trackDirectoryChange(_ line: String) {
        let ctx = CompletionEngine.context(for: line + " ")
        guard ctx.tokens.first == "cd" else { return }
        let target = ctx.tokens.count > 1 ? ctx.tokens[1] : "~"
        if target == "-" { cwd = nil; return }
        if target.hasPrefix("/") || target.hasPrefix("~") {
            cwd = target
        } else {
            let base = cwd ?? "~"
            cwd = (base.hasSuffix("/") ? base : base + "/") + target
        }
    }

    // MARK: - Autocomplete

    private var isInFullScreenApp: Bool { terminalView.getTerminal().isCurrentBufferAlternate }

    /// Heuristic: never suggest while the shell is asking for a secret.
    private var cursorLineLooksLikeSecretPrompt: Bool {
        let term = terminalView.getTerminal()
        let y = term.getCursorLocation().y
        guard let line = term.getLine(row: y)?.translateToString(trimRight: true).lowercased() else { return false }
        return line.contains("password") || line.contains("passphrase") || line.contains("[sudo]") || line.contains("verification code")
    }

    func scheduleCompletion(force: Bool = false) {
        completionTask?.cancel()
        ghost = ""
        guard !find.visible,!sensitive, (!integrationActive || atPrompt), !cursorLineLooksLikeSecretPrompt, (autocompleteEnabled || (force && systemArguments == nil)), state == .connected, let engine else { completion.hide(); return }
        guard tracker.isReliable, tracker.isAtEnd, !isInFullScreenApp else { completion.hide(); return }
        let line = tracker.textBeforeCursor
        if line.utf8.count > 2048 { completion.hide(); return }
        if line.trimmingCharacters(in: .whitespaces).isEmpty && !force { completion.hide(); return }

        let cwd = self.cwd, history = rankedHistory, snippets = self.snippetRefs
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(UserDefaults.standard.object(forKey: "delay") as? Int ?? 65))
            guard !Task.isCancelled else { return }
            let results = await engine.suggestions(lineBeforeCursor: line, cwd: cwd, history: history, snippets: snippets, aliases: self?.aliases ?? []).filter {
                !UserDefaults.standard.bool(forKey: "hide." + $0.kind.rawValue)
            }
            guard !Task.isCancelled, let self else { return }
            // The line may have changed while we were waiting on the remote.
            guard !self.find.visible, !self.sensitive, self.tracker.textBeforeCursor == line, !self.cursorLineLooksLikeSecretPrompt else { return }
            if results.isEmpty {
                self.completion.hide()
            } else {
                let previous = self.completion.selectedSuggestion?.id
                self.completion.suggestions = results
                self.completion.selected = results.firstIndex { $0.id == previous } ?? 0
                if previous == nil { self.completion.userNavigated = false }
                self.completion.query = CompletionEngine.context(for: line).current
                self.updateCaret()
                if !UserDefaults.standard.bool(forKey: "noGhost"), let cmd = results.first(where: {$0.kind == .history && $0.insertText.hasPrefix(line)}) {
                    self.ghost = String(cmd.insertText.dropFirst(line.count))
                }
                self.completion.isVisible = true
            }
        }
    }

    private func updateCaret() {
        completion.caretRect = caretRect()
    }

    /// The caret's frame, top-left origin, in the terminal view's coordinates.
    func caretRect() -> CGRect {
        let frame = terminalView.caretFrame
        let h = terminalView.bounds.height
        return CGRect(x: frame.minX, y: h - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Gives keyboard focus back to the terminal (after an inline panel closes).
    func focusTerminal() {
        guard !find.visible else { return }
        if let owner, owner.activeSession !== self || owner.panel != nil || owner.drawer != nil || owner.showPalette { return }
        terminalView.window?.makeFirstResponder(terminalView)
    }

    /// Raw text of the token under the cursor as typed (including quotes/escapes).
    private var rawCurrentToken: String {
        let text = tracker.textBeforeCursor
        var quote: Character?
        var escaped = false
        var token = ""
        for c in text {
            if !escaped && quote == nil && c.isWhitespace { token = ""; continue }
            token.append(c)
            if escaped { escaped = false }
            else if c == "\\" { escaped = true }
            else if c == quote { quote = nil }
            else if quote == nil && (c == "'" || c == "\"" ) { quote = c }
        }
        return token
    }

    static func escapeForShell(_ s: String) -> String {
        let special = Set(" '\"\\$`!&;|()<>*?[]#{}")
        var out = ""
        for c in s {
            if special.contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }

    func accept(_ suggestion: Suggestion) {
        completion.hide()
        if suggestion.kind == .snippet, let id = suggestion.snippetID {
            // Clear what was typed, then open the snippet form.
            if !tracker.isEmpty { handleUserInput(Array(repeating: 0x7F, count: tracker.textBeforeCursor.count)) }
            onSnippetRequested?(id)
            return
        }
        if suggestion.replacesLine {
            let typed = tracker.textBeforeCursor
            if suggestion.insertText.hasPrefix(typed) {
                sendText(String(suggestion.insertText.dropFirst(typed.count)))
            } else {
                handleUserInput(Array(repeating: 0x7F, count: typed.count))
                sendText(suggestion.insertText)
            }
            completionTask?.cancel()
            completion.hide()
            return
        }

        let raw = rawCurrentToken
        let needsEscaping = suggestion.kind == .file || suggestion.kind == .folder || suggestion.kind == .argument
        let insert = needsEscaping ? Self.escapeForShell(suggestion.insertText) : suggestion.insertText
        var bytes: [UInt8] = []
        if insert.hasPrefix(raw) {
            bytes += Array(String(insert.dropFirst(raw.count)).utf8)
        } else {
            bytes += Array(repeating: 0x7F, count: raw.count)
            bytes += Array(insert.utf8)
        }
        if suggestion.appendSpace { bytes.append(0x20) }
        handleUserInput(bytes)
        // After a folder, immediately show its contents.
        if suggestion.kind == .folder { scheduleCompletion(force: true) }
    }

    // MARK: - Keyboard interception

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // Local monitors run on the main thread; pass only Sendable values across.
            if self.terminalView.window?.firstResponder === self.terminalView, event.window === self.terminalView.window {
                let side = event.modifierFlags.rawValue & 0x40 != 0 ? "rightMeta" : "leftMeta"
                self.terminalView.optionAsMetaKey = !UserDefaults.standard.bool(forKey: side)
                if ShortcutStore.shared.perform(event, in: self) { return nil }
            }
            let keyCode = event.keyCode, flags = event.modifierFlags, windowNumber = event.windowNumber
            let consumed = MainActor.assumeIsolated {
                self.handleKey(keyCode: keyCode, flags: flags, windowNumber: windowNumber)
            }
            return consumed ? nil : event
        }
    }

    /// Returns true when the event was consumed by the autocomplete popup.
    private func handleKey(keyCode: UInt16, flags: NSEvent.ModifierFlags, windowNumber: Int) -> Bool {
        guard let window = terminalView.window, window.windowNumber == windowNumber,
              window.firstResponder === terminalView else { return false }
        let mods = flags.intersection(.deviceIndependentFlagsMask)

        // Hidden autocomplete suggestions must not intercept preview shortcuts.
        guard snippetForm == nil else { return false }

        // Ctrl+Space: summon suggestions.
        if keyCode == 49, mods == .control {
            scheduleCompletion(force: true)
            return true
        }
        guard completion.isVisible, !completion.suggestions.isEmpty else { return false }
        guard mods.isDisjoint(with: [.command, .control, .option]) else { completion.hide(); return false }

        if keyCode == 124 && !ghost.isEmpty { let suffix = ghost; completion.hide(); sendText(suffix); return true }
        if keyCode == 48 && UserDefaults.standard.bool(forKey: "nativeTab") { completion.hide(); return false }
        switch keyCode {
        case 125: completion.move(1); return true // ↓
        case 126: completion.move(-1); return true // ↑
        case 48: // Tab
            if let s = completion.selectedSuggestion { accept(s) }
            return true
        case 36, 76: // Return / Enter
            if completion.userNavigated, let s = completion.selectedSuggestion {
                accept(s)
                return true
            }
            completion.hide()
            return false
        case 53: // Esc
            completion.hide()
            return true
        case 123, 124: // ← → : let the shell handle them, close popup
            completion.hide()
            return false
        default:
            return false
        }
    }
}

/// SwiftTerm delegate → session.
final class TerminalBridge: NSObject, TerminalViewDelegate {
    weak var session: TerminalSession?

    init(session: TerminalSession) { self.session = session }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { session?.resized(cols: newCols, rows: newRows) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        MainActor.assumeIsolated { session?.setTitle(title) }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        MainActor.assumeIsolated { session?.setDirectory(directory) }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { session?.handleUserInput(bytes) }
    }

    func scrolled(source: TerminalView, position: Double) { MainActor.assumeIsolated { session?.syncScroll() } }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
    }

    func bell(source: TerminalView) { MainActor.assumeIsolated { session?.ring() } }

    func clipboardCopy(source: TerminalView, content: Data) {
        if UserDefaults.standard.bool(forKey: "clipboardWrites"), let s = String(data: content, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        }
    }

    /// Remote programs may not read the local clipboard (OSC 52 read).
    func clipboardRead(source: TerminalView) -> Data? { nil }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

// MARK: - Terminal actions

extension TerminalSession {
    /// Clears the screen and scrollback, then asks the shell to redraw its prompt.
    func clearScrollback() {
        if find.visible { find.close() }
        marks.removeAll()
        lastEnd = 0
        outputRange = nil
        terminalView.feed(text: "\u{1b}[H\u{1b}[2J\u{1b}[3J")
        if state == .connected, !terminalView.getTerminal().isCurrentBufferAlternate { shell?.send([0x0C]) }
        focusTerminal()
    }

    func showFindBar() {
        find.open(self)
    }
    func findNext(_ delta: Int) {
        if !find.visible { showFindBar() } else { find.move(delta) }
    }
}
