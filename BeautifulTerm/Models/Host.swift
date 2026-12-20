import Foundation
import SwiftData
import SwiftUI

enum AuthMethod: String, Codable, CaseIterable, Identifiable {
    case password
    case key
    case openSSH

    var id: String { rawValue }
    var label: String {
        switch self {
        case .password: "Password"
        case .key: "Private key"
        case .openSSH: "System OpenSSH"
        }
    }
}

@Model
final class Host {
    @Attribute(.unique) var id: UUID
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var authMethodRaw: String
    var keyPath: String?
    var group: String?
    var tags: [String]
    var colorName: String
    var defaultDirectory: String?
    var startupCommand: String?
    var notes: String?
    var createdAt: Date
    var lastConnectedAt: Date?
    var isFavorite: Bool

    init(
        id: UUID = UUID(),
        name: String,
        hostname: String,
        port: Int = 22,
        username: String,
        authMethod: AuthMethod = .password,
        keyPath: String? = nil,
        group: String? = nil,
        tags: [String] = [],
        colorName: String = HostColor.blue.rawValue,
        defaultDirectory: String? = nil,
        startupCommand: String? = nil
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authMethodRaw = authMethod.rawValue
        self.keyPath = keyPath
        self.group = group
        self.tags = tags
        self.colorName = colorName
        self.defaultDirectory = defaultDirectory
        self.startupCommand = startupCommand
        self.createdAt = .now
        self.isFavorite = false
    }

    var authMethod: AuthMethod {
        get { AuthMethod(rawValue: authMethodRaw) ?? .password }
        set { authMethodRaw = newValue.rawValue }
    }

    var color: Color { (HostColor(rawValue: colorName) ?? .blue).color }

    var address: String { port == 22 ? "\(username)@\(hostname)" : "\(username)@\(hostname):\(port)" }

    func matchesSearch(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query)
            || address.localizedCaseInsensitiveContains(query)
            || (group ?? "").localizedCaseInsensitiveContains(query)
            || tags.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    var snapshot: HostSnapshot {
        HostSnapshot(id: id, name: name, hostname: hostname, port: port, username: username,
                     authMethod: authMethod, keyPath: keyPath, colorName: colorName,
                     defaultDirectory: defaultDirectory, startupCommand: startupCommand)
    }
}

/// An immutable, Sendable copy of a host used by connection code off the main actor.
struct HostSnapshot: Sendable, Hashable, Identifiable {
    var id: UUID
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var authMethod: AuthMethod
    var keyPath: String?
    var colorName: String
    var defaultDirectory: String?
    var startupCommand: String?

    var color: Color { (HostColor(rawValue: colorName) ?? .blue).color }
    var address: String { port == 22 ? "\(username)@\(hostname)" : "\(username)@\(hostname):\(port)" }
    var context: SnippetRenderer.HostContext {
        .init(name: name, hostname: hostname, user: username, port: port)
    }
}

enum HostColor: String, CaseIterable, Identifiable {
    case blue, indigo, purple, pink, red, orange, yellow, green, teal, gray
    var id: String { rawValue }
    var color: Color {
        switch self {
        case .blue: Color(red: 0.25, green: 0.56, blue: 1.0)
        case .indigo: Color(red: 0.42, green: 0.42, blue: 0.98)
        case .purple: Color(red: 0.69, green: 0.42, blue: 0.98)
        case .pink: Color(red: 0.98, green: 0.38, blue: 0.66)
        case .red: Color(red: 0.98, green: 0.36, blue: 0.36)
        case .orange: Color(red: 1.0, green: 0.6, blue: 0.25)
        case .yellow: Color(red: 0.98, green: 0.8, blue: 0.25)
        case .green: Color(red: 0.25, green: 0.82, blue: 0.5)
        case .teal: Color(red: 0.2, green: 0.78, blue: 0.82)
        case .gray: Color(red: 0.55, green: 0.58, blue: 0.64)
        }
    }
}

extension HostSnapshot {
    /// Fixed identity for local shell tabs, so their history and snippet memory persist.
    static let localID = UUID(uuidString: "10CA1000-0000-4000-8000-00000000BEEF")!

    static var local: HostSnapshot {
        HostSnapshot(id: localID, name: "This Mac", hostname: "localhost", port: 22, username: NSUserName(),
                     authMethod: .key, keyPath: nil, colorName: HostColor.indigo.rawValue,
                     defaultDirectory: nil, startupCommand: nil)
    }
}

extension Host {
    var isUnmodifiedSample: Bool {
        let color: HostColor
        switch name {
        case "Production API": color = .red
        case "Postgres primary": color = .purple
        case "Staging": color = .orange
        default: return false
        }
        return hostname == name.lowercased().replacingOccurrences(of: " ", with: "-") + ".example.com"
            && username == "deploy" && port == 22 && authMethodRaw == AuthMethod.key.rawValue
            && keyPath == "~/.ssh/id_ed25519" && colorName == color.rawValue
            && group == (name == "Staging" ? "Development" : "Production")
            && tags.isEmpty && !isFavorite && notes == nil && startupCommand == nil && defaultDirectory == nil
    }
}

/// Explicit groups survive even when empty. Older hosts store only the group name.
@Model
final class ServerGroup {
    @Attribute(.unique) var name: String
    init(_ name: String) { self.name = name }

    static func names(_ saved: [ServerGroup], hosts: [Host]) -> [String] {
        Set(saved.map(\.name) + hosts.compactMap(\.group)).filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func match(_ name: String, in names: [String]) -> String? {
        names.first { $0 == name } ?? names.first { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    static func sections(_ saved: [ServerGroup], hosts: [Host], search: String) -> [(String, [Host])] {
        let grouped = Dictionary(grouping: hosts) { $0.group ?? "" }
        var result = names(saved, hosts: hosts).compactMap { name -> (String, [Host])? in
            guard search.isEmpty || grouped[name] != nil || name.localizedCaseInsensitiveContains(search) else { return nil }
            return (name, grouped[name] ?? [])
        }
        if let ungrouped = grouped[""] { result.append(("", ungrouped)) }
        return result
    }
}
