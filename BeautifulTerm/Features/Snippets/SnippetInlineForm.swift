import SwiftUI
import AppKit

/// A snippet's variables being filled in inside the terminal, under the prompt.
@MainActor
@Observable
final class SnippetForm {
    let snippet: Snippet
    let template: Template
    let fields: [TemplateVariable]
    var values: [String: String]
    var focus = 0
    /// Search text typed into a choice field.
    var filters: [String: String] = [:]
    var rememberSecrets: Bool
    /// Set after a run attempt with blanks left, to point them out.
    var showMissing = false

    init(snippet: Snippet, host: HostSnapshot) {
        self.snippet = snippet
        let template = snippet.template
        self.template = template
        fields = template.inputVariables
        var initial = SnippetValueMemory.load(snippet: snippet.id, host: host.id, template: template)
        for v in template.inputVariables where (initial[v.name] ?? "").isEmpty {
            initial[v.name] = v.defaultValue ?? v.choices.first ?? ""
        }
        values = initial
        rememberSecrets = template.inputVariables.contains { v in
            v.isSecret && KeychainStore.get(KeychainStore.Account.snippetSecret(snippet: snippet.id, host: host.id, variable: v.name)) != nil
        }
    }

    var missing: [String] { SnippetRenderer.missing(template, values: values) }

