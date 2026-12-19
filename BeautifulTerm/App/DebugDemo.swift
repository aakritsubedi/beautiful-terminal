#if DEBUG
import Foundation
import SwiftData
import SwiftUI
import AppKit

/// DEBUG-only launch hooks for demos and UI checks, e.g.
///
///     open "Beautiful Term.app" --args -BSSHDemoHost test@127.0.0.1:2222 -BSSHDemoPassword test \
///         -BSSHDemoMode dashboard -BSSHDemoType "git ch"
///
/// - `BSSHDemoHost`      user@host[:port]: creates (once) and opens a "Demo server" host
/// - `BSSHDemoPassword`  password stored for it in the Keychain
/// - `BSSHAutoTrust`     YES to accept the host key without the sheet (demo only)
/// - `BSSHDemoMode`      terminal | dashboard
/// - `BSSHDemoType`      text typed into the terminal shortly after connecting
/// - `BSSHDemoView`      snippets | palette | home
/// - `BSSHDemoLocalType` text typed into a local terminal tab shortly after launch
/// - `BSSHDumpMenus`     path: writes the main menu's items and shortcuts there
/// - `BSSHDemoSnippet`   name of a snippet to open inline once connected
/// - `BSSHDemoAskSecret` YES: show the inline password prompt instead of connecting
/// - `BSSHDemoPalette`   text typed into the ⌘K palette
@MainActor
enum DebugDemo {
    static var autoTrustHostKeys: Bool { UserDefaults.standard.bool(forKey: "BSSHAutoTrust") }
    static var askSecret: Bool { UserDefaults.standard.bool(forKey: "BSSHDemoAskSecret") }

    static func dumpMenusIfRequested() {
        guard let path = UserDefaults.standard.string(forKey: "BSSHDumpMenus") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            var lines: [String] = []
            func walk(_ menu: NSMenu, _ depth: Int) {
                for item in menu.items where !item.isSeparatorItem {
                    let mods = item.keyEquivalentModifierMask
                    let key = item.keyEquivalent.isEmpty ? "" : (mods.contains(.control) ? "⌃" : "") + (mods.contains(.option) ? "⌥" : "")
                        + (mods.contains(.shift) ? "⇧" : "") + (mods.contains(.command) ? "⌘" : "") + item.keyEquivalent
                    lines.append(String(repeating: "  ", count: depth) + item.title + (key.isEmpty ? "" : "  [\(key)]"))
                    if let sub = item.submenu { walk(sub, depth + 1) }
                }
            }
            if let main = NSApp.mainMenu { walk(main, 0) }
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    static func run(app: AppState, context: ModelContext) {
        let d = UserDefaults.standard
        if let view = d.string(forKey: "BSSHDemoView") {
            switch view {
            case "snippets": app.selection = .snippets
            case "palette":
                app.paletteSeed = d.string(forKey: "BSSHDemoPalette")
                app.showPalette = true
            case "newhost": app.isCreatingHost = true
            default: break
            }
        }
        if let text = d.string(forKey: "BSSHDemoLocalType") {
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                if app.activeSession?.isLocal != true { app.openLocal() }
                guard let session = app.activeSession else { return }
                try? await Task.sleep(for: .seconds(1.5))
                for ch in text {
                    session.sendText(String(ch))
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        }
        guard let spec = d.string(forKey: "BSSHDemoHost"), let at = spec.lastIndex(of: "@") else { return }
        let user = String(spec[..<at])
        let hostPort = spec[spec.index(after: at)...].split(separator: ":")
        let hostname = String(hostPort.first ?? "localhost")
        let port = hostPort.count > 1 ? Int(hostPort[1]) ?? 22 : 22

        let all = (try? context.fetch(FetchDescriptor<Host>())) ?? []
        let existing = all.first { $0.hostname == hostname && $0.port == port && $0.username == user }
        let host = existing ?? {
            let h = Host(name: "Demo server", hostname: hostname, port: port, username: user,
                         authMethod: .password, group: "Development", colorName: HostColor.teal.rawValue)
            context.insert(h)
            let names = Set(all.map(\.name))
            for (name, color) in [("Production API", HostColor.red), ("Postgres primary", HostColor.purple), ("Staging", HostColor.orange)]
            where !names.contains(name) {
                context.insert(Host(name: name, hostname: name.lowercased().replacingOccurrences(of: " ", with: "-") + ".example.com",
                                    username: "deploy", authMethod: .key, keyPath: "~/.ssh/id_ed25519",
                                    group: name == "Staging" ? "Development" : "Production", colorName: color.rawValue))
            }
            try? context.save()
            return h
        }()
        if let pw = d.string(forKey: "BSSHDemoPassword") {
            KeychainStore.set(pw, for: KeychainStore.Account.password(host: host.id))
        }
        app.open(host)
        guard let session = app.activeSession else { return }
        if d.string(forKey: "BSSHDemoMode") == "dashboard" { app.modes[session.id] = .dashboard }
        if let name = d.string(forKey: "BSSHDemoSnippet") {
            Task {
                for _ in 0..<50 where !session.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(2.5))
                let snippets = (try? context.fetch(FetchDescriptor<Snippet>())) ?? []
                if let snip = snippets.first(where: { $0.name == name }) { app.present(snip, in: session) }
            }
        }
        if let text = d.string(forKey: "BSSHDemoType") {
            Task {
                for _ in 0..<50 where !session.state.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
                try? await Task.sleep(for: .seconds(1.5))
                for ch in text {
                    session.sendText(String(ch))
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        }
    }
}
#endif
