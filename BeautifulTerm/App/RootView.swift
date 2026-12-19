import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(Preferences.Keys.appearance) private var appearance = AppAppearance.system.rawValue
    /// Terminal-first: start with the sidebar tucked away, like a plain terminal window.
    @State private var columnVisibility: NavigationSplitViewVisibility =
        Preferences.current.startup == .terminal ? .detailOnly : .all

    var body: some View {
        @Bindable var app = app
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
        } detail: {
            detail
        }
        .overlay {
            if app.showPalette {
                CommandPaletteView()
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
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
        .sheet(isPresented: $app.isCreatingHost) {
            HostEditorView(host: nil)
        }
        .sheet(item: $app.editingHost) { host in
            HostEditorView(host: host)
        }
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
    private var detail: some View {
        switch app.selection {
        case .snippets:
            SnippetLibraryView()
        case .session(let id):
            if let session = app.sessions.first(where: { $0.id == id }) {
                SessionView(session: session)
                    .id(session.id)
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
