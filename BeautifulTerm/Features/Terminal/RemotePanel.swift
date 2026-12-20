import SwiftUI

struct Tunnel: Codable, Identifiable, Equatable {
    var id = UUID()
    var alias = ""
    var type = "L"
    var port = 8080
    var destination = "localhost"
    var remotePort = 80
    static func valid(_ s: String) -> Bool {
        !s.isEmpty && !s.hasPrefix("-") && s.utf8.count < 256 && s
            .allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-@".contains($0)) }
    }

    var valid: Bool {
        Self.valid(alias) && ["L", "R", "D"].contains(type) && (1 ... 65535)
            .contains(port) && (type == "D" || (Self.valid(destination) && (1 ... 65535).contains(remotePort)))
    }

    var spec: String {
        "127.0.0.1:\(port)" + (type == "D" ? "" : ":\(destination):\(remotePort)")
    }

    var arguments: [String] {
        ["-N", "-o", "ExitOnForwardFailure=yes", "-" + type, spec]
    }
}

struct RemotePanel: View {
    @Environment(AppState.self) var app
    @Environment(\.dismiss) var dismiss
    @AppStorage("sshTimeout") var timeout = 15
    @AppStorage("keepalive") var interval = 30
    @AppStorage("autoRetry") var retry = false
    @AppStorage("tunnels") var saved = Data()
    @State var draft = Tunnel()
    @State var trust = HostKeyStore.shared.fingerprints
    @State var forget: String?
    @State var selected = 0
    var list: [Tunnel] {
        (try? JSONDecoder().decode([Tunnel].self, from: saved)) ?? []
    }

