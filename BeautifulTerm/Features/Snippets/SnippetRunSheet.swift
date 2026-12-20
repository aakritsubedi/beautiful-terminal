import SwiftUI

/// "Fill in the blanks" form for a snippet, with a live preview of the final command.
struct SnippetRunSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AppState.self) private var app
    let request: SnippetRunRequest

    @State private var values: [String: String] = [:]
    @State private var rememberSecrets = false
    @State private var targetSessionID: UUID?
    @State private var revealSecrets = false
    @FocusState private var focusedField: String?

    private var template: Template { request.snippet.template }
    private var targetSession: TerminalSession? {
        app.sessions.first { $0.id == targetSessionID } ?? request.session ?? app.sessions.first
    }
    private var hostContext: SnippetRenderer.HostContext? { targetSession?.host.context }
    private var missing: [String] { SnippetRenderer.missing(template, values: values) }
    private var rendered: String { SnippetRenderer.render(template, values: values, host: hostContext) }
    private var preview: String { SnippetRenderer.render(template, values: values, host: hostContext, maskSecrets: !revealSecrets) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if template.inputVariables.isEmpty {
                        Label("This snippet has no variables.", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(template.inputVariables) { v in
                        field(for: v)
                    }
                    if template.inputVariables.contains(where: \.isSecret) {
                        Toggle("Remember secret values in Keychain", isOn: $rememberSecrets)
                            .toggleStyle(.checkbox)
                            .font(.callout)
                    }
                }
                .padding(20)
            }
            .frame(maxHeight: 360)

            previewBox
            Divider()
            footer
        }
        .frame(width: 580)
        .onAppear(perform: load)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "curlybraces")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(request.snippet.name).font(.headline)
                if let d = request.snippet.detail { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if app.sessions.count > 1 {
                Picker("Run on", selection: Binding(get: { targetSession?.id }, set: { targetSessionID = $0 })) {
                    ForEach(app.sessions) { s in Text(s.host.name).tag(Optional(s.id)) }
                }
                .frame(width: 180)
            } else if let s = targetSession {
                Label(s.host.name, systemImage: "server.rack").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private func field(for v: TemplateVariable) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(v.label).font(.callout.weight(.medium))
                Text(v.name).font(.caption.monospaced()).foregroundStyle(.tertiary)
                if v.isSecret { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(Theme.warning) }
                if v.isRaw { Text("raw").font(.caption2).foregroundStyle(.tertiary) }
            }
            let binding = Binding(get: { values[v.name] ?? "" }, set: { values[v.name] = $0 })
            if !v.choices.isEmpty {
                ChoicePicker(choices: v.choices, selection: binding)
            } else if v.isSecret {
                SecureField(v.defaultValue ?? "", text: binding)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: v.name)
                    .onReturn(advance)
            } else {
                TextField(v.defaultValue ?? v.label, text: binding)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .focused($focusedField, equals: v.name)
                    .onReturn(advance)
            }
        }
    }

    private var previewBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PREVIEW").font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                Spacer()
                if template.variables.contains(where: \.isSecret) {
                    Button(revealSecrets ? "Hide secrets" : "Reveal secrets") { revealSecrets.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
            }
            HStack(alignment: .top, spacing: 8) {
                Text("$").foregroundStyle(Theme.success)
                Text(preview).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(Color(nsColor: TerminalTheme.current.foreground))
            .padding(12)
            .background(Color(nsColor: TerminalTheme.current.background), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if !missing.isEmpty {
                Label("Fill in: \(missing.joined(separator: ", "))", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
    }

    private var footer: some View {
        HStack {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(rendered, forType: .string)
                finish()
                app.show(Toast(style: .success, title: "Copied to clipboard"))
            } label: { Label("Copy", systemImage: "doc.on.doc") }
                .disabled(!missing.isEmpty)
            Button {
                targetSession?.insertCommand(rendered, execute: false, sensitive: template.inputVariables.contains { $0.isSecret })
                finish()
            } label: { Label("Insert", systemImage: "text.insert") }
                .disabled(!missing.isEmpty || targetSession?.state.isConnected != true)
                .help("Type into the terminal without pressing Enter")
            Button {
                targetSession?.insertCommand(rendered, execute: true, sensitive: template.inputVariables.contains { $0.isSecret })
                if let s = targetSession { app.modes[s.id] = .terminal; app.selection = .session(s.id) }
                finish()
            } label: { Label("Run", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!missing.isEmpty || targetSession?.state.isConnected != true)
        }
        .padding(16)
    }

    private func load() {
        targetSessionID = request.session?.id ?? app.activeSession?.id ?? app.sessions.first?.id
        var initial = SnippetValueMemory.load(snippet: request.snippet.id, host: targetSession?.host.id, template: template)
        for v in template.inputVariables where (initial[v.name] ?? "").isEmpty {
            initial[v.name] = v.defaultValue ?? ""
        }
        values = initial
        rememberSecrets = template.inputVariables.contains { v in
            v.isSecret && KeychainStore.get(KeychainStore.Account.snippetSecret(snippet: request.snippet.id, host: targetSession?.host.id, variable: v.name)) != nil
        }
        focusedField = template.inputVariables.first { $0.choices.isEmpty }?.name
    }

    private func advance() {
        let fields = template.inputVariables.filter { $0.choices.isEmpty }.map(\.name)
        if let current = focusedField, let i = fields.firstIndex(of: current), i + 1 < fields.count {
            focusedField = fields[i + 1]
        } else if missing.isEmpty, targetSession?.state.isConnected == true {
            targetSession?.insertCommand(rendered, execute: true, sensitive: template.inputVariables.contains { $0.isSecret })
            finish()
        }
    }

    private func finish() {
        SnippetValueMemory.save(snippet: request.snippet.id, host: targetSession?.host.id, template: template,
                                values: values, rememberSecrets: rememberSecrets)
        request.snippet.useCount += 1
        request.snippet.lastUsedAt = .now
        try? modelContext.save()
        dismiss()
    }
}

/// Segmented control for a few choices, a menu for many. Keeps a remembered
/// value visible even if it's no longer one of the choices.
private struct ChoicePicker: View {
    let choices: [String]
    @Binding var selection: String

    private var options: [String] {
        selection.isEmpty || choices.contains(selection) ? choices : choices + [selection]
    }

    var body: some View {
        if options.count <= 4 && options.joined().count < 48 {
            Picker("", selection: $selection) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } else {
            Picker("", selection: $selection) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }
}
