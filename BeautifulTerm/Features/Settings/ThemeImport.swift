import SwiftUI

struct ImportedTheme: Codable {
    var name: String
    var background: UInt32
    var foreground: UInt32
    var cursor: UInt32
    var selection: UInt32
    var ansi: [UInt32]

    enum ImportError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self {
            case let .invalid(key): "Missing or invalid \(key). Choose an iTerm2 .itermcolors file or a Windows Terminal JSON color scheme."
            }
        }
    }

    init(data: Data, fileName: String) throws {
        guard data.count <= 1_048_576 else { throw ImportError.invalid("file size") }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard let values = json ?? plist else { throw ImportError.invalid("theme") }
        func read(_ field: String, _ iterm: String, fallback: UInt32? = nil) throws -> UInt32 {
            if let string = values[field] as? String {
                let hex = string.hasPrefix("#") ? String(string.dropFirst()) : string
                if hex.count == 6, let number = UInt32(hex, radix: 16) {
                    return number
                }
            } else if let object = values[iterm] as? [String: Any] {
                var result: UInt32 = 0
                for channel in ["Red Component", "Green Component", "Blue Component"] {
                    guard let number = object[channel] as? Double,
                          (0 ... 1).contains(number) else { throw ImportError.invalid(iterm) }
                    result = (result << 8) | UInt32((number * 255).rounded())
                }
                return result
            } else if let fallback {
                return fallback
            }
            throw ImportError.invalid(json == nil ? iterm : field)
        }
        name = String(((values["name"] as? String) ?? fileName).prefix(64))
        background = try read("background", "Background Color")
        foreground = try read("foreground", "Foreground Color")
        cursor = try read("cursorColor", "Cursor Color", fallback: foreground)
        selection = try read("selectionBackground", "Selection Color", fallback: 0x426280)
        let names = [
            "black",
            "red",
            "green",
            "yellow",
            "blue",
            "purple",
            "cyan",
            "white",
            "brightBlack",
            "brightRed",
            "brightGreen",
            "brightYellow",
            "brightBlue",
            "brightPurple",
            "brightCyan",
            "brightWhite",
        ]
        ansi = try names.enumerated().map { i, key in try read(key, "Ansi \(i) Color") }
    }

    var theme: TerminalTheme {
        let luma = Double((background >> 16) & 255) * 0.299 + Double((background >> 8) & 255) * 0.587 +
            Double(background & 255) * 0.114
        return TerminalTheme(
            id: "imported." + name,
            name: name,
            background: .hex(background),
            foreground: .hex(foreground),
            cursor: .hex(cursor),
            selection: .hex(selection),
            ansi: ansi,
            isDark: luma < 128
        )
    }

    static var saved: [ImportedTheme] {
        guard let data = UserDefaults.standard.data(forKey: "importedThemes") else { return [] }
        return ((try? JSONDecoder().decode([Self].self, from: data)) ?? []).filter { $0.ansi.count == 16 }
    }
}

struct ThemeImporter: View {
    @Binding var selected: String
    @State private var message: String?
    var body: some View {
        HStack {
            Button("Import Theme…") {
                let panel = NSOpenPanel()
                panel.message = "Choose a .itermcolors file or a Windows Terminal JSON color scheme."
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let item = try ImportedTheme(
                        data: handle.read(upToCount: 1_048_577) ?? Data(),
                        fileName: url.deletingPathExtension().lastPathComponent
                    )
                    var saved = ImportedTheme.saved
                    if let index = saved.firstIndex(where: { $0.name == item.name }) {
                        let alert = NSAlert()
                        alert.messageText = "Replace \(item.name)?"
                        alert.addButton(withTitle: "Cancel")
                        alert.addButton(withTitle: "Replace")
                        guard alert.runModal() == .alertSecondButtonReturn else { return }
                        saved[index] = item
                    } else {
                        saved.append(item)
                    }
                    try UserDefaults.standard.set(JSONEncoder().encode(saved), forKey: "importedThemes")
                    selected = item.theme.id
                    TerminalOptionsUI.refresh()
                    message = nil
                } catch { message = error.localizedDescription }
            }
            if let message {
                Text(message).foregroundStyle(.red).font(.caption)
            }
        }
    }
}
