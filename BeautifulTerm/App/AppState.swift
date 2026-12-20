import SwiftUI
import SwiftData
import Observation

enum SidebarItem: Hashable {
    case home
    case snippets
    case session(UUID)
}

enum SessionMode: String, CaseIterable, Identifiable {
    case terminal, dashboard
    var id: String { rawValue }
    var label: String { self == .terminal ? "Terminal" : "Dashboard" }
    var symbol: String { self == .terminal ? "terminal" : "gauge.with.dots.needle.67percent" }
}

/// A pending "fill in variables and run" request.
struct SnippetRunRequest: Identifiable {
    let id = UUID()
    let snippet: Snippet
    let session: TerminalSession?
}

struct Toast: Identifiable, Equatable {
    enum Style { case success, failure, info }
    let id = UUID()
    var style: Style
    var title: String
    var detail: String?

    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

@MainActor
@Observable
final class AppState {
    /// One app-wide state: the app delegate routes Finder/URL opens here.
    static let shared = AppState()

    var sessions: [TerminalSession] = []
    var selection: SidebarItem? = .home
    var modes: [UUID: SessionMode] = [:]
    var showInspector = true
    enum Drawer: Equatable {
        case settings
        case host(Host?)
    }
    var drawer: Drawer?
    var editingHost: Bool {
        if case .host = drawer { return true }
        return false
    }

    var showPalette = false
    /// Text to start the palette with.
    @ObservationIgnored var paletteSeed: String?
    var showImport = false
    var newGroup: NewGroupRequest?
    var snippetRun: SnippetRunRequest?
    var snippetSearchRequest = 0
    var toast: Toast?

    @ObservationIgnored var modelContext: ModelContext?
    /// Opens (or re-opens) the main window; set by the root view.
    @ObservationIgnored var openMainWindow: (() -> Void)?
    /// Folders, scripts and ssh:// links that arrived before the window was ready.
    @ObservationIgnored private var pendingOpens: [URL] = []
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var didOpenExternally = false
    @ObservationIgnored private lazy var importedShellHistory: [String] = ShellHistoryImporter.load()

    var activeSession: TerminalSession? {
        if case .session(let id) = selection { return sessions.first { $0.id == id } }
        return nil
    }

    func mode(for session: TerminalSession) -> SessionMode { modes[session.id] ?? .terminal }

    // MARK: Sessions

    func open(_ host: Host) {
        let prefs = Preferences.current
        let session = TerminalSession(host: host.snapshot, theme: prefs.theme, fontSize: prefs.fontSize)
        configure(session, prefs: prefs)
        session.history = loadHistory(for: host.id)
        session.onUsernameChange = { [weak self] name in self?.changeUsername(name, host: host.id) }
        host.lastConnectedAt = .now
        add(session)
    }

    /// Switches to the host's open tab, or connects in a new one.
    func connectOrFocus(_ host: Host) {
        if let s = sessions.first(where: { !$0.isLocal && $0.host.id == host.id }) {
            selection = .session(s.id)
            if case .closed = s.state { s.reconnect() }
            if case .failed = s.state { s.reconnect() }
        } else {
            open(host)
        }
    }

