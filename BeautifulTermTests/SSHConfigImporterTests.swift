import SwiftData
import Foundation
import Testing
@testable import BeautifulTerm

@Suite("SSH config importer")
struct SSHConfigImporterTests {
    @Test func basicHosts() {
        let config = """
        # comment
        Host prod web
            HostName 203.0.113.10
            User deploy
            Port 2222
            IdentityFile ~/.ssh/prod_ed25519

        Host staging
          HostName=staging.example.com
          User="ubuntu"
        """
        let e = SSHConfigImporter.parse(config)
        #expect(e.map(\.alias) == ["prod", "web", "staging"])
        #expect(e[0].hostname == "203.0.113.10")
        #expect(e[0].user == "deploy")
        #expect(e[0].port == 2222)
        #expect(e[0].identityFile == NSHomeDirectory() + "/.ssh/prod_ed25519")
        #expect(e[2].hostname == "staging.example.com")
        #expect(e[2].user == "ubuntu")
    }

    @Test func wildcardDefaultsAndPatternsSkipped() {
        let config = """
        Host *
            User admin
            IdentityFile ~/.ssh/id_ed25519
        Host *.internal
            ProxyJump bastion
        Host db
            HostName 10.0.0.9
        Match host foo
            User ignored
        """
        let e = SSHConfigImporter.parse(config)
        #expect(e.map(\.alias) == ["db"])
        #expect(e[0].user == "admin")
        #expect(e[0].identityFile == NSHomeDirectory() + "/.ssh/id_ed25519")
    }

    @Test func aliasWithoutHostNameUsesAlias() {
        let e = SSHConfigImporter.parse("Host myserver.example.com\n  User me")
        #expect(e.first?.hostname == "myserver.example.com")
    }

    @Test func includeIsResolved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("conf.d"), withIntermediateDirectories: true)
        try "Host included\n  HostName 1.2.3.4\n".write(to: dir.appendingPathComponent("conf.d/a.conf"), atomically: true, encoding: .utf8)
        let e = SSHConfigImporter.parse("Include conf.d/*.conf\nHost main\n  HostName 5.6.7.8", baseDir: dir.path)
        #expect(Set(e.map(\.alias)) == ["included", "main"])
    }
}

@Suite("Server groups")
struct ServerGroupTests {
    @Test func savedAndLegacyGroups() throws {
        let container = try ModelContainer(for: ServerGroup.self, Host.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        context.insert(ServerGroup("Team"))
        let host = Host(name: "Demo server", hostname: "localhost", username: "me", group: "Development")
        context.insert(host)
        try context.save()
        let saved = try ModelContext(container).fetch(FetchDescriptor<ServerGroup>())
        let names = ServerGroup.names(saved, hosts: [host])
        #expect(names == ["Development", "Team"])
        #expect(ServerGroup.match("team", in: names) == "Team")
        host.group = "Team"
        #expect(ServerGroup.sections(saved, hosts: [host], search: "").first?.1.count == 1)
        host.group = nil
        let sections = ServerGroup.sections(saved, hosts: [host], search: "")
        #expect(sections.map { $0.0 } == ["Team", ""])
        #expect(sections.first?.1.isEmpty == true)
        #expect(ServerGroup.sections(saved, hosts: [], search: "other").isEmpty)
        #expect(!host.isUnmodifiedSample)
    }

    @Test func sampleCleanupPreservesCustomHosts() {
        for (name, color) in [("Production API", HostColor.red), ("Postgres primary", .purple), ("Staging", .orange)] {
            let host = Host(name: name, hostname: name.lowercased().replacingOccurrences(of: " ", with: "-") + ".example.com",
                            username: "deploy", authMethod: .key, keyPath: "~/.ssh/id_ed25519",
                            group: name == "Staging" ? "Development" : "Production", colorName: color.rawValue)
            #expect(host.isUnmodifiedSample)
            host.notes = "Keep"
            #expect(!host.isUnmodifiedSample)
            host.notes = nil
            host.hostname = "myserver.local"
            #expect(!host.isUnmodifiedSample)
        }
    }
}
