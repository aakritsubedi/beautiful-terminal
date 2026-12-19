import Testing
import Foundation
import AppKit
import SwiftTerm
@testable import BeautifulTerm

@Suite struct LocalShellUnitTests {
    @Test func exitStatusDescriptions() {
        #expect(LocalShell.describe(status: 0) == (true, "Process completed"))
        #expect(LocalShell.describe(status: 1 << 8) == (false, "Process exited with code 1"))
        #expect(LocalShell.describe(status: 130 << 8) == (false, "Process exited with code 130"))
        #expect(LocalShell.describe(status: SIGHUP) == (false, "Process terminated by SIGHUP"))
        #expect(LocalShell.describe(status: SIGKILL) == (false, "Process terminated by SIGKILL"))
        #expect(LocalShell.describe(status: nil).clean == false)
    }

    @Test func launchIsALoginShellWithTerminalEnvironment() {
        let base = ["PATH": "/usr/bin:/bin", "HOME": "/Users/x", "DYLD_INSERT_LIBRARIES": "evil.dylib",
                    "__CFBundleIdentifier": "com.beautifulssh.app", "TERM_PROGRAM": "vscode", "PWD": "/somewhere",
                    "VSCODE_PID": "1", "LANG": "en_GB.UTF-8"]
        let l = LocalShellLaunch.make(shellOverride: "/bin/sh", directory: "/tmp", environment: base, home: "/Users/x", version: "9.9")
        #expect(l.executable == "/bin/sh")
        #expect(l.execName == "-sh")
        #expect(l.directory == "/tmp")
        let env = Dictionary(uniqueKeysWithValues: l.environment.map { e -> (String, String) in
            let parts = e.split(separator: "=", maxSplits: 1).map(String.init)
            return (parts[0], parts.count > 1 ? parts[1] : "")
        })
        #expect(env["TERM"] == "xterm-256color")
        #expect(env["COLORTERM"] == "truecolor")
        #expect(env["TERM_PROGRAM"] == "BeautifulTerm")
        #expect(env["TERM_PROGRAM_VERSION"] == "9.9")
        #expect(env["SHELL"] == "/bin/sh")
        #expect(env["HOME"] == "/Users/x")
        #expect(env["LANG"] == "en_GB.UTF-8")
        #expect(env["PATH"] == "/usr/bin:/bin")
        for dropped in ["DYLD_INSERT_LIBRARIES", "__CFBundleIdentifier", "PWD", "VSCODE_PID"] {
            #expect(env[dropped] == nil, "\(dropped) should not leak into the shell")
        }
    }

    @Test func badShellOverrideAndDirectoryFallBack() {
        let l = LocalShellLaunch.make(shellOverride: "/no/such/shell", directory: "/no/such/dir", environment: [:], home: "/tmp")
        #expect(FileManager.default.isExecutableFile(atPath: l.executable))
        #expect(l.executable != "/no/such/shell")
        #expect(l.directory == "/tmp")
        #expect(l.execName.hasPrefix("-"))
    }

    @Test func pathLabels() {
        #expect(LocalProcessInfo.abbreviate("/Users/me", home: "/Users/me") == "~")
        #expect(LocalProcessInfo.abbreviate("/Users/me/src/app", home: "/Users/me") == "~/src/app")
        #expect(LocalProcessInfo.abbreviate("/Users/meow", home: "/Users/me") == "/Users/meow")
        #expect(LocalProcessInfo.shortName("/Users/me", home: "/Users/me") == "~")
        #expect(LocalProcessInfo.shortName("/Users/me/src/app", home: "/Users/me") == "app")
        #expect(LocalProcessInfo.shortName("/", home: "/Users/me") == "/")
        #expect(LocalProcessInfo.shortName(nil) == "~")
    }

    @Test func ownProcessInfo() {
        let pid = getpid()
        #expect(LocalProcessInfo.currentDirectory(of: pid) == FileManager.default.currentDirectoryPath)
        #expect(LocalProcessInfo.name(of: pid) != nil)
        #expect(LocalProcessInfo.currentDirectory(of: 0) == nil)
    }

    @Test func zshHistory() {
        let text = """
        : 1700000000:0;git status
        : 1700000001:0;cd ~/src
        : 1700000002:3;for f in *; do\\
        echo $f\\
        done
        : 1700000003:0;
        : 1700000004:0;docker ps -a
        plain old entry
        """
        #expect(ShellHistoryImporter.parseZsh(text) == ["git status", "cd ~/src", "docker ps -a", "plain old entry"])
    }

    @Test func zshMetafiedBytesDecode() {
        // "é" is C3 A9; zsh writes A9 as 83 89 (0xA9 ^ 0x20 = 0x89).
        let data = Data([0x65, 0x63, 0x68, 0x6F, 0x20, 0xC3, 0x83, 0x89])
        #expect(String(decoding: ShellHistoryImporter.unmetafy(data), as: UTF8.self) == "echo é")
    }

