import SwiftUI

extension AppState {
    /// Runs a management command (service/container/process action) over an exec
    /// channel. When sudo needs a password we don't have, it falls back to running
    /// the command in the terminal so the user can type it there.
    func runAction(_ title: String, command: String, sudo: Bool, in session: TerminalSession) {
        guard let conn = session.connection else { return }
        Task {
            do {
                let result = sudo
                    ? try await conn.executeSudo(command, password: session.sudoPassword)
                    : try await conn.execute(command)
                if result.succeeded {
                    show(Toast(style: .success, title: title, detail: nil))
                } else if sudo, result.stderr.contains("password") {
                    modes[session.id] = .terminal
                    session.insertCommand("sudo " + command, execute: true)
                    show(Toast(style: .info, title: "sudo needs your password", detail: "Running in the terminal instead."))
                } else {
                    let msg = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                    show(Toast(style: .failure, title: "\(title) failed", detail: msg))
                }
            } catch {
                show(Toast(style: .failure, title: "\(title) failed", detail: error.localizedDescription))
            }
            session.stats.refreshSlow()
        }
    }

    /// Opens a command in the terminal (e.g. follow logs).
    func runInTerminal(_ command: String, session: TerminalSession) {
        modes[session.id] = .terminal
        session.insertCommand(command, execute: true)
    }
}

// MARK: - Processes

struct ProcessTable: View {
    @Environment(AppState.self) private var app
    let session: TerminalSession
    @State private var sortOrder = [KeyPathComparator(\RemoteProcess.cpu, order: .reverse)]
    @State private var filter = ""
    @State private var selection: RemoteProcess.ID?
    @State private var pendingKill: (RemoteProcess, String)?

    private var rows: [RemoteProcess] {
        let all = session.stats.snapshot?.processes ?? []
        let filtered = filter.isEmpty ? all : all.filter {
            $0.command.localizedCaseInsensitiveContains(filter) || $0.user.localizedCaseInsensitiveContains(filter) || String($0.pid).hasPrefix(filter)
        }
        return filtered.sorted(using: sortOrder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SearchField(text: $filter, prompt: "Filter processes")
                Spacer()
                Text("\(rows.count) shown · sorted by \(sortLabel)").font(.caption).foregroundStyle(.secondary)
            }
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("PID", value: \.pid) { Text(String($0.pid)).monospacedDigit() }
                    .width(60)
                TableColumn("User", value: \.user) { Text($0.user).lineLimit(1) }
                    .width(min: 60, ideal: 90)
                TableColumn("CPU %", value: \.cpu) { p in
                    HStack(spacing: 6) {
                        UsageBar(fraction: p.cpu / 100, color: Theme.cpu, height: 4).frame(width: 40)
                        Text(String(format: "%.1f", p.cpu)).monospacedDigit()
                    }
                }
                .width(100)
                TableColumn("Mem %", value: \.mem) { p in
                    Text(String(format: "%.1f", p.mem)).monospacedDigit()
                }
                .width(60)
                TableColumn("RSS", value: \.rssKB) { Text(Fmt.kb($0.rssKB)).monospacedDigit() }
                    .width(80)
                TableColumn("Command", value: \.command) { Text($0.command).font(.callout.monospaced()).lineLimit(1) }
            }
            .contextMenu(forSelectionType: RemoteProcess.ID.self) { ids in
                if let id = ids.first, let p = rows.first(where: { $0.id == id }) {
                    Button("Terminate (SIGTERM)") { pendingKill = (p, "TERM") }
                    Button("Kill (SIGKILL)", role: .destructive) { pendingKill = (p, "KILL") }
                    Divider()
                    Button("Copy PID") { copy(String(p.pid)) }
                }
            }
            .alternatingRowBackgrounds(.disabled)
            .environment(\.defaultMinListRowHeight, 28)
            .frame(minHeight: 360)
        }
        .confirmationDialog(
            pendingKill.map { "Send SIG\($0.1) to \($0.0.command) (\($0.0.pid))?" } ?? "",
            isPresented: Binding(get: { pendingKill != nil }, set: { if !$0 { pendingKill = nil } }),
            titleVisibility: .visible
        ) {
            Button("Send SIG\(pendingKill?.1 ?? "TERM")", role: .destructive) {
                if let (p, sig) = pendingKill {
                    let needsSudo = p.user != session.host.username
                    app.runAction("Signalled \(p.command)", command: "kill -\(sig) \(p.pid)", sudo: needsSudo, in: session)
                }
                pendingKill = nil
            }
        }
    }

    private var sortLabel: String {
        guard let first = sortOrder.first else { return "cpu" }
        switch first.keyPath {
        case \RemoteProcess.cpu: return "CPU"
        case \RemoteProcess.mem: return "memory"
        case \RemoteProcess.rssKB: return "RSS"
        case \RemoteProcess.pid: return "PID"
        default: return "name"
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - Services

struct ServicesList: View {
    @Environment(AppState.self) private var app
    let session: TerminalSession
    @State private var filter = ""
    @State private var scope: Scope = .running

    enum Scope: String, CaseIterable, Identifiable {
        case running = "Running", failed = "Failed", all = "All"
        var id: String { rawValue }
    }

    private var services: [ServiceUnit] {
        session.stats.services.filter { s in
            switch scope {
            case .running: s.isRunning
            case .failed: s.isFailed
            case .all: true
            }
        }
        .filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) || $0.description.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SearchField(text: $filter, prompt: "Filter services")
                Picker("", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
            }
            if !session.stats.hasSystemd {
                ContentUnavailableView("systemd not available", systemImage: "gearshape.2",
                                       description: Text("This host doesn't expose systemd services."))
            } else if services.isEmpty {
                ContentUnavailableView("No \(scope.rawValue.lowercased()) services", systemImage: "checkmark.circle")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(services.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 34) }
                        ServiceRow(service: s, session: session)
                    }
                }
            }
        }
    }
}

