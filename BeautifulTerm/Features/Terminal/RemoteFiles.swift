import SwiftUI
import Citadel
import NIOCore

struct RemoteFiles: View {
    let session: TerminalSession
    @State private var path = "."
    @State private var files: [SFTPPathComponent] = []
    @State private var hidden = false
    @State private var follow = true
    @State private var error = ""
    @State private var task: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var editName = ""
    @State private var renaming: String?
    @State private var prompt = false
    @State private var editing: URL?
    @State private var editTarget = ""
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button { follow = false; load((path as NSString).deletingLastPathComponent) } label: {
                    Image(systemName: "arrow.up")
                }
                Text(path).lineLimit(1).truncationMode(.head).help(path)
                Spacer()
                Button { load(path) } label: { Image(systemName: "arrow.clockwise") }
                Button { session.filesVisible = false } label: { Image(systemName: "xmark") }
            }
            HStack {
                Toggle("Follow shell", isOn: $follow)
                Toggle("Hidden", isOn: $hidden)
            }
            List(files.filter { hidden || !$0.filename.hasPrefix(".") }, id: \.filename) { file in
                let folder = file.longname.hasPrefix("d") || (file.attributes.permissions ?? 0) & 0o170000 == 0o040000
                let name = file.filename
                HStack {
                    Label(name, systemImage: folder ? "folder" : "doc").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Menu {
                        if folder {
                            Button("Open") { follow = false; load(join(name)) }
                        } else {
                            Button("Download…") { download(name, edit: false) }
                            Button("Edit in TextEdit") { download(name, edit: true) }.disabled(editing != nil)
                        }
                        Button("Rename…") { renaming = name; editName = name; prompt = true }
                        Button("Copy Path") { copyString(join(name)) }
                    } label: { Image(systemName: "ellipsis") }.fixedSize()
                }.contentShape(Rectangle()).onTapGesture(count: 2) {
                    if folder {
                        follow = false; load(join(name))
                    } else {
                        download(name, edit: false)
                    }
                }
            }.disabled(task != nil)
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first, urls.count == 1, url.isFileURL, task == nil else { return false }
                    upload(url, to: join(url.lastPathComponent))
                    return true
                }
            if let editing {
                Button("Upload Edits · \(editing.lastPathComponent)") { upload(editing, to: editTarget) }
                Button("Reveal Local Copy") { NSWorkspace.shared.activateFileViewerSelecting([editing]) }
            }
            if task != nil {
                ProgressView(value: progress)
                Button("Cancel") { task?.cancel() }
            }
            if !error.isEmpty {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Button("Upload…") {
                    let panel = NSOpenPanel()
                    if panel.runModal() == .OK, let url = panel.url {
                        upload(url, to: join(url.lastPathComponent))
                    }
                }
                Button("New Folder…") { editName = ""; renaming = nil; prompt = true }
            }.disabled(task != nil)
        }.padding(12).background(.regularMaterial)
            .alert(renaming == nil ? "New Folder" : "Rename", isPresented: $prompt) {
                TextField("Name", text: $editName)
                Button("Save") {
                    let new = join(editName), old = renaming.map(join)
                    run { client in
                        if let old {
                            try await client.rename(at: old, to: new)
                        } else {
                            try await client.createDirectory(atPath: new)
                        }
                    }
                }.disabled(!Self.valid(editName))
                Button("Cancel", role: .cancel) {}
            }
            .onAppear { load(session.cwd ?? ".") }
            .onChange(of: session.cwd) {
                if follow {
                    load(session.cwd ?? ".")
                }
            }
            .onChange(of: follow) {
                if follow {
                    load(session.cwd ?? ".")
                }
            }
            .onDisappear { task?.cancel() }
    }

    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name
            .contains("\0")
    }

    func join(_ name: String) -> String {
        (path as NSString).appendingPathComponent(name)
    }

    func load(_ target: String) {
        guard task == nil else { return }
        run(path: target) { _ in }
    }

    func run(path target: String? = nil, operation: @escaping @MainActor (SFTPClient) async throws -> Void) {
        guard let conn = session.connection, task == nil else { return }
        let location = target ?? path
        error = ""
        progress = 0
        task = Task {
            defer { task = nil }
            do {
                let (dir, entries) = try await conn.client.withSFTP { client in
                    try await operation(client)
                    try Task.checkCancellation()
                    let dir = try await client.getRealPath(atPath: location)
                    return try await (dir, client.listDirectory(atPath: dir).flatMap(\.components))
                }
                path = dir
                files = entries.filter { Self.valid($0.filename) }.sorted { $0.filename < $1.filename }
            } catch {
                self.error = Task.isCancelled ? "Transfer cancelled. A partial upload may remain." : error
                    .localizedDescription
            }
        }
    }

    func upload(_ url: URL, to remote: String) {
        let exists = remote == editTarget || files.contains { join($0.filename) == remote }
        if exists {
            let alert = NSAlert()
            alert.messageText = "Replace \(remote) on \(session.host.name)?"
            alert.informativeText = "The upload overwrites this file. Interrupting it may leave a partial file."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Replace")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        run { client in
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let length = try file.seekToEnd()
            try file.seek(toOffset: 0)
            try await client.withFile(
                filePath: remote,
                flags: exists ? [.write, .create, .truncate] : [.write, .create, .forceCreate]
            ) { stream in
                var offset: UInt64 = 0
                while let data = try file.read(upToCount: 32768), !data.isEmpty {
                    try Task.checkCancellation()
                    try await stream.write(ByteBuffer(bytes: data), at: offset)
                    offset += UInt64(data.count)
                    let fraction = Double(offset) / Double(max(1, length))
                    await MainActor.run { progress = fraction }
                }
            }
            if url == editing {
                editing = nil; editTarget = ""
            }
        }
    }

    func download(_ name: String, edit: Bool) {
        let destination: URL
        if edit {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do { try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            ) } catch { self.error = error.localizedDescription; return }
            destination = folder.appendingPathComponent(name)
        } else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        }
        let remote = join(name)
        run { client in
            let temp = destination.deletingLastPathComponent().appendingPathComponent(".bt-" + UUID().uuidString)
            guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            defer { try? FileManager.default.removeItem(at: temp) }
            let file = try FileHandle(forWritingTo: temp)
            defer { try? file.close() }
            try await client.withFile(filePath: remote, flags: .read) { stream in
                let length = try await stream.readAttributes().size ?? 0
                var offset: UInt64 = 0
                while true {
                    try Task.checkCancellation()
                    let data = try await stream.read(from: offset, length: 32768)
                    guard data.readableBytes > 0 else { break }
                    try file.write(contentsOf: Data(data.readableBytesView))
                    offset += UInt64(data.readableBytes)
                    let fraction = min(1, Double(offset) / Double(max(length, 1)))
                    await MainActor.run { progress = fraction }
                }
            }
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(
                    destination,
                    withItemAt: temp
                )
            } else {
                try FileManager.default.moveItem(at: temp, to: destination)
            }
            if edit {
                editing = destination
                editTarget = remote
                try await NSWorkspace.shared.open(
                    [destination],
                    withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                    configuration: .init()
                )
            }
        }
    }
}