    @Test func bashAndFishHistory() {
        #expect(ShellHistoryImporter.parseBash("#1700000000\nls -la\n#1700000001\nmake test\n# a comment\n") == ["ls -la", "make test", "# a comment"])
        let fish = "- cmd: git push\n  when: 1700000000\n- cmd: echo a\\\\nb\n  when: 1700000001\n- cmd: npm run dev\n"
        #expect(ShellHistoryImporter.parseFish(fish) == ["git push", "npm run dev"])
    }

    @Test func historyFilesMergeMostRecentFirst() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("hist-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let zsh = home.appendingPathComponent(".zsh_history")
        let bash = home.appendingPathComponent(".bash_history")
        try ": 1:0;old zsh\n: 2:0;shared\n: 3:0;new zsh\n".write(to: zsh, atomically: true, encoding: .utf8)
        try "bash one\nshared\n".write(to: bash, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: zsh.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: bash.path)
        #expect(ShellHistoryImporter.load(home: home.path) == ["new zsh", "shared", "old zsh", "bash one"])
    }

    @Test func sshLinks() throws {
        let full = try #require(SSHLink(url: URL(string: "ssh://deploy@example.com:2222")!))
        #expect(full == SSHLink(url: URL(string: "ssh://deploy@example.com:2222/")!))
        #expect(full.user == "deploy")
        #expect(full.host == "example.com")
        #expect(full.port == 2222)
        #expect(full.command == "ssh -p 2222 -- deploy@example.com")

        let bare = try #require(SSHLink(url: URL(string: "ssh://10.0.0.5")!))
        #expect(bare.command == "ssh -- 10.0.0.5")

        let v6 = try #require(SSHLink(url: URL(string: "ssh://root@[::1]:22")!))
        #expect(v6.host == "::1")
        #expect(v6.command == "ssh -p 22 -- root@::1")
    }

    @Test func sshLinksCannotInjectOptionsOrCommands() {
        for s in ["ssh://-oProxyCommand=open%20-a%20Calculator", "ssh://-oProxyCommand=calc@host",
                  "ssh://host;rm%20-rf%20~", "ssh://a%20b@host", "ssh://$(whoami)@host", "http://example.com", "ssh://"] {
            if let url = URL(string: s) { #expect(SSHLink(url: url) == nil, "\(s) should be rejected") }
        }
    }

    @Test func localCompletionRunner() async {
        let out = await LocalCommandRunner().run("cd /usr 2>/dev/null; ls -1pA -- . | head -50")
        #expect(out?.split(separator: "\n").contains("bin/") == true)
    }
}

/// Spawns a real shell in a pseudo-terminal.
@MainActor
@Suite(.serialized) struct LocalShellPTYTests {
    final class Capture {
        var text = ""
        var exitStatus: Int32??
    }

    private func waitFor(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return condition()
    }

    private func start(in dir: String) -> (LocalShell, Capture) {
        let capture = Capture()
        let shell = LocalShell()
        shell.onOutput = { capture.text += String(decoding: $0, as: UTF8.self) }
        shell.onExit = { capture.exitStatus = .some($0) }
        let launch = LocalShellLaunch.make(shellOverride: "/bin/sh", directory: dir,
                                           environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "PS1": "$ "])
        shell.start(launch, cols: 100, rows: 30)
        return (shell, capture)
    }

    @Test func runsCommandsAndTracksDirectoryAndForegroundProcess() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pty-\(UUID().uuidString)")
        let sub = tmp.appendingPathComponent("inner dir")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let realSub = try #require(realpath(sub.path, nil).map { p in defer { free(p) }; return String(cString: p) })

        let (shell, capture) = start(in: tmp.path)
        #expect(shell.isRunning)
        #expect(shell.pid > 0)

        shell.send(Array("echo \"term=$TERM prog=$TERM_PROGRAM\"; stty size\n".utf8))
        #expect(await waitFor { capture.text.contains("term=xterm-256color prog=BeautifulTerm") })
        #expect(await waitFor { capture.text.contains("30 100") })

        shell.resize(cols: 120, rows: 40)
        shell.send(Array("stty size\n".utf8))
        #expect(await waitFor { capture.text.contains("40 120") })

        shell.send(Array("cd 'inner dir'\n".utf8))
        #expect(await waitFor { LocalProcessInfo.currentDirectory(of: shell.pid) == realSub })