private struct ServiceRow: View {
    @Environment(AppState.self) private var app
    let service: ServiceUnit
    let session: TerminalSession
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 8, height: 8)
                .frame(width: 10)
                .help(service.sub)
            VStack(alignment: .leading, spacing: 1) {
                Text(service.shortName).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                Text(service.description).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if hovering {
                HStack(spacing: 2) {
                    if service.isRunning {
                        iconButton("arrow.clockwise", "Restart") { act("restart") }
                        iconButton("stop.fill", "Stop") { act("stop") }
                    } else {
                        iconButton("play.fill", "Start") { act("start") }
                    }
                    iconButton("text.alignleft", "Follow logs in the terminal") {
                        app.runInTerminal("journalctl -u \(SnippetRenderer.shellQuote(service.name)) -n 200 -f", session: session)
                    }
                    iconButton("info.circle", "Status in the terminal") {
                        app.runInTerminal("systemctl status \(SnippetRenderer.shellQuote(service.name)) --no-pager", session: session)
                    }
                }
            } else {
                Text(service.sub).font(.system(size: 11.5)).foregroundStyle(service.isFailed ? Theme.danger : .secondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(hovering ? Theme.hover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var color: Color {
        if service.isFailed { return Theme.danger }
        if service.isRunning { return Theme.success }
        if service.active == "active" { return Theme.accent }
        return .gray
    }

    private func act(_ verb: String) {
        app.runAction("\(verb.capitalized)ed \(service.shortName)",
                      command: "systemctl \(verb) \(SnippetRenderer.shellQuote(service.name))", sudo: true, in: session)
    }
}

// MARK: - Containers

struct ContainersList: View {
    @Environment(AppState.self) private var app
    let session: TerminalSession
    @State private var filter = ""

    private var containers: [Container] {
        session.stats.containers.filter {
            filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) || $0.image.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SearchField(text: $filter, prompt: "Filter containers")
            if !session.stats.hasDocker {
                ContentUnavailableView("Docker not available", systemImage: "shippingbox",
                                       description: Text("Docker isn't installed, or this user can't access the Docker daemon."))
            } else if containers.isEmpty {
                ContentUnavailableView("No containers", systemImage: "shippingbox")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(containers.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 46) }
                        ContainerCard(container: c, session: session)
                    }
                }
            }
        }
    }
}

private struct ContainerCard: View {
    @Environment(AppState.self) private var app
    let container: Container
    let session: TerminalSession
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 15))
                .foregroundStyle(container.isRunning ? Theme.netDown : Color.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(container.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(container.image).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Circle().fill(container.isRunning ? Theme.success : Color.secondary).frame(width: 6, height: 6)
                    Text(container.status).foregroundStyle(.secondary)
                    if !container.ports.isEmpty {
                        Text(container.ports).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                .font(.system(size: 11))
            }
            Spacer()
            HStack(spacing: 2) {
                if container.isRunning {
                    Button("Shell") { app.runInTerminal("docker exec -it \(q) sh -c 'command -v bash >/dev/null && exec bash || exec sh'", session: session) }
                    Button("Logs") { app.runInTerminal("docker logs -f --tail 200 \(q)", session: session) }
                    iconButton("arrow.clockwise", "Restart") { act("restart") }
                    iconButton("stop.fill", "Stop") { act("stop") }
                } else {
                    Button("Logs") { app.runInTerminal("docker logs --tail 200 \(q)", session: session) }
                    iconButton("play.fill", "Start") { act("start") }
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .opacity(hovering ? 1 : 0.0)
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background(hovering ? Theme.hover : .clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var q: String { SnippetRenderer.shellQuote(container.name) }

    private func act(_ verb: String) {
        app.runAction("\(verb.capitalized)ed \(container.name)", command: "docker \(verb) \(q)", sudo: false, in: session)
    }
}

// MARK: - Shared

func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 11.5, weight: .medium))
            .frame(width: 26, height: 24)
            .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .help(help)
}

struct SearchField: View {
    @Binding var text: String
    var prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.caption)
            TextField(prompt, text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .frame(maxWidth: 260)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}
