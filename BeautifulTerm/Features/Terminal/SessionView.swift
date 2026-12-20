import SwiftUI
import SwiftData

struct SessionView: View {
    @Environment(AppState.self) private var app
    let session: TerminalSession
    let theme: TerminalTheme

    private var style: TermStyle { TermStyle(theme: theme, fontSize: session.fontSize) }
    /// Space around the terminal text inside its pane.
    static var terminalInset: EdgeInsets {
        let x = UserDefaults.standard.object(forKey: "horizontal") as? Double ?? 10
        let y = UserDefaults.standard.object(forKey: "vertical") as? Double ?? 8
        return EdgeInsets(top: y, leading: x, bottom: y, trailing: x)
    }

    var body: some View {
        let mode = app.mode(for: session)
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
            if !app.hideChrome && app.activeSession === session && session.filesVisible && session.state.isConnected && session.nativeSSH {
                RemoteFiles(session: session).frame(width: 320)
            } else if !app.hideChrome && app.activeSession === session && app.showInspector && mode == .terminal && session.nativeSSH {
                Rectangle().fill(Theme.hairline).frame(width: 1)
                DashboardView(session: session, compact: true)
                    .frame(width: 300)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: app.showInspector)
        .animation(.easeInOut(duration: 0.2), value: mode)
        .toolbar { if app.activeSession === session { toolbar(mode: mode) } }
        .navigationTitle(app.activeSession?.locationDescription ?? windowTitle)
        .onChange(of: session.hostKeyPrompt?.id) { _, id in
            // Questions about the connection are asked in the terminal.
            if id != nil { app.modes[session.id] = .terminal }
        }
    }

