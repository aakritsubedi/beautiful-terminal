import SwiftUI
import SwiftData

indirect enum PaneTree: Codable, Equatable {
    case leaf(UUID)
    case pair(Bool, Double, PaneTree, PaneTree)

    var ids: [UUID] {
        switch self {
        case let .leaf(id): [id]
        case let .pair(_, _, a, b): a.ids + b.ids
        }
    }

    func replacing(_ id: UUID, with replacement: PaneTree?) -> PaneTree? {
        switch self {
        case let .leaf(key): return key == id ? replacement : self
        case let .pair(row, ratio, a, b):
            let x = a.replacing(id, with: replacement), y = b.replacing(id, with: replacement)
            if let x, let y {
                return .pair(row, ratio, x, y)
            }
            return x ?? y
        }
    }

    func frames(_ rect: CGRect) -> [UUID: CGRect] {
        switch self {
        case let .leaf(id): return [id: rect]
        case let .pair(row, ratio, a, b):
            let (x, y) = rect.divided(atDistance: (row ? rect.width : rect.height) * ratio, from: row ? .minXEdge : .minYEdge)
            return a.frames(x).merging(b.frames(y)) { l, _ in l }
        }
    }
}

struct WorkspaceTab: Identifiable, Codable {
    var id = UUID()
    var tree: PaneTree
    var focus: UUID
    var name = ""
    var color = ""
    var pinned = false
    var zoom = false
}

struct Layout: Codable {
    struct Launch: Codable {
        var host: UUID?
        var directory: String?
    }

    var tabs: [WorkspaceTab]
    var launches: [UUID: Launch]
    var focus: UUID?
    var frame: String?
}

@MainActor @Observable final class Desktop {
    static let shared = Desktop()
    var current = AppState.shared
    var extras: [AppState] = []
    var all: [AppState] {
        [AppState.shared] + extras
    }

    var names: [String] {
        workspaces.keys.sorted()
    }

    var workspaces = (try? JSONDecoder().decode(
        [String: Layout].self,
        from: UserDefaults.standard.data(forKey: "layouts") ?? Data()
    )) ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(workspaces), forKey: "layouts") }
    }

    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    func scheduleSave() {
        guard !testing, UserDefaults.standard.bool(forKey: "restore") else { return }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled {
                self?.save()
            }
        }
    }

    func save() {
        guard !testing else { return }
        pendingSave?.cancel()
        guard UserDefaults.standard.bool(forKey: "restore")
        else { UserDefaults.standard.removeObject(forKey: "lastWindows"); return }
        let layouts = all.map { $0.snapshot($0.tabs) }
        UserDefaults.standard.set(try? JSONEncoder().encode(layouts), forKey: "lastWindows")
    }

    var testing: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func restore() {
        guard !testing, UserDefaults.standard.bool(forKey: "restore"),
              let data = UserDefaults.standard.data(forKey: "lastWindows"),
              let layouts = try? JSONDecoder().decode([Layout].self, from: data) else { return }
        for (i, layout) in layouts.enumerated() where !layout.tabs.isEmpty {
            let app = i == 0 ? AppState.shared : newWindow(blank: true)
            app.restore(layout)
            if let frame = layout.frame {
                app.window?.setFrame(from: frame)
            }
        }
    }

    @discardableResult func newWindow(blank: Bool = false) -> AppState {
        let app = AppState()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.title = "Beautiful Term"
        window.center()
        app.extraWindow = window
        app.modelContext = AppState.shared.modelContext
        extras.append(app)
        if !blank {
            app.openLocal()
        }
        if let context = app.modelContext {
            window
                .contentViewController = NSHostingController(rootView: RootView().environment(app)
                    .modelContainer(context.container).frame(
                        minWidth: 760,
                        minHeight: 480
                    ))
        }
        window.makeKeyAndOrderFront(nil)
        current = app
        return app
    }
}

final class WindowLink: NSView, NSWindowDelegate {
    weak var state: AppState?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let state, let window else { return }
        let value = UserDefaults.standard.double(forKey: "opacity")
        window.alphaValue = value == 0 ? 1 : max(0.65, value)
        state.window = window
        if state.extraWindow != nil {
            window.delegate = self
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(active),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
    }

    @objc func active() {
        if let state {
            Desktop.shared.current = state
        }
    }

    func windowShouldClose(_: NSWindow) -> Bool {
        state?.confirm(state?.sessions ?? []) ?? true
    }

    func windowWillClose(_: Notification) {
        guard let state else { return }
        state.sessions.forEach { $0.tearDown() }
        Desktop.shared.extras.removeAll { $0 === state }
        Desktop.shared.scheduleSave()
        state.extraWindow = nil
        if Desktop.shared.current === state {
            Desktop.shared.current = .shared
        }
    }
}

