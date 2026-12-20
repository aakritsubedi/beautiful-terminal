import SwiftUI
import SwiftData

private extension Snippet {
    var directory: String {
        let value = folder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "General" : value
    }
}

struct SnippetLibraryView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\Snippet.name)]) private var snippets: [Snippet]
    @Query(sort: [SortDescriptor(\Host.name)]) private var hosts: [Host]
    @State private var selection: UUID?
    @State private var search = ""
    @State private var starred = false
    @State private var pendingDelete: Snippet?
    @FocusState private var searching: Bool
    @FocusState private var browsing: Bool
    let theme: TerminalTheme

    private var style: TermStyle { TermStyle(theme: theme, fontSize: 13) }
    private var folders: [(String, [Snippet])] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = snippets.filter { item in
            (!starred || item.isFavorite) && (query.isEmpty ||
                [item.name, item.command, item.directory, item.detail ?? ""].contains {
                    $0.localizedCaseInsensitiveContains(query)
                })
        }
        return Dictionary(grouping: matches, by: \.directory).sorted { $0.key < $1.key }
    }

    var body: some View {
        let groups = folders
        let items = groups.flatMap { $0.1 }
        let selected = items.first { $0.id == selection } ?? items.first
        HSplitView {
            VStack(spacing: 0) {
                searchBar
                Rectangle().fill(style.border).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(groups, id: \.0) { folder, entries in
                                HStack(spacing: 7) {
                                    Image(systemName: "folder")
                                    Text(folder).lineLimit(1)
                                    Spacer()
                                    Text("\(entries.count)").foregroundStyle(style.dim)
                                }
                                .font(style.small.weight(.semibold))
                                .foregroundStyle(style.accent)
                                .padding(.horizontal, 10).padding(.top, 15).padding(.bottom, 5)
                                ForEach(entries) { item in
                                    Button { selection = item.id; browsing = true } label: {
                                        SnippetListRow(snippet: item, selected: selected?.id == item.id, style: style)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { actions(item) }
                                    .id(item.id)
                                }
                            }
                        }
                        .padding(.horizontal, 9).padding(.bottom, 14)
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .focused($browsing)
                    .onChange(of: selected?.id, initial: true) { _, id in
                        selection = id
                        if let id { proxy.scrollTo(id) }
                    }
                }
                HStack {
                    Text("\(items.count) \(items.count == 1 ? "snippet" : "snippets")")
                        .font(style.small).foregroundStyle(style.dim)
                    Spacer()
                    Button { insert(Snippet(name: "New snippet", command: "echo {{message:hello}}")) } label: {
                        Label("New snippet", systemImage: "plus").font(style.small.weight(.semibold))
                    }
                    .buttonStyle(.plain).foregroundStyle(style.green)
                }
                .padding(15).background(style.fg.opacity(0.04))
            }
            .frame(minWidth: 248, idealWidth: 302, maxWidth: 370)
            .background(Color.black.opacity(theme.isDark ? 0.14 : 0.035))
            .onKeyPress(.downArrow) { move(1, in: items, from: selected) }
            .onKeyPress(.upArrow) { move(-1, in: items, from: selected) }

            Group {
                if let selected {
                    SnippetEditorView(snippet: selected, hosts: hosts, style: style)
                        .id(selected.id)
                } else {
                    VStack(spacing: 12) {
                        Text("❯ _").font(.system(size: 26, design: .monospaced)).foregroundStyle(style.green)
                        Text(snippets.isEmpty ? "Create your first snippet" : "No matching snippets").font(.headline)
                        if !snippets.isEmpty {
                            Button("Clear filters") { search = ""; starred = false }
                        }
                    }
                }
            }
            .frame(minWidth: 398, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(style.background)
        .foregroundStyle(style.fg)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .navigationTitle("Snippets")
        .onChange(of: app.snippetSearchRequest) { searching = true }
        .alert("Delete snippet?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { item in
            Button("Delete", role: .destructive) {
                modelContext.delete(item)
                try? modelContext.save()
                app.refreshSnippetRefs()
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.name) }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(style.dim)
                TextField("Search snippets", text: $search)
                    .textFieldStyle(.plain).font(style.font).focused($searching)
                    .onExitCommand { search = ""; browsing = true }
                    .onSubmit { browsing = true }
                if search.isEmpty {
                    Button("⌘F") { searching = true }
                        .font(style.small).foregroundStyle(style.dim)
                } else {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .help("Clear search")
                }
            }
            .padding(9)
            .background(style.fg.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(searching ? style.accent : style.border))
            Button { starred.toggle() } label: {
                Image(systemName: starred ? "star.fill" : "star")
                    .foregroundStyle(starred ? style.focus : style.dim).frame(width: 24)
            }
            .help(starred ? "Show all snippets" : "Show favorites")
        }
        .buttonStyle(.plain).padding(13)
    }

    private func move(_ step: Int, in items: [Snippet], from current: Snippet?) -> KeyPress.Result {
        guard let i = items.firstIndex(where: { $0.id == current?.id }) else { return .ignored }
        selection = items[min(max(i + step, 0), items.count - 1)].id
        return .handled
    }

    @ViewBuilder private func actions(_ item: Snippet) -> some View {
        Button("Run…") { app.run(item) }
        Button(item.isFavorite ? "Remove from favorites" : "Add to favorites") { item.isFavorite.toggle() }
        Button("Duplicate") {
            insert(Snippet(name: item.name + " copy", command: item.command, detail: item.detail,
                           tags: item.tags, folder: item.folder, hostID: item.hostID))
        }
        Divider()
        Button("Delete…", role: .destructive) { pendingDelete = item }
    }

    private func insert(_ item: Snippet) {
        modelContext.insert(item)
        try? modelContext.save()
        search = ""
        starred = false
        searching = false
        selection = item.id
        app.refreshSnippetRefs()
    }
}

