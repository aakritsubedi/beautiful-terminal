import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @AppStorage(Preferences.Keys.theme) private var themeID = TerminalTheme.automaticID
    @AppStorage(Preferences.Keys.appearance) private var appearance = AppAppearance.system.rawValue
    @AppStorage(Preferences.Keys.fontSize) private var fontSize = 13.0
    @AppStorage(Preferences.Keys.autocomplete) private var autocomplete = true
    @AppStorage("stats.showLocal") private var showLocal = true
    @AppStorage(Preferences.Keys.statsInterval) private var statsInterval = 2.0
    @AppStorage(Preferences.Keys.serverIntegration) private var serverIntegration = ShellIntegration.Mode.modernPrompt.rawValue

    var body: some View {
        TabView {
            Form {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { a in Text(a.label).tag(a.rawValue) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("The window follows this setting. The terminal uses the theme below.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Terminal theme") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 12)], spacing: 14) {
                        Button { themeID = TerminalTheme.automaticID } label: {
                            AutomaticSwatch(selected: themeID == TerminalTheme.automaticID)
                        }.buttonStyle(.plain)
                        ForEach(TerminalTheme.all) { t in
                            Button { themeID = t.id } label: {
                                ThemeSwatch(theme: t, selected: themeID == t.id)
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section("Text") {
                    Slider(value: $fontSize, in: 10...20, step: 1) {
                        Text("Font size")
                    } minimumValueLabel: {
                        Text("A").font(.caption)
                    } maximumValueLabel: {
                        Text("A").font(.title3)
                    }
                    Text("\(Int(fontSize)) pt · SF Mono · ⌘+ and ⌘− change it from the terminal")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Appearance", systemImage: "paintpalette") }

            Form {
                Section("Prompt on servers") {
                    Picker("Prompt", selection: $serverIntegration) {
                        ForEach(ShellIntegration.Mode.allCases) { m in Text(m.label).tag(m.rawValue) }
                    }
                    Text(serverIntegrationHint)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Autocomplete") {
                    Toggle("Show suggestions while typing", isOn: $autocomplete)
                    Text("Press ⌃Space to show suggestions at any time. Tab accepts, ↑↓ navigate, Esc dismisses.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Live stats") {
                    Toggle("Show Mac CPU and memory in local tabs", isOn: $showLocal)
                    Picker("Refresh server stats every", selection: $statsInterval) {
                        Text("1 second").tag(1.0)
                        Text("2 seconds").tag(2.0)
                        Text("5 seconds").tag(5.0)
                        Text("10 seconds").tag(10.0)
                    }
                    Text("Stats are collected over your existing SSH connection with a small POSIX shell script. Nothing is installed on the server.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Terminal", systemImage: "terminal") }

            ShellSettingsView()
                .tabItem { Label("Shell", systemImage: "apple.terminal") }

            Form {
                Section("Security") {
                    LabeledContent("Passwords & passphrases") { Text("macOS Keychain") }
                    LabeledContent("Known hosts") {
                        Button("Show in Finder") {
                            let file = HostKeyStore.shared.url
                            if FileManager.default.fileExists(atPath: file.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([file])
                            } else {
                                NSWorkspace.shared.open(file.deletingLastPathComponent())
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Privacy", systemImage: "lock") }
        }
        .frame(width: 600, height: 620)
        .onChange(of: themeID) { app.applyPreferences() }
        .onChange(of: appearance) {
            AppAppearance.apply(appearance)
            app.applyPreferences()
        }
        .onChange(of: fontSize) { app.applyPreferences() }
        .onChange(of: autocomplete) { app.applyPreferences() }
        .onChange(of: statsInterval) { app.applyPreferences() }
    }

    private var serverIntegrationHint: String {
        switch ShellIntegration.Mode(rawValue: serverIntegration) ?? .modernPrompt {
        case .modernPrompt:
            "bash and zsh servers get a two-line prompt with the folder, git branch, run time and exit status. The status bar shows each command's result. Nothing is written to the server. Applies from the next connection."
        case .integrationOnly:
            "Keeps the server's prompt but still reports exit status and the current folder to the status bar. Applies from the next connection."
        case .off:
            "Nothing is typed into the server's shell. The current folder is guessed from cd commands."
        }
    }
}

/// A small terminal preview: a prompt line and the theme's colours.
private struct ThemePreview: View {
    let theme: TerminalTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Text("~/app ").foregroundColor(theme.color(6))
                Text("main").foregroundColor(theme.color(5))
            }
            HStack(spacing: 0) {
                Text("❯ ").foregroundColor(theme.color(2))
                Text("ls").foregroundColor(Color(nsColor: theme.foreground))
            }
            HStack(spacing: 3) {
                ForEach(1..<7, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5).fill(theme.color(i)).frame(width: 9, height: 5)
                }
            }
            .padding(.top, 2)
        }
        .font(.system(size: 10.5, design: .monospaced))
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: theme.background))
    }
}

private struct ThemeSwatch: View {
    let theme: TerminalTheme
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            ThemePreview(theme: theme)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 2.5 : 0.5))
            Text(theme.name).font(.caption.weight(selected ? .semibold : .regular))
        }
        .contentShape(Rectangle())
    }
}