struct WindowReader: NSViewRepresentable {
    let app: AppState
    func makeNSView(context _: Context) -> WindowLink {
        let view = WindowLink(); view.state = app; return view
    }

    func updateNSView(_: WindowLink, context _: Context) {}
}

extension AppState {
    var tabIndex: Int? {
        activeSession.flatMap { s in tabs.firstIndex { $0.tree.ids.contains(s.id) } }
    }

    var tabSessions: [TerminalSession] {
        tabs.compactMap { session($0.focus) }
    }

    func session(_ id: UUID) -> TerminalSession? {
        sessions.first { $0.id == id }
    }

    func focus(_ id: UUID) {
        guard let s = session(id) else { return }
        selection = .session(id)
        DispatchQueue.main.async { [weak self, weak s] in
            if let s, self?.activeSession === s, s.snippetForm == nil, s.state.isConnected {
                s.focusTerminal()
            }
        }
    }

    func navigate(_ dx: CGFloat, _ dy: CGFloat) {
        guard let i = tabIndex else { return }
        let rects = tabs[i].tree.frames(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let r = rects[tabs[i].focus] else { return }
        let point = CGPoint(x: r.midX + dx * (r.width / 2 + 0.00001), y: r.midY + dy * (r.height / 2 + 0.00001))
        if let id = rects.first(where: { $0.value.contains(point) })?.key {
            focus(id)
        }
    }

    func split(_ right: Bool, host: Host? = nil, local: Bool = false) {
        guard let i = tabIndex, let s = activeSession else { return }
        let original = tabs[i].id
        if let host {
            open(host)
        } else if local || s.isLocal {
            openLocal(directory: s.isLocal ? s.cwd : nil, privateMode: s.isPrivate)
        } else if let h = hosts.first(where: { $0.id == s.host.id }) {
            open(h, directory: s.cwd)
        }
        guard let new = activeSession, new !== s else { return }
        movePane(new.id, to: original, right: right)
    }

    var hosts: [Host] {
        (try? modelContext?.fetch(FetchDescriptorHosts.all)) ?? []
    }

    func removeLeaf(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.tree.ids.contains(id) }) else { return }
        if let tree = tabs[i].tree.replacing(id, with: nil) {
            tabs[i].tree = tree
            if tabs[i].focus == id {
                tabs[i].focus = tree.ids[0]
            }
            tabs[i].zoom = false
        } else {
            tabs.remove(at: i)
        }
    }

    func movePane(_ id: UUID, to target: UUID?, right: Bool = true) {
        guard session(id) != nil else { return }
        removeLeaf(id)
        if let i = tabs.firstIndex(where: { $0.id == target }) {
            let old = tabs[i].focus
            tabs[i].tree = tabs[i].tree.replacing(old, with: .pair(right, 0.5, .leaf(old), .leaf(id)))!
            tabs[i].zoom = false
        } else {
            tabs.append(.init(tree: .leaf(id), focus: id))
        }
        focus(id)
    }

    func transfer(_ tab: WorkspaceTab, to destination: AppState, before target: UUID? = nil) {
        guard tabs.contains(where: { $0.id == tab.id }), tab.id != target else { return }
        tabs.removeAll { $0.id == tab.id }
        if destination !== self {
            for id in tab.tree.ids {
                guard let s = session(id) else { continue }
                sessions.removeAll { $0 === s }
                destination.sessions.append(s)
                destination.configure(s, prefs: .current)
                destination.bindExit(s)
                destination.modes[id] = modes.removeValue(forKey: id)
            }
            if activeSession == nil {
                selection = tabs.first.map { .session($0.focus) } ?? .home
            }
        }
        let idx = destination.tabs.firstIndex { $0.id == target } ?? destination.tabs.endIndex
        destination.tabs.insert(tab, at: idx)
        destination.tabs.sort { $0.pinned && !$1.pinned }
        destination.focus(tab.focus)
        destination.window?.makeKeyAndOrderFront(nil)
    }

    func bindExit(_ s: TerminalSession) {
        s.onLocalExit = { [weak self, weak s] clean in
            if let s, clean, Preferences.current.closeOnCleanExit {
                self?.close(s)
            }
        }
        s.onUsernameChange = { [weak self, weak s] name in
            if let s {
                self?.changeUsername(name, host: s.host.id)
            }
        }
    }

    func confirm(_ list: [TerminalSession]) -> Bool {
        let running = list.compactMap { s -> String? in
            s.refreshLocalInfo()
            if !s.isLocal && s.state.isConnected {
                return s.host.name
            }
            return s.systemArguments != nil && s.state.isConnected ? s.tabTitle : s.foregroundProcess
        }
        guard !running.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "End active sessions?"
        alert.informativeText = running.joined(separator: ", ")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "End Sessions")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func closeTabs(_ list: [WorkspaceTab]) {
        let items = list.flatMap(\.tree.ids).compactMap(session)
        guard confirm(items) else { return }
        for t in list {
            remember(snapshot([t]))
        }
        items.forEach { close($0, remembering: false) }
    }

    func remember(_ layout: Layout) {
        guard !layout.launches.isEmpty else { return }
        closedTabs = Array((closedTabs + [layout]).suffix(20))
    }

    func snapshot(_ list: [WorkspaceTab]) -> Layout {
        var launches = [UUID: Layout.Launch]()
        var saved = [WorkspaceTab]()
        for var t in list {
            var tree: PaneTree? = t.tree
            for id in t.tree.ids {
                guard let s = session(id), !s.isPrivate else { tree = tree?.replacing(id, with: nil); continue }
                launches[id] = .init(host: s.isLocal ? nil : s.host.id, directory: s.cwd)
            }
            if let tree {
                t.tree = tree
                if !tree.ids.contains(t.focus) {
                    t.focus = tree.ids[0]
                }
                saved.append(t)
            }
        }
        let selected = activeSession.flatMap { launches[$0.id] == nil ? nil : $0.id }
        return Layout(tabs: saved, launches: launches, focus: selected, frame: window?.frameDescriptor)
    }

    func restore(_ layout: Layout) {
        var ids = [UUID: UUID]()
        var missing = 0
        let hostList = hosts
        for var t in layout.tabs {
            var tree: PaneTree? = t.tree
            for old in t.tree.ids {
                guard let spec = layout.launches[old] else { tree = tree?.replacing(old, with: nil); continue }
                if let id = spec.host {
                    guard let h = hostList.first(where: { $0.id == id })
                    else { missing += 1; tree = tree?.replacing(old, with: nil); continue }
                    open(h, deferred: true, directory: spec.directory)
                } else {
                    let dir = LocalShellLaunch.resolveDirectory(spec.directory, home: NSHomeDirectory())
                    if let original = spec.directory, dir != original {
                        missing += 1
                    }
                    openLocal(directory: dir)
                }
                let id = tabs.removeLast().focus
                ids[old] = id
                tree = tree?.replacing(old, with: .leaf(id))
            }
            guard let tree else { continue }
            t.id = UUID()
            t.tree = tree
            t.focus = ids[t.focus] ?? tree.ids[0]
            tabs.append(t)
            focus(t.focus)
        }
        tabs.sort { $0.pinned && !$1.pinned }
        if missing > 0 {
            show(Toast(
                style: .info,
                title: "Some workspace locations are unavailable",
                detail: "Missing servers were skipped. Missing directories opened at home."
            ))
        }
        if let old = layout.focus, let id = ids[old] {
            focus(id)
        }
    }
}