private struct SnippetListRow: View {
    let snippet: Snippet
    let selected: Bool
    let style: TermStyle
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(selected ? "❯" : "$").font(style.bold).foregroundStyle(selected ? style.green : style.dim)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(snippet.name.isEmpty ? "Untitled" : snippet.name).font(.body.weight(.medium))
                    if snippet.hostID != nil { Image(systemName: "server.rack").font(.caption) }
                    Spacer(minLength: 0)
                    if snippet.isFavorite { Image(systemName: "star.fill").foregroundStyle(style.focus).font(.caption) }
                }
                Text(snippet.command).font(style.small).foregroundStyle(style.fg.opacity(0.64))
            }
        }
        .lineLimit(1).padding(.horizontal, 10).padding(.vertical, 8)
        .background(selected ? style.green.opacity(0.12) : style.fg.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SnippetEditorView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Bindable var snippet: Snippet
    let hosts: [Host]
    let style: TermStyle
    @State private var help = false
    @FocusState private var editing: Bool

    var body: some View {
        let template = snippet.template
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                command(template)
                if !template.variables.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        caption("Variables").padding(.bottom, 6)
                        ForEach(template.variables) { variable in
                            VariableRow(value: variable, style: style)
                            Rectangle().fill(style.border).frame(height: 1)
                        }
                    }
                }
                organization
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(24).frame(maxWidth: .infinity)
        }
        .onChange(of: snippet.command) { app.refreshSnippetRefs() }
        .onChange(of: snippet.name) { app.refreshSnippetRefs() }
        .onChange(of: snippet.hostID) { app.refreshSnippetRefs() }
        .onDisappear { try? modelContext.save() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("~/snippets/").foregroundStyle(style.dim) + Text(snippet.directory).foregroundStyle(style.accent)
                Spacer()
                Button { snippet.isFavorite.toggle() } label: {
                    Image(systemName: snippet.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(snippet.isFavorite ? style.focus : style.dim)
                        .frame(width: 26, height: 26)
                }
                .help(snippet.isFavorite ? "Remove from favorites" : "Add to favorites")
                Button { app.run(snippet) } label: {
                    Label(app.sessions.isEmpty ? "Preview" : "Run…", systemImage: app.sessions.isEmpty ? "eye" : "play.fill")
                        .font(style.font.weight(.semibold)).foregroundStyle(style.background)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(style.green, in: RoundedRectangle(cornerRadius: 7))
                }
                .disabled(snippet.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(app.sessions.isEmpty ? "Fill in variables and copy" : "Review in terminal before running")
            }
            .buttonStyle(.plain).font(style.font).lineLimit(1)
            TextField("Snippet name", text: $snippet.name, axis: .vertical)
                .font(.system(size: 23, weight: .semibold)).lineLimit(1...3)
            TextField("Add a description", text: Binding(get: { snippet.detail ?? "" },
                set: { snippet.detail = $0.isEmpty ? nil : $0 }), axis: .vertical)
                .foregroundStyle(style.fg.opacity(0.72)).font(.system(size: 14))
        }
        .textFieldStyle(.plain)
    }

    private func command(_ template: Template) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                caption("Command")
                Spacer()
                Button { help.toggle() } label: { Label("Syntax", systemImage: "curlybraces") }
                    .popover(isPresented: $help) { SyntaxHelp(style: style) }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet.command, forType: .string)
                    app.show(Toast(style: .success, title: "Template copied"))
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                .help("Copy the template with placeholders")
            }
            .font(style.small).buttonStyle(.plain).foregroundStyle(style.accent)
            .padding(.horizontal, 15).padding(.vertical, 11)
            .background(style.fg.opacity(0.05))
            HStack(alignment: .top, spacing: 6) {
                Text("❯").foregroundStyle(style.green).bold()
                TextEditor(text: $snippet.command)
                    .scrollContentBackground(.hidden).focused($editing)
                    .frame(height: CGFloat(min(12, max(4, snippet.command.components(separatedBy: "\n").count + 1))) * 19)
                    .accessibilityLabel("Command template")
            }
            .font(.system(size: 14, design: .monospaced))
            .padding(15)
            if !template.variables.isEmpty {
                Rectangle().fill(style.border).frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    caption("Preview")
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("$").foregroundStyle(style.green)
                        preview(template).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.font(style.font)
                }.padding(15)
            }
        }
        .background(Color.black.opacity(style.theme.isDark ? 0.18 : 0.035))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(editing ? style.accent : style.border))
    }

    private func preview(_ template: Template) -> Text {
        template.segments.reduce(Text("")) { acc, segment in
            switch segment {
            case .literal(let text): return acc + Text(text)
            case .variable(let v):
                let initial = v.defaultValue.map { v.isRaw || v.isBuiltin ? $0 : SnippetRenderer.shellQuote($0) }
                let token = v.isSecret ? "••••" : initial ?? "<\(v.name)>"
                return acc + Text(token).foregroundColor(v.defaultValue == nil ? style.focus : style.accent)
            }
        }
    }

    private var organization: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 9) {
                caption("Folder")
                HStack {
                    Image(systemName: "folder").foregroundStyle(style.accent)
                    TextField("General", text: Binding(get: { snippet.folder ?? "" },
                        set: { snippet.folder = $0.isEmpty ? nil : $0 })).textFieldStyle(.plain)
                }
                .padding(10).background(style.fg.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 9) {
                caption("Available on")
                Picker("Available on", selection: $snippet.hostID) {
                    Text("All hosts").tag(UUID?.none)
                    ForEach(hosts) { host in Text(host.name).tag(Optional(host.id)) }
                }
                .labelsHidden().buttonStyle(.borderless).tint(style.fg)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .padding(.horizontal, 10).background(style.fg.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
        }.font(style.font)
    }

    private func caption(_ title: String) -> some View {
        Text(title.uppercased()).font(style.small.weight(.semibold)).tracking(1).foregroundStyle(style.fg.opacity(0.68))
    }
}