    /// Choices for a field, filtered by what was typed. A remembered value that
    /// is no longer a choice is kept so it stays selectable.
    func options(for v: TemplateVariable) -> [String] {
        var all = v.choices
        if let current = values[v.name], !current.isEmpty, !all.contains(current) { all.append(current) }
        let q = (filters[v.name] ?? "").trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    func next() { if !fields.isEmpty { focus = (focus + 1) % fields.count } }
    func previous() { if !fields.isEmpty { focus = (focus - 1 + fields.count) % fields.count } }

    /// ↑/↓ in a choice field.
    func moveChoice(_ delta: Int) -> Bool {
        guard fields.indices.contains(focus) else { return false }
        let v = fields[focus]
        guard !v.choices.isEmpty else { return false }
        let opts = options(for: v)
        guard !opts.isEmpty else { return true }
        let i = opts.firstIndex(of: values[v.name] ?? "") ?? -1
        values[v.name] = opts[((i + delta) % opts.count + opts.count) % opts.count]
        return true
    }

    /// Typing in a choice field selects the first match.
    func filterChanged(for v: TemplateVariable) {
        let opts = options(for: v)
        if let first = opts.first, !opts.contains(values[v.name] ?? "") { values[v.name] = first }
    }

    enum PreviewAction: Equatable { case run, insert, cancel }

    // A preview with no fields keeps the shell as first responder.
    func previewAction(for code: UInt16, modifiers: NSEvent.ModifierFlags) -> PreviewAction? {
        guard fields.isEmpty else { return nil }
        if code == KeyCode.escape { return .cancel }
        guard KeyCode.isReturn(code) else { return nil }
        return modifiers.contains(.option) ? .insert : .run
    }

    func perform(_ action: PreviewAction, in session: TerminalSession) {
        guard session.snippetForm === self else { return }
        switch action {
        case .run: complete(in: session, execute: true)
        case .insert: complete(in: session, execute: false)
        case .cancel: cancel(in: session)
        }
    }

    /// Return: move on, or run once the last field is done.
    func advanceOrRun(in session: TerminalSession) {
        if focus < fields.count - 1 {
            next()
        } else {
            complete(in: session, execute: true)
        }
    }

    func complete(in session: TerminalSession, execute: Bool) {
        guard missing.isEmpty else {
            showMissing = true
            if let first = fields.firstIndex(where: { missing.contains($0.name) }) { focus = first }
            return
        }
        let command = SnippetRenderer.render(template, values: values, host: session.host.context)
        SnippetValueMemory.save(snippet: snippet.id, host: session.host.id, template: template,
                                values: values, rememberSecrets: rememberSecrets)
        snippet.useCount += 1
        snippet.lastUsedAt = .now
        try? snippet.modelContext?.save()
        session.snippetForm = nil
        session.insertCommand(command, execute: execute, sensitive: template.inputVariables.contains { $0.isSecret })
        session.focusTerminal()
    }

    func cancel(in session: TerminalSession) {
        session.snippetForm = nil
        session.focusTerminal()
    }
}

/// The form itself, drawn in the terminal's font and colours:
///
///     ❯ Connect to Postgres  psql -h {{host}} -d {{db}}
///     ╭ host ───────────────╮
///     │ localhost           │
///     ╰─────────────────────╯
///     $ psql -h localhost -d app
///     enter next  •  tab next  •  shift+tab previous  •  esc cancel
struct SnippetInlineForm: View {
    @Environment(AppState.self) private var app
    @Bindable var form: SnippetForm
    let session: TerminalSession
    let style: TermStyle
    @FocusState private var focused: Int?
    @State private var revealSecrets = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ForEach(Array(form.fields.enumerated()), id: \.element.id) { i, v in
                field(i, v)
            }
            preview
            footer
        }
        .frame(maxWidth: 720, alignment: .leading)
        .onAppear {
            // Let the panel land before taking focus from the terminal.
            DispatchQueue.main.async {
                guard session.snippetForm === form, app.activeSession === session,
                      !app.showPalette, app.drawer == nil else { return }
                if form.fields.isEmpty { session.focusTerminal() }
                else { focused = form.focus }
            }
        }
        .onChange(of: form.focus) { _, new in focused = new }
        .onChange(of: focused) { old, new in
            // Leaving a choice field clears its search, so it shows the choice again.
            if let old, form.fields.indices.contains(old) { form.filters[form.fields[old].name] = nil }
            if let new { form.focus = new }
        }
        .panelKeys(window: { [weak session] in session?.terminalView.window }, handle: handleKey)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("❯").font(style.bold).foregroundStyle(style.green)
            Text(form.snippet.name).font(style.bold).foregroundStyle(style.fg)
            if let d = form.snippet.detail, !d.isEmpty {
                Text(d).font(style.small).foregroundStyle(style.dim).lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func field(_ i: Int, _ v: TemplateVariable) -> some View {
        let isFocused = form.focus == i && focused == i
        let missing = form.showMissing && form.missing.contains(v.name)
        TermBox(title: v.label, detail: v.isSecret ? "secret" : (missing ? "required" : nil),
                focused: isFocused, style: style) {
            if !v.choices.isEmpty {
                choiceField(i, v, isFocused: isFocused)
            } else {
                let binding = Binding(get: { form.values[v.name] ?? "" }, set: { form.values[v.name] = $0 })
                let prompt = Text(v.defaultValue ?? v.label.lowercased()).foregroundStyle(style.faint)
                Group {
                    if v.isSecret && !revealSecrets {
                        SecureField("", text: binding, prompt: prompt)
                    } else {
                        TextField("", text: binding, prompt: prompt)
                    }
                }
                .textFieldStyle(.plain)
                .font(style.font)
                .foregroundStyle(style.fg)
                .focused($focused, equals: i)
            }
        }
        .overlay(alignment: .topLeading) {
            if missing && !isFocused {
                RoundedRectangle(cornerRadius: 4).strokeBorder(style.red.opacity(0.7), lineWidth: 1)
                    .padding(.top, style.fontSize * 0.62)
                    .allowsHitTesting(false)
            }
        }
    }

    /// A search field with the matching choices listed beneath it (when focused).
    @ViewBuilder
    private func choiceField(_ i: Int, _ v: TemplateVariable, isFocused: Bool) -> some View {
        let filter = Binding(get: { form.filters[v.name] ?? "" },
                             set: { form.filters[v.name] = $0; form.filterChanged(for: v) })
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("▹").foregroundStyle(style.dim)
                // One field throughout: it filters while focused and shows the choice otherwise.
                TextField("", text: filter, prompt: isFocused
                          ? Text("Search…").foregroundStyle(style.faint)
                          : Text(form.values[v.name] ?? "").foregroundStyle(style.fg))
                    .textFieldStyle(.plain)
                    .font(style.font)
                    .foregroundStyle(style.fg)
                    .focused($focused, equals: i)
            }
            if isFocused {
                let opts = form.options(for: v)
                if opts.isEmpty {
                    Text("  no match").foregroundStyle(style.faint)
                }
                ForEach(opts.prefix(8), id: \.self) { option in
                    let selected = option == form.values[v.name]
                    HStack(spacing: 6) {
                        Text(selected ? "▸" : " ").foregroundStyle(style.accent)
                        Text(option).foregroundStyle(selected ? style.accent : style.fg)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { form.values[v.name] = option; form.next() }
                }
            }
        }
    }