struct PaneView: View {
    @Environment(AppState.self) var app
    @Binding var tree: PaneTree
    let theme: TerminalTheme
    @State private var start: Double?
    var body: some View {
        switch tree {
        case let .leaf(id):
            if let s = app.session(id) {
                SessionView(session: s, theme: theme)
                    .overlay {
                        if app
                            .activeSession ===
                            s
                        {
                            Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false)
                        }
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        if app.activeSession !== s {
                            app.selection = .session(id)
                        }
                    })
                    .clipped()
            }
        case let .pair(right, ratio, a, b):
            GeometryReader { g in
                let length = max(0, (right ? g.size.width : g.size.height) - 5)
                let layout = right ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    AnyView(PaneView(tree: child(true, a), theme: theme))
                        .frame(width: right ? length * ratio : nil, height: right ? nil : length * ratio)
                    Rectangle().fill(Color.secondary.opacity(0.32)).frame(width: right ? 5 : nil, height: right ? nil : 5)
                        .onHover { inside in
                            if inside {
                                (right ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                            } else {
                                NSCursor.pop()
                            }
                        }
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { value in
                            if start == nil {
                                start = ratio
                            }
                            let ratio = min(
                                0.9,
                                max(
                                    0.1,
                                    (start ?? ratio) + (right ? value.translation.width : value.translation.height) / max(
                                        1,
                                        length
                                    )
                                )
                            )
                            if case let .pair(_, _, x, y) = tree {
                                tree = .pair(right, ratio, x, y)
                            }
                        }.onEnded { _ in start = nil })
                    AnyView(PaneView(tree: child(false, b), theme: theme))
                        .frame(width: right ? length * (1 - ratio) : nil, height: right ? nil : length * (1 - ratio))
                }
            }
        }
    }

    func child(_ first: Bool, _ fallback: PaneTree) -> Binding<PaneTree> {
        Binding(get: {
                    if case let .pair(_, _, a, b) = tree {
                        return first ? a : b
                    }; return fallback
                },
                set: { value in
                    if case let .pair(r, p, a, b) = tree {
                        tree = .pair(r, p, first ? value : a, first ? b : value)
                    }
                })
    }
}