        // At the prompt the shell owns the terminal; while `sleep` runs, it does.
        #expect(LocalProcessInfo.foregroundGroup(ptyFD: shell.ptyFD) == shell.pid)
        shell.send(Array("sleep 5\n".utf8))
        #expect(await waitFor {
            LocalProcessInfo.foregroundGroup(ptyFD: shell.ptyFD).flatMap(LocalProcessInfo.name(of:)) == "sleep"
        })
        shell.send([0x03]) // ^C interrupts the foreground job, not the shell
        #expect(await waitFor { LocalProcessInfo.foregroundGroup(ptyFD: shell.ptyFD) == shell.pid })
        #expect(shell.isRunning)

        shell.send(Array("exit 3\n".utf8))
        #expect(await waitFor { capture.exitStatus != nil })
        #expect(LocalShell.describe(status: capture.exitStatus ?? nil) == (false, "Process exited with code 3"))
    }

    @Test func finishHangsUpTheShell() async {
        let (shell, capture) = start(in: NSTemporaryDirectory())
        #expect(await waitFor { shell.isRunning })
        shell.finish()
        #expect(await waitFor { capture.exitStatus != nil || !shell.isRunning })
        #expect(!shell.isRunning)
    }
}

@Suite struct TerminalWheelTests {
    @Test func trackpadAccumulatesAndReverses() {
        var wheel = TerminalWheel()
        #expect(wheel.lines(delta: 10, precise: true, rowHeight: 16) == 0)
        #expect(wheel.lines(delta: 9, precise: true, rowHeight: 16) == 1)
        #expect(wheel.lines(delta: -16, precise: true, rowHeight: 16) == -1)
        #expect(wheel.lines(delta: 0, precise: true, rowHeight: 16) == 0)
    }

    @Test func wheelTicksAndFastScroll() {
        var wheel = TerminalWheel()
        #expect(wheel.lines(delta: 1, precise: false, rowHeight: 16) == 3)
        #expect(wheel.lines(delta: -1, precise: false, rowHeight: 16) == -3)
        #expect(wheel.lines(delta: 900, precise: true, rowHeight: 16) == 12)
    }
}

extension TerminalWheelTests {
    private final class Output: TerminalViewDelegate {
        var bytes: [UInt8] = []
        func send(source: TerminalView, data: ArraySlice<UInt8>) { bytes += data }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    @Test @MainActor func terminalHistoryAndEditor() throws {
        let session = TerminalSession(local: .init(), theme: .defaultDark, fontSize: 13)
        defer { session.tearDown() }
        let host = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 962, height: 580))
        let view = session.terminalView
        host.attach(view)
        let output = Output()
        view.terminalDelegate = output
        let bar = try #require(view.subviews.compactMap { $0 as? NSScroller }.first)
        for size in [12.0, 16.0, 13.0] {
            session.apply(theme: .defaultDark, fontSize: size)
            #expect(view.getOptimalFrameSize().width <= view.bounds.width)
        }
        #expect(bar.isHidden)
        view.feed(text: String(repeating: "Output\r\n", count: 160))
        #expect(!bar.isHidden)
        host.scroll(lines: 4, at: .zero, modifiers: [])
        #expect(view.scrollPosition < 1)
        host.scroll(lines: -4, at: .zero, modifiers: [])
        #expect(view.scrollPosition == 1)
        #expect(output.bytes.isEmpty)

        view.feed(text: "\u{1b}[?1049h")
        #expect(bar.isHidden)
        host.scroll(lines: 2, at: .zero, modifiers: [])
        #expect(String(decoding: output.bytes, as: UTF8.self) == "\u{1b}[A\u{1b}[A")
        output.bytes = []
        view.feed(text: "\u{1b}[?1h")
        host.scroll(lines: -1, at: .zero, modifiers: [])
        #expect(String(decoding: output.bytes, as: UTF8.self) == "\u{1b}OB")
        output.bytes = []
        view.feed(text: "\u{1b}[?1000h\u{1b}[?1006h")
        host.scroll(lines: 1, at: NSPoint(x: 0, y: 580), modifiers: [])
        #expect(String(decoding: output.bytes, as: UTF8.self) == "\u{1b}[<64;1;1M")
        view.feed(text: "\u{1b}[?1000l\u{1b}[?1049l")
        #expect(!bar.isHidden)
    }
}

@Suite struct TerminalTabTests {
    @Test @MainActor func reattachingPreservesEditorUntilLayout() {
        let frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let first = TerminalHostView(frame: frame)
        let view = TerminalView(frame: frame)
        first.attach(view)
        view.feed(text: "\u{1b}[?1049h\u{1b}[5;10HUnsaved draft")
        let terminal = view.getTerminal()
        let original = terminal.getBufferAsData()
        let rows = terminal.rows
        let cols = terminal.cols

        // A tab switch creates a new host before SwiftUI assigns its size.
        let restored = TerminalHostView(frame: .zero)
        restored.attach(view)
        restored.layoutSubtreeIfNeeded()
        #expect(terminal.rows == rows)
        #expect(terminal.cols == cols)
        #expect(terminal.getBufferAsData() == original)

        // Opening the second tab takes a little space for the tab strip.
        restored.setFrameSize(NSSize(width: frame.width, height: frame.height - 38))
        restored.layoutSubtreeIfNeeded()
        #expect(terminal.rows < rows)
        #expect(terminal.cols == cols)
        #expect(terminal.isCurrentBufferAlternate)
        #expect(String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains("Unsaved draft"))
    }
}
