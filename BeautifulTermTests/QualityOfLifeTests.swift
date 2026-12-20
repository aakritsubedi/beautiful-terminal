import Foundation
import Testing
import SwiftUI
import AppKit
import SwiftTerm
@testable import BeautifulTerm

struct QualityOfLifeTests {
    @Test func hostSearchIncludesConnectionDetails() {
        let host = Host(name: "Build box", hostname: "worker.test", port: 2222,
                        username: "deploy", group: "Staging", tags: ["Linux"])
        for query in ["", "BOX", "worker", "Deploy", "DEPLOY@worker.test:2222", "2222", "staging", "linux"] {
            #expect(host.matchesSearch(query))
        }
        #expect(!host.matchesSearch("production"))
    }

    @Test func scrollbackMatches() throws {
        let data = Data("Error 403\n\nerror 500\ntry again: error 502\n".utf8)
        #expect(try BufferSearch.matches(data, query: "error", regex: false, matchCase: false).map(\.row) == [0, 2, 3])
        #expect(try BufferSearch.matches(data, query: "Error", regex: false, matchCase: true).count == 1)
        #expect(try BufferSearch.matches(data, query: #"error 5\d+"#, regex: true, matchCase: false).map(\.row) == [2, 3])
        #expect(throws: Error.self) { try BufferSearch.matches(data, query: "[", regex: true, matchCase: false) }
    }

    @Test @MainActor func matchNavigationAndScroll() async throws {
        let session = TerminalSession(local: .init(), theme: .slate, fontSize: 13)
        defer { session.tearDown() }
        let view = session.terminalView
        view.feed(text: "hit\r\n" + String(repeating: "line\r\n", count: 120) + "hit\r\n")
        session.showFindBar()
        let find = session.find
        find.query = "hit"
        find.search()
        for _ in 0 ..< 60 where find.searching {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(find.hits.count == 2)
        find.move(-1)
        #expect(find.index == 0)
        #expect(session.awayFromBottom)
        let saved = view.getTerminal().buffer.yDisp
        let first = TerminalHostView()
        first.attach(view)
        let next = TerminalHostView()
        next.attach(view)
        #expect(view.getTerminal().buffer.yDisp == saved)
        find.move(1)
        #expect(find.index == 1)
        session.latest()
        #expect(!session.awayFromBottom)
        #expect(view.scrollPosition == 1)
    }

    @Test @MainActor func independentZoom() {
        let a = AppState()
        let size = Preferences.current.fontSize
        let left = TerminalSession(local: .init(), theme: .slate, fontSize: size)
        let right = TerminalSession(local: .init(), theme: .slate, fontSize: size)
        defer { left.tearDown(); right.tearDown() }
        a.sessions = [left, right]
        a.tabs = [.init(tree: .pair(true, 0.5, .leaf(left.id), .leaf(right.id)), focus: left.id)]
        a.focus(left.id)
        a.adjustFontSize(1)
        #expect(left.fontSize == size + 1)
        #expect(right.fontSize == size)
        #expect(Preferences.current.fontSize == size)
        a.adjustFontSize(0)
        #expect(left.fontSize == size)
    }

    @Test func localLinks() {
        #expect(LocalLink.url("localhost:3000/api")?.absoluteString == "http://localhost:3000/api")
        #expect(LocalLink.url("127.0.0.1:5173")?.port == 5173)
        #expect(LocalLink.url("localhost:65536") == nil)
        #expect(LocalLink.url("javascript:alert(1)") == nil)
        #expect(LocalLink.url("(https://example.org/path),")?.host == "example.org")
    }

    @Test @MainActor func recentDirectories() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let folders = RecentFolders(defaults: defaults)
        for n in 0 ..< 45 {
            folders.remember("/dir/\(n)")
        }
        folders.remember("/dir/37")
        #expect(folders.paths.count == 25)
        #expect(folders.paths.first == "/dir/37")
        #expect(RecentFolders(defaults: defaults).paths == folders.paths)
        folders.clear()
        defaults.set(true, forKey: "skipFolders")
        folders.remember("/private")
        #expect(folders.paths.isEmpty)
    }

