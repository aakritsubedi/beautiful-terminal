import Foundation
import Citadel
import Crypto
import NIOCore
import NIOSSH

enum SSHConnectionError: LocalizedError {
    case keyFileMissing(String)
    case keyUnreadable(String)
    case unsupportedKey(String)
    case passphraseRequired
    case wrongPassphrase
    case passwordRequired
    case hostKeyRejected
    case notConnected

    var errorDescription: String? {
        switch self {
        case .keyFileMissing(let p): "Private key not found at \(p)."
        case .keyUnreadable(let p): "Couldn't read the private key at \(p)."
        case .unsupportedKey(let t): "\(t) key isn't supported. Supported: RSA, ed25519 and ECDSA keys, or a password."
        case .passphraseRequired: "This private key is encrypted. Enter its passphrase."
        case .wrongPassphrase: "Couldn't decrypt the private key. Check the passphrase."
        case .passwordRequired: "No password saved for this host."
        case .hostKeyRejected: "The server's host key was not trusted."
        case .notConnected: "Not connected."
        }
    }
}

/// Information shown to the user when a host key needs approval.
struct HostKeyPrompt: Identifiable, Sendable {
    var id = UUID()
    var host: String
    var port: Int
    var keyType: String
    var fingerprint: String
    /// Set when the server presents a different key than the one we trusted before.
    var previousFingerprint: String?
}

struct ExecResult: Sendable {
    var stdout: String
    var stderr: String
    var exitCode: Int
    var succeeded: Bool { exitCode == 0 }
}

/// Validates host keys against `HostKeyStore`, asking the user on first use or mismatch.
final class InteractiveHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let host: String
    let port: Int
    let store: HostKeyStore
    let rememberApproval: Bool
    let decide: @Sendable (HostKeyPrompt) async -> Bool

    init(host: String, port: Int, store: HostKeyStore = .shared,
         rememberApproval: Bool = true, decide: @escaping @Sendable (HostKeyPrompt) async -> Bool) {
        self.host = host
        self.port = port
        self.store = store
        self.rememberApproval = rememberApproval
        self.decide = decide
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let key = String(openSSHPublicKey: hostKey)
        let verdict = store.verdict(host: host, port: port, key: key)
        if verdict == .trusted {
            validationCompletePromise.succeed(())
            return
        }
        var previous: String?
        if case .mismatch(let old) = verdict { previous = HostKeyStore.fingerprint(of: old) }
        let prompt = HostKeyPrompt(host: host, port: port, keyType: HostKeyStore.keyType(of: key),
                                   fingerprint: HostKeyStore.fingerprint(of: key), previousFingerprint: previous)
        let store = self.store, host = self.host, port = self.port, decide = self.decide
        Task { [rememberApproval] in
            if await decide(prompt) {
                if rememberApproval { store.trust(host: host, port: port, key: key) }
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(SSHConnectionError.hostKeyRejected)
            }
        }
    }
}

/// One authenticated SSH connection. The interactive shell and every background
/// command (stats, completions, service actions) are separate channels on it.
final class SSHConnection: @unchecked Sendable, RemoteCompletionSource {
    let host: HostSnapshot
    let client: SSHClient

    private init(host: HostSnapshot, client: SSHClient) {
        self.host = host
        self.client = client
    }

    var isConnected: Bool { client.isConnected }

    static func connect(
        host: HostSnapshot,
        password: String?,
        passphrase: String?,
        hostKeyStore: HostKeyStore = .shared,
        rememberApproval: Bool = true,
        decideHostKey: @escaping @Sendable (HostKeyPrompt) async -> Bool
    ) async throws -> SSHConnection {
        let auth = try authenticationMethod(for: host, password: password, passphrase: passphrase)
        let validator = InteractiveHostKeyValidator(host: host.hostname, port: host.port, store: hostKeyStore,
                                                    rememberApproval: rememberApproval, decide: decideHostKey)
        let client = try await SSHClient.connect(
            host: host.hostname,
            port: host.port,
            authenticationMethod: auth,
            hostKeyValidator: .custom(validator),
            reconnect: .never,
            algorithms: .all,
            connectTimeout: .seconds(Int64(UserDefaults.standard.object(forKey:"sshTimeout") as? Int ?? 15))
        )
        return SSHConnection(host: host, client: client)
    }

