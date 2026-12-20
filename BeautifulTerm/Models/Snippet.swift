import Foundation
import SwiftData

@Model
final class Snippet {
    @Attribute(.unique) var id: UUID
    var name: String
    var command: String
    var detail: String?
    var tags: [String]
    var folder: String?
    /// When set, the snippet only shows for this host.
    var hostID: UUID?
    var isFavorite: Bool
    var useCount: Int
    var lastUsedAt: Date?
    var createdAt: Date

    init(id: UUID = UUID(), name: String, command: String, detail: String? = nil,
         tags: [String] = [], folder: String? = nil, hostID: UUID? = nil) {
        self.id = id
        self.name = name
        self.command = command
        self.detail = detail
        self.tags = tags
        self.folder = folder
        self.hostID = hostID
        self.isFavorite = false
        self.useCount = 0
        self.createdAt = .now
    }

    var template: Template { TemplateParser.parse(command) }

    var ref: SnippetRef { SnippetRef(id: id, name: name, command: command, detail: detail) }

    func isAvailable(for host: UUID?) -> Bool { hostID == nil || hostID == host }
}

@Model
final class HistoryEntry {
    var hostID: UUID
    var command: String
    var directory:String?
    var duration:Double?
    var status:Int?
    var date: Date

    init(hostID: UUID, command: String, date: Date = .now) {
        self.hostID = hostID
        self.command = command
        self.date = date
    }
}

/// Last-used values for snippet variables, remembered per (snippet, host).
/// Non-secret values live in UserDefaults; secrets go to the Keychain.
enum SnippetValueMemory {
    private static func key(_ snippet: UUID, _ host: UUID?) -> String {
        "snippetValues.\(snippet.uuidString).\(host?.uuidString ?? "global")"
    }

    static func load(snippet: UUID, host: UUID?, template: Template) -> [String: String] {
        var values = (UserDefaults.standard.dictionary(forKey: key(snippet, host)) as? [String: String]) ?? [:]
        for v in template.inputVariables where v.isSecret {
            if let secret = KeychainStore.get(KeychainStore.Account.snippetSecret(snippet: snippet, host: host, variable: v.name)) {
                values[v.name] = secret
            }
        }
        return values
    }

    static func save(snippet: UUID, host: UUID?, template: Template, values: [String: String], rememberSecrets: Bool) {
        var plain: [String: String] = [:]
        for v in template.inputVariables {
            let value = values[v.name] ?? ""
            if v.isSecret {
                let account = KeychainStore.Account.snippetSecret(snippet: snippet, host: host, variable: v.name)
                KeychainStore.set(rememberSecrets ? value : nil, for: account)
            } else if !value.isEmpty {
                plain[v.name] = value
            }
        }
        UserDefaults.standard.set(plain, forKey: key(snippet, host))
    }
}

enum DefaultSnippets {
    static let all: [(name: String, command: String, detail: String, folder: String)] = [
        ("Connect to PostgreSQL", "psql -h {{host:localhost}} -p {{port:5432}} -U {{user:postgres}} -d {{database}}", "Open a psql session", "Databases"),
        ("Connect to MySQL", "mysql -h {{host:127.0.0.1}} -P {{port:3306}} -u {{user:root}} -p {{database}}", "Open a MySQL session (prompts for password)", "Databases"),
        ("Redis CLI", "redis-cli -h {{host:127.0.0.1}} -p {{port:6379}} -n {{db|0,1,2,3}}", "Open redis-cli", "Databases"),
        ("Dump PostgreSQL database", "pg_dump -h {{host:localhost}} -U {{user:postgres}} -Fc {{database}} > {{output:backup.dump}}", "Custom-format backup", "Databases"),
        ("Tail a log file", "tail -n {{lines|200,500,1000}} -f {{file:/var/log/syslog}}", "Follow a log file", "Logs"),
        ("Service logs", "journalctl -u {{service}} -n {{lines|100,500,1000}} -f", "Follow systemd unit logs", "Logs"),
        ("Restart service", "sudo systemctl restart {{service}} && systemctl status {{service}} --no-pager", "Restart a systemd unit and show status", "Services"),
        ("Shell into container", "docker exec -it {{container}} {{shell|bash,sh,zsh}}", "Interactive shell in a running container", "Docker"),
        ("Container logs", "docker logs -f --tail {{lines|100,500,1000}} {{container}}", "Follow container logs", "Docker"),
        ("Docker cleanup", "docker system prune -af --volumes", "Remove unused images, containers and volumes", "Docker"),
        ("Disk usage (top 20)", "sudo du -xh {{path:/}} --max-depth={{depth|1,2,3}} 2>/dev/null | sort -rh | head -20", "Largest directories", "System"),
        ("Who is listening", "sudo ss -tulpn", "Open ports and owning processes", "Network"),
        ("Find large files", "sudo find {{path:/}} -xdev -type f -size +{{size:100M}} -exec ls -lh {} \\; 2>/dev/null | sort -k5 -rh | head -20", "Files bigger than a size", "System"),
        ("Copy file from URL", "curl -fL {{url}} -o {{output}}", "Download with curl", "Network"),
        ("Git pull & restart", "cd {{path}} && git pull && {{~restart_command:sudo systemctl restart app}}", "Deploy-style pull and restart", "Deploy"),
    ]
}
