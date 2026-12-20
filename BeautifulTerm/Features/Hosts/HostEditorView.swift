import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct HostEditorView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AppState.self) private var app
    @Query private var savedGroups: [ServerGroup]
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

    private enum TestResult {
        case success
        case failed(String)
        case verify(HostKeyPrompt)
    }

    @State private var testTask: Task<Void, Never>?
    @State private var result: TestResult?
    private var testing: Bool { testTask != nil }

    private var address: String { hostname.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var user: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sameLogin: Bool {
        guard let host else { return false }
        return host.hostname == address && host.username == user && host.port == Int(port)
            && host.authMethod == authMethod
    }

    private var isValid: Bool {
        !address.isEmpty && !user.isEmpty && (authMethod != .openSSH || (Tunnel.valid(address) && Tunnel.valid(user)))
            && Int(port).map { (1 ... 65535).contains($0) } == true
    }

    private var existingGroups: [String] {
        ServerGroup.names(savedGroups, hosts: allHosts)
    }

    private var hostColor: Color { (HostColor(rawValue: colorName) ?? .blue).color }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HostIcon(color: hostColor, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(host == nil ? "New Host" : "Edit Host").font(.title3.weight(.semibold))
                    Text(preview)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(preview)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 4)
                Button("Cancel", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Cancel (Esc)")
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)

            Form {
                if host == nil {
                    Section {
                        LabeledContent("Paste a command") {
                            TextField("Paste a command", text: $quickFill, prompt: Text("ssh user@example.com"))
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
                    TextField("Name", text: $name, prompt: Text(hostname.isEmpty ? "My server" : hostname))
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
                        Text("OpenSSH").tag(AuthMethod.openSSH)
                    }
                    .pickerStyle(.segmented)

                    switch authMethod {
                    case .openSSH:
                        Text("Uses your SSH agent and ~/.ssh/config. Enter the config alias as the address to use jump hosts or certificates. User and port above override the config. Native dashboard, SFTP and startup commands are unavailable.")
                            .font(.caption).foregroundStyle(.secondary)
                    case .password:
                        SecureField("Password", text: $password,
                                    prompt: Text(sameLogin ? "Unchanged" : "Enter password"))
                    case .key:
                        LabeledContent("Private key") {
                            HStack(spacing: 6) {
                                Picker("Private key", selection: $keyPath) {
                                    ForEach(keyChoices, id: \.self) { k in
                                        Text(k).tag(k)
                                    }
                                }
                                .labelsHidden()
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(keyPath)
                                Button("Choose…", action: chooseKey).fixedSize()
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
                                } label: { Image(systemName: "folder") }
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
                        if authMethod != .openSSH {
                            TextField("Start in folder", text: $defaultDirectory, prompt: Text("/var/www/app"))
                            TextField("Run on connect", text: $startupCommand, prompt: Text("tmux attach || tmux"))
                        }
                        TextField("Tags", text: $tags, prompt: Text("web, eu-west"))
                        if authMethod == .key {
                            SecureField("Password for sudo", text: $password, prompt: Text("Optional"))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .disabled(testing)

            VStack(alignment: .leading, spacing: 12) {
                testFeedback
                HStack(spacing: 8) {
                    if testing {
                        ProgressView().controlSize(.small)
                        Button("Stop Test") { stopTest() }
                    } else {
                        if authMethod != .openSSH { Button("Test Connection") { test() }.disabled(!isValid) }
                    }
                    Spacer(minLength: 0)
                    if host == nil {
                        Button("Save") { save(connect: false) }
                            .disabled(!isValid || testing)
                        Button("Save & Connect") { save(connect: true) }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!isValid || testing)
                    } else {
                        Button("Save") { save(connect: false) }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!isValid || testing)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .onAppear(perform: load)
        .onDisappear(perform: stopTest)
        .onChange(of: [hostname, username, port, authMethod.rawValue, password, keyPath, passphrase]) {
            stopTest()
        }
    }

    @ViewBuilder
    private var testFeedback: some View {
        switch result {
        case .success:
            Label("SSH authentication succeeded.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
        case .verify(let prompt):
            VStack(alignment: .leading, spacing: 6) {
                let changed = prompt.previousFingerprint != nil
                Label(changed ? "Server key changed" : "Verify server identity", systemImage: "lock.shield")
                    .font(.headline)
                    .foregroundStyle(changed ? Theme.danger : .primary)
                Text("Confirm the \(prompt.keyType) fingerprint for \(HostKeyStore.identity(host: prompt.host, port: prompt.port)) with the server administrator before continuing.")
                Text(prompt.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                if let previous = prompt.previousFingerprint {
                    Text("Previous key: \(previous)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel Test") { result = nil }
                    Button("Trust Once & Test") { test(approval: prompt) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }

    private func stopTest() {
        testTask?.cancel()
        testTask = nil
        result = nil
    }

    private func dismiss() {
        stopTest()
        app.drawer = nil
    }

    private func test(approval: HostKeyPrompt? = nil) {
        guard isValid, let port = Int(port), !testing else { return }
        let draft = HostSnapshot(id: host?.id ?? UUID(), name: name, hostname: address,
                                 port: port, username: user, authMethod: authMethod,
                                 keyPath: authMethod == .key ? keyPath : nil, colorName: colorName)
        // Never forward a saved password to a different endpoint or account.
        var secret = authMethod == .password ? password : passphrase
        if secret.isEmpty, let host, sameLogin {
            if authMethod == .password {
                secret = KeychainStore.get(KeychainStore.Account.password(host: host.id)) ?? ""
            } else if keyPath == host.keyPath {
                secret = KeychainStore.get(KeychainStore.Account.passphrase(host: host.id)) ?? ""
            }
        }
        if authMethod == .password && secret.isEmpty {
            result = .failed("Enter a password to test this connection.")
            return
        }
        result = nil
        testTask = Task {
            do {
                let prompt = try await HostConnectionTest.run(
                    host: draft, password: draft.authMethod == .password ? secret : nil,
                    passphrase: draft.authMethod == .key ? secret : nil, approval: approval)
                guard !Task.isCancelled else { return }
                result = prompt.map(TestResult.verify) ?? .success
            } catch {
                guard !Task.isCancelled else { return }
                result = .failed(TerminalSession.describe(error))
            }
            testTask = nil
        }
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
        focus = .name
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
        let trimmedHost = address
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
        target.username = user
        target.authMethod = authMethod
        target.keyPath = authMethod == .key ? keyPath : nil
        let trimmedGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        target.group = trimmedGroup.isEmpty ? nil : ServerGroup.match(trimmedGroup, in: existingGroups) ?? trimmedGroup
        if let name = target.group, !savedGroups.contains(where: { $0.name == name }) {
            modelContext.insert(ServerGroup(name))
        }
        target.tags = tagList
        target.colorName = colorName
        target.defaultDirectory = defaultDirectory.isEmpty ? nil : defaultDirectory
        target.startupCommand = startupCommand.isEmpty ? nil : startupCommand

        if authMethod != .openSSH, !password.isEmpty { KeychainStore.set(password, for: KeychainStore.Account.password(host: target.id)) }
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