    @Test func launcherRequest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("request.abcdef012345")
        for mode in ["workspace", "window", "ssh", "tab", "shell"] {
            #expect(FileManager.default.createFile(
                atPath: file.path,
                contents: Data("\(mode)\nDemo project".utf8),
                attributes: [.posixPermissions: 0o600]
            ))
            #expect(!LauncherRequest.accepts(file))
            if mode == "shell" {
                #expect(throws: Error.self) { try LauncherRequest.consume(file, root: root) }
            } else {
                let r = try LauncherRequest.consume(file, root: root)
                #expect(r.mode.rawValue == mode)
                #expect(r.value == "Demo project")
                #expect(!FileManager.default.fileExists(atPath: file.path))
            }
        }
    }

    @Test func importColors() throws {
        let color = ["Red Component": 0.0, "Green Component": 0.5, "Blue Component": 1.0]
        var plist = ["Foreground Color": color, "Background Color": color]
        for i in 0 ..< 16 {
            plist["Ansi \(i) Color"] = color
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let parsed = try ImportedTheme(data: data, fileName: "Test")
        #expect(parsed.ansi == Array(repeating: 0x0080FF, count: 16))
        let names = [
            "background",
            "foreground",
            "black",
            "red",
            "green",
            "yellow",
            "blue",
            "purple",
            "cyan",
            "white",
            "brightBlack",
            "brightRed",
            "brightGreen",
            "brightYellow",
            "brightBlue",
            "brightPurple",
            "brightCyan",
            "brightWhite",
        ]
        let json = try JSONSerialization.data(withJSONObject: Dictionary(uniqueKeysWithValues: names.map { ($0, "#F0F0F0") }))
        #expect(try ImportedTheme(data: json, fileName: "Test").theme.isDark == false)
        #expect(throws: Error.self) { try ImportedTheme(data: Data("{}".utf8), fileName: "Invalid") }
    }

    @Test func savedAgentArguments() {
        var host = HostSnapshot(
            id: UUID(),
            name: "Build",
            hostname: "work",
            port: 2222,
            username: "dev",
            authMethod: .openSSH,
            colorName: "blue"
        )
        #expect(OpenSSHLaunch.arguments(host)?.suffix(6) == ["-p", "2222", "-l", "dev", "--", "work"])
        host.hostname = "-option"
        #expect(OpenSSHLaunch.arguments(host) == nil)
    }
}

extension QualityOfLifeTests {
    @Test @MainActor func projectHistoryIsScoped() {
        let s = TerminalSession(local: .init(directory: "/private/tmp"), theme: .slate, fontSize: 13)
        defer { s.tearDown() }
        let a = HistoryEntry(hostID: s.host.id, command: "make build")
        a.directory = "/"
        let b = HistoryEntry(hostID: s.host.id, command: "make check")
        b.directory = s.cwd
        s.seedHistory([a, b], imported: [])
        if !UserDefaults.standard.bool(forKey: "hide.history") {
            #expect(s.rankedHistory.first == b.command)
        }
        s.isPrivate = true
        #expect(s.rankedHistory.isEmpty)
        s.seedHistory([a], imported: ["git status"])
        #expect(s.history.isEmpty)
    }

    @Test @MainActor func savedLayoutDoesNotRetainPrivateFocus() {
        let app = AppState()
        let session = TerminalSession(local: .init(), theme: .slate, fontSize: 13)
        defer { session.tearDown() }
        session.isPrivate = true
        app.sessions = [session]
        app.tabs = [.init(tree: .leaf(session.id), focus: session.id)]
        app.focus(session.id)
        let layout = app.snapshot(app.tabs)
        #expect(layout.tabs.isEmpty)
        #expect(layout.launches.isEmpty)
        #expect(layout.focus == nil)
    }
}
