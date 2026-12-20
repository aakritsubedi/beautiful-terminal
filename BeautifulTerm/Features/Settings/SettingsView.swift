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

    private enum Page: String, CaseIterable {
        case appearance = "Appearance"
        case terminal = "Terminal"
        case shell = "Shell"
        case privacy = "Privacy"

        var symbol: String {
            switch self {
            case .appearance: "paintpalette"
            case .terminal: "terminal"
            case .shell: "chevron.left.forwardslash.chevron.right"
            case .privacy: "lock"
            }
        }
    }

    @State private var page = Page.appearance
    @State private var hoveredPage: Page?
    @Namespace private var tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var drawerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings").font(.title3.weight(.semibold))
                Spacer()
                Button("Close Settings", systemImage: "xmark") { app.drawer = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("Close Settings (Esc)")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            ViewThatFits(in: .horizontal) {
                navigation(showIcons: true)
                navigation(showIcons: false)
            }
            .padding(.horizontal, 20)

            content
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($drawerFocused)
        .onAppear { drawerFocused = true }
        .onKeyPress(.escape) {
            app.drawer = nil
            return .handled
        }
        .onChange(of: themeID) { TerminalOptionsUI.refresh() }
        .onChange(of: fontSize) { TerminalOptionsUI.refresh() }
        .onChange(of: autocomplete) { TerminalOptionsUI.refresh() }
        .onChange(of: statsInterval) { TerminalOptionsUI.refresh() }
    }

    private func navigation(showIcons: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Page.allCases, id: \.self) { item in
                let selected = page == item
                Button {
                    page = item
                } label: {
                    HStack(spacing: 6) {
                        if showIcons {
                            Image(systemName: item.symbol)
                        }
                        Text(item.rawValue)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    .foregroundStyle(selected || hoveredPage == item ? .primary : .secondary)
                    .background(hoveredPage == item ? Theme.hover : .clear, in: .rect(cornerRadius: 7))
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) {
                        if selected {
                            Capsule()
                                .fill(Theme.accent)
                                .frame(height: 2)
                                .matchedGeometryEffect(id: "selection", in: tabs)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onHover { inside in
                    if inside { hoveredPage = item }
                    else if hoveredPage == item { hoveredPage = nil }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: page)
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .appearance:
            Form {
                Section {
                    HStack(spacing: 12) {
                        ForEach(AppAppearance.allCases) { option in
                            Button { appearance = option.rawValue } label: {
                                AppearanceChoice(option: option, selected: appearance == option.rawValue)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.label)
                            .accessibilityAddTraits(appearance == option.rawValue ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text("Window appearance and terminal theme can be set independently.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Terminal theme") {
                    ThemeImporter(selected:$themeID)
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
                TerminalOptionsUI()
                Section("Text") {
                    Slider(value: $fontSize, in: 10...20, step: 1) {
                        Text("Font size")
                    } minimumValueLabel: {
                        Text("A").font(.caption)
                    } maximumValueLabel: {
                        Text("A").font(.title3)
                    }
                    Text("\(Int(fontSize)) pt · ⌘+ and ⌘− zoom the focused pane")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .terminal:
            Form {
                Section("Prompt on servers") {
                    Picker("Prompt", selection: $serverIntegration) {
                        ForEach(ShellIntegration.Mode.allCases) { m in Text(m.label).tag(m.rawValue) }
                    }
                    Text(serverIntegrationHint)
                        .font(.caption).foregroundStyle(.secondary)
                }
                BehaviorOptions()
                LauncherSettings()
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
        case .shell:
            ShellSettingsView()
        case .privacy:
            Form {
                Section("Updates") {
                    Toggle("Automatically check for updates", isOn: Binding(
                        get: { Updates.shared.automatic },
                        set: { Updates.shared.setAutomatic($0) }
                    ))
                    Text("Checks GitHub for new releases. Downloads start only when you choose Download.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                PrivacyOptions()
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
        }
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

/// A miniature window shows the sidebar and content in each appearance.
private struct AppearanceChoice: View {
    let option: AppAppearance
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 7) {
            window(dark: option == .dark)
                .overlay {
                    if option == .system {
                        window(dark: true)
                            .mask { HStack(spacing: 0) { Color.clear; Color.black } }
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? Theme.accent : .primary.opacity(hovering ? 0.35 : 0.1),
                                      lineWidth: selected ? 2 : 1)
                }
            HStack(spacing: 4) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                }
                Text(option == .system ? "System" : option.label)
            }
            .font(.system(size: 11, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected || hovering ? .primary : .secondary)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private func window(dark: Bool) -> some View {
        let ink = dark ? Color.white : Color.black
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 3) {
                    ForEach(0..<3) { _ in Circle().frame(width: 4, height: 4) }
                }
                Capsule().fill(Theme.accent.opacity(0.65)).frame(width: 24, height: 5)
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink.opacity(0.32))
            .padding(7)
            .background(ink.opacity(0.07))

            VStack(alignment: .leading, spacing: 5) {
                Capsule().frame(width: 24, height: 4)
                Capsule().frame(height: 3).opacity(0.5)
                Capsule().frame(height: 3).opacity(0.5)
            }
            .foregroundStyle(ink.opacity(0.25))
            .padding(.trailing, 9)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .background(Color(white: dark ? 0.16 : 0.98))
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
                Picker("On launch", selection: $startup) {
                    Text("Open a terminal tab").tag(Preferences.Startup.terminal.rawValue)
                    Text("Show the hosts page").tag(Preferences.Startup.home.rawValue)
                }
            }
            Section("Shell") {
                TextField("Shell", text: $shellPath, prompt: Text(loginShell))
                    .font(.body.monospaced())
                Text(shellHint)
                    .font(.caption).foregroundStyle(.secondary)
                Picker("New tabs", selection: $newTabDirectory) {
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