    @ToolbarContentBuilder
    private func toolbar(mode: SessionMode) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { app.panel = .history } label: { Label("History", systemImage: "clock.arrow.circlepath") }
            Menu { PaneMenu(app: app) } label: { Image(systemName: "rectangle.split.2x1") }
            if session.nativeSSH {
                Button { session.filesVisible.toggle() } label: { Label("Remote Files", systemImage: "folder") }.disabled(!session.state.isConnected)
                Picker("View", selection: Binding(get: { app.mode(for: session) }, set: { app.modes[session.id] = $0 })) {
                    ForEach(SessionMode.allCases) { m in
                        Label(m.label, systemImage: m.symbol).labelStyle(.iconOnly).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .help("Terminal or dashboard (⌥⌘D)")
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
        let _ = app.styleRevision
        let inset = Self.terminalInset
        return ZStack(alignment: .top) {
            Color(nsColor: TerminalOptionsUI.color("backgroundColor") ?? theme.background)
            TerminalContainerView(session: session)
                .padding(inset)
                .overlay {
                    AutocompletePopover(session: session, theme: theme)
                        .padding(inset)
                }
            if session.find.visible {
                FindHighlights(session: session).padding(inset).allowsHitTesting(false)
                FindStrip(find: session.find).frame(maxWidth: 490).environment(\.colorScheme, theme.colorScheme)
            }
            inlinePanel
        }
        .clipped()
        .overlay(alignment: .bottomTrailing) {
            if session.awayFromBottom {
                Button { session.latest() } label: { Label("Latest", systemImage: "arrow.down") }
                    .buttonStyle(.borderedProminent).controlSize(.small).clipShape(Capsule()).padding(14)
            }
        }
        .overlay { if session.flashing { Rectangle().strokeBorder(style.accent, lineWidth: 4).allowsHitTesting(false) } }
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
                guard app.activeSession === session, app.drawer == nil, !app.showPalette, session.hostKeyPrompt != nil else { return false }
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

struct SessionTabBar: View {
    @Environment(AppState.self) private var app
    let theme: TerminalTheme

    var body: some View {
        GeometryReader { bounds in
            let count = max(1, app.tabs.count)
            let available = max(0, bounds.size.width - 48)
            let width = min(208, max(128, (available - 16) / CGFloat(count)))
            HStack(spacing: 4) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(Array(app.tabSessions.enumerated()), id: \.element.id) { index, session in
                                let active = session.id == app.activeSession?.id
                                SessionTab(session: session, index: index, isActive: active)
                                    .frame(width: width, height: 32)
                                    .background {
                                        if active {
                                            BrowserTabShape().fill(theme.swiftUIBackground)
                                        }
                                    }
                                    .zIndex(active ? 1 : 0)
                                    .id(session.id)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: app.activeSession?.id, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: available) {
                        if let id = app.activeSession?.id { proxy.scrollTo(id) }
                    }
                }
                .frame(width: min(available, width * CGFloat(count) + 16))

                NewTabMenu()
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(TabIconStyle())
                    .padding(.bottom, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .frame(height: 38)
        .background(Color.black.opacity(theme.isDark ? 0.30 : 0.09))
        .background(theme.swiftUIBackground)
        .environment(\.colorScheme, theme.colorScheme)
    }
}

/// The bottom corners flare out to meet the terminal surface.
private struct BrowserTabShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        return Path { p in
            p.move(to: CGPoint(x: -8, y: h))
            p.addQuadCurve(to: CGPoint(x: 0, y: h - 8), control: CGPoint(x: 0, y: h))
            p.addLine(to: CGPoint(x: 0, y: 10))
            p.addQuadCurve(to: CGPoint(x: 10, y: 0), control: .zero)
            p.addLine(to: CGPoint(x: w - 10, y: 0))
            p.addQuadCurve(to: CGPoint(x: w, y: 10), control: CGPoint(x: w, y: 0))
            p.addLine(to: CGPoint(x: w, y: h - 8))
            p.addQuadCurve(to: CGPoint(x: w + 8, y: h), control: CGPoint(x: w, y: h))
            p.closeSubpath()
        }
    }
}

private struct NewTabMenu: View {
    @Environment(AppState.self) private var app

    var body: some View {
        Menu {
            HostPickerMenu()
        } label: {
            Label("New Tab", systemImage: "plus")
                .labelStyle(.iconOnly)
        } primaryAction: {
            app.openLocal()
        }
        .help("New terminal tab (⌘T). Hold to connect to a server.")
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
        Button("New Host…") { app.drawer = .host(nil) }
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

    private var tab: WorkspaceTab? { app.tabs.first { $0.focus == session.id } }
    private var title: String {
        if let tab, !tab.name.isEmpty { return tab.name }
        if session.isLocal, session.tabTitle == "~", let shell = session.shellName {
            return "\(shell) · ~"
        }
        return session.tabTitle
    }

    var body: some View {
        HStack(spacing: 2) {
            Button {
                app.selection = .session(session.id)
                session.focusTerminal()
            } label: {
                HStack(spacing: 8) {
                    if let tab, tab.pinned { Image(systemName: "pin.fill") }
                    if session.isPrivate { Image(systemName: "eye.slash") }
                    if let c = HostColor(rawValue: tab?.color ?? "") { Circle().fill(c.color).frame(width: 7, height: 7) }
                    if session.isLocal {
                        Image(systemName: "terminal")
                            .font(.system(size: 12, weight: .medium))
                    } else {
                        StatusDot(state: session.state, color: session.host.color, size: 8)
                    }
                    if let tab, tab.tree.ids.count > 1 { Text("\(tab.tree.ids.count)").font(.caption) }
                    if let tab {
                        let panes = tab.tree.ids.compactMap(app.session)
                        if panes.contains(where: { $0.awaitingInput }) {
                            Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange).accessibilityLabel("Waiting for input")
                        } else if let changed = panes.first(where: { $0.unread }) {
                            if let result = changed.lastCommand {
                                Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(result.succeeded ? Color.green : Color.red)
                                    .accessibilityLabel(result.succeeded ? "Command succeeded" : "Command failed")
                            } else {
                                Image(systemName: "circle.fill").foregroundStyle(Color.accentColor).accessibilityLabel("Background activity")
                            }
                        }
                    }
                    Text(title)
                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive || hovering ? .primary : .secondary)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .help(session.locationDescription + (index < 9 ? "  (⌘\(index + 1))" : ""))

            Button("Close tab", systemImage: "xmark") {
                if let tab { app.closeTabs([tab]) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(TabIconStyle(size: 20))
            .opacity(isActive || hovering ? 1 : 0)
            .allowsHitTesting(isActive || hovering)
            .help(isActive ? "Close tab (⌘W)" : "Close tab")
            .padding(.trailing, 7)
        }
        .background {
            if hovering && !isActive {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.primary.opacity(0.07))
                    .padding(2)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .modifier(TabActions(app: app, session: session, tab: tab))
    }
}

private struct TabIconStyle: ButtonStyle {
    var size: CGFloat = 26
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.47, weight: .semibold))
            .foregroundStyle(hovering ? .primary : .secondary)
            .frame(width: size, height: size)
            .background(Circle().fill(.primary.opacity(configuration.isPressed ? 0.18 : hovering ? 0.1 : 0)))
            .contentShape(Circle())
            .onHover { hovering = $0 }
    }
}
