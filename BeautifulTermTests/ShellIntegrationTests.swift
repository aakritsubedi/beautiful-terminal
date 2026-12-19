import Foundation
import Testing
@testable import BeautifulTerm

@Suite struct ShellIntegrationUnitTests {
    static let combos: [(ShellIntegration.Shell, Bool)] = [(.bash, true), (.bash, false), (.zsh, true), (.zsh, false)]

    @Test func installCommandIsOneSafeLine() {
        for (shell, modern) in Self.combos {
            let cmd = ShellIntegration.installCommand(for: shell, modernPrompt: modern)
            #expect(cmd.hasPrefix(" \(ShellIntegration.sentinel); eval $'"))
            #expect(cmd.hasSuffix("\r"))
            #expect(!cmd.dropLast().contains("\n"))
            #expect(!cmd.contains("\r\n"))
            #expect(!cmd.contains("\t"))
            // `!` would trigger history expansion in interactive bash and zsh.
            #expect(!cmd.contains("!"))
            // Well under the 4 KB canonical-mode line limit.
            #expect(cmd.utf8.count < 3800, "\(shell) \(modern): \(cmd.utf8.count) bytes")
        }
    }

    @Test func ansiCQuotingRoundTripsThroughBash() throws {
        let sample = "a 'quoted' \\ back\\slash $HOME `x` \"dq\" ❯ ✘\nline2 $'\\001\\033[' %F{red}"
        let out = try run("/bin/bash", ["-c", "printf %s " + ShellIntegration.ansiCQuoted(sample)])
        #expect(out == sample)
        let zout = try run("/bin/zsh", ["-f", "-c", "printf %s " + ShellIntegration.ansiCQuoted(sample)])
        #expect(zout == sample)
    }

    @Test func scriptsParse() throws {
        for modern in [true, false] {
            _ = try run("/bin/bash", ["-n", "-c", ShellIntegration.script(for: .bash, modernPrompt: modern)])
            _ = try run("/bin/zsh", ["-f", "-n", "-c", ShellIntegration.script(for: .zsh, modernPrompt: modern)])
        }
    }

    @Test func supportedShells() {
        #expect(ShellIntegration.supportedShell("/bin/bash") == .bash)
        #expect(ShellIntegration.supportedShell("/usr/bin/zsh\n") == .zsh)
        #expect(ShellIntegration.supportedShell("-bash") == .bash)
        #expect(ShellIntegration.supportedShell("/usr/bin/fish") == nil)
        #expect(ShellIntegration.supportedShell("/bin/sh") == nil)
        #expect(ShellIntegration.supportedShell("") == nil)
        // A forced command (AWS refusing root) answers with a message, not a path.
        #expect(ShellIntegration.supportedShell("Please login as the user \"ec2-user\" rather than the user \"root\".\n\n") == nil)
    }

    private func bytes(_ s: String) -> ArraySlice<UInt8> { Array(s.utf8)[...] }
    private let marker = String(decoding: ShellIntegration.readyMarker, as: UTF8.self)
    private let clearLine = "\r\u{1b}[2K"

    @Test func filterHidesEchoAndKeepsNewPrompt() {
        var f = InstallerOutputFilter()
        #expect(f.process(bytes("passthrough")) == (Array("passthrough".utf8), false))
        f.begin()
        #expect(f.isActive)
        let r1 = f.process(bytes(" __bssh_i=1; eval $'...long...'; printf '\\033]7777;bssh-ready\\007'\r\n"))
        #expect(r1.show.isEmpty && !r1.finished)
        let r2 = f.process(bytes(marker + "\u{1b}]133;D;0\u{07}user@host ~\r\n❯ "))
        #expect(r2.finished)
        #expect(String(decoding: r2.show, as: UTF8.self) == clearLine + "\u{1b}]133;D;0\u{07}user@host ~\r\n❯ ")
        #expect(!f.isActive)
    }

    @Test func filterKeepsLateBannerAndHandlesSplitMarker() {
        var f = InstallerOutputFilter()
        f.begin()
        _ = f.process(bytes("Last login: today\r\n[u@h ~]$  __bssh_i=1; eval $'x'"))
        let half = marker.utf8.count / 2
        let m = Array(marker.utf8)
        let r1 = f.process(Array("\r\n".utf8)[...] + m[..<half])
        #expect(!r1.finished)
        let r2 = f.process(m[half...] + Array("NEW".utf8)[...])
        #expect(r2.finished)
        #expect(String(decoding: r2.show, as: UTF8.self) == "Last login: today\r\n[u@h ~]$ " + clearLine + "NEW")
    }

    @Test func filterAbandonReturnsEverything() {
        var f = InstallerOutputFilter()
        f.begin()
        _ = f.process(bytes("abc"))
        _ = f.process(bytes("def"))
        #expect(f.abandon() == Array("abcdef".utf8))
        #expect(!f.isActive)
    }

