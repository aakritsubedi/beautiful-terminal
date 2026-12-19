import SwiftUI
import SwiftData

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Host.name)]) private var hosts: [Host]
    @State private var search = ""
    @State private var hostToDelete: Host?

    private var filtered: [Host] {
        guard !search.isEmpty else { return hosts }
        return hosts.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.hostname.localizedCaseInsensitiveContains(search)
                || ($0.group ?? "").localizedCaseInsensitiveContains(search)
                || $0.tags.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    private var groups: [(String, [Host])] {
        let grouped = Dictionary(grouping: filtered) { $0.group?.isEmpty == false ? $0.group! : "Servers" }
        return grouped.sorted { a, b in
            if a.key == "Servers" { return false }
            if b.key == "Servers" { return true }
            return a.key < b.key
        }
    }

    var body: some View {
        @Bindable var app = app
        List(selection: $app.selection) {
            Section {
                Label("Hosts", systemImage: "server.rack")
                    .tag(SidebarItem.home)
                Label("Snippets", systemImage: "curlybraces")
                    .tag(SidebarItem.snippets)
            }

            if !app.sessions.isEmpty {
                Section("Open") {
                    ForEach(app.sessions) { session in
                        SessionRow(session: session)
                            .tag(SidebarItem.session(session.id))
                            .contextMenu {
                                Button(session.isLocal ? "Restart Shell" : "Reconnect") { session.reconnect() }
                                Button("Close Tab", role: .destructive) { app.requestClose(session) }
                            }
                    }
                }
            }

            ForEach(groups, id: \.0) { group, items in
                Section(group) {
                    ForEach(items) { host in
                        HostRow(host: host, isOpen: app.sessions.contains { !$0.isLocal && $0.host.id == host.id && $0.state.isConnected })
                            .contentShape(Rectangle())
                            .onTapGesture { app.connectOrFocus(host) }
                            .help("\(host.address): click to connect")
                            .contextMenu {
                                Button("Connect") { app.connectOrFocus(host) }
                                Button("Open in New Tab") { app.open(host) }
                                Divider()
                                Button("Edit…") { app.editingHost = host }
                                Button("Duplicate") { duplicate(host) }
                                Divider()
                                Button("Delete…", role: .destructive) { hostToDelete = host }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $search, placement: .sidebar, prompt: "Search hosts")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 4) {
                Menu {
                    Button("New Host…") { app.isCreatingHost = true }
                    Button("Import from ~/.ssh/config…") { app.showImport = true }
                } label: {
                    Label("New Host", systemImage: "plus")
                        .font(.system(size: 12))
                } primaryAction: {
                    app.isCreatingHost = true
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.borderless)
                .fixedSize()
                .help("New host (⇧⌘N). Hold for import.")
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.borderless)
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .confirmationDialog("Delete \(hostToDelete?.name ?? "host")?", isPresented: .init(
            get: { hostToDelete != nil }, set: { if !$0 { hostToDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let h = hostToDelete {
                    KeychainStore.deleteAll(host: h.id)
                    modelContext.delete(h)
                    try? modelContext.save()
                }
                hostToDelete = nil
            }
        } message: {
            Text("Saved credentials for this host will be removed from the Keychain.")
        }
    }

    private func duplicate(_ host: Host) {
        let copy = Host(name: host.name + " copy", hostname: host.hostname, port: host.port, username: host.username,
                        authMethod: host.authMethod, keyPath: host.keyPath, group: host.group, tags: host.tags,
                        colorName: host.colorName, defaultDirectory: host.defaultDirectory, startupCommand: host.startupCommand)
        modelContext.insert(copy)
        try? modelContext.save()
    }
}

private struct HostRow: View {
    let host: Host
    let isOpen: Bool

    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(host.name).lineLimit(1)
                Spacer(minLength: 4)
                if isOpen {
                    Circle().fill(Theme.success).frame(width: 6, height: 6)
                        .help("Connected")
                }
            }
        } icon: {
            HostIcon(color: host.color, size: 18)
        }
    }
}

private struct SessionRow: View {
    let session: TerminalSession

    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(session.tabTitle).lineLimit(1)
                Spacer(minLength: 4)
                Text(trailing)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        } icon: {
            if session.isLocal {
                HostIcon(color: Color(nsColor: .systemGray), size: 18, symbol: "terminal.fill")
            } else {
                HostIcon(color: session.host.color, size: 18)
                    .overlay(alignment: .bottomTrailing) {
                        StatusDot(state: session.state, color: Theme.success, size: 7)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(-1.5))
                            .offset(x: 3, y: 3)
                    }
            }
        }
    }

    private var trailing: String {
        if session.isLocal {
            if case .closed = session.state { return "exited" }
            return session.shellName ?? ""
        }
        return switch session.state {
        case .connecting: "connecting"
        case .needsSecret: "password"
        case .connected: session.stats.snapshot != nil ? Fmt.percent(session.stats.cpuUsage) : ""
        case .closed: "closed"
        case .failed: "failed"
        }
    }
}

/// Connection state as a dot: the host colour when connected, hollow while
/// connecting, red on failure, grey when closed.
struct StatusDot: View {
    let state: TerminalSession.State
    var color: Color = Theme.success
    var size: CGFloat = 7

    var body: some View {
        switch state {
        case .connected: HostDot(color: color, size: size)
        case .connecting, .needsSecret: HostDot(color: color, size: size, filled: false)
        case .closed: HostDot(color: .secondary, size: size, filled: false)
        case .failed: HostDot(color: Theme.danger, size: size)
        }
    }
}
