import SwiftUI
import AppKit

enum LocalLink {
    static func url(_ text: String) -> URL? {
        let candidate = text.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}\"'\u{60},;.<>"))
        if let url = URL(string: candidate), ["http", "https"].contains(url.scheme?.lowercased()),
           url.host != nil
        {
            return url
        }
        guard candidate.range(
            of: #"^(localhost|127\.0\.0\.1|0\.0\.0\.0):[0-9]{1,5}([/?#]|$)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil,
            let url = URL(string: "http://" + candidate), let port = url.port,
            (1 ... 65535).contains(port) else { return nil }
        return url
    }

    @MainActor static func open(_ file: URL, suffix: String = "", reveal: Bool = false) {
        let editor = UserDefaults.standard.string(forKey: "editor") ?? "vscode"
        if !reveal, ["vscode", "cursor"].contains(editor),
           let url = URL(string: editor + "://file" + file.path(percentEncoded: true) + suffix),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil, NSWorkspace.shared.open(url)
        {
            return
        }
        if file.hasDirectoryPath {
            NSWorkspace.shared.open(file)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}

@MainActor @Observable final class RecentFolders {
    static let shared = RecentFolders()
    private(set) var paths: [String]
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paths = defaults.stringArray(forKey: "recentFolders") ?? []
    }

    func remember(_ path: String) {
        guard !path.isEmpty, paths.first != path, !defaults.bool(forKey: "skipFolders") else { return }
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        paths = Array(paths.prefix(25))
        defaults.set(paths, forKey: "recentFolders")
    }

    func clear() {
        paths.removeAll()
        defaults.removeObject(forKey: "recentFolders")
    }
}

extension AppState {
    var localFolder: URL? {
        guard let s = activeSession, s.isLocal, s.systemArguments == nil, let path = s.cwd else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func togglePresentation() {
        guard let window else { return }
        if presenting {
            endPresentation()
            if enteredFullscreen, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        } else if activeSession != nil {
            enteredFullscreen = !window.styleMask.contains(.fullScreen)
            presenting = true
            applyPreferences()
            if enteredFullscreen {
                window.toggleFullScreen(nil)
            }
        }
    }

    func endPresentation() {
        guard presenting else { return }
        presenting = false
        applyPreferences()
    }

    func openFolder(reveal: Bool) {
        if let localFolder {
            LocalLink.open(localFolder, reveal: reveal)
        }
    }
}

struct DeveloperMenu: View {
    let app: AppState
    var body: some View {
        Button("Reveal Folder in Finder") { app.openFolder(reveal: true) }.mapped("Reveal Folder")
            .disabled(app.localFolder == nil)
        Button("Open Folder in Editor") { app.openFolder(reveal: false) }.mapped("Open Folder")
            .disabled(app.localFolder == nil)
        Menu("Recent Directories") {
            ForEach(RecentFolders.shared.paths, id: \.self) { path in
                Button(LocalProcessInfo.abbreviate(path)) {
                    if FileManager.default.fileExists(atPath: path) {
                        app.openLocal(directory: path)
                    } else {
                        app.show(Toast(style: .failure, title: "Directory unavailable", detail: path))
                    }
                }
            }
            Divider()
            Button("Clear Recent Directories") { RecentFolders.shared.clear() }
        }
        Divider()
        Button(app.focusMode ? "Leave Focus Mode" : "Focus Mode") { app.focusMode.toggle() }
            .mapped("Focus Mode").disabled(app.activeSession == nil || app.presenting)
        Button(app.presenting ? "End Presentation" : "Start Presentation") { app.togglePresentation() }
            .mapped("Presentation").disabled(app.activeSession == nil && !app.presenting)
        Button("Scroll to Latest Output") { app.activeSession?.latest() }.mapped("Latest Output")
        Button("Shortcut Cheat Sheet") { app.panel = .cheatSheet }.mapped("Shortcut Cheat Sheet")
    }
}

struct ShortcutSheet: View {
    @State private var filter = ""
    private let gestures = [
        "Close tab": "Middle-click tab",
        "Rename tab": "Double-click tab",
        "Open path or link": "⌘ Click",
        "Copy rectangle": "⌥ Drag",
        "Accept inline suggestion": "→",
        "Complete": "⌃ Space",
        "Insert snippet": "⌥ Return",
    ]
    var body: some View {
        TextField("Search shortcuts and gestures", text: $filter)
        let entries = ShortcutStore.defaults.merging(gestures) { old, _ in old }.keys.sorted()
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(entries.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) },
                        id: \.self)
                { name in
                    HStack {
                        Text(name).lineLimit(1)
                        Spacer()
                        let value = gestures[name] ?? ShortcutStore.shared.value(name)
                        Text(value.isEmpty ? "Unbound" : value.replacingOccurrences(of: "cmd+", with: "⌘")
                            .replacingOccurrences(
                                of: "opt+",
                                with: "⌥"
                            ).replacingOccurrences(of: "shift+", with: "⇧").replacingOccurrences(of: "ctrl+", with: "⌃")
                            .uppercased())
                            .font(.system(.caption, design: .monospaced).weight(.medium))
                            .padding(.horizontal, 7).padding(.vertical, 4).background(.quaternary, in: .rect(cornerRadius: 5))
                    }.padding(.horizontal, 10).padding(.vertical, 4)
                }
            }
        }
    }
}

struct RunningCommand: View {
    let start: Date
    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            if context.date.timeIntervalSince(start) >= 1 {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(Fmt.duration(context.date.timeIntervalSince(start))).monospacedDigit()
                }.help("Command running")
            }
        }
    }
}
