import SwiftUI
import SwiftData

struct SnippetLibraryView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Snippet.name)]) private var snippets: [Snippet]
    @Query(sort: [SortDescriptor(\Host.name)]) private var hosts: [Host]
    @State private var selection: Snippet.ID?
    @State private var search = ""

    private var filtered: [Snippet] {
        guard !search.isEmpty else { return snippets }
        return snippets.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.command.localizedCaseInsensitiveContains(search)
                || ($0.folder ?? "").localizedCaseInsensitiveContains(search)
        }
    }

    private var folders: [(String, [Snippet])] {
        Dictionary(grouping: filtered) { $0.folder?.isEmpty == false ? $0.folder! : "General" }
            .sorted { $0.key < $1.key }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    SearchField(text: $search, prompt: "Search snippets")
                    Spacer()
                    Button {
                        let s = Snippet(name: "New snippet", command: "echo {{message:hello}}", folder: "General")
                        modelContext.insert(s)
                        try? modelContext.save()
                        selection = s.id
                        app.refreshSnippetRefs()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("New snippet")
                }
                .padding(12)
                List(selection: $selection) {
                    ForEach(folders, id: \.0) { folder, items in
                        Section(folder) {
                            ForEach(items) { s in
                                SnippetListRow(snippet: s).tag(s.id)
                                    .contextMenu {
                                        Button("Run…") { app.run(s) }
                                        Button("Duplicate") { duplicate(s) }
                                        Divider()
                                        Button("Delete", role: .destructive) { delete(s) }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            .frame(minWidth: 280, idealWidth: 320, maxWidth: 420)

            Group {
                if let id = selection, let snippet = snippets.first(where: { $0.id == id }) {
                    SnippetEditorView(snippet: snippet, hosts: hosts)
                        .id(snippet.id)
                } else {
                    ContentUnavailableView {
                        Label("Snippets", systemImage: "curlybraces.square")
                    } description: {
                        Text("Save commands with `{{variables}}`. When you run one, you'll be asked to fill in the values.")
                    } actions: {
                        Button("Learn the syntax") { selection = snippets.first?.id }
                    }
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Snippets")
        .onAppear { if selection == nil { selection = snippets.first?.id } }
    }

    private func duplicate(_ s: Snippet) {
        let copy = Snippet(name: s.name + " copy", command: s.command, detail: s.detail, tags: s.tags, folder: s.folder, hostID: s.hostID)
        modelContext.insert(copy)
        try? modelContext.save()
        selection = copy.id
        app.refreshSnippetRefs()
    }

    private func delete(_ s: Snippet) {
        if selection == s.id { selection = nil }
        modelContext.delete(s)
        try? modelContext.save()
        app.refreshSnippetRefs()
    }
}

private struct SnippetListRow: View {
    let snippet: Snippet
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(snippet.name).font(.body.weight(.medium)).lineLimit(1)
                if snippet.hostID != nil {
                    Image(systemName: "server.rack").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text(snippet.command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.vertical, 3)
    }
}

struct SnippetEditorView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Bindable var snippet: Snippet
    let hosts: [Host]

    var body: some View {
        let template = TemplateParser.parse(snippet.command)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 16) {
                    TextField("Name", text: $snippet.name, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(1...3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    Button {
                        app.run(snippet)
                    } label: {
                        Label("Run", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(app.activeSession == nil && app.sessions.isEmpty)
                    .help(app.sessions.isEmpty ? "Open a session first" : "Fill in variables and run")
                }

                VStack(alignment: .leading, spacing: 6) {
                    fieldLabel("Command")
                    TextEditor(text: $snippet.command)
                        .font(.system(size: 13, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .frame(minHeight: 90)
                        .background(Color(nsColor: TerminalTheme.current.background), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(Color(nsColor: TerminalTheme.current.foreground))
                    TemplatePreview(template: template)
                }

                if !template.variables.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        fieldLabel("Variables")
                        FlowLayout(spacing: 6) {
                            ForEach(template.variables) { v in VariableChip(variable: v) }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    fieldLabel("Description")
                    TextField("What does this do?", text: Binding(get: { snippet.detail ?? "" }, set: { snippet.detail = $0.isEmpty ? nil : $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        fieldLabel("Folder")
                        TextField("General", text: Binding(get: { snippet.folder ?? "" }, set: { snippet.folder = $0.isEmpty ? nil : $0 }))
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        fieldLabel("Available on")
                        Picker("", selection: $snippet.hostID) {
                            Text("All hosts").tag(UUID?.none)
                            ForEach(hosts) { h in Text(h.name).tag(Optional(h.id)) }
                        }
                        .labelsHidden()
                    }
                }

                SyntaxHelp()
            }
            .padding(24)
        }
        .onChange(of: snippet.command) { app.refreshSnippetRefs() }
        .onChange(of: snippet.name) { app.refreshSnippetRefs() }
        .onDisappear { try? modelContext.save() }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
    }
}

/// Renders the template with variables as coloured tokens.
struct TemplatePreview: View {
    let template: Template

    var body: some View {
        template.segments.reduce(Text("")) { acc, seg in
            switch seg {
            case .literal(let s):
                return acc + Text(s).foregroundColor(.secondary)
            case .variable(let v):
                return acc + Text(" \(v.isSecret ? "🔒 " : "")\(v.name) ")
                    .foregroundColor(v.isBuiltin ? Theme.success : Theme.accent)
                    .fontWeight(.semibold)
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .textSelection(.enabled)
    }
}

private struct VariableChip: View {
    let variable: TemplateVariable

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(variable.name).font(.caption.monospaced().weight(.medium))
            if let d = variable.defaultValue, !variable.isSecret {
                Text("= \(d)").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
    }

    private var icon: String {
        if variable.isBuiltin { return "server.rack" }
        if variable.isSecret { return "lock.fill" }
        if !variable.choices.isEmpty { return "list.bullet" }
        return "character.cursor.ibeam"
    }

    private var color: Color {
        if variable.isBuiltin { return Theme.success }
        if variable.isSecret { return Theme.warning }
        return Theme.accent
    }
}

private struct SyntaxHelp: View {
    private let rows: [(String, String)] = [
        ("{{name}}", "Ask for a value"),
        ("{{name:default}}", "With a default value"),
        ("{{env|staging,prod}}", "Pick from choices"),
        ("{{!password}}", "Secret: masked, optionally saved in Keychain"),
        ("{{~raw}}", "Insert without shell quoting"),
        ("{{host.ip}} {{host.user}}", "Filled from the current host"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Template syntax", systemImage: "info.circle").font(.callout.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { r in
                    GridRow {
                        Text(r.0).font(.caption.monospaced()).foregroundStyle(Theme.accent)
                        Text(r.1).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Values are shell-quoted automatically, so spaces and special characters are safe.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxWidth, x > 0 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
            widest = max(widest, x)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}
