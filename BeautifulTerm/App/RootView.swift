import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(Preferences.Keys.appearance) private var appearance = AppAppearance.system.rawValue
    @AppStorage(Preferences.Keys.theme) private var themeID = TerminalTheme.automaticID
    private var theme: TerminalTheme { TerminalTheme.resolve(themeID, dark: colorScheme == .dark) }

    /// Terminal-first: start with the sidebar tucked away, like a plain terminal window.
    @State private var showSidebar = Preferences.current.startup != .terminal
    @AppStorage("compactToolbar") private var compact = true
    @State private var sidebarSearch = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var app = app
        let _ = app.styleRevision
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showSidebar && !app.hideChrome {
                    SidebarPanel(search: $sidebarSearch)
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .disabled(app.editingHost)
            .overlay {
                GeometryReader { bounds in
                    ZStack(alignment: .trailing) {
                        if let drawer = app.drawer {
                            Color.black.opacity(0.08)
                                .onTapGesture { if drawer == .settings { app.drawer = nil } }
                                .accessibilityHidden(true)
                                .transition(.opacity)
                            drawerContent(drawer)
                                .frame(width: bounds.size.width * 0.4, height: bounds.size.height - 16)
                                .background(.regularMaterial, in: .rect(cornerRadius: 12))
                                .clipShape(.rect(cornerRadius: 12))
                                .shadow(color: .black.opacity(0.14), radius: 12, x: -3, y: 3)
                                .padding(.trailing, 8)
                                .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .animation(.easeOut(duration: reduceMotion ? 0.1 : 0.2), value: app.drawer != nil)
                }
            }
            .onChange(of: app.drawer) {
                if app.drawer == nil, !app.showPalette, let session = app.activeSession, app.mode(for: session) == .terminal {
                    session.focusTerminal()
                }
            }
            .onChange(of: app.showPalette) { if app.showPalette, app.drawer == .settings { app.drawer = nil } }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .toolbar {
                if !compact {
                    if #available(macOS 26, *) {
                        ToolbarItem { ToolbarStatus() }
                            .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem { ToolbarStatus() }
                    }
                }
                ToolbarItem(placement: .navigation) {
                    Button("Toggle Sidebar", systemImage: "sidebar.left") { showSidebar.toggle() }
                        .help("Toggle Sidebar (⌃⌘S)")
                        .mapped("Toggle Sidebar")
                }
            }
            if showsStatusBar, !app.hideChrome, let session = app.activeSession {
                TerminalStatusBar(session: session, theme: theme)
                    .id(session.id)
            }
        }
        .background {
            if app.activeSession != nil {
                theme.swiftUIBackground
            }
        }
        .overlay {
            if app.showPalette {
                CommandPaletteView()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .overlay(alignment: .top) {
            if let notice = Updates.shared.notice, app.drawer == nil, !app.showPalette {
                UpdateBanner(updates: .shared, notice: notice)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                ToastView(toast: toast, theme: theme)
                    .id(toast.id)
                    .padding(.horizontal, 16)
                    .padding(.bottom, showsStatusBar ? 40 : 16)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .offset(y: 8).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.22), value: app.showPalette)
        .onChange(of: appearance) { AppAppearance.apply(appearance) }
        // "Automatic" terminal themes follow light and dark mode.
        .onChange(of: colorScheme) { app.applyPreferences() }
        .sheet(item: $app.newGroup) { request in NewGroupSheet(selected: request.selected) }
        .sheet(isPresented: $app.showImport) {
            ImportSSHConfigSheet()
        }
        .sheet(item: $app.snippetRun) { request in
            SnippetRunSheet(request: request)
        }
        .toolbarVisibility(app.hideChrome ? .hidden : .automatic, for: .windowToolbar)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if (note.object as? NSWindow) === app.window { app.endPresentation() }
        }
        .background(WindowReader(app: app))
        .sheet(item: $app.panel, onDismiss: { app.activeSession?.focusTerminal() }) { panel in UtilityView(panel: panel) }
        .onAppear {
            AppAppearance.apply(appearance)
            app.modelContext = modelContext
            if app.extraWindow == nil { app.openMainWindow = { [openWindow] in openWindow(id: "main") } }
            else { app.openMainWindow = { [weak app] in app?.window?.makeKeyAndOrderFront(nil) } }
            app.seedDefaultsIfNeeded()
            #if DEBUG
                DebugDemo.run(app: app, context: modelContext)
            #endif
            app.windowDidAppear()
        }
    }

    private var showsStatusBar: Bool {
        guard let session = app.activeSession else { return false }
        return app.mode(for: session) == .terminal
    }

    @ViewBuilder
    private func drawerContent(_ drawer: AppState.Drawer) -> some View {
        switch drawer {
        case .settings: SettingsView()
        case .host(let host): HostEditorView(host: host).id(host?.id)
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch app.selection {
        case .snippets:
            SnippetLibraryView(theme: theme)
        case .session(let id):
            if let session = app.sessions.first(where: { $0.id == id }) {
                // Keep the strip mounted while the terminal changes underneath it.
                VStack(spacing: 0) {
                    if !app.hideChrome { SessionTabBar(theme: theme) }
                    if let i = app.tabIndex, app.tabs[i].tree.ids.count > 1, !app.tabs[i].zoom, !app.presenting {
                        let tab = app.tabs[i]
                        PaneView(tree: Binding(get: { app.tabs.first { $0.id == tab.id }?.tree ?? tab.tree },
                                               set: { value in if let j = app.tabs.firstIndex(where: {$0.id == tab.id}) { app.tabs[j].tree = value } }), theme: theme)
                            .id(tab.id)
                    } else {
                        SessionView(session: session, theme: theme).id(session.id)
                    }
                }
            } else {
                HostsHomeView()
            }
        default:
            HostsHomeView()
        }
    }
}

struct ToastView: View {
    let toast: Toast
    let theme: TerminalTheme
    private var style: TermStyle { TermStyle(theme: theme, fontSize: 13) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 23, height: 23)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            if toast.style == .success, let detail = toast.detail, !detail.isEmpty {
                title
                Rectangle().fill(style.border).frame(width: 1, height: 14)
                Text(detail)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(style.fg.opacity(0.8))
                    .lineLimit(1).truncationMode(.middle)
                    .layoutPriority(-1)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    title
                    if let detail = toast.detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 12))
                            .foregroundStyle(style.fg.opacity(0.8)).lineLimit(3)
                    }
                }
            }
        }
        .padding(.leading, 9).padding(.trailing, 14).padding(.vertical, 8)
        .background(theme.swiftUIChrome, in: shape)
        .overlay(shape.strokeBorder(tint.opacity(0.28), lineWidth: 1))
        .shadow(color: .black.opacity(theme.isDark ? 0.24 : 0.12), radius: 8, y: 3)
        // Limit long messages without stretching the visible background.
        .frame(maxWidth: 460)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(toast.title).font(.system(size: 13, weight: .semibold))
            .foregroundStyle(style.fg).lineLimit(2)
    }

    private var symbol: String {
        switch toast.style {
        case .success: "checkmark"
        case .failure: "exclamationmark.triangle"
        case .info: "info"
        }
    }

    private var tint: Color {
        switch toast.style {
        case .success: style.green
        case .failure: style.red
        case .info: style.accent
        }
    }
}
