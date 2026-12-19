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
    @State private var sidebarSearch = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showSidebar {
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
                ToolbarItem(placement: .automatic) {
                    Text("v\(Updates.version)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help("Beautiful Term v\(Updates.version)")
                }
                ToolbarItem(placement: .navigation) {
                    Button("Toggle Sidebar", systemImage: "sidebar.left") { showSidebar.toggle() }
                        .help("Toggle Sidebar (⌃⌘S)")
                        .keyboardShortcut("s", modifiers: [.command, .control])
                }
            }
            if let session = app.activeSession, app.mode(for: session) == .terminal {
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
                ToastView(toast: toast)
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.22), value: app.showPalette)
        .onChange(of: appearance) { AppAppearance.apply(appearance) }
        // "Automatic" terminal themes follow light and dark mode.
        .onChange(of: colorScheme) { app.applyPreferences() }
        .sheet(isPresented: $app.showImport) {
            ImportSSHConfigSheet()
        }
        .sheet(item: $app.snippetRun) { request in
            SnippetRunSheet(request: request)
        }
        .onAppear {
            AppAppearance.apply(appearance)
            app.modelContext = modelContext
            app.openMainWindow = { [openWindow] in openWindow(id: "main") }
            app.seedDefaultsIfNeeded()
            #if DEBUG
            DebugDemo.run(app: app, context: modelContext)
            #endif
            app.windowDidAppear()
        }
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
            SnippetLibraryView()
        case .session(let id):
            if let session = app.sessions.first(where: { $0.id == id }) {
                // Keep the strip mounted while the terminal changes underneath it.
                VStack(spacing: 0) {
                    if app.sessions.count > 1 {
                        SessionTabBar(theme: theme)
                    }
                    SessionView(session: session, theme: theme)
                        .id(session.id)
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

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title).font(.callout.weight(.semibold))
                if let d = toast.detail, !d.isEmpty {
                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline.opacity(0.7), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }

    private var symbol: String {
        switch toast.style {
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }

    private var color: Color {
        switch toast.style {
        case .success: Theme.success
        case .failure: Theme.danger
        case .info: Theme.accent
        }
    }
}
