import SwiftUI
import SwiftData

/// ⌘K palette: run snippets, connect to hosts, jump around the app.
struct CommandPaletteView: View {
    @Environment(AppState.self) private var app
    @Query(sort: [SortDescriptor(\Snippet.name)]) private var snippets: [Snippet]
    @Query(sort: [SortDescriptor(\Host.name)]) private var hosts: [Host]
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        enum Kind { case snippet, host, action, connect }
        let id: String
        let kind: Kind
        let title: String
        let subtitle: String?
        let symbol: String
        let tint: Color
        let score: Double
        let perform: () -> Void
    }

    private var items: [Item] {
        let hostID = app.activeSession?.host.id
        var result: [Item] = []
        if SSHCommandParser.looksLikeAddress(query), let t = SSHCommandParser.parse(query) {
            let address = "\(t.user ?? NSUserName())@\(t.host)\(t.port.map { ":\($0)" } ?? "")"
            result.append(Item(id: "connect", kind: .connect, title: "Connect to \(address)",
                               subtitle: t.identityFile.map { "with key \($0)" } ?? "Saved to your hosts",
                               symbol: "bolt.horizontal.fill", tint: Theme.accent, score: 10_000) { app.quickConnect(t) })
        }

        for s in snippets where s.isAvailable(for: hostID) {
            guard let score = match(s.name, s.command, s.folder ?? "") else { continue }
            let usage = Double(min(s.useCount, 20))
            result.append(Item(id: "s-\(s.id)", kind: .snippet, title: s.name, subtitle: s.command, symbol: "curlybraces",
                               tint: Suggestion.Kind.snippet.tint, score: score + usage) { app.run(s) })
        }
        for h in hosts {
            guard let score = match(h.name, h.hostname, h.group ?? "") else { continue }
            result.append(Item(id: "h-\(h.id)", kind: .host, title: h.name, subtitle: h.address,
                               symbol: "server.rack", tint: h.color, score: score - 5) { app.connectOrFocus(h) })
        }
        let actions: [(String, String, () -> Void)] = [
            ("New Terminal Tab", "apple.terminal", { app.openLocal() }),
            ("New Window","macwindow.badge.plus",{ Desktop.shared.newWindow() }),
            ("Search Tabs","rectangle.on.rectangle",{ app.panel = .findTab }),
            ("Command History","clock.arrow.circlepath",{ app.panel = .history }),
            ("Workspaces","square.grid.2x2",{ app.panel = .workspace }),
            ("SSH & Port Forwarding","network",{ app.panel = .remote }),
            ("Keyboard Shortcuts","keyboard",{ app.panel = .shortcuts }),
            ("Split Right","rectangle.split.2x1",{ app.split(true) }),
            ("Split Below","rectangle.split.1x2",{ app.split(false) }),
            ("Recent Directories", "clock", { app.panel = .directories }),
            ("Reveal in Finder", "folder", { app.openFolder(reveal:true) }),
            ("Open Folder in Editor", "chevron.left.forwardslash.chevron.right", { app.openFolder(reveal:false) }),
            ("Focus Mode", "viewfinder", { app.focusMode.toggle() }),
            ("Presentation Mode", "display", { app.togglePresentation() }),
            ("Shortcut Cheat Sheet", "keyboard", { app.panel = .cheatSheet }),
            ("New Host…", "plus.circle", { app.drawer = .host(nil) }),
            ("Import from SSH Config…", "square.and.arrow.down", { app.showImport = true }),
            ("Open Snippet Library", "curlybraces.square", { app.selection = .snippets }),
            ("Go Home", "square.grid.2x2", { app.selection = .home }),
        ] + (app.activeSession.map { s in !s.nativeSSH ? [
            ("Restart Shell", "arrow.clockwise", { s.reconnect() }),
            ("Clear Scrollback", "eraser", { s.clearScrollback() }),
        ] : [
            ("Toggle Dashboard", "gauge.with.dots.needle.67percent", { app.modes[s.id] = app.mode(for: s) == .terminal ? .dashboard : .terminal }),
            ("Reconnect \(s.host.name)", "arrow.clockwise", { s.reconnect() }),
        ] } ?? [])
        for (title, symbol, perform) in actions {
            guard let score = match(title) else { continue }
            result.append(Item(id: "a-\(title)", kind: .action, title: title, subtitle: nil, symbol: symbol,
                               tint: .gray, score: score - 10, perform: perform))
        }
        return result.sorted { $0.score > $1.score }.prefix(50).map { $0 }
    }

    private func match(_ fields: String...) -> Double? {
        if query.isEmpty { return 0 }
        return fields.compactMap { CompletionEngine.fuzzyScore(query, $0) }.max()
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.08)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(.tertiary)
                    TextField("Run a snippet, open a host, or type user@host…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17))
                        .focused($focused)
                        .onReturn(runSelected)
                    if let s = app.activeSession {
                        HStack(spacing: 5) {
                            if s.isLocal {
                                Image(systemName: "terminal").font(.system(size: 9.5))
                            } else {
                                HostDot(color: s.host.color, size: 6)
                            }
                            Text(s.tabTitle).font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline, lineWidth: 1))
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 52)

                Rectangle().fill(Theme.hairline).frame(height: 1)

                let list = items
                if list.isEmpty {
                    Text("No matches").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                                    row(item, selected: i == selected)
                                        .id(i)
                                        .onTapGesture { selected = i; runSelected() }
                                }
                            }
                            .padding(6)
                        }
                        .frame(maxHeight: 360)
                        .onChange(of: selected) { _, new in withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(new) } }
                    }
                }

                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack(spacing: 12) {
                    KeyCap("↑↓"); Text("select").font(.system(size: 11)).foregroundStyle(.tertiary)
                    KeyCap("↩"); Text("run").font(.system(size: 11)).foregroundStyle(.tertiary)
                    KeyCap("esc"); Text("close").font(.system(size: 11)).foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 32)
            }
            .frame(width: 620)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.28), radius: 36, y: 16)
            .padding(.top, 80)
        }
        .onAppear {
            focused = true
            selected = 0
            if let seed = app.paletteSeed { query = seed; app.paletteSeed = nil }
        }
        .onChange(of: query) { selected = 0 }
        .onKeyPress(.downArrow) { selected = min(selected + 1, max(items.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func row(_ item: Item, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                switch item.kind {
                case .host: HostIcon(color: item.tint, size: 24)
                case .snippet, .connect: HostIcon(color: item.tint, size: 24, symbol: item.symbol)
                case .action:
                    Image(systemName: item.symbol)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                        .frame(width: 24, height: 24)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let sub = item.subtitle {
                    Text(sub).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary).lineLimit(1)
                }
            }
            Spacer()
            Text(label(item.kind)).font(.system(size: 11))
                .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary.opacity(0.7))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .foregroundStyle(selected ? Color.white : Color.primary)
        .contentShape(Rectangle())
    }

    private func label(_ kind: Item.Kind) -> String {
        switch kind {
        case .snippet: "Snippet"
        case .host: "Host"
        case .action: "Action"
        case .connect: "Connect"
        }
    }

    private func runSelected() {
        let list = items
        guard list.indices.contains(selected) else { return }
        let item = list[selected]
        close()
        DispatchQueue.main.async { item.perform() }
    }

    private func close() {
        app.showPalette = false
        query = ""
    }
}
