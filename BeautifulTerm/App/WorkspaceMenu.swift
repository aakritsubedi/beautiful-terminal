import SwiftUI
import SwiftData

enum UtilityPanel: String, Identifiable {
    case history, workspace, findTab, shortcuts, remote, cheatSheet, directories
    var id: String {
        rawValue
    }
}

struct WorkspaceMenu: View {
    let app: AppState
    var body: some View {
        Button("New Window") { Desktop.shared.newWindow() }.mapped("New Window")
        Button("Private Tab") { app.openLocal(privateMode: true) }.mapped("Private Tab")
        Button("Reopen Closed Tab") {
            if let l = app.closedTabs.popLast() {
                app.restore(l)
            }
        }
        .mapped("Reopen Closed Tab").disabled(app.closedTabs.isEmpty)
        Button("Search Tabs…") { app.panel = .findTab }.mapped("Search Tabs")
        Button("Save or Open Workspace…") { app.panel = .workspace }
        Button("History…") { app.panel = .history }.mapped("History")
        Button("Keybindings…") { app.panel = .shortcuts }
        Button("SSH, Tunnels & Trusted Keys…") { app.panel = .remote }
        Divider()
        DeveloperMenu(app: app)
        Divider()
        PaneMenu(app: app)
        Divider()
        Button("Previous Prompt") { app.activeSession?.jump(-1) }.mapped("Previous Prompt")
        Button("Next Prompt") { app.activeSession?.jump(1) }.mapped("Next Prompt")
        Button("Copy Last Command") { app.activeSession?.copyLast(false) }
        Button("Copy Last Output") { app.activeSession?.copyLast(true) }
        Button("Copy Working Directory") {
            if let path = app.activeSession?.cwd {
                copyString(path)
            }
        }
    }
}

