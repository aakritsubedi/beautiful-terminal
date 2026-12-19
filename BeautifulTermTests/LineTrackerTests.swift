import Testing
@testable import BeautifulTerm

@Suite("Line tracker")
struct LineTrackerTests {
    private func feed(_ t: inout LineTracker, _ s: String) -> [LineTracker.Event] {
        t.feed(Array(s.utf8))
    }

    @Test func typingAndBackspace() {
        var t = LineTracker()
        _ = feed(&t, "git chex")
        _ = t.feed([0x7F])
        #expect(t.line == "git che")
        #expect(t.isAtEnd)
    }

    @Test func enterSubmits() {
        var t = LineTracker()
        let events = feed(&t, "ls -la\r")
        #expect(events == [.submitted("ls -la")])
        #expect(t.isEmpty)
    }

    @Test func cursorMovementAndInsert() {
        var t = LineTracker()
        _ = feed(&t, "echo world")
        _ = feed(&t, "\u{1b}[D\u{1b}[D\u{1b}[D\u{1b}[D\u{1b}[D") // ← ×5
        _ = feed(&t, "hello ")
        #expect(t.line == "echo hello world")
        #expect(!t.isAtEnd)
        _ = feed(&t, "\u{05}") // ^E
        #expect(t.isAtEnd)
    }

    @Test func applicationCursorKeys() {
        var t = LineTracker()
        _ = feed(&t, "abc\u{1b}OD\u{1b}ODX")
        #expect(t.line == "aXbc")
    }

    @Test func killWordAndLine() {
        var t = LineTracker()
        _ = feed(&t, "docker compose up")
        _ = t.feed([0x17]) // ^W
        #expect(t.line == "docker compose ")
        _ = t.feed([0x15]) // ^U
        #expect(t.line == "")
    }

    @Test func historyAndTabMakeLineUnreliable() {
        var t = LineTracker()
        _ = feed(&t, "\u{1b}[A")
        #expect(!t.isReliable)
        #expect(feed(&t, "\r") == [.submitted(nil)])
        #expect(t.isReliable)

        _ = feed(&t, "cd /us\t")
        #expect(!t.isReliable)
        _ = t.feed([0x03])
        #expect(t.isReliable)
    }

    @Test func bracketedPaste() {
        var t = LineTracker()
        _ = feed(&t, "\u{1b}[200~echo pasted\u{1b}[201~")
        #expect(t.line == "echo pasted")
        #expect(t.isReliable)
    }

    @Test func utf8() {
        var t = LineTracker()
        _ = feed(&t, "echo héllo 🚀")
        #expect(t.line == "echo héllo 🚀")
        _ = t.feed([0x7F])
        #expect(t.line == "echo héllo ")
    }

    @Test func deleteKeyAndHomeEnd() {
        var t = LineTracker()
        _ = feed(&t, "xls\u{1b}[H\u{1b}[3~")
        #expect(t.line == "ls")
        #expect(t.cursor == 0)
        _ = feed(&t, "\u{1b}[F")
        #expect(t.isAtEnd)
    }
}

@MainActor
@Suite("Login refusal detection")
struct LoginRefusalTests {
    @Test func awsAndUbuntuMessages() {
        #expect(TerminalSession.refusedLoginSuggestion(in: "Please login as the user \"ec2-user\" rather than the user \"root\".\r\n") == "ec2-user")
        #expect(TerminalSession.refusedLoginSuggestion(in: "\u{1b}[0mPlease login as the user \"ubuntu\" rather than the user \"root\".") == "ubuntu")
        #expect(TerminalSession.refusedLoginSuggestion(in: "Welcome to Ubuntu 24.04\r\n$ ") == nil)
    }
}
