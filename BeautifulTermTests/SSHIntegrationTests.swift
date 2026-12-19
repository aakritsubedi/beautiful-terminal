import Foundation
import Testing
import NIOCore
import Citadel
import NIOSSH
import Crypto
@testable import BeautifulTerm

/// End-to-end tests against a real SSH server. Opt-in: set
///   TEST_RUNNER_BSSH_IT_HOST="user:password@host:port"
/// and optionally TEST_RUNNER_BSSH_IT_KEY=/path/to/ed25519 (unencrypted) and
/// TEST_RUNNER_BSSH_IT_ENC_KEY=/path/to/key:passphrase when running `xcodebuild test`.
/// A disposable server: see README ("Integration tests").
/// Connection details for the integration server, read from the environment.
enum IntegrationEnv {
    struct Target {
        var user: String, password: String, host: String, port: Int
    }

    static let target: Target? = {
        guard let raw = ProcessInfo.processInfo.environment["BSSH_IT_HOST"],
              let at = raw.lastIndex(of: "@") else { return nil }
        let creds = raw[..<at].split(separator: ":", maxSplits: 1)
        let hostPort = raw[raw.index(after: at)...].split(separator: ":")
        guard creds.count == 2, let host = hostPort.first else { return nil }
        return Target(user: String(creds[0]), password: String(creds[1]), host: String(host),
                      port: hostPort.count > 1 ? Int(hostPort[1]) ?? 22 : 22)
    }()
}

@Suite("SSH integration", .enabled(if: IntegrationEnv.target != nil), .serialized)
struct SSHIntegrationTests {
    static var target: IntegrationEnv.Target? { IntegrationEnv.target }

    static func snapshot(auth: AuthMethod = .password, keyPath: String? = nil) -> HostSnapshot {
        let t = target!
        return HostSnapshot(id: UUID(), name: "it", hostname: t.host, port: t.port, username: t.user,
                            authMethod: auth, keyPath: keyPath, colorName: "blue")
    }