func copyString(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

struct PaneMenu: View {
    let app: AppState
    var body: some View {
        Button("Split Right") { app.split(true) }.mapped("Split Right")
        Button("Split Below") { app.split(false) }.mapped("Split Below")
        Menu("Split With") {
            Button("Local Shell") { app.split(true, local: true) }
            ForEach(app.hosts) { h in Button(h.name) { app.split(true, host: h) } }
        }
        Button("Maximize or Restore Pane") {
            if let i = app.tabIndex {
                app.tabs[i].zoom.toggle()
            }
        }.mapped("Maximize or Restore Pane")
        Button("Focus Left") { app.navigate(-1, 0) }.mapped("Focus Left")
        Button("Focus Right") { app.navigate(1, 0) }.mapped("Focus Right")
        Button("Focus Above") { app.navigate(0, -1) }.mapped("Focus Above")
        Button("Focus Below") { app.navigate(0, 1) }.mapped("Focus Below")
        Menu("Move Pane To") {
            if let s = app.activeSession {
                Button("New Tab") { app.movePane(s.id, to: nil) }
                ForEach(app.tabs.filter { !$0.tree.ids.contains(s.id) }) { t in
                    Button(t.name.isEmpty ? app.session(t.focus)?.tabTitle ?? "Tab" : t.name) { app.movePane(s.id, to: t.id) }
                }
            }
        }
    }
}

struct TabActions: ViewModifier {
    let app: AppState
    let session: TerminalSession
    let tab: WorkspaceTab?
    @State private var rename = false
    @State private var name = ""
    func body(content: Content) -> some View {
        content.contextMenu {
            if let tab, let i = app.tabs.firstIndex(where: { $0.id == tab.id }) {
                Button("Rename…") { name = tab.name; rename = true }
                Button(tab.pinned ? "Unpin" : "Pin") {
                    app.tabs[i].pinned.toggle()
                    app.tabs.sort { $0.pinned && !$1.pinned }
                }
                Menu("Color") {
                    Button("Default") { app.tabs[i].color = "" }
                    ForEach(HostColor.allCases) { c in Button(c.rawValue.capitalized) { app.tabs[i].color = c.rawValue } }
                }
                Button("Duplicate Tab") { app.restore(app.snapshot([tab])) }.disabled(session.isPrivate)
                Menu("Move to Window") {
                    Button("New Window") { app.transfer(tab, to: Desktop.shared.newWindow(blank: true)) }
                    ForEach(Desktop.shared.all.filter { $0 !== app }, id: \.window) { other in
                        Button(other.activeSession?.locationDescription ?? "Hosts") { app.transfer(tab, to: other) }
                    }
                }
                Divider()
                Button("Close Others") { app.closeTabs(app.tabs.filter { !$0.pinned && $0.id != tab.id }) }
                Button("Close to Right") { app.closeTabs(app.tabs.dropFirst(i + 1).filter { !$0.pinned }) }
                Button("Close Tab") { app.closeTabs([tab]) }
            }
        }
        .alert("Rename Tab", isPresented: $rename) {
            TextField("Automatic", text: $name)
            Button("Save") {
                if let i = app.tabs.firstIndex(where: { $0.id == tab?.id }) {
                    app.tabs[i].name = name
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .background(TabTarget(app: app, id: tab?.id))
        .simultaneousGesture(TapGesture(count: 2).onEnded { name = tab?.name ?? ""; rename = true })
        .simultaneousGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { _ in NSCursor.closedHand.set() }
            .onEnded { _ in
                NSCursor.arrow.set()
                guard let tab else { return }
                let point = NSEvent.mouseLocation
                let targets = TabTarget.Marker.targets.allObjects
                    .filter { $0.window?.isVisible == true && $0.screenRect.contains(point) }
                if let marker = targets.min(by: { ($0.window?.orderedIndex ?? 100) < ($1.window?.orderedIndex ?? 100) }),
                   let destination = marker.app, let key = marker.id, key != tab.id
                {
                    var before: UUID? = key
                    if let i = destination.tabs.firstIndex(where: { $0.id == key }), point.x > marker.screenRect.midX {
                        before = destination.tabs.dropFirst(i + 1).first?.id
                    }
                    app.transfer(tab, to: destination, before: before)
                } else if !Desktop.shared.all
                    .contains(where: { $0.window?.isVisible == true && $0.window?.frame.contains(point) == true })
                {
                    let other = Desktop.shared.newWindow(blank: true)
                    other.window?.setFrameTopLeftPoint(point)
                    app.transfer(tab, to: other)
                }
            })
    }
}

struct TabTarget: NSViewRepresentable {
    let app: AppState
    let id: UUID?
    final class Marker: NSView {
        static let targets = NSHashTable<Marker>.weakObjects()
        private var mouseMonitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor); self.mouseMonitor = nil
            }
            guard window != nil else { return }
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
                guard event.buttonNumber == 2, let self, let app = self.app, self.window === event.window,
                      self.window?.attachedSheet == nil, app.drawer == nil, !app.showPalette,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                      let tab = app.tabs.first(where: { $0.id == self.id }) else { return event }
                app.closeTabs([tab])
                return nil
            }
        }

        weak var app: AppState?
        var id: UUID?
        var screenRect: CGRect {
            window?.convertToScreen(convert(bounds, to: nil)) ?? .zero
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }
    }

    func makeNSView(context _: Context) -> Marker {
        let view = Marker()
        Marker.targets.add(view)
        return view
    }

    func updateNSView(_ view: Marker, context _: Context) {
        view.app = app; view.id = id
    }
}