    private var preview: some View {
        let text = SnippetRenderer.render(form.template, values: form.values, host: session.host.context,
                                          maskSecrets: !revealSecrets)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("$").foregroundStyle(style.green)
            Text(text).foregroundStyle(style.fg.opacity(0.85)).textSelection(.enabled)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(style.font)
        .padding(.top, 2)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if form.fields.isEmpty {
                TermAction(key: "enter", label: "run", style: style) { form.perform(.run, in: session) }
                TermAction(key: "⌥enter", label: "insert", style: style) { form.perform(.insert, in: session) }
                TermAction(key: "esc", label: "cancel", style: style) { form.perform(.cancel, in: session) }
            } else {
                KeyHints(hints: hints, style: style)
            }
            if form.fields.contains(where: \.isSecret) {
                Button { form.rememberSecrets.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(form.rememberSecrets ? "[x]" : "[ ]").foregroundStyle(form.rememberSecrets ? style.green : style.dim)
                        Text("remember secrets").foregroundStyle(style.dim)
                    }
                    .font(style.small)
                }
                .buttonStyle(.plain)
                Button(revealSecrets ? "hide" : "reveal") { revealSecrets.toggle() }
                    .buttonStyle(.plain).font(style.small).foregroundStyle(style.dim)
            }
            Spacer(minLength: 0)
        }
    }

    private var hints: [(String, String)] {
        let last = form.focus >= form.fields.count - 1
        var h: [(String, String)] = [("enter", last ? "run" : "next")]
        if form.fields.count > 1 { h.append(("tab", "next")); h.append(("shift+tab", "previous")) }
        if form.fields.contains(where: { !$0.choices.isEmpty }) { h.append(("↑↓", "choose")) }
        h.append(("⌥enter", "insert"))
        h.append(("esc", "cancel"))
        return h
    }

    private func handleKey(_ code: UInt16, _ mods: NSEvent.ModifierFlags) -> Bool {
        guard session.snippetForm === form, app.activeSession === session,
              app.mode(for: session) == .terminal, !app.showPalette, app.drawer == nil else { return false }
        let terminalFocused = session.terminalView.window?.firstResponder === session.terminalView
        if form.fields.isEmpty {
            guard terminalFocused, let action = form.previewAction(for: code, modifiers: mods) else { return false }
            form.perform(action, in: session)
            return true
        }
        // Clicking back into the shell leaves forms with editable fields alone.
        guard !terminalFocused else { return false }
        switch code {
        case KeyCode.tab:
            if mods.contains(.shift) { form.previous() } else { form.next() }
            return true
        case _ where KeyCode.isReturn(code):
            if mods.contains(.option) { form.complete(in: session, execute: false) }
            else if mods.contains(.command) { form.complete(in: session, execute: true) }
            else { form.advanceOrRun(in: session) }
            return true
        case KeyCode.escape:
            form.cancel(in: session)
            return true
        case KeyCode.down:
            return form.moveChoice(1)
        case KeyCode.up:
            return form.moveChoice(-1)
        default:
            return false
        }
    }
}
