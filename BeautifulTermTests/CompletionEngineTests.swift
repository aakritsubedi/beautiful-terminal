import Foundation
import Testing
@testable import BeautifulTerm

/// Fake remote that answers path listings and generators.
struct FakeRemote: RemoteCompletionSource {
    var responses: [String: String]
    func run(_ command: String) async -> String? {
        responses.first { command.contains($0.key) }?.value
    }
}

@Suite("Completion engine")
struct CompletionEngineTests {
    static let library: SpecLibrary = {
        let json = """
        {
          "git": {
            "description": "VCS",
            "options": [{ "name": "-C", "args": { "template": "folders" }, "persistent": true }],
            "subcommands": [
              { "name": "checkout", "description": "Switch", "options": [{ "name": "-b", "args": {} }], "args": { "generator": "git-branches" } },
              { "name": "commit", "options": [{ "name": ["-m", "--message"], "args": {} }, { "name": "--amend" }] },
              { "name": "cherry-pick" }
            ]
          },
          "systemctl": {
            "subcommands": [{ "name": "restart", "args": { "generator": "systemd-services", "variadic": true } }]
          },
          "cd": { "args": { "template": "folders" } }
        }
        """
        return SpecLibrary(specs: try! SpecLibrary.decode(Data(json.utf8)))
    }()

    static let remote = FakeRemote(responses: [
        "git branch": "main\nfeature/login\nfix-ui\n",
        "systemctl list-units": "nginx\npostgresql\nredis-server\n",
        "ls -1pA -- /etc/ ": "nginx/\nhosts\n.hidden\n",
        "ls -1pA -- . ": "src/\nREADME.md\n",
    ])

    private func suggest(_ line: String, history: [String] = []) async -> [Suggestion] {
        let engine = CompletionEngine(library: Self.library, remote: Self.remote)
        return await engine.suggestions(lineBeforeCursor: line, cwd: nil, history: history, snippets: [])
    }

    @Test func tokenizer() {
        let c = CompletionEngine.context(for: "cat file | sudo -u root git ch")
        #expect(c.tokens == ["git"])
        #expect(c.current == "ch")
        let q = CompletionEngine.context(for: "echo \"a b\" 'c d' e\\ f ")
        #expect(q.tokens == ["echo", "a b", "c d", "e f"])
        #expect(q.current == "")
        #expect(CompletionEngine.context(for: "ls && cd /e").tokens == ["cd"])
    }

    @Test func subcommandsRankedByPrefix() async {
        let s = await suggest("git ch")
        #expect(s.first?.insertText == "checkout")
        #expect(s.contains { $0.insertText == "cherry-pick" })
    }

    @Test func generatorArguments() async {
        let s = await suggest("git checkout fe")
        #expect(s.first?.insertText == "feature/login")
        let svc = await suggest("sudo systemctl restart ng")
        #expect(svc.first?.insertText == "nginx")
    }

    @Test func optionsAndOptionArguments() async {
        let opts = await suggest("git commit --")
        #expect(opts.contains { $0.insertText == "--amend" })
        #expect(opts.allSatisfy { $0.kind == .option })
        // After an option that takes a value, don't suggest subcommands.
        let afterM = await suggest("git commit -m ")
        #expect(!afterM.contains { $0.kind == .subcommand })
    }

    @Test func persistentOptionsInherited() async {
        let s = await suggest("git checkout -")
        #expect(s.contains { $0.insertText == "-C" })
        #expect(s.contains { $0.insertText == "-b" })
    }

    @Test func folderPaths() async {
        let s = await suggest("cd /etc/n")
        #expect(s.first?.insertText == "/etc/nginx/")
        #expect(s.first?.appendSpace == false)
        #expect(!s.contains { $0.insertText == "/etc/hosts" }) // folders only
        #expect(!s.contains { $0.display.hasPrefix(".") })
    }

    @Test func unknownCommandFallsBackToPaths() async {
        let s = await suggest("vim ")
        #expect(Set(s.map(\.insertText)).isSuperset(of: ["src/", "README.md"]))
    }

    @Test func historyAndCommandPosition() async {
        let history = ["git checkout main", "git status", "docker ps -a"]
        let s = await suggest("git st", history: history)
        #expect(s.contains { $0.kind == .history && $0.insertText == "git status" })
        let cmd = await suggest("gi", history: history)
        #expect(cmd.contains { $0.kind == .command && $0.insertText == "git" })
    }

    @Test func fuzzyScoring() {
        #expect(CompletionEngine.fuzzyScore("ch", "checkout")! > CompletionEngine.fuzzyScore("ch", "cherry-pick")!)
        #expect(CompletionEngine.fuzzyScore("co", "checkout") != nil) // subsequence
        #expect(CompletionEngine.fuzzyScore("xyz", "checkout") == nil)
    }

    @Test func bundledSpecsDecode() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("BeautifulTerm/Resources/specs.json")
        let specs = try SpecLibrary.decode(Data(contentsOf: url))
        #expect(specs.count > 80)
        #expect(specs["git"]?.subcommand(named: "checkout") != nil)
        #expect(specs["docker"]?.subcommand(named: "compose")?.subcommand(named: "up") != nil)
        // Every generator referenced by a spec must exist.
        func generators(_ s: CompletionSpec) -> [String] {
            ([s.args?.generator] + s.options.map { $0.args?.generator } ).compactMap { $0 } + s.subcommands.flatMap(generators)
        }
        let missing = Set(specs.values.flatMap(generators)).subtracting(CompletionGenerators.commands.keys)
        #expect(missing.isEmpty, "unknown generators: \(missing)")
    }
}