    var body: some View {
        Picker("Section", selection: $selected) {
            Text("OpenSSH").tag(0); Text("Port forwarding").tag(1); Text("Trusted keys").tag(2); Text("Preferences").tag(3)
        }.pickerStyle(.segmented).labelsHidden()
        switch selected {
        case 0:
            Text(
                "Use your SSH agent, certificates, ProxyJump and other ~/.ssh/config options. System SSH uses its own known_hosts file and runs without the native dashboard."
            )
            .foregroundStyle(.secondary)
            HStack {
                TextField("user@host or SSH config alias", text: $draft.alias)
                Button("Connect") { app.systemSSH(draft.alias); dismiss() }.disabled(!Tunnel.valid(draft.alias))
            }
            List(SSHConfigImporter.load()) { e in
                HStack {
                    Text(e.alias).bold()
                    Text(e.hostname).foregroundStyle(.secondary)
                    if let jump = e.proxyJump {
                        Text("via " + jump)
                    }
                    Spacer()
                    Button("Connect") { app.systemSSH(e.alias); dismiss() }.disabled(!Tunnel.valid(e.alias))
                }
            }
        case 1:
            HStack {
                TextField("SSH alias or user@host", text: $draft.alias)
                Picker("Type", selection: $draft.type) {
                    Text("Local").tag("L"); Text("Remote").tag("R"); Text("SOCKS").tag("D")
                }
            }
            HStack {
                Text("127.0.0.1")
                TextField("Port", value: $draft.port, format: .number.grouping(.never))
                if draft.type != "D" {
                    Image(systemName: "arrow.right")
                    TextField("Target", text: $draft.destination)
                    TextField("Port", value: $draft.remotePort, format: .number.grouping(.never))
                }
                Button("Save Tunnel") { saved = (try? JSONEncoder().encode(list + [draft])) ?? saved; draft = Tunnel() }
                    .disabled(!draft.valid)
            }
            Text("Start opens an OpenSSH tab. Authentication and port conflicts appear there. Stop closes that connection.")
                .foregroundStyle(.secondary)
            List(list) { item in
                HStack {
                    Text(item.alias).bold()
                    Text("-" + item.type + " " + item.spec).monospaced()
                    Spacer()
                    if let s = Desktop.shared.all.flatMap(\.sessions)
                        .first(where: { $0.tunnelID == item.id && $0.state.isConnected })
                    {
                        Text("Running").foregroundStyle(.green)
                        Button("Stop") { s.owner?.close(s) }
                    } else {
                        Button("Start") { app.systemSSH(item.alias, tunnel: item); dismiss() }.disabled(!item.valid)
                        Button("Delete", role: .destructive) {
                            saved = (try? JSONEncoder().encode(list.filter { $0.id != item.id })) ?? saved
                        }
                    }
                }
            }
        case 2:
            List(trust.keys.sorted(), id: \.self) { key in
                HStack {
                    VStack(alignment: .leading) {
                        Text(key); Text(trust[key] ?? "").font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Spacer()
                    Button("Forget…") { forget = key }
                }
            }.confirmationDialog(
                "Forget the trusted key for \(forget ?? "")?",
                isPresented: Binding(get: { forget != nil }, set: {
                    if !$0 {
                        forget = nil
                    }
                })
            ) {
                Button("Forget", role: .destructive) {
                    if let forget {
                        HostKeyStore.shared.forget(identity: forget); trust = HostKeyStore.shared.fingerprints
                    }
                }
            }
        default:
            Form {
                Stepper("Connection timeout · \(timeout)s", value: $timeout, in: 3 ... 120)
                Stepper("Keepalive interval · \(interval)s (0 disables)", value: $interval, in: 0 ... 300, step: 5)
                Toggle("Retry dropped native connections once after 5 seconds", isOn: $retry)
                Text("A reconnect starts a new shell. Automatic retries skip saved startup commands.")
                ForEach(app.hosts) { host in HostPreferences(host: host) }
            }.formStyle(.grouped)
        }
        Spacer(minLength: 0)
    }
}

struct HostPreferences: View {
    let host: Host
    @State var disabled = false
    @State var font = 0
    var body: some View {
        Section(host.name) {
            Toggle("Disable autocomplete", isOn: $disabled)
                .onChange(of: disabled) {
                    UserDefaults.standard.set(disabled, forKey: "disable." + host.id.uuidString); TerminalOptionsUI.refresh()
                }
            Stepper(font == 0 ? "Global font size" : "Font · \(font) pt", value: $font, in: 0 ... 28)
                .onChange(of: font) {
                    UserDefaults.standard.set(font, forKey: "size." + host.id.uuidString); TerminalOptionsUI.refresh()
                }
        }.onAppear {
            disabled = UserDefaults.standard.bool(forKey: "disable." + host.id.uuidString)
            font = UserDefaults.standard.integer(forKey: "size." + host.id.uuidString)
        }
    }
}

extension AppState {
    func systemSSH(_ alias: String, tunnel: Tunnel? = nil) {
        guard Tunnel.valid(alias), tunnel?.valid != false else { return }
        let prefs = Preferences.current
        let s = TerminalSession(local: .init(keepOpenOnExit: true), theme: prefs.theme, fontSize: prefs.fontSize)
        s.systemArguments = OpenSSHLaunch.options + (tunnel?.arguments ?? []) + ["--", alias]
        s.tunnelID = tunnel?.id
        s.isPrivate = true
        configure(s, prefs: prefs)
        s.autocompleteEnabled = false
        add(s)
    }
}

enum OpenSSHLaunch {
    static var options: [String] {
        let defaults = UserDefaults.standard
        return ["-o", "ConnectTimeout=\(defaults.object(forKey: "sshTimeout") as? Int ?? 15)",
                "-o", "ServerAliveInterval=\(defaults.object(forKey: "keepalive") as? Int ?? 30)"]
    }

    static func arguments(_ host: HostSnapshot) -> [String]? {
        guard (1 ... 65535).contains(host.port), Tunnel.valid(host.hostname), Tunnel.valid(host.username),
              !host.hostname.contains("@") else { return nil }
        return options + ["-p", String(host.port), "-l", host.username, "--", host.hostname]
    }
}
