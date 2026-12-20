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
    private(set) var cwd: String?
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
    @ObservationIgnored var onCommandSubmitted: ((String) -> Void)?
    @ObservationIgnored var onSnippetRequested: ((UUID) -> Void)?
    /// Persists a username change to the saved host.
    @ObservationIgnored var onUsernameChange: ((String) -> Void)?
    /// The first few KB of each connection's output, scanned for login refusals.
    @ObservationIgnored private var greeting = ""
    @ObservationIgnored private var installerFilter = InstallerOutputFilter()
    @ObservationIgnored private var integrationTask: Task<Void, Never>?
    @ObservationIgnored private var lastOutputAt: Date?
    /// Keys typed while the integration installer runs; sent once it finishes.
    @ObservationIgnored private var heldInput: [UInt8]?
    @ObservationIgnored private var commandStartedAt: Date?

    convenience init(local options: LocalLaunchOptions, theme: TerminalTheme, fontSize: CGFloat) {
        self.init(host: .local, theme: theme, fontSize: fontSize, kind: .local)
        localOptions = options
        cwd = LocalShellLaunch.resolveDirectory(options.directory, home: NSHomeDirectory())
    }

    init(host: HostSnapshot, theme: TerminalTheme, fontSize: CGFloat, kind: Kind = .ssh) {
        self.host = host
        self.kind = kind
        self.title = host.name
        self.terminalView = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        let bridge = TerminalBridge(session: self)
        self.bridge = bridge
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
        term.registerOscHandler(code: 7777) { _ in }
    }

    private func shellMark(_ text: String) {
        let parts = text.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.first == "D" else { return }
        guard let started = commandStartedAt else { return }
        commandStartedAt = nil
        let code = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        lastCommand = CommandResult(exitCode: code, duration: Date().timeIntervalSince(started))
    }

    // MARK: - Appearance

    func apply(theme: TerminalTheme, fontSize: CGFloat) {
        self.fontSize = fontSize
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        if terminalView.font != font {
            terminalView.font = font
            // SwiftTerm's font setter measures the full width. Its frame setter
            // subtracts the scrollbar gutter before notifying the PTY.
            terminalView.setFrameSize(terminalView.frame.size)
        }
        terminalView.installColors(theme.swiftTermColors)
        terminalView.nativeBackgroundColor = theme.background
        terminalView.nativeForegroundColor = theme.foreground
        terminalView.caretColor = theme.cursor
        terminalView.selectedTextBackgroundColor = theme.selection
        terminalView.optionAsMetaKey = true
    }

    // MARK: - Connection lifecycle

    /// Label for the tab: the host for SSH; the running program or folder for local shells.
    var tabTitle: String {
        guard isLocal else { return host.name }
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
        switch host.authMethod {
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
                guard let self else { await conn.close(); return }
                await self.didConnect(conn)
            } catch {
                self?.didFail(error, usedPassword: password != nil)
            }
        }
    }

    private func didConnect(_ conn: SSHConnection) async {
        connection = conn
        engine = CompletionEngine(remote: conn)
        state = .connected
        tracker.reset()
        lastCommand = nil
        commandStartedAt = nil
        integrationActive = false
        stats.start(connection: conn)
        conn.onDisconnect { [weak self] in
            Task { @MainActor in self?.didClose(nil) }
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
                    Task { @MainActor in self?.shellReady(handle) }
                },
                onOutput: { buffer in
                    continuation.yield(Array(buffer.readableBytesView))
                })
            continuation.finish()
            didClose(nil)
        } catch {
            continuation.finish()
            didClose(error.localizedDescription)
        }
    }

    private func shellReady(_ handle: ShellHandle) {
        shell = handle
        let term = terminalView.getTerminal()
        handle.resize(cols: term.cols, rows: term.rows)
        terminalView.window?.makeFirstResponder(terminalView)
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
        if let dir = host.defaultDirectory, !dir.isEmpty {
            handle.send("cd \(CompletionEngine.shellPath(dir))\n")
            if !integrationActive { cwd = dir }
        }
        if let cmd = host.startupCommand, !cmd.isEmpty {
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

    private func startLocal() {
        let launch = LocalShellLaunch.make(shellOverride: Preferences.current.shellPath,
                                           directory: cwd ?? localOptions.directory,
                                           environment: ProcessInfo.processInfo.environment)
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
        cwd = launch.directory
        foregroundProcess = nil
        engine = CompletionEngine(remote: LocalCommandRunner())
        tracker.reset()
        state = .connected
        if let command = localOptions.command, !command.isEmpty {
            localOptions.command = nil
            shell.send(Array((command + "\n").utf8))
        }
        terminalView.window?.makeFirstResponder(terminalView)
    }

    private func localExited(_ status: Int32?) {
        localShell = nil
        shell = nil
        foregroundProcess = nil
        completion.hide()
        guard state == .connected else { return }
        let (clean, message) = LocalShell.describe(status: status)
        state = .closed(clean ? nil : message)
        terminalView.feed(text: "\r\n\u{1b}[2m[\(message)]\u{1b}[0m\r\n")
        onLocalExit?(clean && !localOptions.keepOpenOnExit)
    }

    /// Re-reads the shell's working directory and foreground program from the kernel.
    func refreshLocalInfo() {
        guard let shell = localShell, shell.isRunning else { return }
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
        if let dir = LocalProcessInfo.currentDirectory(of: dirPID), dir != cwd { cwd = dir }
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
        state = .closed(reason)
        terminalView.feed(text: "\r\n\u{1b}[2m Connection closed\(reason.map { ": \($0)" } ?? "").\u{1b}[0m\r\n")
    }

    func reconnect() {
        disconnect()
        if isLocal { terminalView.feed(text: "\r\n") }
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
        shellTask?.cancel()
        outputTask?.cancel()
        integrationTask?.cancel()
        integrationTask = nil
        if installerFilter.isActive { _ = installerFilter.abandon() }
        heldInput = nil
        integrationActive = false
        commandStartedAt = nil
        stats.stop()
        let shell = self.shell
        self.shell = nil
        localShell = nil
        foregroundProcess = nil
        shell?.finish()
        if let connection { Task { await connection.close() } }
        connection = nil
        completion.hide()
        if state == .connected { state = .closed(nil) }
    }

    func tearDown() {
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

    // MARK: - I/O

    private func receive(_ bytes: [UInt8]) { receive(bytes[...]) }

    private func receive(_ bytes: ArraySlice<UInt8>) {
        lastOutputAt = Date()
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
        if heldInput != nil {
            heldInput! += bytes
            return
        }
        for event in tracker.feed(bytes) {
            switch event {
            case .submitted(let line):
                completion.hide()
                if line.map({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? true { commandStartedAt = Date() }
                if let line { commandSubmitted(line) }
            case .interrupted:
                completion.hide()
            }
        }
        shell.send(bytes)
        scheduleCompletion()
    }

    func sendText(_ text: String) { handleUserInput(Array(text.utf8)) }

    /// Inserts a command at the prompt (optionally executing it). Clears the
    /// current line first so snippets never get appended to half-typed text.
    func insertCommand(_ command: String, execute: Bool) {
        guard state == .connected else { return }
        if !tracker.isEmpty {
            handleUserInput([0x05]) // ^E: go to end
            handleUserInput(Array(repeating: 0x7F, count: tracker.line.count))
        }
        sendText(command + (execute ? "\r" : ""))
        terminalView.window?.makeFirstResponder(terminalView)
    }

    func resized(cols: Int, rows: Int) {
        gridCols = cols
        gridRows = rows
        shell?.resize(cols: cols, rows: rows)
        if completion.isVisible { updateCaret() }
    }

    func setTitle(_ t: String) { if !t.isEmpty { title = t } }

    func setDirectory(_ dir: String?) {
        guard !isLocal, let dir, let path = WorkingDirectoryReport.path(from: dir), path != cwd else { return }
        cwd = path
    }

    private func commandSubmitted(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        history.removeAll { $0 == trimmed }
        history.insert(trimmed, at: 0)
        if history.count > 1000 { history.removeLast(history.count - 1000) }
        onCommandSubmitted?(trimmed)
        if !isLocal && !integrationActive { trackDirectoryChange(trimmed) }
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
        guard autocompleteEnabled, state == .connected, let engine else { completion.hide(); return }
        guard tracker.isReliable, tracker.isAtEnd, !isInFullScreenApp else { completion.hide(); return }
        let line = tracker.textBeforeCursor
        if line.trimmingCharacters(in: .whitespaces).isEmpty && !force { completion.hide(); return }

        let cwd = self.cwd, history = self.history, snippets = self.snippetRefs
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            let results = await engine.suggestions(lineBeforeCursor: line, cwd: cwd, history: history, snippets: snippets)
            guard !Task.isCancelled, let self else { return }
            // The line may have changed while we were waiting on the remote.
            guard self.tracker.textBeforeCursor == line, !self.cursorLineLooksLikeSecretPrompt else { return }
            if results.isEmpty {
                self.completion.hide()
            } else {
                let previous = self.completion.selectedSuggestion?.id
                self.completion.suggestions = results
                self.completion.selected = results.firstIndex { $0.id == previous } ?? 0
                if previous == nil { self.completion.userNavigated = false }
                self.completion.query = CompletionEngine.context(for: line).current
                self.updateCaret()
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
        terminalView.window?.makeFirstResponder(terminalView)
    }

    /// Raw text of the token under the cursor as typed (including quotes/escapes).
    private var rawCurrentToken: String {
        let text = tracker.textBeforeCursor
        guard let lastSpace = text.lastIndex(where: { $0 == " " }) else { return text }
        // A backslash-escaped space belongs to the token.
        if lastSpace > text.startIndex, text[text.index(before: lastSpace)] == "\\" {
            let ctx = CompletionEngine.context(for: text)
            return String(text.suffix(ctx.current.count + ctx.current.filter { $0 == " " }.count))
        }
        return String(text[text.index(after: lastSpace)...])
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

    func scrolled(source: TerminalView, position: Double) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
    }

    func bell(source: TerminalView) {}

    func clipboardCopy(source: TerminalView, content: Data) {
        if let s = String(data: content, encoding: .utf8) {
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
        terminalView.feed(text: "\u{1b}[H\u{1b}[2J\u{1b}[3J")
        if state == .connected, !terminalView.getTerminal().isCurrentBufferAlternate { shell?.send([0x0C]) }
        terminalView.window?.makeFirstResponder(terminalView)
    }

    func showFindBar() {
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        terminalView.performFindPanelAction(item)
    }
}
