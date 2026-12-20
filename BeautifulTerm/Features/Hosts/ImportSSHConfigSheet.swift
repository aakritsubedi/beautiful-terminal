import SwiftUI
import SwiftData

struct ImportSSHConfigSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var existing: [Host]

    @State private var entries: [SSHConfigEntry] = []
    @State private var selected = Set<String>()
    @State private var loaded = false
    @State private var preferSystem = false

    private func alreadyImported(_ e: SSHConfigEntry) -> Bool {
        existing.contains { ($0.hostname == e.hostname || ($0.authMethod == .openSSH && $0.hostname == e.alias)) && $0.username == (e.user ?? NSUserName()) && $0.port == (e.port ?? 22) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Import from SSH Config").font(.title3.weight(.semibold))
                Text(SSHConfigImporter.defaultPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            if entries.isEmpty && loaded {
                ContentUnavailableView("No hosts found", systemImage: "doc.text.magnifyingglass",
                                       description: Text("We couldn't find any concrete Host entries in your SSH config."))
                    .frame(maxHeight: .infinity)
            } else {
                List(entries) { e in
                    let imported = alreadyImported(e)
                    Toggle(isOn: Binding(
                        get: { selected.contains(e.id) },
                        set: { if $0 { selected.insert(e.id) } else { selected.remove(e.id) } })
                    ) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.alias).font(.body.weight(.medium))
                                Text("\(e.user ?? NSUserName())@\(e.hostname)\(e.port.map { ":\($0)" } ?? "")")
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if e.proxyJump != nil { Text("OpenSSH · Jump host").font(.caption) }
                            if let key = e.identityFile {
                                Label((key as NSString).lastPathComponent, systemImage: "key.fill")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if imported {
                                Text("Imported").font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(imported)
                }
            }

            Divider()

            HStack {
                Toggle("Use OpenSSH for all", isOn: $preferSystem)
                Text("\(selected.count) selected").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") { importSelected() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 540, height: 520)
        .task {
            entries = SSHConfigImporter.load()
            selected = Set(entries.filter { !alreadyImported($0) }.map(\.id))
            loaded = true
        }
    }

    private func importSelected() {
        let defaultKey = NSHomeDirectory() + "/.ssh/id_ed25519"
        let colors = HostColor.allCases
        for (i, e) in entries.enumerated() where selected.contains(e.id) {
            let keyPath = e.identityFile ?? (FileManager.default.fileExists(atPath: defaultKey) ? defaultKey : nil)
            let system = preferSystem || e.proxyJump != nil
            let host = Host(
                name: e.alias, hostname: system ? e.alias : e.hostname, port: e.port ?? 22, username: e.user ?? NSUserName(),
                authMethod: system ? .openSSH : (keyPath != nil ? .key : .password),
                keyPath: keyPath?.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                group: "Imported", colorName: colors[i % colors.count].rawValue)
            modelContext.insert(host)
        }
        try? modelContext.save()
        dismiss()
    }
}
