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
