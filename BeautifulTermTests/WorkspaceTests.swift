import Testing
import Foundation
import AppKit
import SwiftUI
@testable import BeautifulTerm

struct WorkspaceTests {
    @Test func layoutRoundTrip() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let tree = PaneTree.pair(true, 0.25, .leaf(a), .pair(false, 0.5, .leaf(b), .leaf(c)))
        let copy = try JSONDecoder().decode(PaneTree.self, from: JSONEncoder().encode(tree))
        #expect(copy == tree)
        #expect(copy.frames(CGRect(x: 0, y: 0, width: 800, height: 400))[c] == CGRect(
            x: 200,
            y: 200,
            width: 600,
            height: 200
        ))
        #expect(copy.replacing(b, with: nil) == .pair(true, 0.25, .leaf(a), .leaf(c)))
        #expect(copy.replacing(a, with: nil)?.ids == [b, c])
    }

    @Test @MainActor func privatePaneNotRestored() {
        let app = AppState()
        let s = TerminalSession(local: .init(), theme: .slate, fontSize: 13)
        let other = TerminalSession(local: .init(), theme: .slate, fontSize: 13)
        defer { s.tearDown(); other.tearDown() }
        app.sessions = [s, other]
        other.isPrivate = true
        app.tabs = [.init(tree: .pair(true, 0.6, .leaf(s.id), .leaf(other.id)), focus: other.id)]
        app.focus(other.id)
        let layout = app.snapshot(app.tabs)
        #expect(layout.tabs.first?.focus == s.id)
        #expect(layout.launches.count == 1)
        #expect(layout.launches[other.id] == nil)
        app.navigate(-1, 0)
        #expect(app.activeSession === s)
        app.movePane(other.id, to: nil)
        #expect(app.tabs.count == 2)
        app.movePane(other.id, to: app.tabs[0].id)
        #expect(app.tabs.count == 1)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 540),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window
            .contentView = NSHostingView(rootView: PaneView(tree: .constant(app.tabs[0].tree), theme: .slate)
                .environment(app))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(s.terminalView.window === window)
        #expect(other.terminalView.window === window)
        window.contentView = nil
    }

    @Test func historyFilters() {
        #expect(HistoryPolicy.allows("git status"))
        #expect(!HistoryPolicy.allows(" export VALUE=foo"))
        #expect(!HistoryPolicy.allows("PGPASSWORD=example psql"))
        #expect(!HistoryPolicy.allows("abc\nxyz"))
        #expect(!HistoryPolicy.allows("deploy staging", exclusions: "deploy,ignore"))
    }

    @Test func tunnels() {
        var t = Tunnel(alias: "demo")
        #expect(t.valid)
        #expect(t.spec == "127.0.0.1:8080:localhost:80")
        t.type = "D"
        #expect(t.spec == "127.0.0.1:8080")
        t.port = 65536
        #expect(!t.valid)
        #expect(!Tunnel.valid("-option"))
        #expect(!Tunnel.valid("user@host extra"))
    }

    @Test @MainActor func bindingsAndPaths() {
        #expect(ShortcutStore.shared.validate([:]) == nil)
        #expect(ShortcutStore.shared.validate(["New Tab": "cmd+d"]) != nil)
        #expect(ShortcutStore.parse("a") == nil)
        #expect(!RemoteFiles.valid("../abc"))
        #expect(!RemoteFiles.valid(".."))
        #expect(RemoteFiles.valid("a b"))
    }

    @Test @MainActor func localShellHooks() async throws {
        for path in ["/bin/zsh", "/bin/bash"] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: dir) }
            var launch = LocalShellLaunch.make(
                shellOverride: path,
                directory: dir.path,
                environment: ["PATH": "/bin:/usr/bin:/usr/sbin:/sbin", "HOME": dir.path],
                home: dir.path
            )
            let folder = try LocalIntegration.prepare(&launch)
            defer {
                if let folder {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
            let shell = LocalShell()
            var output = ""
            shell.onOutput = { output += String(decoding: $0, as: UTF8.self) }
            shell.start(launch, cols: 100, rows: 30)
            defer { shell.finish() }
            for _ in 0 ..< 100 where !output.contains("\u{1b}]133;D;") {
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(output.contains("\u{1b}]133;D;"))
            shell.send(Array("false\r".utf8))
            for _ in 0 ..< 100 where !output.contains("\u{1b}]133;D;1") {
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(output.contains("\u{1b}]133;D;1"))
        }
    }
}

extension WorkspaceTests {
    @Test func projectSuggestions() async {
        let remote = FakeRemote(responses: [
            "package.json": #"{"scripts":{"dev:web":"vite"}}"#,
            "get-contexts": "local\nstage",
            "compgen": "PATH",
            "Makefile": "lint\nbuild",
            "*/bin/activate": ".venv/bin/activate",
            "env |": "EDITOR",
        ])
        let engine = CompletionEngine(remote: remote)
        for (line, match) in [
            ("pnpm run dev", "dev:web"),
            ("kubectl config use-context st", "stage"),
            ("make li", "lint"),
            ("source .v", ".venv/bin/activate"),
            ("echo $ED", "$EDITOR"),
            ("gco", "gcommit"),
        ] {
            let items = await engine.suggestions(
                lineBeforeCursor: line,
                cwd: nil,
                history: [],
                snippets: [],
                aliases: ["gcommit"]
            )
            #expect(items.contains { $0.insertText == match })
        }
    }

    @Test @MainActor func resizeAndScrollback() {
        let session = TerminalSession(local: .init(), theme: .slate, fontSize: 13)
        defer { session.tearDown() }
        let view = session.terminalView
        let start = ContinuousClock.now
        view.feed(text: String(repeating: "✅ 目录 λ café 👨‍💻 0123456789\r\n", count: 12000))
        view.setFrameSize(NSSize(width: 600, height: 430))
        view.setFrameSize(NSSize(width: 910, height: 600))
        view.feed(text: "END_OF_OUTPUT")
        let term = view.getTerminal()
        #expect(term.getLine(row: term.buffer.y)?.translateToString(trimRight: true).contains("END_OF_OUTPUT") == true)
        #expect(view.canScroll)
        print("12k unicode lines with two resizes", ContinuousClock.now - start)
    }

    @Test @MainActor func sessionHistoryPrivacy() async throws {
        let session = TerminalSession(local: .init(directory: "/private/tmp"), theme: .slate, fontSize: 13)
        var recorded: [String] = []
        session.onCommandSubmitted = { command, _, _ in recorded.append(command) }
        defer { session.tearDown() }
        let launch = LocalShellLaunch.make(
            shellOverride: "/bin/zsh",
            directory: "/private/tmp",
            environment: ["PATH": "/bin:/usr/bin", "HOME": "/var/empty"],
            home: "/var/empty"
        )
        session.startLocal(launch)
        func waitForPrompt(_ count: Int) async throws {
            for _ in 0 ..< 100 where session.promptCount < count {
                try await Task.sleep(for: .milliseconds(30))
            }
            try #require(session.promptCount >= count)
        }
        try await waitForPrompt(1)
        session.sendText("echo hello\r")
        try await waitForPrompt(2)
        #expect(recorded == ["echo hello"])
        session.insertCommand("echo masked", execute: true, sensitive: true)
        try await waitForPrompt(3)
        session.insertCommand("echo maskedAgain", execute: false, sensitive: true)
        session.sendText("\r")
        try await waitForPrompt(4)
        session.isPrivate = true
        session.sendText("echo private\r")
        try await waitForPrompt(5)
        #expect(recorded == ["echo hello"])
        #expect(session.history == ["echo hello"])
    }
}

extension WorkspaceTests {
    @Test @MainActor func moveLiveTabBetweenOwners() {
        let first = AppState(), second = AppState()
        let session = TerminalSession(local: .init(), theme: .slate, fontSize: 13)
        defer { session.tearDown() }
        let tab = WorkspaceTab(tree: .leaf(session.id), focus: session.id, name: "Frontend", color: "purple", pinned: true)
        first.sessions = [session]
        first.tabs = [tab]
        first.focus(session.id)
        first.transfer(tab, to: second)
        #expect(first.sessions.isEmpty)
        #expect(first.tabs.isEmpty)
        #expect(second.activeSession === session)
        #expect(second.tabs[0].name == "Frontend")
        #expect(session.owner === second)
        #expect(second.tabs[0].pinned)
        second.close(session)
        #expect(second.closedTabs.count == 1)
    }

    @Test @MainActor func twentyTerminalBuffers() {
        let start = ContinuousClock.now
        let sessions = (0 ..< 20).map { _ in TerminalSession(local: .init(), theme: .slate, fontSize: 13) }
        defer { sessions.forEach { $0.tearDown() } }
        for (i, session) in sessions.enumerated() {
            session.terminalView.feed(text: "Session \(i)")
        }
        print("20 terminal views with independent buffers", ContinuousClock.now - start)
        for (i, session) in sessions.enumerated() {
            #expect(session.terminalView.getTerminal().getLine(row: 0)?.translateToString(trimRight: true) == "Session \(i)")
        }
    }
}
