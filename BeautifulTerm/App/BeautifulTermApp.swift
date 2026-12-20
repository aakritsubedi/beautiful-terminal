import SwiftUI
import SwiftData
import Network

@main
struct BeautifulTermApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var desktop = Desktop.shared
    var body: some Scene {
        let app = desktop.current
        Window("Beautiful Term", id: "main") {
            RootView()
                .environment(AppState.shared)
                .frame(minWidth: 980, minHeight: 620)
        }
        .defaultSize(width: 1380, height: 860)
        .modelContainer(for: [Host.self, ServerGroup.self, Snippet.self, HistoryEntry.self])
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    app.openMainWindow?()
                    Updates.shared.check()
                }
                .disabled(app.drawer != nil || app.showPalette)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    app.openMainWindow?()
                    app.showPalette = false
                    app.drawer = .settings
                }
                .mapped("Settings")
                .disabled(app.editingHost)
            }
            CommandGroup(after: .newItem) {
                Button("New Tab") { app.openLocal(); app.openMainWindow?() }
                    .mapped("New Tab")
                Button("New Host…") { app.openMainWindow?(); app.drawer = .host(nil) }
                    .disabled(app.editingHost)
                    .mapped("New Host")
                Button("Import from SSH Config…") { app.showImport = true }
                Divider()
                Button("Close Tab") { app.closeTabOrWindow() }
                    .mapped("Close Tab")
            }
            CommandGroup(after: .toolbar) {
                Button("Bigger") { app.adjustFontSize(1) }
                    .mapped("Bigger")
                Button("Smaller") { app.adjustFontSize(-1) }
                    .mapped("Smaller")
                Button("Actual Size") { app.adjustFontSize(0) }
                    .mapped("Actual Size")
                Divider()
            }
            CommandMenu("Workspace") {
                WorkspaceMenu(app: app)
            }
            CommandMenu("Session") {
                let session = app.activeSession
                let isSSH = session?.nativeSSH == true
                Button("Command Palette") { app.showPalette.toggle() }
                    .disabled(app.editingHost)
                    .mapped("Command Palette")
                Button("Find…") {
                    if app.selection == .snippets { app.snippetSearchRequest += 1 }
                    else { session?.showFindBar() }
                }
                .mapped("Find")
                .disabled(session == nil && app.selection != .snippets)
                Button("Find Next") { session?.findNext(1) }.mapped("Find Next").disabled(session == nil)
                Button("Find Previous") { session?.findNext(-1) }.mapped("Find Previous").disabled(session == nil)
                Button("Clear Scrollback") { session?.clearScrollback() }
                    .mapped("Clear Scrollback")
                    .disabled(session == nil)
                Divider()
                Button(app.showInspector ? "Hide Inspector" : "Show Inspector") { app.showInspector.toggle() }
                    .mapped("Inspector")
                    .disabled(!isSSH)
                Button("Toggle Dashboard") {
                    if let s = session {
                        app.modes[s.id] = app.mode(for: s) == .terminal ? .dashboard : .terminal
                    }
                }
                .mapped("Toggle Dashboard")
                .disabled(!isSSH)
                Divider()
                Button(session?.isLocal == true ? "Restart Shell" : "Reconnect") { session?.reconnect() }
                    .mapped("Restart Shell")
                    .disabled(session == nil)
                Divider()
                Button("Show Next Tab") { app.selectAdjacent(1) }
                    .mapped("Show Next Tab")
                    .disabled(app.tabs.count < 2)
                Button("Show Previous Tab") { app.selectAdjacent(-1) }
                    .mapped("Show Previous Tab")
                    .disabled(app.tabs.count < 2)
                ForEach(0 ..< 9, id: \.self) { i in
                    Button("Tab \(i + 1)") { app.select(index: i) }
                        .mapped("Tab \(i + 1)")
                        .disabled(i >= app.tabs.count)
                }
            }
        }
    }
}

/// Routes Finder, Dock and URL opens (folders, `.command` scripts, `ssh://` links)
/// and provides the "New Beautiful Term Tab at Folder" Finder service.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let desktop = Desktop.shared
        guard desktop.current.confirm(desktop.all.flatMap(\.sessions)) else { return .terminateCancel }
        desktop.save()
        return .terminateNow
    }
    @MainActor func applicationWillTerminate(_ notification: Notification) {
        for window in Desktop.shared.all { window.sessions.forEach { $0.tearDown() } }
    }
    private let network = NWPathMonitor()
    @MainActor private func checkConnections() {
        for app in Desktop.shared.all {
            for session in app.sessions where !session.isLocal {
                session.checkTransport()
            }
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        network.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied {
                Task { @MainActor in self?.checkConnections() }
            }
        }
        network.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkConnections() }
        }
        MainActor.assumeIsolated { AppAppearance.apply(UserDefaults.standard.string(forKey: Preferences.Keys.appearance)) }
        #if !DEBUG
            MainActor.assumeIsolated { Updates.shared.start() }
        #endif
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        #if DEBUG
            DebugDemo.dumpMenusIfRequested()
        #endif
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Desktop.shared.current.handle(urls) }
    }

    /// Like Terminal: closing the window keeps the app (and background tabs) alive.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { AppState.shared.openMainWindow?() } }
        return true
    }

    /// NSServices entry point (`NSMessage = newTabAtFolder`).
    @objc func newTabAtFolder(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else {
            error.pointee = "No folder was selected." as NSString
            return
        }
        MainActor.assumeIsolated { Desktop.shared.current.handle(urls) }
    }
}
