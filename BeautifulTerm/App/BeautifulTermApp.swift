import SwiftUI
import SwiftData

@main
struct BeautifulTermApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var app = AppState.shared

    var body: some Scene {
        // One window with tabs: sessions own their terminal views, so they can't be
        // shown in two windows at once.
        Window("Beautiful Term", id: "main") {
            RootView()
                .environment(app)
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
                .keyboardShortcut(",", modifiers: .command)
                .disabled(app.editingHost)
            }
            CommandGroup(after: .newItem) {
                Button("New Tab") { app.openLocal(); app.openMainWindow?() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("New Host…") { app.openMainWindow?(); app.drawer = .host(nil) }
                    .disabled(app.editingHost)
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Import from SSH Config…") { app.showImport = true }
                Divider()
                Button("Close Tab") { app.closeTabOrWindow() }
                    .keyboardShortcut("w", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Button("Bigger") { app.adjustFontSize(1) }
                    .keyboardShortcut("=", modifiers: .command)
                Button("Smaller") { app.adjustFontSize(-1) }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Actual Size") { app.adjustFontSize(0) }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
            }
            CommandMenu("Session") {
                let session = app.activeSession
                let isSSH = session.map { !$0.isLocal } ?? false
                Button("Command Palette") { app.showPalette.toggle() }
                    .disabled(app.editingHost)
                    .keyboardShortcut("k", modifiers: .command)
                Button("Find…") {
                    if app.selection == .snippets { app.snippetSearchRequest += 1 }
                    else { session?.showFindBar() }
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(session == nil && app.selection != .snippets)
                Button("Clear Scrollback") { session?.clearScrollback() }
                    .keyboardShortcut("k", modifiers: [.command, .option])
                    .disabled(session == nil)
                Divider()
                Button(app.showInspector ? "Hide Inspector" : "Show Inspector") { app.showInspector.toggle() }
                    .keyboardShortcut("i", modifiers: .command)
                    .disabled(!isSSH)
                Button("Toggle Dashboard") {
                    if let s = session {
                        app.modes[s.id] = app.mode(for: s) == .terminal ? .dashboard : .terminal
                    }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!isSSH)
                Divider()
                Button(session?.isLocal == true ? "Restart Shell" : "Reconnect") { session?.reconnect() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(session == nil)
                Divider()
                Button("Show Next Tab") { app.selectAdjacent(1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                    .disabled(app.sessions.count < 2)
                Button("Show Previous Tab") { app.selectAdjacent(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                    .disabled(app.sessions.count < 2)
                ForEach(0..<9, id: \.self) { i in
                    Button("Tab \(i + 1)") { app.select(index: i) }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                        .disabled(i >= app.sessions.count)
                }
            }
        }
    }
}

/// Routes Finder, Dock and URL opens (folders, `.command` scripts, `ssh://` links)
/// and provides the "New Beautiful Term Tab at Folder" Finder service.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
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
        MainActor.assumeIsolated { AppState.shared.handle(urls) }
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
        MainActor.assumeIsolated { AppState.shared.handle(urls) }
    }
}
