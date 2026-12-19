import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct HostEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AppState.self) private var app
    @Query private var allHosts: [Host]

    let host: Host?

    @State private var name = ""
    @State private var hostname = ""
    @State private var port = "22"
    @State private var username = "root"
    @State private var authMethod: AuthMethod = .key
    @State private var password = ""
    @State private var keyPath = "~/.ssh/id_ed25519"
    @State private var passphrase = ""
    @State private var group = ""
    @State private var colorName = HostColor.blue.rawValue
    @State private var defaultDirectory = ""
    @State private var startupCommand = ""
    @State private var tags = ""
    @State private var quickFill = ""
    @State private var quickFillApplied = false
    @State private var detectedKeys: [String] = []
    @State private var showAdvanced = false
    @FocusState private var focus: Field?

    enum Field { case quickFill, name, hostname }

    private var isValid: Bool {
        !hostname.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && Int(port).map { (1...65535).contains($0) } == true
    }

    private var existingGroups: [String] {
        Array(Set(allHosts.compactMap { $0.group }.filter { !$0.isEmpty })).sorted()
    }

    private var hostColor: Color { (HostColor(rawValue: colorName) ?? .blue).color }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 14) {
                        HostIcon(color: hostColor, size: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(host == nil ? "New Host" : (name.isEmpty ? "Edit Host" : name))
                                .font(.system(size: 15, weight: .semibold))
                            Text(preview)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                    if host == nil {
                        LabeledContent("Paste a command") {
                            TextField("Paste a command", text: $quickFill, prompt: Text("ssh -i ~/.ssh/key.pem ubuntu@203.0.113.10"))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .font(.system(size: 12, design: .monospaced))
                                .focused($focus, equals: .quickFill)
                                .onChange(of: quickFill) { applyQuickFill() }
                                .onReturn { focus = .name }
                        }
                        if quickFillApplied {
                            Label("Filled in from the command. Check the details below.", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .symbolRenderingMode(.multicolor)
                        }
                    }
                }

                Section("Server") {
                    TextField("Name", text: $name, prompt: Text(hostname.isEmpty ? "Production API" : hostname))
                        .focused($focus, equals: .name)
                    TextField("Address", text: $hostname, prompt: Text("203.0.113.10 or api.example.com"))
                        .focused($focus, equals: .hostname)
                    TextField("User", text: $username, prompt: Text("root"))
                    TextField("Port", text: $port, prompt: Text("22"))
                }

                Section("Authentication") {
                    Picker("Sign in with", selection: $authMethod) {
                        Text("SSH Key").tag(AuthMethod.key)
                        Text("Password").tag(AuthMethod.password)
                    }
                    .pickerStyle(.segmented)

                    switch authMethod {
                    case .password:
                        SecureField("Password", text: $password,
                                    prompt: Text(host == nil ? "Saved in your Keychain" : "Unchanged"))
                    case .key:
                        LabeledContent("Private key") {
                            HStack(spacing: 6) {
                                Picker("Private key", selection: $keyPath) {
                                    ForEach(keyChoices, id: \.self) { k in
                                        Text(k).tag(k)
                                    }
                                }
                                .labelsHidden()
                                .fixedSize()
                                Button("Choose…", action: chooseKey)
                            }
                        }
                        SecureField("Passphrase", text: $passphrase, prompt: Text("If the key has one"))
                        if !keyExists {
                            Label("No file at \(keyPath)", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                        }
                    }
                }

                Section("Organize") {
                    LabeledContent("Group") {
                        HStack(spacing: 4) {
                            TextField("Group", text: $group, prompt: Text("None"))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                            if !existingGroups.isEmpty {
                                Menu {
                                    ForEach(existingGroups, id: \.self) { g in Button(g) { group = g } }
                                    if !group.isEmpty {
                                        Divider()
                                        Button("None") { group = "" }
                                    }
                                } label: { EmptyView() }
                                    .menuStyle(.button)
                                    .fixedSize()
                            }
                        }
                    }
                    LabeledContent("Color") {
                        HStack(spacing: 7) {
                            ForEach(HostColor.allCases) { c in
                                ColorSwatch(color: c.color, selected: colorName == c.rawValue)
                                    .onTapGesture { colorName = c.rawValue }
                                    .help(c.rawValue.capitalized)
                            }
                        }
                    }
                }

                Section {
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        TextField("Start in folder", text: $defaultDirectory, prompt: Text("/var/www/app"))
                        TextField("Run on connect", text: $startupCommand, prompt: Text("tmux attach || tmux"))
                        TextField("Tags", text: $tags, prompt: Text("web, eu-west"))
                        if authMethod == .key {
                            SecureField("Password for sudo", text: $password, prompt: Text("Optional"))
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if host == nil {
                    Button("Save") { save(connect: false) }
                        .disabled(!isValid)
                    Button("Save & Connect") { save(connect: true) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isValid)
                } else {
                    Button("Save") { save(connect: false) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isValid)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 520, height: 640)
        .onAppear(perform: load)
    }

    private var keyChoices: [String] {
        var keys = detectedKeys
        if !keyPath.isEmpty, !keys.contains(keyPath) { keys.insert(keyPath, at: 0) }
        return keys
    }

    private var keyExists: Bool {
        FileManager.default.fileExists(atPath: SSHConfigImporter.expandTilde(keyPath))
    }

    private var preview: String {
        let h = hostname.isEmpty ? "host" : hostname
        let u = username.isEmpty ? "user" : username
        var parts = ["ssh"]
        if authMethod == .key, !keyPath.isEmpty { parts += ["-i", keyPath] }
        if !port.isEmpty, port != "22" { parts += ["-p", port] }
        parts.append("\(u)@\(h)")
        return parts.joined(separator: " ")
    }

    private func applyQuickFill() {
        guard let t = SSHCommandParser.parse(quickFill) else { quickFillApplied = false; return }
        hostname = t.host
        if let u = t.user { username = u }
        port = String(t.port ?? 22)
        if let key = t.identityFile {
            authMethod = .key
            keyPath = key.hasPrefix("/") ? key.replacingOccurrences(of: NSHomeDirectory(), with: "~") : key
        }
        quickFillApplied = true
    }

    private func load() {
        detectedKeys = SSHKeyFinder.privateKeys()
        guard let host else {
            if let first = detectedKeys.first {
                keyPath = first
                authMethod = .key
            } else {
                authMethod = .password
            }
            focus = .quickFill
            return
        }
        name = host.name
        hostname = host.hostname
        port = String(host.port)
        username = host.username
        authMethod = host.authMethod
        keyPath = host.keyPath ?? detectedKeys.first ?? "~/.ssh/id_ed25519"
        group = host.group ?? ""
        colorName = host.colorName
        defaultDirectory = host.defaultDirectory ?? ""
        startupCommand = host.startupCommand ?? ""
        tags = host.tags.joined(separator: ", ")
        showAdvanced = !defaultDirectory.isEmpty || !startupCommand.isEmpty || !tags.isEmpty
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh")
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a private key"
        if panel.runModal() == .OK, let url = panel.url {
            keyPath = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        }
    }

    private func save(connect: Bool) {
        let trimmedHost = hostname.trimmingCharacters(in: .whitespaces)
        let finalName = name.trimmingCharacters(in: .whitespaces).isEmpty ? trimmedHost : name.trimmingCharacters(in: .whitespaces)
        let tagList = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let target: Host
        if let host {
            target = host
        } else {
            target = Host(name: finalName, hostname: trimmedHost, username: username)
            modelContext.insert(target)
        }
        target.name = finalName
        target.hostname = trimmedHost
        target.port = Int(port) ?? 22
        target.username = username.trimmingCharacters(in: .whitespaces)
        target.authMethod = authMethod
        target.keyPath = authMethod == .key ? keyPath : nil
        target.group = group.trimmingCharacters(in: .whitespaces).isEmpty ? nil : group.trimmingCharacters(in: .whitespaces)
        target.tags = tagList
        target.colorName = colorName
        target.defaultDirectory = defaultDirectory.isEmpty ? nil : defaultDirectory
        target.startupCommand = startupCommand.isEmpty ? nil : startupCommand

        if !password.isEmpty { KeychainStore.set(password, for: KeychainStore.Account.password(host: target.id)) }
        if authMethod == .key {
            if !passphrase.isEmpty { KeychainStore.set(passphrase, for: KeychainStore.Account.passphrase(host: target.id)) }
        } else {
            KeychainStore.delete(KeychainStore.Account.passphrase(host: target.id))
        }
        try? modelContext.save()
        app.hostDidChange(target)
        dismiss()
        if host == nil && connect { app.open(target) }
    }
}

/// A colour choice, like the accent colour picker in System Settings.
struct ColorSwatch: View {
    let color: Color
    let selected: Bool

    var body: some View {
        Circle()
            .fill(color.gradient)
            .frame(width: 16, height: 16)
            .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
            .overlay {
                if selected { Circle().fill(.white).frame(width: 6, height: 6) }
            }
            .contentShape(Circle())
    }
}