    static func tempStore() -> HostKeyStore {
        HostKeyStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("kh-\(UUID().uuidString).json"))
    }

    final class PromptLog: @unchecked Sendable {
        var prompts: [HostKeyPrompt] = []
    }

    static func connect(store: HostKeyStore = tempStore(), log: PromptLog = PromptLog()) async throws -> SSHConnection {
        try await SSHConnection.connect(host: snapshot(), password: target!.password, passphrase: nil, hostKeyStore: store) { p in
            log.prompts.append(p)
            return true
        }
    }

    @Test func hostKeyTrustOnFirstUse() async throws {
        let store = Self.tempStore()
        let log = PromptLog()
        let c1 = try await Self.connect(store: store, log: log)
        await c1.close()
        #expect(log.prompts.count == 1)
        #expect(log.prompts[0].fingerprint.hasPrefix("SHA256:"))
        #expect(log.prompts[0].previousFingerprint == nil)
        // Second connection: key is trusted, no prompt.
        let c2 = try await Self.connect(store: store, log: log)
        await c2.close()
        #expect(log.prompts.count == 1)
    }

    @Test func rejectedHostKeyFailsConnection() async {
        await #expect(throws: (any Error).self) {
            _ = try await SSHConnection.connect(host: Self.snapshot(), password: Self.target!.password, passphrase: nil,
                                                hostKeyStore: Self.tempStore()) { _ in false }
        }
    }

    @Test func wrongPasswordFails() async {
        await #expect(throws: (any Error).self) {
            _ = try await SSHConnection.connect(host: Self.snapshot(), password: "definitely-wrong", passphrase: nil,
                                                hostKeyStore: Self.tempStore()) { _ in true }
        }
    }

    @Test func execCollectsOutputAndExitCode() async throws {
        let c = try await Self.connect()
        defer { Task { await c.close() } }
        let ok = try await c.execute("echo hello; echo oops >&2")
        #expect(ok.stdout == "hello\n")
        #expect(ok.stderr == "oops\n")
        #expect(ok.exitCode == 0)
        let fail = try await c.execute("echo partial; exit 3")
        #expect(fail.exitCode == 3)
        #expect(fail.stdout == "partial\n")
        // Quoting survives the sh -c wrapper.
        let quoted = try await c.execute("printf '%s|' \"a b\" 'c'\"'\"'d'")
        #expect(quoted.stdout == "a b|c'd|")
    }

    @Test func statsScriptParses() async throws {
        let c = try await Self.connect()
        defer { Task { await c.close() } }
        let out = try await c.execute(StatsScript.main)
        let s = StatsParser.parse(out.stdout)
        #expect(s.isLinux)
        #expect(!s.hostname.isEmpty)
        #expect(s.memory.totalKB > 0)
        #expect(s.cpuTotal != nil)
        #expect(!s.processes.isEmpty)
        #expect(s.uptimeSeconds > 0)
    }

    @Test func sudoWithPassword() async throws {
        let c = try await Self.connect()
        defer { Task { await c.close() } }
        let r = try await c.executeSudo("id -u", password: Self.target!.password)
        #expect(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
    }

    @Test func remoteCompletions() async throws {
        let c = try await Self.connect()
        defer { Task { await c.close() } }
        let engine = CompletionEngine(remote: c)
        let s = await engine.suggestions(lineBeforeCursor: "cd /et", cwd: nil, history: [], snippets: [])
        #expect(s.first?.insertText == "/etc/")
        let home = await engine.suggestions(lineBeforeCursor: "cat projects/demo-app/R", cwd: "~", history: [], snippets: [])
        #expect(home.contains { $0.insertText == "projects/demo-app/README.md" })
    }

    @Test func interactiveShell() async throws {
        let c = try await Self.connect()
        defer { Task { await c.close() } }
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var output = ""
            var handle: ShellHandle?
            func append(_ s: String) { lock.lock(); output += s; lock.unlock() }
            var text: String { lock.lock(); defer { lock.unlock() }; return output }
        }
        let box = Box()
        let shell = Task {
            try await c.runShell(cols: 100, rows: 30, onReady: { box.handle = $0 }, onOutput: { buf in
                box.append(String(buffer: buf))
            })
        }
        func waitFor(_ needle: String, timeout: Double = 10) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if box.text.contains(needle) { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        while box.handle == nil { try await Task.sleep(for: .milliseconds(20)) }
        box.handle?.resize(cols: 120, rows: 40)
        box.handle?.send("echo marker-$((20+22)); stty size\r")
        #expect(await waitFor("marker-42"))
        #expect(await waitFor("40 120"))
        box.handle?.send("exit\r")
        try await shell.value // returns when the remote shell exits
    }

    /// The installer over a real SSH login shell: the echo is hidden, the modern
    /// prompt appears, exit codes and run time are reported, history stays clean.
    @Test func shellIntegrationOverSSH() async throws {
        let c = try await Self.connect()
        defer { Task { await c.close() } }
        let kind = try #require(ShellIntegration.supportedShell(await c.run("printf %s \"$SHELL\"") ?? ""))
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var bytes: [UInt8] = []
            var handle: ShellHandle?
            var lastOutput = Date()
            func append(_ b: [UInt8]) { lock.lock(); bytes += b; lastOutput = Date(); lock.unlock() }
            var snapshot: [UInt8] { lock.lock(); defer { lock.unlock() }; return bytes }
            var quietFor: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastOutput) }
        }
        let box = Box()
        let shell = Task {
            try await c.runShell(cols: 160, rows: 40, onReady: { box.handle = $0 }, onOutput: { buf in
                box.append(Array(buf.readableBytesView))
            })
        }
        func waitFor(from start: Int, timeout: Double = 10, _ needle: String) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if String(decoding: box.snapshot.dropFirst(start), as: UTF8.self).contains(needle) { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        while box.handle == nil { try await Task.sleep(for: .milliseconds(20)) }
        while box.snapshot.isEmpty || box.quietFor < 0.4 { try await Task.sleep(for: .milliseconds(50)) }

        let start = box.snapshot.count
        box.handle?.send(Array(ShellIntegration.installCommand(for: kind, modernPrompt: true).utf8))
        #expect(await waitFor(from: start, "bssh-ready"))
        #expect(await waitFor(from: start, "❯"))
        try await Task.sleep(for: .milliseconds(300))

        // What the user sees: everything after the send, through the filter.
        var filter = InstallerOutputFilter()
        filter.begin()
        let (shown, finished) = filter.process(box.snapshot[start...])
        #expect(finished)
        let visible = String(decoding: shown, as: UTF8.self)
        #expect(!visible.contains("__bssh"), "\(visible)")
        #expect(!visible.contains("eval"))
        #expect(visible.contains("\(Self.target!.user)@"))
        #expect(visible.contains("❯"))

        var mark = box.snapshot.count
        box.handle?.send("false\r")
        #expect(await waitFor(from: mark, "133;D;1"))
        #expect(await waitFor(from: mark, "✘ 1"))

        mark = box.snapshot.count
        box.handle?.send("sleep 2\r")
        #expect(await waitFor(from: mark, "took"))
        #expect(await waitFor(from: mark, "133;D;0"))

        mark = box.snapshot.count
        box.handle?.send("cd /tmp\r")
        #expect(await waitFor(from: mark, "\u{1b}]7;file://"))
        #expect(await waitFor(from: mark, "/tmp\u{07}"))

        mark = box.snapshot.count
        box.handle?.send("echo \"hist=$(history | grep -c '__bssh[_]i=1')\"\r")
        #expect(await waitFor(from: mark, "hist=0"), "\(String(decoding: box.snapshot.dropFirst(mark), as: UTF8.self))")

        box.handle?.send("exit\r")
        try await shell.value
    }

    @Test func keyAuthentication() async throws {
        guard let key = ProcessInfo.processInfo.environment["BSSH_IT_KEY"] else { return }
        let c = try await SSHConnection.connect(host: Self.snapshot(auth: .key, keyPath: key), password: nil, passphrase: nil,
                                                hostKeyStore: Self.tempStore()) { _ in true }
        let r = try await c.execute("whoami")
        #expect(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == Self.target!.user)
        await c.close()
    }

    @Test func encryptedKeyNeedsPassphrase() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BSSH_IT_ENC_KEY"],
              let colon = spec.lastIndex(of: ":") else { return }
        let path = String(spec[..<colon]), pass = String(spec[spec.index(after: colon)...])
        let host = Self.snapshot(auth: .key, keyPath: path)
        await #expect(throws: SSHConnectionError.self) {
            _ = try await SSHConnection.connect(host: host, password: nil, passphrase: nil, hostKeyStore: Self.tempStore()) { _ in true }
        }
        await #expect(throws: SSHConnectionError.self) {
            _ = try await SSHConnection.connect(host: host, password: nil, passphrase: "wrong", hostKeyStore: Self.tempStore()) { _ in true }
        }
        let c = try await SSHConnection.connect(host: host, password: nil, passphrase: pass, hostKeyStore: Self.tempStore()) { _ in true }
        let r = try await c.execute("echo ok")
        #expect(r.stdout == "ok\n")
        await c.close()
    }

    /// TEST_RUNNER_BSSH_IT_RSA_KEYS="path[:passphrase];path[:passphrase]"
    @Test func rsaKeysInEveryFormat() async throws {
        guard let spec = ProcessInfo.processInfo.environment["BSSH_IT_RSA_KEYS"] else { return }
        for entry in spec.split(separator: ";") {
            let parts = entry.split(separator: ":", maxSplits: 1).map(String.init)
            let path = parts[0], pass = parts.count > 1 ? parts[1] : nil
            let name = (path as NSString).lastPathComponent
            let host = Self.snapshot(auth: .key, keyPath: path)

            // Local sanity: parse, sign, verify with our own public key.
            let text = try String(contentsOfFile: path, encoding: .utf8)
            #expect(RSAKeyLoader.isRSA(text), "\(name) not detected as RSA")
            let parsed = try RSAKeyLoader.load(text, passphrase: pass)
            let priv = RSASHA2PrivateKey<RSASHA512>(parsed)
            let sig = try priv.signature(for: Data("hello".utf8))
            #expect(priv.publicKey.isValidSignature(sig, for: Data("hello".utf8)), "\(name) signature invalid")

            if pass != nil {
                await #expect(throws: SSHConnectionError.self, "\(name) without passphrase") {
                    _ = try await SSHConnection.connect(host: host, password: nil, passphrase: nil, hostKeyStore: Self.tempStore()) { _ in true }
                }
                await #expect(throws: SSHConnectionError.self, "\(name) wrong passphrase") {
                    _ = try await SSHConnection.connect(host: host, password: nil, passphrase: "nope", hostKeyStore: Self.tempStore()) { _ in true }
                }
            }
            do {
                let c = try await SSHConnection.connect(host: host, password: nil, passphrase: pass, hostKeyStore: Self.tempStore()) { _ in true }
                let r = try await c.execute("whoami")
                #expect(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == Self.target!.user, "\(name)")
                await c.close()
            } catch {
                Issue.record("\(name): \(error)")
            }
        }
    }
}


