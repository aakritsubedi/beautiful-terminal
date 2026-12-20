import SwiftUI

struct TerminalOptionsUI: View {
    @AppStorage("family") var family = ""
    @AppStorage("ligatures") var ligatures = false
    @AppStorage("bold") var bold = false
    @AppStorage("cursor") var cursor = "Block"
    @AppStorage("blink") var blink = false
    @AppStorage("hideScroll") var hideScroll = false
    @AppStorage("horizontal") var horizontal = 10.0
    @AppStorage("vertical") var vertical = 8.0
    @AppStorage("opacity") var opacity = 1.0
    @AppStorage("contrast") var contrast = false
    @AppStorage("spacing") var spacing = 1.0
    @AppStorage("height") var height = 1.0
    @Environment(AppState.self) var app
    static func font(_ size: CGFloat) -> NSFont {
        let d = UserDefaults.standard
        let base = NSFont(name: d.string(forKey: "family") ?? "", size: size) ?? NSFont.monospacedSystemFont(
            ofSize: size,
            weight: .regular
        )
        var f = d.bool(forKey: "bold") ? NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask) : base
        let settings: [[NSFontDescriptor.FeatureKey: Int]] = [
            [
                .typeIdentifier: kLigaturesType,
                .selectorIdentifier: d.bool(forKey: "ligatures") ? kCommonLigaturesOnSelector : kCommonLigaturesOffSelector,
            ],
            [
                .typeIdentifier: kLigaturesType,
                .selectorIdentifier: d
                    .bool(forKey: "ligatures") ? kContextualLigaturesOnSelector : kContextualLigaturesOffSelector,
            ],
        ]
        f = NSFont(descriptor: f.fontDescriptor.addingAttributes([.featureSettings: settings]), size: size) ?? f
        let x = d.double(forKey: "spacing"), y = d.double(forKey: "height")
        if (x == 0 || x == 1) && (y == 0 || y == 1) {
            return f
        }
        var matrix = AffineTransform()
        matrix.m11 = x == 0 ? 1 : x
        matrix.m22 = y == 0 ? 1 : y
        return NSFont(descriptor: f.fontDescriptor, textTransform: matrix) ?? f
    }

    static func color(_ key: String) -> NSColor? {
        guard let v = UserDefaults.standard.array(forKey: key) as? [Double], v.count == 3 else { return nil }
        return NSColor(srgbRed: v[0], green: v[1], blue: v[2], alpha: 1)
    }

    static func foreground(_ theme: TerminalTheme) -> NSColor {
        if UserDefaults.standard.bool(forKey: "contrast") {
            let bg = (color("backgroundColor") ?? theme.background).usingColorSpace(.sRGB) ?? .black
            return bg.redComponent * 0.299 + bg.greenComponent * 0.587 + bg.blueComponent * 0.114 > 0.5 ? .black : .white
        }
        return color("foregroundColor") ?? theme.foreground
    }

    static func refresh() {
        for app in Desktop.shared.all {
            app.applyPreferences()
            let value = UserDefaults.standard.double(forKey: "opacity")
            app.window?.alphaValue = value == 0 ? 1 : max(0.65, value)
            app.styleRevision += 1
        }
    }

    var body: some View {
        Section("Typography") {
            Picker("Font", selection: $family) {
                Text("System Mono").tag("")
                ForEach(
                    NSFontManager.shared.availableFontFamilies
                        .filter {
                            NSFont(name: $0, size: 13)?.isFixedPitch == true || $0.lowercased().contains("mono") || $0
                                .contains("Nerd")
                        },
                    id: \.self
                ) { Text($0).tag($0) }
            }
            Toggle("Bold text", isOn: $bold)
            Toggle("Ligatures where supported", isOn: $ligatures)
            Slider(value: $spacing, in: 0.85 ... 1.3, step: 0.05) { Text("Glyph width") }
            Slider(value: $height, in: 0.9 ... 1.5, step: 0.05) { Text("Glyph height") }
            Picker("Cursor", selection: $cursor) { ForEach(["Block", "Underline", "Bar"], id: \.self) { Text($0) } }
            Toggle("Blink cursor", isOn: $blink)
            Toggle("Hide scrollbars", isOn: $hideScroll)
            Slider(value: $horizontal, in: 0 ... 32) { Text("Side padding") }
            Slider(value: $vertical, in: 0 ... 32) { Text("Vertical padding") }
            Slider(value: $opacity, in: 0.65 ... 1) { Text("Window opacity") }
            Toggle("High contrast text", isOn: $contrast)
            let theme = Preferences.current.theme
            ForEach(["foregroundColor", "backgroundColor", "selectionColor"], id: \.self) { key in
                ColorPicker(key.replacingOccurrences(of: "Color", with: "").capitalized, selection: Binding(get: {
                    Color(nsColor: Self
                        .color(key) ??
                        (key == "selectionColor" ? theme.selection : key == "backgroundColor" ? theme.background : theme
                            .foreground))
                }, set: { value in
                    if let c = NSColor(value).usingColorSpace(.sRGB) {
                        UserDefaults.standard.set([c.redComponent, c.greenComponent, c.blueComponent], forKey: key)
                        Self.refresh()
                    }
                }), supportsOpacity: false)
            }
            Button("Use Theme Colors") {
                for key in ["foregroundColor", "backgroundColor", "selectionColor"] {
                    UserDefaults.standard.removeObject(forKey: key)
                }
                Self.refresh()
            }
            Text("❯ git status\nOn branch main").font(Font(Self.font(Preferences.current.fontSize)))
                .foregroundStyle(Color(nsColor: Self.foreground(theme))).padding().frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )
                .background(Color(nsColor: Self.color("backgroundColor") ?? theme.background))
                .clipShape(.rect(cornerRadius: 8)).id(app.styleRevision)
        }
        .onChange(
            of: "\(ligatures)\(family)\(bold)\(cursor)\(blink)\(hideScroll)\(horizontal)\(vertical)\(opacity)\(contrast)\(spacing)\(height)"
        ) {
            Self.refresh()
        }
    }
}