private struct VariableRow: View {
    let value: TemplateVariable
    let style: TermStyle

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: value.isSecret ? "lock" : value.isBuiltin ? "server.rack" : "curlybraces")
                .frame(width: 16).foregroundStyle(style.dim)
            Text(value.name).foregroundStyle(style.accent)
            if value.isRaw { Text("raw").foregroundStyle(style.focus) }
            Spacer(minLength: 6)
            if value.isBuiltin {
                Text("From host").foregroundStyle(style.dim)
            } else if value.isSecret {
                Text("Secret").foregroundStyle(style.focus)
            } else if !value.choices.isEmpty {
                Text(value.choices.joined(separator: "  ·  "))
            } else if let initial = value.defaultValue {
                Text("default").font(style.small).foregroundStyle(style.dim)
                Text(initial)
            } else {
                Text("Required").foregroundStyle(style.focus)
            }
        }
        .font(style.font).padding(.vertical, 10)
    }
}

private struct SyntaxHelp: View {
    let style: TermStyle
    private let rows = [
        ("{{name}}", "Ask for a value"),
        ("{{name:default}}", "Set a default"),
        ("{{env|staging,prod}}", "Offer choices"),
        ("{{!password}}", "Mask a secret"),
        ("{{~raw}}", "Skip shell quoting"),
        ("{{host.ip}} {{host.user}}", "Use the current host")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Template syntax").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 10) {
                ForEach(rows, id: \.0) { token, label in
                    GridRow {
                        Text(token).font(style.font).foregroundStyle(style.accent).textSelection(.enabled)
                        Text(label)
                    }
                }
            }
            Text("Values are shell-quoted by default. Secrets can be saved in Keychain.")
                .font(.caption).foregroundStyle(style.fg.opacity(0.72))
        }
        .padding(20).foregroundStyle(style.fg).background(style.background)
    }
}