@Suite("Host drawer connection test")
struct HostConnectionTests {
    private struct Login: NIOSSHServerUserAuthenticationDelegate {
        let password: String
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .password }

        func requestReceived(request: NIOSSHUserAuthenticationRequest,
                             responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            if case .password(let submitted) = request.request,
               request.username == "tester", submitted.password == password {
                responsePromise.succeed(.success)
            } else {
                responsePromise.succeed(.failure)
            }
        }
    }

    @Test func temporaryTrustAndLogin() async throws {
        let key = NIOSSHPrivateKey(ed25519Key: .init())
        let password = UUID().uuidString
        let port = Int.random(in: 49152...65535)
        let host = HostSnapshot(id: UUID(), name: "Test", hostname: "127.0.0.1", port: port,
                                username: "tester", authMethod: .password, colorName: "blue")
        let store = SSHIntegrationTests.tempStore()
        let server = try await SSHServer.host(host: host.hostname, port: port, hostKeys: [key],
                                              authenticationDelegate: Login(password: password))
        do {
            let review = try await HostConnectionTest.run(host: host, password: password, passphrase: nil, store: store)
            let prompt = try #require(review)
            let publicKey = String(openSSHPublicKey: key.publicKey)
            #expect(prompt.fingerprint == HostKeyStore.fingerprint(of: publicKey))
            let accepted = try await HostConnectionTest.run(host: host, password: password, passphrase: nil,
                                                            store: store, approval: prompt)
            #expect(accepted == nil)
            #expect(store.verdict(host: host.hostname, port: port, key: publicKey) == .unknown)
            await #expect(throws: (any Error).self) {
                _ = try await HostConnectionTest.run(host: host, password: "wrong", passphrase: nil,
                                                      store: store, approval: prompt)
            }
        } catch {
            try? await server.close()
            throw error
        }
        try await server.close()
    }
}
