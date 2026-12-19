import Foundation

/// A Fig-style completion spec. Specs are bundled as JSON (`Specs/specs.json`) as a
/// dictionary of command name → spec, so adding a command never needs code changes.
///
/// ```json
/// "git": {
///   "description": "Distributed version control",
///   "subcommands": [{ "name": "checkout", "args": { "generator": "git-branches" } }],
///   "options": [{ "name": ["-C"], "args": { "template": "folders" } }]
/// }
/// ```
final class CompletionSpec: Decodable, @unchecked Sendable {
    var names: [String]
    var description: String?
    var subcommands: [CompletionSpec]
    var options: [Option]
    var args: Arg?
    /// Options inherited by subcommands (e.g. `docker --context`, `kubectl -n`).
    var persistentOptions: [Option] { options.filter(\.isPersistent) }

    struct Option: Decodable, Sendable {
        var names: [String]
        var description: String?
        var args: Arg?
        var isPersistent: Bool

        enum CodingKeys: String, CodingKey { case name, description, args, persistent }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            names = try CompletionSpec.decodeNames(c, key: .name)
            description = try c.decodeIfPresent(String.self, forKey: .description)
            args = try c.decodeIfPresent(Arg.self, forKey: .args)
            isPersistent = try c.decodeIfPresent(Bool.self, forKey: .persistent) ?? false
        }
    }

    struct Arg: Decodable, Sendable {
        enum Template: String, Decodable, Sendable { case filepaths, folders }
        var name: String?
        var suggestions: [String]
        var template: Template?
        /// Name of a dynamic generator (see `CompletionGenerators`).
        var generator: String?
        /// Argument may repeat (e.g. `rm a b c`).
        var isVariadic: Bool

        enum CodingKeys: String, CodingKey { case name, suggestions, template, generator, variadic }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            suggestions = try c.decodeIfPresent([String].self, forKey: .suggestions) ?? []
            template = try c.decodeIfPresent(Template.self, forKey: .template)
            generator = try c.decodeIfPresent(String.self, forKey: .generator)
            isVariadic = try c.decodeIfPresent(Bool.self, forKey: .variadic) ?? false
        }

        init(template: Template?, variadic: Bool = true) {
            name = nil; suggestions = []; self.template = template; generator = nil; isVariadic = variadic
        }
    }

    enum CodingKeys: String, CodingKey { case name, description, subcommands, options, args }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        names = (try? CompletionSpec.decodeNames(c, key: .name)) ?? []
        description = try c.decodeIfPresent(String.self, forKey: .description)
        subcommands = try c.decodeIfPresent([CompletionSpec].self, forKey: .subcommands) ?? []
        options = try c.decodeIfPresent([Option].self, forKey: .options) ?? []
        args = try c.decodeIfPresent(Arg.self, forKey: .args)
    }

    /// `name` may be a string or an array of aliases.
    fileprivate static func decodeNames<K: CodingKey>(_ c: KeyedDecodingContainer<K>, key: K) throws -> [String] {
        if let one = try? c.decode(String.self, forKey: key) { return [one] }
        return try c.decode([String].self, forKey: key)
    }

    func subcommand(named name: String) -> CompletionSpec? {
        subcommands.first { $0.names.contains(name) }
    }
}

/// Loads and caches all bundled specs.
final class SpecLibrary: @unchecked Sendable {
    static let shared = SpecLibrary()

    let specs: [String: CompletionSpec]

    init(specs: [String: CompletionSpec]) { self.specs = specs }

    private convenience init() {
        self.init(specs: SpecLibrary.loadBundled())
    }

    static func loadBundled() -> [String: CompletionSpec] {
        guard let url = Bundle.main.url(forResource: "specs", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? decode(data)) ?? [:]
    }

    static func decode(_ data: Data) throws -> [String: CompletionSpec] {
        let raw = try JSONDecoder().decode([String: CompletionSpec].self, from: data)
        var result: [String: CompletionSpec] = [:]
        for (name, spec) in raw {
            if spec.names.isEmpty { spec.names = [name] }
            result[name] = spec
            // Allow lookups by alias, e.g. "docker-compose" ↔ "compose".
            for alias in spec.names where result[alias] == nil { result[alias] = spec }
        }
        return result
    }

    func spec(for command: String) -> CompletionSpec? { specs[command] }
}

/// Dynamic generators: remote shell commands whose output (one item per line)
/// becomes suggestions. `$CWD` is replaced by the tracked working directory.
enum CompletionGenerators {
    static let commands: [String: String] = [
        "git-branches": "git branch --all --format='%(refname:short)' 2>/dev/null | sed 's#^origin/##' | sort -u",
        "git-remotes": "git remote 2>/dev/null",
        "git-tags": "git tag 2>/dev/null | tail -100",
        "git-changed-files": "git status --porcelain 2>/dev/null | cut -c4-",
        "systemd-services": "systemctl list-units --type=service --all --no-pager --plain --no-legend 2>/dev/null | awk '{print $1}' | sed 's/\\.service$//'",
        "docker-containers": "docker ps -a --format '{{.Names}}' 2>/dev/null",
        "docker-running": "docker ps --format '{{.Names}}' 2>/dev/null",
        "docker-images": "docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep -v '<none>'",
        "docker-networks": "docker network ls --format '{{.Name}}' 2>/dev/null",
        "docker-volumes": "docker volume ls --format '{{.Name}}' 2>/dev/null",
        "k8s-pods": "kubectl get pods -o name 2>/dev/null | cut -d/ -f2",
        "k8s-namespaces": "kubectl get ns -o name 2>/dev/null | cut -d/ -f2",
        "k8s-deployments": "kubectl get deploy -o name 2>/dev/null | cut -d/ -f2",
        "k8s-contexts": "kubectl config get-contexts -o name 2>/dev/null",
        "processes": "ps -eo pid=,comm= 2>/dev/null | head -100 | awk '{print $1}'",
        "users": "cut -d: -f1 /etc/passwd 2>/dev/null",
        "groups": "cut -d: -f1 /etc/group 2>/dev/null",
        "npm-scripts": "node -e \"try{console.log(Object.keys(require('./package.json').scripts||{}).join('\\n'))}catch(e){}\" 2>/dev/null",
        "pm2-apps": "pm2 jlist 2>/dev/null | grep -o '\"name\":\"[^\"]*\"' | cut -d'\"' -f4 | sort -u",
        "apt-installed": "dpkg-query -W -f='${Package}\\n' 2>/dev/null | head -2000",
        "env-vars": "env | cut -d= -f1",
    ]
}
