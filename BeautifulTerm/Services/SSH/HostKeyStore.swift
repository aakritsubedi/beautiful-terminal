import Foundation
import CryptoKit

/// The app's own known_hosts: `[host:port] → "ssh-ed25519 AAAA…"`, stored as JSON in
/// Application Support. Trust-on-first-use; a changed key is surfaced loudly.
final class HostKeyStore: @unchecked Sendable {
    static let shared = HostKeyStore()

    enum Verdict: Equatable {
        case trusted
        case unknown
        case mismatch(previous: String)
    }

    let url: URL
    private let lock = NSLock()
    private var keys: [String: String]

    init(url: URL? = nil) {
        // Keep the original location so previously trusted host keys remain available.
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BeautifulSSH", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.url = url ?? dir.appendingPathComponent("known_hosts.json")
        if let data = try? Data(contentsOf: self.url),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            keys = decoded
        } else {
            keys = [:]
        }
    }

    static func identity(host: String, port: Int) -> String { port == 22 ? host : "[\(host)]:\(port)" }

    func verdict(host: String, port: Int, key: String) -> Verdict {
        lock.lock(); defer { lock.unlock() }
        guard let known = keys[Self.identity(host: host, port: port)] else { return .unknown }
        return known == key ? .trusted : .mismatch(previous: known)
    }

    func trust(host: String, port: Int, key: String) {
        lock.lock()
        keys[Self.identity(host: host, port: port)] = key
        let snapshot = keys
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    var fingerprints: [String: String] {
        lock.lock(); defer { lock.unlock() }
        return keys.mapValues(Self.fingerprint)
    }
    func forget(identity: String) {
        lock.lock(); defer { lock.unlock() }
        keys[identity] = nil
        if let data = try? JSONEncoder().encode(keys) { try? data.write(to: url, options: .atomic) }
    }

    func forget(host: String, port: Int) {
        lock.lock()
        keys[Self.identity(host: host, port: port)] = nil
        let snapshot = keys
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
    }

    /// OpenSSH-style `SHA256:…` fingerprint of an OpenSSH public key line.
    static func fingerprint(of openSSHKey: String) -> String {
        let parts = openSSHKey.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return openSSHKey }
        let digest = SHA256.hash(data: blob)
        let b64 = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:" + b64
    }

    static func keyType(of openSSHKey: String) -> String {
        String(openSSHKey.split(separator: " ").first ?? "")
    }
}
