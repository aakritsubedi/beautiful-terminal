import SwiftUI
import SwiftData

private enum SidebarLayout {
    // The small macOS sidebar adds four points above and below row content.
    static let rowHeight: CGFloat = 28
    static let contentHeight = rowHeight - 8
    static let iconSize: CGFloat = 18
}

/// Keep the panel inside the content area, including when the full-screen toolbar moves.
struct SidebarPanel: View {
    @Binding var search: String
    @AppStorage("sidebar.width") private var sidebarWidth = 260.0
    @GestureState private var dragOffset: CGFloat = 0

    private func panelWidth(offset: CGFloat) -> CGFloat {
        min(340, max(230, sidebarWidth + offset))
    }

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(search: $search)
                .scrollContentBackground(.hidden)
                .background(.regularMaterial)
                .clipShape(.rect(cornerRadius: 12))
                .frame(width: panelWidth(offset: dragOffset))
                .padding([.leading, .vertical], 8)

            // The trailing gap doubles as a resize handle without a visible divider.
            Color.clear
                .frame(width: 8)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($dragOffset) { value, offset, _ in offset = value.translation.width }
                    .onEnded { value in
                        sidebarWidth = panelWidth(offset: value.translation.width)
                    })
                .accessibilityLabel("Sidebar width")
                .accessibilityAdjustableAction { direction in
                    sidebarWidth = panelWidth(offset: direction == .increment ? 10 : -10)
                }
        }
    }
}

private struct SidebarView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Query private var savedGroups: [ServerGroup]
    @Query(sort: [SortDescriptor(\Host.name)]) private var hosts: [Host]
    @Binding var search: String
    @State private var hostToDelete: Host?
    @FocusState private var searchFocused: Bool

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var groups: [(String, [Host])] {
        ServerGroup.sections(savedGroups, hosts: hosts.filter { $0.matchesSearch(query) }, search: query)
    }

    var body: some View {
        @Bindable var app = app
        let results = groups
        List(selection: $app.selection) {
            Section {
                Label("Hosts", systemImage: "server.rack")
                    .frame(minHeight: SidebarLayout.contentHeight)
                    .tag(SidebarItem.home)
                Label("Snippets", systemImage: "curlybraces")
                    .frame(minHeight: SidebarLayout.contentHeight)
                    .tag(SidebarItem.snippets)
            }

            if !app.sessions.isEmpty {
                Section {
                    ForEach(app.sessions) { session in
                        SessionRow(session: session)
                            .frame(minHeight: SidebarLayout.contentHeight)
                            .tag(SidebarItem.session(session.id))
                            .contextMenu {
                                Button(session.isLocal ? "Restart Shell" : "Reconnect") { session.reconnect() }
                                Button("Close Tab", role: .destructive) { app.requestClose(session) }
                            }
                    }
                } header: {
                    heading("Open")
                }
            }

            if !query.isEmpty && results.isEmpty {
                Text("No matching hosts")
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
            ForEach(results, id: \.0) { group, items in
                Section {
                    if items.isEmpty { Text("No hosts").foregroundStyle(.secondary) }
                    ForEach(items) { host in
                        HostRow(host: host, isOpen: app.sessions.contains { !$0.isLocal && $0.host.id == host.id && $0.state.isConnected })
                            .frame(minHeight: SidebarLayout.contentHeight)
                            .contentShape(Rectangle())
                            .onTapGesture { app.connectOrFocus(host) }
                            .help("\(host.address): click to connect")
                            .contextMenu {
                                Button("Connect") { app.connectOrFocus(host) }
                                Button("Open in New Tab") { app.open(host) }
                                Divider()
                                Button("Edit…") { app.drawer = .host(host) }
                                MoveHostMenu(host: host)
                                Button("Duplicate") { duplicate(host) }
                                Divider()
                                Button("Delete…", role: .destructive) { hostToDelete = host }
                            }
                    }
                } header: {
                    heading(group.isEmpty ? "Ungrouped" : group)
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, .small)
        .environment(\.defaultMinListHeaderHeight, 16)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search hosts", text: $search)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($searchFocused)
                    .onExitCommand {
                        search = ""
                        // Let AppKit finish handling Escape before moving the first responder.
                        if let session = app.activeSession, app.mode(for: session) == .terminal {
                            DispatchQueue.main.async { session.focusTerminal() }
                        } else {
                            searchFocused = false
                        }
                    }
                if !search.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") {
                        search = ""
                        searchFocused = true
                    }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: SidebarLayout.rowHeight)
            .background(.primary.opacity(0.06), in: Capsule())
            .contentShape(Rectangle())
            .onTapGesture { searchFocused = true }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Laid out on the list's grid: the plus sits in the icon column, the
            // title lines up with row titles, and hover pills match row selection.
            HStack(spacing: 0) {
                Menu {
                    Button("New Host…") { app.drawer = .host(nil) }
                    Button("New Group…") { app.newGroup = NewGroupRequest() }
                    Button("Import from ~/.ssh/config…") { app.showImport = true }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: SidebarLayout.iconSize)
                        Text("New Host")
                    }
                    .padding(.horizontal, 8)
                } primaryAction: {
                    app.drawer = .host(nil)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(SidebarFooterButtonStyle())
                .fixedSize()
                .help("New host (⇧⌘N). Hold for import.")
                Spacer(minLength: 0)
                Button { app.newGroup = NewGroupRequest() } label: {
                    Image(systemName: "folder.badge.plus").frame(width: SidebarLayout.rowHeight)
                }
                .buttonStyle(SidebarFooterButtonStyle())
                .help("New Group")
                .accessibilityLabel("New Group")
                Button { app.drawer = .settings } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13))
                        .frame(width: SidebarLayout.rowHeight)
                }
                .buttonStyle(SidebarFooterButtonStyle())
                .accessibilityLabel("Settings")
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 8)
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

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.leading, 4)
    }

    private func duplicate(_ host: Host) {
        let copy = Host(name: host.name + " copy", hostname: host.hostname, port: host.port, username: host.username,
                        authMethod: host.authMethod, keyPath: host.keyPath, group: host.group, tags: host.tags,
                        colorName: host.colorName, defaultDirectory: host.defaultDirectory, startupCommand: host.startupCommand)
        modelContext.insert(copy)
        try? modelContext.save()
    }
}

/// Quiet buttons for the sidebar's bottom bar: secondary text that gains a
/// soft rounded highlight on hover, so both buttons read as one row.
private struct SidebarFooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FooterButton(configuration: configuration)
    }

    private struct FooterButton: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(height: SidebarLayout.rowHeight)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.07 : 0))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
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
            HostIcon(color: host.color, size: SidebarLayout.iconSize)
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
                HostIcon(color: Color(nsColor: .systemGray), size: SidebarLayout.iconSize, symbol: "terminal.fill")
            } else {
                HostIcon(color: session.host.color, size: SidebarLayout.iconSize)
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