struct BehaviorOptions: View {
    @Environment(AppState.self) var app
    @AppStorage("delay") var delay = 65
    @AppStorage("scrollback") var lines = 10000
    @AppStorage("noGhost") var ghost = false
    @AppStorage("compactToolbar") var compact = true
    @AppStorage("nativeTab") var tab = false
    @AppStorage("disableHooks") var hooks = false
    @AppStorage("trimPaste") var trim = false
    @AppStorage("copySelection") var copy = false
    @AppStorage("bell") var bell = "off"
    @AppStorage("editor") var editor = "vscode"
    var body: some View {
        Section("Interaction") {
            Button("Edit Keyboard Shortcuts…") { app.panel = .shortcuts }
            Picker("Scrollback", selection: $lines) {
                ForEach([1000, 5000, 10000, 50000, 100_000], id: \.self) { Text("\($0) lines") }
            }
            .onChange(of: lines) { TerminalOptionsUI.refresh() }
            Toggle("Disable local shell hooks for new tabs", isOn: $hooks)
            Picker("Terminal bell", selection: $bell) {
                Text("Off").tag("off"); Text("Sound").tag("sound"); Text("Flash pane").tag("visual"); Text("Both").tag("both")
            }
            Toggle("Compact toolbar", isOn: $compact)
            Toggle("Copy on selection", isOn: $copy)
            Toggle("Strip trailing newlines on paste", isOn: $trim)
            Picker("Open paths with", selection: $editor) {
                Text("VS Code").tag("vscode"); Text("Cursor").tag("cursor"); Text("Finder").tag("finder")
            }
        }
        Section("Suggestions") {
            Stepper("Delay · \(delay) ms", value: $delay, in: 0 ... 500, step: 5)
            Toggle("Keep Tab for the shell", isOn: $tab)
            Toggle("Hide inline suggestions", isOn: $ghost)
            DisclosureGroup("Sources") {
                ForEach(["command", "subcommand", "option", "argument", "file", "folder", "history", "snippet"], id: \.self) {
                    SourceToggle(source: $0)
                }
            }
        }
    }
}

struct SourceToggle: View {
    let source: String
    @State private var hidden = false
    var body: some View {
        Toggle(
            source.capitalized,
            isOn: Binding(
                get: { !hidden },
                set: { hidden = !$0; UserDefaults.standard.set(hidden, forKey: "hide." + source) }
            )
        )
        .onAppear { hidden = UserDefaults.standard.bool(forKey: "hide." + source) }
    }
}

struct PrivacyOptions: View {
    @AppStorage("skipFolders") var skipFolders = false
    @AppStorage("retention") var days = 0
    @AppStorage("exclude") var exclusions = ""
    @AppStorage("clipboardWrites") var writes = false
    @AppStorage("importHistory") var history = false
    var body: some View {
        Section("History & clipboard") {
            Picker("Keep app history", selection: $days) { Text("Until cleared").tag(0); ForEach(
                [1, 7, 30, 90, 365],
                id: \.self
            ) { Text("\($0) days") } }
            TextField("Exclude commands containing", text: $exclusions, prompt: Text("Comma-separated terms"))
            Toggle("Disable recent directories", isOn: $skipFolders)
                .onChange(of: skipFolders) {
                    if skipFolders {
                        RecentFolders.shared.clear()
                    }
                }
            Toggle("Suggest from zsh history in new tabs", isOn: $history)
            Toggle("Allow terminal programs to write the clipboard", isOn: $writes)
            Text(
                "Private tabs skip app history and restoration. Shells maintain their own history. Expired entries are removed on launch."
            )
            .font(.caption)
        }
        .onChange(of: exclusions) { for app in Desktop.shared.all {
            for s in app.sessions {
                app.populateHistory(s)
            }
        } }
        .onChange(of: history) {
            for app in Desktop.shared.all {
                for s in app.sessions where s.isLocal {
                    app.populateHistory(s)
                }
            }
        }
    }
}
