import Foundation
import SwiftUI

struct LauncherRequest: Equatable {
    enum Mode: String { case tab, window, workspace, ssh }
    let mode: Mode
    let value: String
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/com.beautifulssh.app/Launch", isDirectory: true)
    static func accepts(_ url: URL, root: URL = directory) -> Bool {
        url.isFileURL && url.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path &&
            url.lastPathComponent.range(of: #"^request\.[a-zA-Z0-9]{12}$"#, options: .regularExpression) != nil
    }

    static func consume(_ url: URL, root: URL = directory) throws -> Self {
        guard accepts(url, root: root) else { throw CocoaError(.fileReadInvalidFileName) }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600,
              (attrs[.size] as? NSNumber)?.intValue ?? Int.max <= 8192,
              let date = attrs[.creationDate] as? Date, abs(date.timeIntervalSinceNow) < 120
        else {
            throw CocoaError(.fileReadNoPermission)
        }
        let content = try String(contentsOf: url, encoding: .utf8)
        let fields = content.components(separatedBy: "\n")
        guard fields.count == 2, let mode = Mode(rawValue: fields[0]),!fields[1].isEmpty,
              !fields[1].unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try FileManager.default.removeItem(at: url)
        return Self(mode: mode, value: fields[1])
    }
}

extension AppState {
    func handleLauncher(_ url: URL) {
        do {
            let request = try LauncherRequest.consume(url)
            let value = request.value
            switch request.mode {
            case .tab, .window:
                var isDir: ObjCBool = false
                guard value.hasPrefix("/"), FileManager.default.fileExists(atPath: value, isDirectory: &isDir),
                      isDir.boolValue
                else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                let target = request.mode == .window && !sessions.isEmpty ? Desktop.shared.newWindow(blank: true) : self
                target.openLocal(directory: value)
            case .workspace:
                guard let layout = Desktop.shared.workspaces[value] else {
                    show(Toast(style: .failure, title: "Workspace not found", detail: value)); return
                }
                let target = sessions.isEmpty ? self : Desktop.shared.newWindow(blank: true)
                target.restore(layout)
            case .ssh:
                let matches = hosts.filter { $0.name == value || $0.address == value }
                if matches.count == 1, let h = matches.first {
                    open(h)
                } else if matches.isEmpty, Tunnel.valid(value) {
                    systemSSH(value)
                } else {
                    show(Toast(style: .failure, title: "Choose a unique SSH host or config alias", detail: value))
                }
            }
        } catch { show(Toast(style: .failure, title: "Cannot open launcher request", detail: error.localizedDescription)) }
    }
}

struct LauncherSettings: View {
    @State private var message = ""
    var body: some View {
        Section("Command line") {
            Button("Install bterm in ~/.local/bin") {
                guard let script = Bundle.main.url(forResource: "bterm", withExtension: "zsh")
                else { message = "Launcher resource unavailable"; return }
                let target = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/bterm")
                do {
                    try FileManager.default.createDirectory(
                        at: target.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: script)
                    message = "Installed. Run bterm --help to get started."
                } catch { message = error.localizedDescription }
            }
            Text(message
                .isEmpty ? "Open folders, named workspaces and SSH hosts from any shell. Existing files are preserved." :
                message).font(.caption).foregroundStyle(.secondary)
        }
    }
}