/// "Automatic": dark theme on the left, light on the right.
private struct AutomaticSwatch: View {
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                ThemePreview(theme: TerminalTheme.defaultLight)
                ThemePreview(theme: TerminalTheme.defaultDark)
                    .mask(GeometryReader { g in
                        Path { p in
                            p.move(to: .zero)
                            p.addLine(to: CGPoint(x: g.size.width * 0.62, y: 0))
                            p.addLine(to: CGPoint(x: g.size.width * 0.38, y: g.size.height))
                            p.addLine(to: CGPoint(x: 0, y: g.size.height))
                        }
                    })
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 2.5 : 0.5))
            Text("Automatic").font(.caption.weight(selected ? .semibold : .regular))
        }
        .contentShape(Rectangle())
        .help("\(TerminalTheme.defaultDark.name) in dark mode, \(TerminalTheme.defaultLight.name) in light mode")
    }
}

/// Local shell behaviour and "use as my terminal" integration.
private struct ShellSettingsView: View {
    @AppStorage(Preferences.Keys.startup) private var startup = Preferences.Startup.terminal.rawValue
    @AppStorage(Preferences.Keys.shellPath) private var shellPath = ""
    @AppStorage(Preferences.Keys.newTabDirectory) private var newTabDirectory = Preferences.NewTabDirectory.current.rawValue
    @AppStorage(Preferences.Keys.closeOnCleanExit) private var closeOnCleanExit = true
    @State private var isDefault = DefaultTerminal.isDefault
    @State private var error: String?

    private var loginShell: String { LocalShellLaunch.resolveShell(override: nil, environment: ProcessInfo.processInfo.environment) }

    var body: some View {
        Form {
            Section("Startup") {
                Picker("When Beautiful Term opens", selection: $startup) {
                    Text("Open a terminal tab").tag(Preferences.Startup.terminal.rawValue)
                    Text("Show the hosts page").tag(Preferences.Startup.home.rawValue)
                }
            }
            Section("Shell") {
                TextField("Shell", text: $shellPath, prompt: Text(loginShell))
                    .font(.body.monospaced())
                Text(shellHint)
                    .font(.caption).foregroundStyle(.secondary)
                Picker("New tabs open in", selection: $newTabDirectory) {
                    Text("The current tab's folder").tag(Preferences.NewTabDirectory.current.rawValue)
                    Text("Your home folder").tag(Preferences.NewTabDirectory.home.rawValue)
                }
                Toggle("Close the tab when the shell exits cleanly", isOn: $closeOnCleanExit)
            }
            Section("Default terminal") {
                HStack {
                    if isDefault {
                        Label("Beautiful Term opens ssh:// links and .command scripts", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Theme.success)
                    } else {
                        Text("Open ssh:// links and .command scripts with Beautiful Term instead of Terminal.")
                    }
                    Spacer()
                    if !isDefault {
                        Button("Make Default") { Task { await makeDefault() } }
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.danger)
                }
                Text("In Finder you can also drop a folder on the app icon, or right-click a folder and choose Services › New Beautiful Term Tab at Folder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { isDefault = DefaultTerminal.isDefault }
    }

    private var shellHint: String {
        let trimmed = shellPath.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Leave empty to use your login shell (\(loginShell)). It starts as a login shell, like in Terminal." }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return FileManager.default.isExecutableFile(atPath: expanded)
            ? "New tabs will run \(expanded)."
            : "Not an executable file. New tabs will use \(loginShell) instead."
    }

    private func makeDefault() async {
        do {
            try await DefaultTerminal.makeDefault()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        isDefault = DefaultTerminal.isDefault
    }
}

/// Registers the app with Launch Services as the handler terminals usually own.
enum DefaultTerminal {
    static let contentTypes = ["com.apple.terminal.shell-script", "public.unix-executable"]

    static var isDefault: Bool {
        guard let url = URL(string: "ssh://localhost"),
              let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        return Bundle(url: handler)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    static func makeDefault() async throws {
        let app = Bundle.main.bundleURL
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "ssh")
        for id in contentTypes {
            if let type = UTType(id) { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) }
        }
    }
}
