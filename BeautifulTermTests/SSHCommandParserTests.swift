import Foundation
import Testing
@testable import BeautifulTerm

@Suite("ssh command parser")
struct SSHCommandParserTests {
    @Test func fullCommand() {
        let t = SSHCommandParser.parse("ssh -i ~/.ssh/aws.pem -p 2222 ec2-user@203.0.113.10")
        #expect(t == SSHTarget(user: "ec2-user", host: "203.0.113.10", port: 2222, identityFile: "~/.ssh/aws.pem"))
    }

    @Test func attachedValuesAndGroupedFlags() {
        #expect(SSHCommandParser.parse("ssh -tAp2222 root@db")?.port == 2222)
        #expect(SSHCommandParser.parse("ssh -i'my key.pem' db")?.identityFile == "my key.pem")
        #expect(SSHCommandParser.parse("ssh -o Port=2200 -o User=deploy web")
                == SSHTarget(user: "deploy", host: "web", port: 2200))
        #expect(SSHCommandParser.parse("ssh -l admin -L 8080:localhost:80 web")
                == SSHTarget(user: "admin", host: "web"))
    }

    @Test func destinationForms() {
        #expect(SSHCommandParser.parse("ubuntu@10.0.0.5:2200") == SSHTarget(user: "ubuntu", host: "10.0.0.5", port: 2200))
        #expect(SSHCommandParser.parse("api.example.com") == SSHTarget(host: "api.example.com"))
        #expect(SSHCommandParser.parse("root@[2001:db8::1]:22") == SSHTarget(user: "root", host: "2001:db8::1", port: 22))
        #expect(SSHCommandParser.parse("2001:db8::1") == SSHTarget(host: "2001:db8::1"))
        #expect(SSHCommandParser.parse("ssh://deploy@web:2222") == SSHTarget(user: "deploy", host: "web", port: 2222))
    }

    @Test func userAtHostWinsOverDashL() {
        #expect(SSHCommandParser.parse("ssh -l other me@web")?.user == "me")
    }

    @Test func remoteCommandIsIgnored() {
        #expect(SSHCommandParser.parse("ssh web uptime -p") == SSHTarget(host: "web"))
    }

    @Test func rejectsJunk() {
        #expect(SSHCommandParser.parse("") == nil)
        #expect(SSHCommandParser.parse("ssh -p") == nil)
        #expect(SSHCommandParser.parse("ssh -- -oProxyCommand=evil") == nil)
        #expect(SSHCommandParser.parse("me@host;rm -rf") == nil)
        #expect(SSHCommandParser.parse("me@host:99999") == nil)
        #expect(SSHCommandParser.parse("@host") == nil)
    }

    @Test func addressDetection() {
        #expect(SSHCommandParser.looksLikeAddress("ubuntu@1.2.3.4"))
        #expect(SSHCommandParser.looksLikeAddress("ssh web"))
        #expect(!SSHCommandParser.looksLikeAddress("restart nginx"))
        #expect(!SSHCommandParser.looksLikeAddress("postgres"))
    }

    @Test func findsPrivateKeysByHeaderOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ name: String, _ text: String) throws {
            try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("id_rsa", "-----BEGIN RSA PRIVATE KEY-----\nAAAA\n")
        try write("id_ed25519", "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n")
        try write("id_ed25519.pub", "ssh-ed25519 AAAA me@mac\n")
        try write("server.pem", "-----BEGIN PRIVATE KEY-----\nAAAA\n")
        try write("config", "Host *\n")
        try write("notes.txt", "hello\n")
        #expect(SSHKeyFinder.privateKeys(in: dir.path) == ["~/.ssh/id_ed25519", "~/.ssh/id_rsa", "~/.ssh/server.pem"])
    }
}
