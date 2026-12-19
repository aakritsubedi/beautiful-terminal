import SwiftUI
import SwiftData

struct SessionView: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(Preferences.Keys.theme) private var themeID = TerminalTheme.automaticID
    let session: TerminalSession

    private var theme: TerminalTheme { TerminalTheme.resolve(themeID, dark: colorScheme == .dark) }
    private var style: TermStyle { TermStyle(theme: theme, fontSize: session.fontSize) }
    /// Space around the terminal text inside its pane.
    static let terminalInset = EdgeInsets(top: 10, leading: 14, bottom: 6, trailing: 4)

    var body: some View {
        let mode = app.mode(for: session)
        VStack(spacing: 0) {
            if app.sessions.count > 1 {
                SessionTabBar()
            }
            HStack(spacing: 0) {
                ZStack {
                    terminal
                        .opacity(mode == .terminal ? 1 : 0)
                        .allowsHitTesting(mode == .terminal)
                    if mode == .dashboard {
                        DashboardView(session: session, compact: false)
                            .transition(.opacity)
                    }
                }
                if app.showInspector && mode == .terminal && !session.isLocal {
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    DashboardView(session: session, compact: true)
                        .frame(width: 300)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.3), value: app.showInspector)
            .animation(.easeInOut(duration: 0.2), value: mode)
            if mode == .terminal {
                TerminalStatusBar(session: session, theme: theme)
            }
        }
        .background(theme.swiftUIBackground)
        .toolbar { toolbar(mode: mode) }
        .navigationTitle(windowTitle)
        .onChange(of: session.hostKeyPrompt?.id) { _, id in
            // Questions about the connection are asked in the terminal.
            if id != nil { app.modes[session.id] = .terminal }
        }
    }

    @ToolbarContentBuilder
    private func toolbar(mode: SessionMode) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                HostPickerMenu()
            } label: {
                Label("New Tab", systemImage: "plus")
            } primaryAction: {
                app.openLocal()
            }
            .help("New terminal tab (⌘T). Hold to connect to a server.")
            if !session.isLocal {
                Picker("View", selection: Binding(get: { app.mode(for: session) }, set: { app.modes[session.id] = $0 })) {
                    ForEach(SessionMode.allCases) { m in
                        Label(m.label, systemImage: m.symbol).labelStyle(.iconOnly).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .help("Terminal or dashboard (⇧⌘D)")
                Button {
                    app.showInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help("Live stats beside the terminal (⌘I)")
                .disabled(mode == .dashboard)
            }
            Button {
                app.showPalette = true
            } label: {
                Label("Command Palette", systemImage: "magnifyingglass")
            }
            .help("Snippets, hosts and actions (⌘K)")
        }
    }

    private var windowTitle: String {
        if session.isLocal { return session.locationDescription }
        let base = "\(session.host.username)@\(session.host.hostname)"
        return session.host.port == 22 ? base : base + ":\(session.host.port)"
    }

    private var terminal: some View {
        let inset = Self.terminalInset
        return ZStack(alignment: .top) {
            theme.swiftUIBackground
            TerminalContainerView(session: session)
                .padding(inset)
                .overlay {
                    AutocompletePopover(session: session, theme: theme)
                        .padding(inset)
                }
            inlinePanel
        }
        .clipped()
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
    }

    /// Questions asked in the terminal, under the prompt.
    @ViewBuilder
    private var inlinePanel: some View {
        let inset = Self.terminalInset
        if let prompt = session.hostKeyPrompt {
            InlinePlacement(session: session, inset: inset, background: style.background) {
                HostKeyInline(prompt: prompt, style: style) { session.resolveHostKey($0) }
            }
            .id(prompt.id)
            .panelKeys(window: { [weak session] in session?.terminalView.window }) { code, _ in
                guard session.hostKeyPrompt != nil else { return false }
                if KeyCode.isReturn(code) { session.resolveHostKey(true); return true }
                if code == KeyCode.escape { session.resolveHostKey(false); return true }
                return false
            }
        } else if case .needsSecret(let kind, let message) = session.state {
            InlinePlacement(session: session, inset: inset, background: style.background) {
                CredentialInline(session: session, kind: kind, message: message, style: style)
            }
            .id("\(kind)-\(message ?? "")")
        } else if let form = session.snippetForm {
            InlinePlacement(session: session, inset: inset, background: style.background) {
                SnippetInlineForm(form: form, session: session, style: style)
            }
            .id(ObjectIdentifier(form))
        }
    }

    /// Connection problems, as a bar along the bottom of the terminal.
    @ViewBuilder
    private var actionBar: some View {
        if let user = session.suggestedUsername {
            TerminalActionBar(tone: .warning, title: "The server asks you to log in as \(user)",
                              detail: "\(session.host.username) was refused. Reconnecting saves \(user) as this host's user.",
                              actions: [("⌘R", "reconnect as \(user)", { session.reconnect(as: user) })],
                              style: style, primary: { session.reconnect(as: user) })
        } else {
            switch session.state {
            case .failed(let message):
                TerminalActionBar(tone: .error, title: session.isLocal ? "Couldn't start the shell" : "Couldn't connect",
                                  detail: message, actions: failureActions, style: style, primary: { session.reconnect() })
            case .closed(let reason):
                if session.isLocal {
                    TerminalActionBar(tone: .neutral, title: reason ?? "Process completed", detail: nil,
                                      actions: [("⌘R", "restart shell", { session.reconnect() }),
                                                ("⌘W", "close tab", { app.close(session) })],
                                      style: style, primary: { session.reconnect() })
                } else {
                    TerminalActionBar(tone: .neutral, title: "Disconnected", detail: reason,
                                      actions: [("⌘R", "reconnect", { session.reconnect() }),
                                                ("⌘W", "close tab", { app.close(session) })],
                                      style: style, primary: { session.reconnect() })
                }
            default:
                EmptyView()
            }
        }
    }

    private var failureActions: [(key: String, label: String, perform: () -> Void)] {
        var actions: [(key: String, label: String, perform: () -> Void)] = [("⌘R", session.isLocal ? "try again" : "reconnect", { session.reconnect() })]
        if !session.isLocal {
            actions.append(("", "edit host…", { app.editHost(id: session.host.id) }))
        }
        return actions
    }
}