struct UtilityView: View {
    @Environment(AppState.self) var app
    @Environment(\.dismiss) var dismiss
    let panel: UtilityPanel
    @State var query = ""
    @AppStorage("restore") var restore = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text([
                    "cheatSheet": "Keyboard Shortcuts", "directories": "Recent Directories",
                    "history": "Command History",
                    "workspace": "Workspaces",
                    "findTab": "Open Tabs",
                    "shortcuts": "Keybindings",
                    "remote": "SSH Connections",
                ][panel.rawValue] ?? "").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            switch panel {
            case .workspace:
                Toggle("Restore windows and layouts on launch", isOn: $restore)
                    .onChange(of: restore) { Desktop.shared.save() }
                Text("Layouts open fresh shells. SSH panes wait for reconnect. Private panes are excluded.")
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("Workspace name", text: $query)
                    Button("Save Layout") { Desktop.shared.workspaces[query] = app.snapshot(app.tabs); query = "" }
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || Desktop.shared.names
                            .contains(query) || app.sessions.allSatisfy(\.isPrivate))
                }
                List(Desktop.shared.names, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Button("Open in New Window") {
                            if let l = Desktop.shared
                                .workspaces[name]
                            {
                                dismiss(); Desktop.shared.newWindow(blank: true).restore(l)
                            }
                        }
                        Button("Delete", role: .destructive) { Desktop.shared.workspaces[name] = nil }
                    }
                }
            case .findTab:
                TextField("Search titles, paths and hosts", text: $query)
                List(app.tabs.filter { t in
                    query.isEmpty || (t.name + t.tree.ids.compactMap { app.session($0)?.locationDescription }.joined())
                        .localizedCaseInsensitiveContains(query)
                }) { t in
                    Button((t.name.isEmpty ? app.session(t.focus)?.tabTitle ?? "" : t.name) + "    " +
                        (app.session(t.focus)?.locationDescription ?? "")) { dismiss(); app.focus(t.focus) }
                }
            case .directories:
                TextField("Filter by path", text: $query)
                List(
                    RecentFolders.shared.paths.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) },
                    id: \.self
                ) { path in
                    Button(LocalProcessInfo.abbreviate(path)) { dismiss(); app.openLocal(directory: path) }
                        .disabled(!FileManager.default.fileExists(atPath: path))
                }
            case .cheatSheet: ShortcutSheet()
            case .history: HistoryPanel()
            case .shortcuts: ShortcutPanel()
            case .remote: RemotePanel()
            }
        }.padding(22).frame(width: 740, height: 540)
    }
}

struct HistoryPanel: View {
    @Environment(AppState.self) var app
    @Environment(\.modelContext) var context
    @Environment(\.dismiss) var dismiss
    @Query(sort: \HistoryEntry.date, order: .reverse) var entries: [HistoryEntry]
    @State var query = ""
    @State var directory = ""
    @State var result = 0
    @State var host: UUID?
    @AppStorage("exclude") var exclusions = ""
    @State var clear = false
    var filtered: [HistoryEntry] {
        entries.filter { e in
            HistoryPolicy.allows(e.command, exclusions: exclusions) && (host == nil || e.hostID == host) &&
                (directory.isEmpty || (e.directory ?? "").localizedCaseInsensitiveContains(directory)) &&
                (result == 0 || (result == 1 ? e.status == 0 : e.status.map { $0 != 0 } == true)) &&
                (query.isEmpty || CompletionEngine.fuzzyScore(query, e.command) != nil)
        }
    }

    func remove(_ list: [HistoryEntry]) {
        for e in list {
            context.delete(e)
        }
        try? context.save()
        for a in Desktop.shared.all {
            for s in a.sessions {
                s.forgetHistory()
            }
        }
    }

    var body: some View {
        TextField("Search commands", text: $query)
        HStack {
            Picker("Host", selection: $host) {
                Text("All").tag(UUID?.none)
                Text("Local").tag(Optional(HostSnapshot.localID))
                ForEach(app.hosts) { h in Text(h.name).tag(Optional(h.id)) }
            }
            TextField("Directory", text: $directory)
            Picker("Result", selection: $result) { Text("Any").tag(0); Text("Success").tag(1); Text("Failure").tag(2) }
        }
        List(filtered) { e in
            HStack {
                VStack(alignment: .leading) {
                    Text(e.command).font(.system(.body, design: .monospaced)).lineLimit(2)
                    Text([
                        e.date.formatted(),
                        e.hostID == HostSnapshot.localID ? "Local" : app.hosts.first { $0.id == e.hostID }?.name,
                        e.directory,
                        e.status.map { "Exit \($0)" },
                        e.duration.map { String(format: "%.2fs", $0) },
                    ].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Insert") { dismiss(); app.activeSession?.insertCommand(e.command, execute: false) }
                    .disabled(app.activeSession == nil)
                Menu {
                    Button("Copy") { copyString(e.command) }
                    Button("Save as Snippet") { context.insert(Snippet(
                        name: String(e.command.prefix(40)),
                        command: e.command
                    )); app.refreshSnippetRefs() }
                    Button("Delete", role: .destructive) { remove([e]) }
                } label: { Image(systemName: "ellipsis") }.fixedSize()
            }.padding(.vertical, 4)
        }
        Button("Clear App History…", role: .destructive) { clear = true }
            .confirmationDialog("Clear all app history? Shell history files are separate.", isPresented: $clear) {
                Button("Clear All", role: .destructive) { remove(entries) }
            }
    }
}
