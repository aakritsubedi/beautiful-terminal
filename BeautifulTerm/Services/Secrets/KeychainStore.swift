import Foundation
import Security

/// Thin wrapper over the macOS Keychain (generic passwords).
/// Accounts are namespaced strings, e.g. `host.<uuid>.password`.
enum KeychainStore {
    static let service = "com.beautifulssh.secrets"

    enum Account {
        static func password(host: UUID) -> String { "host.\(host.uuidString).password" }
        static func passphrase(host: UUID) -> String { "host.\(host.uuidString).passphrase" }
        static func snippetSecret(snippet: UUID, host: UUID?, variable: String) -> String {
            "snippet.\(snippet.uuidString).\(host?.uuidString ?? "global").\(variable)"
        }
    }

    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return true }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) { set(nil, for: account) }

    /// Removes every secret belonging to a host.
    static func deleteAll(host: UUID) {
        delete(Account.password(host: host))
        delete(Account.passphrase(host: host))
    }
}