// MARK: - Tab bar

/// Terminal-style tabs: equal widths across the window, shown with two or more tabs.
struct SessionTabBar: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(app.sessions.enumerated()), id: \.element.id) { index, s in
                let active = app.activeSession?.id == s.id
                if index > 0 {
                    Rectangle().fill(Theme.hairline).frame(width: 1).padding(.vertical, active ? 0 : 6)
                }
                SessionTab(session: s, index: index, isActive: active)
            }
        }
        .frame(height: 30)
        // Unselected tabs sit a shade darker than the window; the selected one matches it.
        .background(Color.black.opacity(colorScheme == .dark ? 0.28 : 0.07))
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

struct HostPickerMenu: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        let hosts = (try? modelContext.fetch(FetchDescriptorHosts.all)) ?? []
        Button("New Terminal Tab") { app.openLocal() }
        Divider()
        ForEach(hosts) { h in
            Button(h.name) { app.open(h) }
        }
        if !hosts.isEmpty { Divider() }
        Button("New Host…") { app.isCreatingHost = true }
    }
}

enum FetchDescriptorHosts {
    static var all: FetchDescriptor<Host> { FetchDescriptor<Host>(sortBy: [SortDescriptor(\.name)]) }
}

private struct SessionTab: View {
    @Environment(AppState.self) private var app
    let session: TerminalSession
    let index: Int
    let isActive: Bool
    @State private var hovering = false

    var body: some View {
        ZStack {
            HStack(spacing: 6) {
                Group {
                    if session.isLocal {
                        Image(systemName: "terminal")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else {
                        StatusDot(state: session.state, color: session.host.color, size: 6)
                    }
                }
                Text(session.tabTitle)
                    .font(.system(size: 12, weight: isActive ? .medium : .regular))
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 26)
            HStack {
                Button {
                    app.requestClose(session)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .help("Close tab (⌘W)")
                Spacer()
                if index < 9 {
                    Text("⌘\(index + 1)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .opacity(hovering ? 1 : 0)
                }
            }
            .padding(.horizontal, 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isActive ? Color(nsColor: .windowBackgroundColor) : (hovering ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { app.selection = .session(session.id) }
        .onHover { hovering = $0 }
        .help(session.isLocal ? session.locationDescription : session.host.address)
    }
}

