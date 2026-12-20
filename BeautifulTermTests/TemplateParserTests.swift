import SwiftUI
import Testing
@testable import BeautifulTerm

@Suite("Template parser")
struct TemplateParserTests {
    @Test func plainVariable() {
        let t = TemplateParser.parse("psql -d {{database}}")
        #expect(t.variables.map(\.name) == ["database"])
        #expect(t.segments.first == .literal("psql -d "))
    }

    @Test func defaultsChoicesSecretsAndRaw() {
        let t = TemplateParser.parse("x {{host:localhost}} {{env|staging, prod}} {{!pw}} {{~cmd}} {{!~tok:abc}}")
        let vars = Dictionary(uniqueKeysWithValues: t.variables.map { ($0.name, $0) })
        #expect(vars["host"]?.defaultValue == "localhost")
        #expect(vars["env"]?.choices == ["staging", "prod"])
        #expect(vars["env"]?.defaultValue == "staging")
        #expect(vars["pw"]?.isSecret == true)
        #expect(vars["cmd"]?.isRaw == true)
        #expect(vars["tok"]?.isSecret == true && vars["tok"]?.isRaw == true && vars["tok"]?.defaultValue == "abc")
    }

    @Test func defaultMayContainColonsAndSpaces() {
        let t = TemplateParser.parse("{{url:http://localhost:8080/a b}}")
        #expect(t.variables.first?.defaultValue == "http://localhost:8080/a b")
    }

    @Test func dockerGoTemplatesAreLeftAlone() {
        let source = "docker ps --format '{{json .}}' {{.Names}} {{ .ID }}"
        let t = TemplateParser.parse(source)
        #expect(t.variables.isEmpty)
        #expect(SnippetRenderer.render(t, values: [:]) == source)
    }

    @Test func repeatedVariableIsAskedOnce() {
        let t = TemplateParser.parse("systemctl restart {{service}} && systemctl status {{service}}")
        #expect(t.variables.count == 1)
        #expect(SnippetRenderer.render(t, values: ["service": "nginx"]) == "systemctl restart nginx && systemctl status nginx")
    }

    @Test func builtinsComeFromHost() {
        let t = TemplateParser.parse("scp file {{host.user}}@{{host.ip}}:/tmp -P {{host.port}}")
        #expect(t.inputVariables.isEmpty)
        let host = SnippetRenderer.HostContext(name: "prod", hostname: "10.0.0.5", user: "deploy", port: 2222)
        #expect(SnippetRenderer.render(t, values: [:], host: host) == "scp file deploy@10.0.0.5:/tmp -P 2222")
    }

    @Test func valuesAreShellQuoted() {
        let t = TemplateParser.parse("echo {{msg}} {{~raw}}")
        let out = SnippetRenderer.render(t, values: ["msg": "it's a $test", "raw": "$HOME"])
        #expect(out == "echo 'it'\\''s a $test' $HOME")
    }

    @Test func safeWordsStayUnquoted() {
        #expect(SnippetRenderer.shellQuote("my_db-01") == "my_db-01")
        #expect(SnippetRenderer.shellQuote("/var/log/syslog") == "/var/log/syslog")
        #expect(SnippetRenderer.shellQuote("") == "''")
        #expect(SnippetRenderer.shellQuote("a b") == "'a b'")
    }

    @Test func secretsAreMaskedInPreview() {
        let t = TemplateParser.parse("mysql -p{{!pw}}")
        #expect(SnippetRenderer.render(t, values: ["pw": "hunter2"], maskSecrets: true) == "mysql -p••••••")
    }

    @Test func missingValues() {
        let t = TemplateParser.parse("psql -h {{host:localhost}} -d {{db}}")
        #expect(SnippetRenderer.missing(t, values: [:]) == ["db"])
        #expect(SnippetRenderer.missing(t, values: ["db": "app"]).isEmpty)
    }

    @Test func labels() {
        #expect(TemplateParser.parseVariable("db_name")?.label == "Db name")
        #expect(TemplateParser.parseVariable("databaseName")?.label == "Database name")
    }

    @Test func unterminatedBracesAreLiteral() {
        let t = TemplateParser.parse("echo {{oops")
        #expect(t.variables.isEmpty)
        #expect(SnippetRenderer.render(t, values: [:]) == "echo {{oops")
    }
}

@Suite("Inline snippet preview")
@MainActor
struct SnippetPreviewTests {
    @Test func shortcutsWithoutFields() {
        let form = SnippetForm(snippet: Snippet(name: "Test", command: "echo hello"), host: .local)
        #expect(form.previewAction(for: KeyCode.returnKey, modifiers: []) == .run)
        #expect(form.previewAction(for: KeyCode.enter, modifiers: [.option]) == .insert)
        #expect(form.previewAction(for: KeyCode.escape, modifiers: []) == .cancel)
        #expect(form.previewAction(for: KeyCode.tab, modifiers: []) == nil)
    }

    @Test func editableFieldsKeepTheirOwnReturnHandling() {
        let form = SnippetForm(snippet: Snippet(name: "Test", command: "echo {{text}}"), host: .local)
        #expect(form.previewAction(for: KeyCode.returnKey, modifiers: []) == nil)
    }

    @Test func typingInShellDismissesPreview() {
        let session = TerminalSession(host: .local, theme: .slate, fontSize: 13)
        defer { session.tearDown() }
        let snippet = Snippet(name: "Test", command: "echo hello")
        let form = SnippetForm(snippet: snippet, host: session.host)
        session.snippetForm = form
        session.sendText("pwd")
        #expect(session.snippetForm == nil)
        form.perform(.run, in: session)
        #expect(snippet.useCount == 0)
    }
}

extension SnippetPreviewTests {
    @Test func returnWithTerminalFocused() async throws {
        let app = AppState()
        let session = TerminalSession(local: .init(), theme: .slate, fontSize: 13)
        app.sessions = [session]
        app.selection = .session(session.id)
        let snippet = Snippet(name: "Test", command: "echo hello")
        let form = SnippetForm(snippet: snippet, host: session.host)
        session.snippetForm = form
        let content = ZStack {
            TerminalContainerView(session: session)
            SnippetInlineForm(form: form, session: session, style: TermStyle(theme: .slate, fontSize: 13))
        }.environment(app)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        defer {
            window.contentView = nil
            session.tearDown()
            UserDefaults.standard.removeObject(forKey: "snippetValues.\(snippet.id.uuidString).\(session.host.id.uuidString)")
        }
        window.contentView = NSHostingView(rootView: content)
        window.contentView?.layoutSubtreeIfNeeded()
        await Task.yield()
        session.focusTerminal()
        try #require(window.firstResponder === session.terminalView)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: KeyCode.returnKey))
        NSApp.sendEvent(event)
        #expect(session.snippetForm == nil)
        #expect(snippet.useCount == 1)
    }
}