    static func authenticationMethod(for host: HostSnapshot, password: String?, passphrase: String?) throws -> SSHAuthenticationMethod {
        switch host.authMethod {
        case .openSSH: throw SSHConnectionError.notConnected
        case .password:
            guard let password, !password.isEmpty else { throw SSHConnectionError.passwordRequired }
            return .passwordBased(username: host.username, password: password)
        case .key:
            let path = SSHConfigImporter.expandTilde(host.keyPath ?? "~/.ssh/id_ed25519")
            guard FileManager.default.fileExists(atPath: path) else { throw SSHConnectionError.keyFileMissing(path) }
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw SSHConnectionError.keyUnreadable(path) }
            return try keyAuth(text: text, username: host.username, passphrase: passphrase)
        }
    }

    static func keyAuth(text: String, username: String, passphrase: String?) throws -> SSHAuthenticationMethod {
        let decryptionKey = passphrase.flatMap { $0.isEmpty ? nil : $0.data(using: .utf8) }
        // RSA in any format (PEM PKCS#1, PKCS#8, OpenSSH), signed with rsa-sha2-512/256.
        if RSAKeyLoader.isRSA(text) {
            do {
                let key = try RSAKeyLoader.load(text, passphrase: passphrase)
                return .custom(RSAUserAuthDelegate(username: username, key: key))
            } catch let failure as RSAKeyLoader.Failure {
                switch failure {
                case .passphraseRequired: throw SSHConnectionError.passphraseRequired
                case .wrongPassphrase: throw SSHConnectionError.wrongPassphrase
                case .unsupported(let why): throw SSHConnectionError.unsupportedKey(why + ": this RSA")
                }
            }
        }
        // PEM-encoded ECDSA keys (BEGIN EC PRIVATE KEY / BEGIN PRIVATE KEY).
        if text.contains("BEGIN EC PRIVATE KEY") || text.contains("BEGIN PRIVATE KEY") {
            if let k = try? P256.Signing.PrivateKey(pemRepresentation: text) { return .p256(username: username, privateKey: k) }
            if let k = try? P384.Signing.PrivateKey(pemRepresentation: text) { return .p384(username: username, privateKey: k) }
            if let k = try? P521.Signing.PrivateKey(pemRepresentation: text) { return .p521(username: username, privateKey: k) }
            throw SSHConnectionError.unsupportedKey("This PEM")
        }
        let type: SSHKeyType
        do {
            type = try SSHKeyDetection.detectPrivateKeyType(from: text)
        } catch let e as SSHKeyDetectionError where e == .passphraseRequired || e == .encryptedPrivateKey {
            throw SSHConnectionError.passphraseRequired
        }
        do {
            switch type {
            case .ed25519:
                return .ed25519(username: username, privateKey: try Curve25519.Signing.PrivateKey(sshEd25519: text, decryptionKey: decryptionKey))
            default:
                throw SSHConnectionError.unsupportedKey(type.description)
            }
        } catch let e as SSHConnectionError {
            throw e
        } catch {
            // Citadel's key errors are internal types; match them by name.
            let text = String(describing: error)
            let isKeyCryptoError = ["DecryptionKey", "cryptoError", "invalidCheck", "encrypt", "passphrase"].contains { text.localizedCaseInsensitiveContains($0) }
            if isKeyCryptoError {
                throw decryptionKey == nil ? SSHConnectionError.passphraseRequired : SSHConnectionError.wrongPassphrase
            }
            throw error
        }
    }

    func close() async {
        try? await client.close()
    }

    func onDisconnect(_ handler: @escaping @Sendable () -> Void) {
        client.onDisconnect(perform: handler)
    }

    // MARK: - Exec

    /// Wraps a POSIX script so it runs the same regardless of the user's login shell (fish, nushell…).
    static func wrap(_ script: String) -> String {
        "sh -c " + SnippetRenderer.shellQuote(script)
    }

    /// Runs a command, collecting stdout/stderr and the exit status.
    func execute(_ command: String, timeout: Duration = .seconds(20), maxBytes: Int = 4 << 20) async throws -> ExecResult {
        try await withThrowingTaskGroup(of: ExecResult.self) { group in
            group.addTask { [client] in
                var out = ByteBuffer(), err = ByteBuffer()
                var code = 0
                do {
                    let stream = try await client.executeCommandStream(Self.wrap(command))
                    for try await chunk in stream {
                        switch chunk {
                        case .stdout(let b): if out.readableBytes < maxBytes { out.writeImmutableBuffer(b) }
                        case .stderr(let b): if err.readableBytes < maxBytes { err.writeImmutableBuffer(b) }
                        }
                    }
                } catch let failed as SSHClient.CommandFailed {
                    code = failed.exitCode
                }
                return ExecResult(stdout: String(buffer: out), stderr: String(buffer: err), exitCode: code)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw CancellationError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    /// `RemoteCompletionSource`: stdout of a command, or nil on any failure.
    func run(_ command: String) async -> String? {
        guard let result = try? await execute(command, timeout: .seconds(6), maxBytes: 512 << 10) else { return nil }
        return result.stdout
    }

    /// Runs a command with sudo. Tries passwordless sudo first, then the supplied password.
    func executeSudo(_ command: String, password: String?) async throws -> ExecResult {
        let first = try await execute("sudo -n \(command)")
        if first.succeeded || !first.stderr.contains("password") { return first }
        guard let password, !password.isEmpty else { return first }
        let script = "printf '%s\\n' \(SnippetRenderer.shellQuote(password)) | sudo -S -p '' \(command)"
        return try await execute(script)
    }

    // MARK: - Interactive shell

    /// Opens a PTY shell. `onOutput` receives terminal bytes; returns when the shell exits.
    /// The returned `ShellHandle` (delivered via `onReady`) writes input and resizes.
    @available(macOS 15.0, *)
    func runShell(
        cols: Int,
        rows: Int,
        onReady: @escaping @Sendable (ShellHandle) -> Void,
        onOutput: @escaping @Sendable (ByteBuffer) -> Void
    ) async throws {
        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: max(cols, 20),
            terminalRowHeight: max(rows, 5),
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: .init([.ECHO: 1])
        )
        do {
            try await client.withPTY(request) { inbound, outbound in
                let handle = ShellHandle(writer: outbound)
                onReady(handle)
                defer { handle.finish() }
                for try await chunk in inbound {
                    switch chunk {
                    case .stdout(let b), .stderr(let b): onOutput(b)
                    }
                }
            }
        } catch ChannelError.alreadyClosed {
            // The remote shell exited and closed the channel first: a normal end of session.
        }
    }
}

/// Serialises writes to the PTY so keystrokes can never be reordered.
final class ShellHandle: @unchecked Sendable {
    private enum Input { case bytes([UInt8]), resize(Int, Int) }

    private let continuation: AsyncStream<Input>.Continuation
    private let pump: Task<Void, Never>

    init(writer: TTYStdinWriter) {
        let (stream, continuation) = AsyncStream<Input>.makeStream()
        self.continuation = continuation
        self.pump = Task {
            for await item in stream {
                switch item {
                case .bytes(let bytes):
                    try? await writer.write(ByteBuffer(bytes: bytes))
                case .resize(let cols, let rows):
                    try? await writer.changeSize(cols: cols, rows: rows, pixelWidth: 0, pixelHeight: 0)
                }
            }
        }
    }

    func send(_ bytes: [UInt8]) { continuation.yield(.bytes(bytes)) }
    func send(_ text: String) { send(Array(text.utf8)) }
    func resize(cols: Int, rows: Int) { continuation.yield(.resize(max(cols, 1), max(rows, 1))) }

    func finish() {
        continuation.finish()
    }
}


/// Authenticate and disconnect without opening a shell. End an untrusted handshake
/// before asking for approval so the user can verify the key without a login timeout.
actor HostConnectionTest {
    private var pendingKey: HostKeyPrompt?

    static func run(host: HostSnapshot, password: String?, passphrase: String?,
             store: HostKeyStore = .shared, approval: HostKeyPrompt? = nil) async throws -> HostKeyPrompt? {
        let review = HostConnectionTest()
        try Task.checkCancellation()
        do {
            let connection = try await SSHConnection.connect(
                host: host, password: password, passphrase: passphrase,
                hostKeyStore: store, rememberApproval: false
            ) { prompt in
                if let approval, approval.host == prompt.host, approval.port == prompt.port,
                   approval.fingerprint == prompt.fingerprint, approval.keyType == prompt.keyType {
                    return true
                }
                await review.record(prompt)
                return false
            }
            await connection.close()
            return nil
        } catch {
            if let pendingKey = await review.pendingKey { return pendingKey }
            throw error
        }
    }

    private func record(_ prompt: HostKeyPrompt) {
        pendingKey = prompt
    }
}
