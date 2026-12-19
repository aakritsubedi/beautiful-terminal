import SwiftUI
import SwiftData

/// The hosts page: a quick-connect bar over grouped host lists, in the style
/// of System Settings.
struct HostsHomeView: View {
    @Environment(AppState.self) private var app
    @Query(sort: [SortDescriptor(\Host.name)]) private var hosts: [Host]
    @State private var query = ""
    @FocusState private var queryFocused: Bool

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }
    /// Set when the text is an address to connect to rather than a search.
    private var target: SSHTarget? {
        SSHCommandParser.looksLikeAddress(trimmed) ? SSHCommandParser.parse(trimmed) : nil
    }

    private var filtered: [Host] {
        guard !trimmed.isEmpty, target == nil else { return hosts }
        return hosts.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.hostname.localizedCaseInsensitiveContains(trimmed)
                || $0.username.localizedCaseInsensitiveContains(trimmed) || ($0.group ?? "").localizedCaseInsensitiveContains(trimmed)
                || $0.tags.contains { $0.localizedCaseInsensitiveContains(trimmed) }
        }
    }

    private var recent: [Host] {
        guard trimmed.isEmpty else { return [] }
        return hosts.filter { $0.lastConnectedAt != nil }
            .sorted { ($0.lastConnectedAt ?? .distantPast) > ($1.lastConnectedAt ?? .distantPast) }
            .prefix(3).map { $0 }
    }

    private var groups: [(String, [Host])] {
        let grouped = Dictionary(grouping: filtered) { $0.group?.isEmpty == false ? $0.group! : "" }
        return grouped.sorted { a, b in
            if a.key.isEmpty { return false }
            if b.key.isEmpty { return true }
            return a.key.localizedCaseInsensitiveCompare(b.key) == .orderedAscending
        }
        .map { ($0.key.isEmpty ? (grouped.count == 1 ? "All Hosts" : "Other") : $0.key, $0.value) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                quickConnect
                if hosts.isEmpty && target == nil {
                    emptyState
                } else {
                    if let target {
                        connectSuggestion(target)
                    }
                    if !recent.isEmpty {
                        section("Recent") { HostGroupBox(hosts: recent) }
                    }
                    ForEach(groups, id: \.0) { name, items in
                        section(name) { HostGroupBox(hosts: items) }
                    }
                    if filtered.isEmpty && target == nil {
                        Text("No hosts match “\(trimmed)”. Type an address like user@host to connect.")
                            .font(.callout).foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                }
                footer
            }
            .padding(.horizontal, 32)
            .padding(.top, 26)
            .padding(.bottom, 32)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(AppBackground())
        .navigationTitle("Hosts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("New Host…") { app.isCreatingHost = true }
                    Button("Import from ~/.ssh/config…") { app.showImport = true }
                } label: {
                    Label("Add Host", systemImage: "plus")
                } primaryAction: {
                    app.isCreatingHost = true
                }
                .help("New host (⇧⌘N)")
            }
        }
        .onAppear { queryFocused = true }
    }

    /// One field for both: search saved hosts, or type an address and press Return.
    private var quickConnect: some View {
        HStack(spacing: 10) {
            Image(systemName: target == nil ? "magnifyingglass" : "bolt.horizontal.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(target == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accent))
                .frame(width: 18)
                .contentTransition(.symbolEffect(.replace))
            TextField("Search hosts, or connect: user@host, ssh -i key user@host", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($queryFocused)
                .onReturn(submit)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
            if target != nil || (!trimmed.isEmpty && !filtered.isEmpty) {
                KeyCap("⏎ connect")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(queryFocused ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: queryFocused ? 1.5 : 1))
        .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
    }

    /// Return: connect to the typed address, or to the only/first matching host.
    private func submit() {
        if let target {
            app.quickConnect(target)
            query = ""
        } else if !trimmed.isEmpty, let first = filtered.first {
            app.connectOrFocus(first)
        }
    }

    private func connectSuggestion(_ t: SSHTarget) -> some View {
        let address = "\(t.user ?? NSUserName())@\(t.host)\(t.port.map { ":\($0)" } ?? "")"
        return Button {
            submit()
        } label: {
            HStack(spacing: 12) {
                HostIcon(color: Theme.accent, size: 28, symbol: "bolt.horizontal.fill")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect to \(address)").font(.system(size: 13, weight: .medium))
                    Text(t.identityFile.map { "Key \($0) · saved to your hosts" } ?? "Asks for the password · saved to your hosts")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "return").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 50)
            .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel(title).padding(.leading, 4)
            content()
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Button { app.isCreatingHost = true } label: { Label("New Host…", systemImage: "plus") }
            Button { app.showImport = true } label: { Label("Import from SSH Config…", systemImage: "square.and.arrow.down") }
            Spacer()
        }
        .buttonStyle(.link)
        .font(.callout)
        .padding(.horizontal, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            HostIcon(color: Theme.accent, size: 44)
            Text("No saved hosts yet").font(.system(size: 15, weight: .semibold))
            Text("Type an address above to connect, or save a server once and connect with a click. Passwords and passphrases are kept in your Keychain.")
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 8) {
                Button("New Host…") { app.isCreatingHost = true }
                    .buttonStyle(.borderedProminent)
                Button("Import from SSH Config…") { app.showImport = true }
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

/// Hosts in a grouped box with inset dividers, like a System Settings list.
struct HostGroupBox: View {
    let hosts: [Host]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(hosts.enumerated()), id: \.element.id) { i, host in
                if i > 0 { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 52) }
                HostListRow(host: host)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline.opacity(0.7), lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct HostListRow: View {
    @Environment(AppState.self) private var app
    let host: Host
    @State private var hovering = false

    private var openSession: TerminalSession? {
        app.sessions.first { !$0.isLocal && $0.host.id == host.id }
    }

    var body: some View {
        HStack(spacing: 12) {
            HostIcon(color: host.color, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(host.address)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background(hovering ? Theme.hover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { app.connectOrFocus(host) }
        .contextMenu { HostActions(host: host) }
        .help("\(host.address): click to connect")
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 10) {
            if let s = openSession {
                HStack(spacing: 5) {
                    Circle().fill(s.state.isConnected ? Theme.success : Color.secondary).frame(width: 6, height: 6)
                    Text(s.state.isConnected ? "Connected" : "Open")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else if let last = host.lastConnectedAt {
                Text(last, format: .relative(presentation: .named))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
            if hovering {
                Menu {
                    HostActions(host: host)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.borderless)
                .fixedSize()
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
    }
}

/// Menu items shared by host rows.
struct HostActions: View {
    @Environment(AppState.self) private var app
    let host: Host

    var body: some View {
        Button("Connect") { app.connectOrFocus(host) }
        Button("Open in New Tab") { app.open(host) }
        Divider()
        Button("Edit…") { app.editingHost = host }
        Button("Copy ssh Command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("ssh \(host.port == 22 ? "" : "-p \(host.port) ")\(host.username)@\(host.hostname)", forType: .string)
        }
    }
}

struct KeyCap: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