    @Test func workingDirectoryReports() {
        #expect(WorkingDirectoryReport.path(from: "file://ip-10-0-0-1/home/ec2-user/my app") == "/home/ec2-user/my app")
        #expect(WorkingDirectoryReport.path(from: "file://host/srv/a%20b") == "/srv/a b")
        #expect(WorkingDirectoryReport.path(from: "file:///tmp") == "/tmp")
        #expect(WorkingDirectoryReport.path(from: "file://host/data/100%done") == "/data/100%done")
        #expect(WorkingDirectoryReport.path(from: "/var/log") == "/var/log")
        #expect(WorkingDirectoryReport.path(from: "file://host") == nil)
        #expect(WorkingDirectoryReport.path(from: "garbage") == nil)
    }

    @Test func durations() {
        #expect(Fmt.duration(0.12) == "120ms")
        #expect(Fmt.duration(4.21) == "4.2s")
        #expect(Fmt.duration(42) == "42s")
        #expect(Fmt.duration(185) == "3m 05s")
        #expect(Fmt.duration(3720) == "1h 02m")
    }
}

/// Runs the real installer in interactive bash and zsh on a PTY.
@Suite(.serialized) struct ShellIntegrationPTYTests {
    final class Capture { var text = "" }

    private func waitFor(_ timeout: Duration = .seconds(8), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return condition()
    }

    /// A git repo whose branch name would run a command if the prompt evaluated it.
    private func hostileRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("si-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try run("/usr/bin/git", ["-c", "init.defaultBranch=$(id>pwned)", "init", "-q", dir.path],
                    env: ["HOME": dir.path, "PATH": "/usr/bin:/bin"])
        return dir
    }

    private func start(_ executable: String, args: [String], in dir: URL) -> (LocalShell, Capture) {
        let capture = Capture()
        let shell = LocalShell()
        shell.onOutput = { capture.text += String(decoding: $0, as: UTF8.self) }
        let env = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(dir.path)", "TERM=xterm-256color",
                   "LANG=en_US.UTF-8", "HISTFILE=/dev/null", "USER=tester", "PS1=$ "]
        let launch = LocalShellLaunch(executable: executable, execName: (executable as NSString).lastPathComponent,
                                      args: args, environment: env, directory: dir.path)
        shell.start(launch, cols: 160, rows: 40)
        return (shell, capture)
    }

    private func afterMarker(_ text: String) -> String? {
        let marker = String(decoding: ShellIntegration.readyMarker, as: UTF8.self)
        guard let r = text.range(of: marker) else { return nil }
        return String(text[r.upperBound...])
    }

    @Test(arguments: [("/bin/bash", ["--noprofile", "--norc", "-i"], ShellIntegration.Shell.bash),
                      ("/bin/zsh", ["-f", "-i"], ShellIntegration.Shell.zsh)])
    func installsPromptAndReportsStatus(executable: String, args: [String], kind: ShellIntegration.Shell) async throws {
        let repo = try hostileRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let (shell, capture) = start(executable, args: args, in: repo)
        defer { shell.finish() }
        #expect(shell.isRunning)
        #expect(await waitFor { capture.text.contains("$ ") })

        shell.send(Array(ShellIntegration.installCommand(for: kind, modernPrompt: true).utf8))
        #expect(await waitFor { afterMarker(capture.text)?.contains("❯") == true }, "\(capture.text)")
        let prompt = afterMarker(capture.text) ?? ""
        // The branch is shown literally and never executed.
        #expect(prompt.contains("$(id>pwned)"))
        #expect(prompt.contains("\(kind == .bash ? "tester" : NSUserName())@"))
        #expect(prompt.contains("133;D;0"))
        #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent("pwned").path))

        let mark = capture.text.count
        shell.send(Array("false\r".utf8))
        #expect(await waitFor { capture.text.dropFirst(mark).contains("133;D;1") })
        #expect(await waitFor { capture.text.dropFirst(mark).contains("✘ 1") })
        #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent("pwned").path))

        if kind == .bash {
            // The installer line is removed from history.
            let mark2 = capture.text.count
            shell.send(Array("echo \"hist=$(history | grep -c '__bssh[_]i=1')\"\r".utf8))
            #expect(await waitFor { capture.text.dropFirst(mark2).contains("hist=0") }, "\(capture.text.dropFirst(mark2))")
        }
    }

    @Test func integrationOnlyKeepsThePrompt() async throws {
        let repo = try hostileRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let (shell, capture) = start("/bin/bash", args: ["--noprofile", "--norc", "-i"], in: repo)
        defer { shell.finish() }
        #expect(await waitFor { capture.text.contains("$ ") })
        shell.send(Array(ShellIntegration.installCommand(for: .bash, modernPrompt: false).utf8))
        #expect(await waitFor { afterMarker(capture.text)?.contains("$ ") == true })
        let mark = capture.text.count
        shell.send(Array("cd /tmp; false\r".utf8))
        #expect(await waitFor { capture.text.dropFirst(mark).contains("133;D;1") })
        #expect(capture.text.dropFirst(mark).contains("\u{1b}]7;file://"))
        #expect(!capture.text.dropFirst(mark).contains("❯"))
    }
}

@discardableResult
func run(_ exe: String, _ args: [String], env: [String: String]? = nil) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    if let env { p.environment = env }
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else {
        throw NSError(domain: "run", code: Int(p.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "\(exe) failed: \(String(decoding: errData, as: UTF8.self))"])
    }
    return String(decoding: data, as: UTF8.self)
}
