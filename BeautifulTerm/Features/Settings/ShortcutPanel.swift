import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class ShortcutStore {
    static let shared = ShortcutStore()
    var keys = UserDefaults.standard.dictionary(forKey: "keyMap") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(keys, forKey: "keyMap") }
    }

    static let defaults: [String: String] = [
        "Find Next": "cmd+g", "Find Previous": "cmd+shift+g",
        "Focus Mode": "cmd+shift+f", "Presentation": "cmd+opt+return",
        "Latest Output": "cmd+shift+↓", "Shortcut Cheat Sheet": "cmd+/",
        "Reveal Folder": "cmd+opt+f", "Open Folder": "cmd+opt+o",
        "Tab 1": "cmd+1",
        "Tab 2": "cmd+2",
        "Tab 3": "cmd+3",
        "Tab 4": "cmd+4",
        "Tab 5": "cmd+5",
        "Tab 6": "cmd+6",
        "Tab 7": "cmd+7",
        "Tab 8": "cmd+8",
        "Tab 9": "cmd+9",
        "Toggle Sidebar": "cmd+ctrl+s",
        "Word Left": "opt+←", "Word Right": "opt+→", "Delete Word": "opt+delete", "Send Sequence": "",
        "Show Previous Tab": "cmd+shift+[",
        "Show Next Tab": "cmd+shift+]",
        "Restart Shell": "cmd+shift+r",
        "Toggle Dashboard": "cmd+opt+d",
        "Inspector": "cmd+i",
        "Clear Scrollback": "cmd+opt+k",
        "Find": "cmd+f",
        "Command Palette": "cmd+k",
        "Actual Size": "cmd+0",
        "Smaller": "cmd+-",
        "Bigger": "cmd+=",
        "Close Tab": "cmd+w",
        "New Host": "cmd+shift+n",
        "New Tab": "cmd+t",
        "Settings": "cmd+,",
        "Focus Below": "cmd+opt+↓",
        "Focus Above": "cmd+opt+↑",
        "Focus Right": "cmd+opt+→",
        "Focus Left": "cmd+opt+←",
        "Maximize or Restore Pane": "cmd+return",
        "Split Below": "cmd+shift+d",
        "Split Right": "cmd+d",
        "Next Prompt": "cmd+↓",
        "Previous Prompt": "cmd+↑",
        "History": "cmd+shift+h",
        "Search Tabs": "cmd+shift+o",
        "Reopen Closed Tab": "cmd+shift+t",
        "Private Tab": "cmd+shift+p",
        "New Window": "cmd+n",
    ]
    func value(_ name: String) -> String {
        keys[name] ?? Self.defaults[name] ?? ""
    }

    static func parse(_ spec: String) -> KeyboardShortcut? {
        var tokens = spec.lowercased().components(separatedBy: "+")
        guard let key = tokens.popLast(), !key.isEmpty else { return nil }
        var mods: EventModifiers = []
        for token in tokens {
            switch token {
            case "cmd": mods.insert(.command)
            case "opt": mods.insert(.option)
            case "ctrl": mods.insert(.control)
            case "shift": mods.insert(.shift)
            default: return nil
            }
        }
        let special: [String: KeyEquivalent] = [
            "←": .leftArrow,
            "→": .rightArrow,
            "↑": .upArrow,
            "↓": .downArrow,
            "return": .return,
            "delete": .delete,
            "space": .space,
        ]
        guard !mods.intersection([.command, .control, .option]).isEmpty,
              let k = special[key] ?? (key.count == 1 ? KeyEquivalent(key.first!) : nil) else { return nil }
        return KeyboardShortcut(k, modifiers: mods)
    }

    func validate(_ map: [String: String]) -> String? {
        var used: [KeyboardShortcut: String] = [:]
        for (name, defaultKey) in Self.defaults {
            let spec = map[name] ?? defaultKey
            if spec.isEmpty {
                continue
            }
            guard let shortcut = Self.parse(spec) else { return "Invalid shortcut for \(name)" }
            if let other = used[shortcut] {
                return "\(other) and \(name) both use \(spec)"
            }
            used[shortcut] = name
        }
        return nil
    }

    func perform(_ event: NSEvent, in session: TerminalSession) -> Bool {
        let custom = UserDefaults.standard.string(forKey: "sequence") ?? ""
        let sequences = [
            "Word Left": "\u{1b}b",
            "Word Right": "\u{1b}f",
            "Delete Word": "\u{1b}\u{7f}",
            "Send Sequence": custom.replacingOccurrences(of: "\\e", with: "\u{1b}").replacingOccurrences(
                of: "\\r",
                with: "\r"
            ),
        ]
        var mods: EventModifiers = []
        if event.modifierFlags.contains(.command) {
            mods.insert(.command)
        }
        if event.modifierFlags.contains(.option) {
            mods.insert(.option)
        }
        if event.modifierFlags.contains(.shift) {
            mods.insert(.shift)
        }
        if event.modifierFlags.contains(.control) {
            mods.insert(.control)
        }
        guard !mods.isEmpty, let c = event.charactersIgnoringModifiers?.lowercased().first else { return false }
        for (name, text) in sequences where !text.isEmpty {
            if let shortcut = Self.parse(value(name)), shortcut.modifiers == mods, shortcut.key.character == c {
                session.sendText(text)
                return true
            }
        }
        return false
    }
}

extension View {
    @MainActor func mapped(_ action: String) -> some View {
        keyboardShortcut(ShortcutStore.parse(ShortcutStore.shared.value(action)))
    }
}

struct ShortcutPanel: View {
    @State var draft = ShortcutStore.shared.keys
    @State var filter = ""
    @State var message = ""
    @AppStorage("leftMeta") var left = false
    @AppStorage("rightMeta") var right = false
    @AppStorage("sequence") var sequence = ""
    var body: some View {
        HStack {
            Toggle("Left Option types characters", isOn: $left)
            Toggle("Right Option types characters", isOn: $right)
        }
        Text("Unchecked Option keys send Meta. Use cmd+shift+d, opt+←, ctrl+return or leave blank to unbind.").font(.caption)
        TextField("Search actions", text: $filter)
        List(
            ShortcutStore.defaults.keys.sorted().filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) },
            id: \.self
        ) { name in
            HStack {
                Text(name)
                Spacer()
                TextField(
                    "Unbound",
                    text: Binding(get: { draft[name] ?? ShortcutStore.defaults[name] ?? "" }, set: { draft[name] = $0 })
                ).frame(width: 200)
            }
        }
        TextField("Send Sequence · use \\e for Escape and \\r for Return", text: $sequence)
        HStack {
            Button("Defaults") { draft = [:] }
            Button("Import…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.json]
                if panel.runModal() == .OK, let url = panel.url {
                    do { draft = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url)) } catch {
                        message = error.localizedDescription
                    }
                }
            }
            Button("Export…") {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Keybindings.json"
                if panel.runModal() == .OK, let url = panel.url {
                    do { try JSONEncoder().encode(ShortcutStore.defaults.merging(draft) { _, b in b }).write(
                        to: url,
                        options: .atomic
                    ) } catch { message = error.localizedDescription }
                }
            }
            Spacer()
            Text(ShortcutStore.shared.validate(draft) ?? message).foregroundStyle(.secondary)
            Button("Apply") { ShortcutStore.shared.keys = draft; message = "Saved" }
                .disabled(ShortcutStore.shared.validate(draft) != nil)
        }
    }
}