    /// Connects to a typed or pasted address (`ubuntu@1.2.3.4`, `ssh -i key …`).
    /// A matching saved host is reused; otherwise the address is saved as a new
    /// host, so its password, history and stats carry over to next time.
    func quickConnect(_ target: SSHTarget) {
        guard let ctx = modelContext else { return }
        let user = target.user ?? NSUserName()
        let port = target.port ?? 22
        let hosts = (try? ctx.fetch(FetchDescriptor<Host>())) ?? []
        if let existing = hosts.first(where: {
            $0.hostname.caseInsensitiveCompare(target.host) == .orderedSame && $0.username == user && $0.port == port
        }) {
            connectOrFocus(existing)
            return
        }
        let key = target.identityFile.map { $0.hasPrefix("/") ? $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") : $0 }
        let colors = HostColor.allCases
        let host = Host(name: target.host, hostname: target.host, port: port, username: user,
                        authMethod: key == nil ? .password : .key, keyPath: key,
                        colorName: colors[hosts.count % colors.count].rawValue)
        ctx.insert(host)
        try? ctx.save()
        open(host)
        show(Toast(style: .info, title: "Saved \(target.host) to your hosts", detail: "Rename or remove it from the sidebar."))
    }

    /// Opens a tab running your login shell on this Mac.
    func openLocal(directory: String? = nil, command: String? = nil, keepOpenOnExit: Bool = false) {
        let prefs = Preferences.current
        var dir = directory
        if dir == nil, prefs.newTabDirectory == .current, let s = activeSession, s.isLocal { dir = s.cwd }
        let session = TerminalSession(local: LocalLaunchOptions(directory: dir, command: command, keepOpenOnExit: keepOpenOnExit),
                                      theme: prefs.theme, fontSize: prefs.fontSize)
        configure(session, prefs: prefs)
        var seen = Set<String>()
        session.history = (loadHistory(for: HostSnapshot.localID) + importedShellHistory).filter { seen.insert($0).inserted }
        session.onLocalExit = { [weak self, weak session] clean in
            guard let self, let session, clean, Preferences.current.closeOnCleanExit else { return }
            self.close(session)
        }
        add(session)
    }

    private func configure(_ session: TerminalSession, prefs: Preferences) {
        let hostID = session.host.id
        session.autocompleteEnabled = prefs.autocomplete
        session.stats.interval = prefs.statsInterval
        session.snippetRefs = loadSnippets(for: hostID)
        session.onCommandSubmitted = { [weak self] cmd in self?.recordHistory(cmd, host: hostID) }
        session.onSnippetRequested = { [weak self, weak session] id in
            guard let self, let snippet = self.snippet(id: id) else { return }
            self.present(snippet, in: session)
        }
    }

    private func add(_ session: TerminalSession) {
        sessions.append(session)
        selection = .session(session.id)
        session.connect()
    }

    /// Keeps open tabs in step with an edited host; changes apply on the next reconnect.
    func hostDidChange(_ host: Host) {
        let snap = host.snapshot
        for s in sessions where s.host.id == host.id { s.update(host: snap) }
    }

    /// Opens the host editor for a saved host.
    func editHost(id: UUID) {
        guard let ctx = modelContext,
              let host = try? ctx.fetch(FetchDescriptor<Host>(predicate: #Predicate { $0.id == id })).first else { return }
        drawer = .host(host)
    }

    private func changeUsername(_ name: String, host id: UUID) {
        guard let ctx = modelContext,
              let host = try? ctx.fetch(FetchDescriptor<Host>(predicate: #Predicate { $0.id == id })).first else { return }
        host.username = name
        try? ctx.save()
        hostDidChange(host)
    }

    func close(_ session: TerminalSession) {
        session.tearDown()
        let index = sessions.firstIndex { $0.id == session.id }
        sessions.removeAll { $0.id == session.id }
        modes[session.id] = nil
        if case .session(let id) = selection, id == session.id {
            if let index, !sessions.isEmpty {
                selection = .session(sessions[min(index, sessions.count - 1)].id)
            } else {
                selection = .home
            }
        }
    }

    /// Closes a tab, asking first if a local program is still running in it.
    func requestClose(_ session: TerminalSession) {
        if session.isLocal {
            session.refreshLocalInfo()
            if let running = session.foregroundProcess {
                let alert = NSAlert()
                alert.messageText = "Close this tab?"
                alert.informativeText = "“\(running)” is still running. Closing the tab will end it."
                alert.addButton(withTitle: "Close")
                alert.addButton(withTitle: "Cancel")
                if let window = session.terminalView.window {
                    alert.beginSheetModal(for: window) { [weak self] response in
                        if response == .alertFirstButtonReturn { self?.close(session) }
                    }
                } else if alert.runModal() == .alertFirstButtonReturn {
                    close(session)
                }
                return
            }
        }
        close(session)
    }

    /// ⌘W: closes the active tab when the main window is in front, otherwise the front window.
    func closeTabOrWindow() {
        let key = NSApp.keyWindow
        if let s = activeSession, let w = s.terminalView.window, w === key, w.attachedSheet == nil {
            requestClose(s)
        } else {
            key?.performClose(nil)
        }
    }

    func selectAdjacent(_ delta: Int) {
        guard !sessions.isEmpty else { return }
        let current = activeSession.flatMap { s in sessions.firstIndex { $0.id == s.id } } ?? -1
        select(index: ((current + delta) % sessions.count + sessions.count) % sessions.count)
    }

    func adjustFontSize(_ delta: Int) {
        let size = delta == 0 ? 13 : min(28, max(9, Preferences.current.fontSize + CGFloat(delta)))
        UserDefaults.standard.set(Double(size), forKey: Preferences.Keys.fontSize)
        applyPreferences()
    }

    // MARK: Startup and external opens

    /// Called once the window and model context exist.
    func windowDidAppear() {
        isReady = true
        if sessions.isEmpty, Preferences.current.startup == .terminal {
            // Give Finder/URL open events a moment to arrive first, so a cold
            // launch for a script doesn't also open an empty tab.
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                if self.sessions.isEmpty, !self.didOpenExternally { self.openLocal() }
            }
        }
        drainPendingOpens()
    }

    /// Folders, shell scripts and ssh:// links from Finder, the Dock or other apps.
    func handle(_ urls: [URL]) {
        pendingOpens += urls
        didOpenExternally = true
        if isReady { drainPendingOpens() }
        if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { openMainWindow?() }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func drainPendingOpens() {
        let urls = pendingOpens
        pendingOpens = []
        for url in urls { route(url) }
    }

    private func route(_ url: URL) {
        if url.isFileURL {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
            if isDir.boolValue {
                openLocal(directory: url.path)
            } else if FileManager.default.isExecutableFile(atPath: url.path) || ["command", "tool", "sh"].contains(url.pathExtension.lowercased()) {
                // Like Terminal.app: run the script in a new tab and leave its output on screen.
                openLocal(directory: url.deletingLastPathComponent().path,
                          command: SnippetRenderer.shellQuote(url.path) + " ; exit", keepOpenOnExit: true)
            } else {
                openLocal(directory: url.deletingLastPathComponent().path)
            }
            return
        }
        guard let link = SSHLink(url: url) else {
            show(Toast(style: .failure, title: "Can't open this link", detail: url.absoluteString))
            return
        }
        if let host = savedHost(matching: link) {
            open(host)
        } else {
            // Unknown server: hand it to the system ssh client in a local tab.
            openLocal(command: link.command, keepOpenOnExit: true)
        }
    }

    private func savedHost(matching link: SSHLink) -> Host? {
        guard let ctx = modelContext, let hosts = try? ctx.fetch(FetchDescriptor<Host>()) else { return nil }
        return hosts.first { h in
            h.hostname.caseInsensitiveCompare(link.host) == .orderedSame
                && (link.user == nil || h.username == link.user)
                && (link.port == nil || h.port == link.port)
        }
    }

    func select(index: Int) {
        guard sessions.indices.contains(index) else { return }
        selection = .session(sessions[index].id)
    }

    func applyPreferences() {
        let prefs = Preferences.current
        for s in sessions {
            s.apply(theme: prefs.theme, fontSize: prefs.fontSize)
            s.autocompleteEnabled = prefs.autocomplete
            s.stats.interval = prefs.statsInterval
        }
    }

    // MARK: Snippets

    func snippet(id: UUID) -> Snippet? {
        guard let ctx = modelContext else { return nil }
        var d = FetchDescriptor<Snippet>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first
    }

    func loadSnippets(for host: UUID?) -> [SnippetRef] {
        guard let ctx = modelContext, let all = try? ctx.fetch(FetchDescriptor<Snippet>()) else { return [] }
        return all.filter { $0.isAvailable(for: host) }.map(\.ref)
    }

    func refreshSnippetRefs() {
        for s in sessions { s.snippetRefs = loadSnippets(for: s.host.id) }
    }

    func run(_ snippet: Snippet) {
        present(snippet, in: activeSession)
    }

    /// Fills in a snippet's variables right in the terminal, below the prompt.
    /// Without a connected terminal, a sheet offers to copy the command instead.
    func present(_ snippet: Snippet, in session: TerminalSession?) {
        let target = session ?? activeSession ?? sessions.first
        if let s = target, s.state.isConnected {
            modes[s.id] = .terminal
            selection = .session(s.id)
            s.snippetForm = SnippetForm(snippet: snippet, host: s.host)
        } else {
            snippetRun = SnippetRunRequest(snippet: snippet, session: target)
        }
    }

    func seedDefaultsIfNeeded() {
        guard let ctx = modelContext else { return }
        let cleanupKey = "removedSampleHosts.v1"
        if !UserDefaults.standard.bool(forKey: cleanupKey) {
            do {
                let hosts = try ctx.fetch(FetchDescriptor<Host>())
                for host in hosts where host.isUnmodifiedSample { ctx.delete(host) }
                try ctx.save()
                UserDefaults.standard.set(true, forKey: cleanupKey)
            } catch {
                show(Toast(style: .failure, title: "Couldn’t remove sample hosts", detail: error.localizedDescription))
            }
        }
        let key = "didSeedSnippets.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        for s in DefaultSnippets.all {
            ctx.insert(Snippet(name: s.name, command: s.command, detail: s.detail, folder: s.folder))
        }
        try? ctx.save()
        UserDefaults.standard.set(true, forKey: key)
    }

    // MARK: History

    private func loadHistory(for host: UUID) -> [String] {
        guard let ctx = modelContext else { return [] }
        var d = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.hostID == host },
                                              sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 1000
        var seen = Set<String>()
        return ((try? ctx.fetch(d)) ?? []).map(\.command).filter { seen.insert($0).inserted }
    }

    private func recordHistory(_ command: String, host: UUID) {
        guard let ctx = modelContext else { return }
        ctx.insert(HistoryEntry(hostID: host, command: command))
        try? ctx.save()
    }

    // MARK: Toasts

    func show(_ toast: Toast) {
        withAnimation(.spring(duration: 0.3)) { self.toast = toast }
        let id = toast.id
        Task {
            try? await Task.sleep(for: .seconds(toast.style == .success ? 2 : 3.5))
            if self.toast?.id == id { withAnimation(.easeOut(duration: 0.25)) { self.toast = nil } }
        }
    }
}

/// User preferences backed by UserDefaults (also bound with @AppStorage in Settings).
struct Preferences {
    enum Startup: String, CaseIterable, Identifiable {
        case terminal, home
        var id: String { rawValue }
    }

    enum NewTabDirectory: String, CaseIterable, Identifiable {
        case home, current
        var id: String { rawValue }
    }

    var themeID: String
    var fontSize: CGFloat
    var autocomplete: Bool
    var statsInterval: Double
    var startup: Startup
    var shellPath: String?
    var newTabDirectory: NewTabDirectory
    var closeOnCleanExit: Bool
    var serverIntegration: ShellIntegration.Mode

    var appearance: AppAppearance

    /// The terminal theme for the app's current light or dark appearance.
    @MainActor var theme: TerminalTheme { TerminalTheme.resolve(themeID, dark: AppAppearance.isDark) }

    static var current: Preferences {
        let d = UserDefaults.standard
        return Preferences(
            themeID: d.string(forKey: Keys.theme) ?? TerminalTheme.automaticID,
            fontSize: d.object(forKey: Keys.fontSize) as? CGFloat ?? 13,
            autocomplete: d.object(forKey: Keys.autocomplete) as? Bool ?? true,
            statsInterval: d.object(forKey: Keys.statsInterval) as? Double ?? 2,
            startup: Startup(rawValue: d.string(forKey: Keys.startup) ?? "") ?? .terminal,
            shellPath: d.string(forKey: Keys.shellPath).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 },
            newTabDirectory: NewTabDirectory(rawValue: d.string(forKey: Keys.newTabDirectory) ?? "") ?? .current,
            closeOnCleanExit: d.object(forKey: Keys.closeOnCleanExit) as? Bool ?? true,
            serverIntegration: ShellIntegration.Mode(rawValue: d.string(forKey: Keys.serverIntegration) ?? "") ?? .modernPrompt,
            appearance: AppAppearance(rawValue: d.string(forKey: Keys.appearance) ?? "") ?? .system)
    }

    enum Keys {
        static let theme = "terminal.theme"
        static let fontSize = "terminal.fontSize"
        static let autocomplete = "terminal.autocomplete"
        static let statsInterval = "stats.interval"
        static let startup = "app.startup"
        static let shellPath = "local.shellPath"
        static let newTabDirectory = "local.newTabDirectory"
        static let closeOnCleanExit = "local.closeOnCleanExit"
        static let serverIntegration = "ssh.shellIntegration"
        static let appearance = "app.appearance"
    }
}
