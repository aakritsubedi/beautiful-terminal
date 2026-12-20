import SwiftUI
import AppKit
import SwiftTerm

/// SwiftTerm also exports `Color`; inside this module `Color` always means SwiftUI's.
typealias Color = SwiftUI.Color

/// Design tokens shared by every screen. The app chrome is plain macOS (it
/// follows the system or the chosen appearance); only the terminal carries the
/// terminal theme's colours.
enum Theme {
    static let corner: CGFloat = 8
    static let smallCorner: CGFloat = 6
    static let cardPadding: CGFloat = 12
    static let gap: CGFloat = 10

    static let accent = Color.accentColor
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let danger = Color(nsColor: .systemRed)

    static let cpu = Color(nsColor: .systemBlue)
    static let memory = Color(nsColor: .systemPurple)
    static let disk = Color(nsColor: .systemOrange)
    static let netDown = Color(nsColor: .systemTeal)
    static let netUp = Color(nsColor: .systemPink)

    /// Hairline borders and dividers.
    static let hairline = Color(nsColor: .separatorColor)
    /// Resting surface for grouped content.
    static let surface = Color.primary.opacity(0.04)
    static let hover = Color.primary.opacity(0.06)
    static let selection = Color.primary.opacity(0.10)

    /// Small uppercase label used for section headers.
    static let sectionFont = Font.system(size: 11, weight: .semibold)

    static func levelColor(_ fraction: Double) -> Color {
        switch fraction {
        case ..<0.6: success
        case ..<0.85: warning
        default: danger
        }
    }

    static let mono = Font.system(.body, design: .monospaced)
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// A grouped surface with a hairline border, like a System Settings group.
struct CardBackground: ViewModifier {
    var padding: CGFloat = Theme.cardPadding
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous).strokeBorder(Theme.hairline.opacity(0.6), lineWidth: 1))
    }
}

extension View {
    func card(padding: CGFloat = Theme.cardPadding) -> some View { modifier(CardBackground(padding: padding)) }
}

/// Section title, in the style of a macOS grouped list header.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

/// A host's identity colour, as a small dot. Hollow while not connected.
struct HostDot: View {
    var color: Color
    var size: CGFloat = 7
    var filled = true

    var body: some View {
        Circle()
            .fill(filled ? color : .clear)
            .overlay(Circle().strokeBorder(color, lineWidth: filled ? 0 : 1.2))
            .frame(width: size, height: size)
    }
}

/// A host's icon: a server glyph on a rounded square in the host's colour,
/// like the icons in System Settings.
struct HostIcon: View {
    var color: Color
    var size: CGFloat = 22
    var symbol = "server.rack"

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

/// Page background for the non-terminal screens: the standard window background.
struct AppBackground: View {
    var body: some View {
        Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
    }
}

// MARK: - Appearance

/// The app's light/dark setting. The terminal theme is chosen separately.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    @MainActor static func apply(_ raw: String?) {
        NSApp.appearance = (AppAppearance(rawValue: raw ?? "") ?? .system).nsAppearance
    }

    @MainActor static var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

// MARK: - Terminal themes

struct TerminalTheme: Identifiable, Hashable {
    var id: String
    var name: String
    var background: NSColor
    var foreground: NSColor
    var cursor: NSColor
    var selection: NSColor
    /// 16 ANSI colours as hex: black, red, green, yellow, blue, magenta, cyan, white, then bright variants.
    var ansi: [UInt32]
    var isDark: Bool

    static func == (a: TerminalTheme, b: TerminalTheme) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    var swiftTermColors: [SwiftTerm.Color] {
        ansi.map { hex in
            let r = UInt16((hex >> 16) & 0xFF), g = UInt16((hex >> 8) & 0xFF), b = UInt16(hex & 0xFF)
            return SwiftTerm.Color(red: r * 257, green: g * 257, blue: b * 257)
        }
    }

    var swiftUIBackground: SwiftUI.Color { SwiftUI.Color(nsColor: background) }
    var swiftUIForeground: SwiftUI.Color { SwiftUI.Color(nsColor: foreground) }
    func color(_ index: Int) -> SwiftUI.Color { SwiftUI.Color(nsColor: .hex(ansi[index])) }

    /// Status bar: the background, nudged slightly toward the foreground.
    var chrome: NSColor { background.blended(withFraction: isDark ? 0.04 : 0.035, of: isDark ? .white : .black) ?? background }
    var swiftUIChrome: SwiftUI.Color { SwiftUI.Color(nsColor: chrome) }
    /// Floating panels (autocomplete) drawn over the terminal.
    var panel: NSColor { background.blended(withFraction: isDark ? 0.08 : 0.0, of: .white) ?? background }
    var colorScheme: ColorScheme { isDark ? .dark : .light }

    /// Selectable themes, dark first. "Automatic" is not in this list; see `resolve`.
    static var all: [TerminalTheme] { builtIns + ImportedTheme.saved.map(\.theme) }
    static let builtIns: [TerminalTheme] = [slate, charcoal, dusk, midnight, graphite, aurora,
        dracula, nord, tokyoNight, mocha, gruvbox, daylight, paper, linen, latte]

    static let automaticID = "auto"

    /// The theme in use right now (for previews outside the terminal).
    @MainActor static var current: TerminalTheme { Preferences.current.theme }
    static let defaultDark = slate
    static let defaultLight = daylight

    static func named(_ id: String) -> TerminalTheme { (id.hasPrefix("imported.") ? all : builtIns).first { $0.id == id } ?? slate }

    /// The theme for a stored id; "auto" follows the app's light or dark appearance.
    static func resolve(_ id: String, dark: Bool) -> TerminalTheme {
        id == automaticID ? (dark ? defaultDark : defaultLight) : named(id)
    }

    static let dracula = TerminalTheme(
        id: "dracula", name: "Dracula",
        background: .hex(0x282A36), foreground: .hex(0xF8F8F2), cursor: .hex(0xF8F8F2), selection: .hex(0x44475A),
        ansi: [0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
               0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF],
        isDark: true)

    static let nord = TerminalTheme(
        id: "nord", name: "Nord",
        background: .hex(0x2E3440), foreground: .hex(0xD8DEE9), cursor: .hex(0xD8DEE9), selection: .hex(0x434C5E),
        ansi: [0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
               0x4C566A, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x8FBCBB, 0xECEFF4],
        isDark: true)

    static let tokyoNight = TerminalTheme(
        id: "tokyoNight", name: "Tokyo Night",
        background: .hex(0x1A1B26), foreground: .hex(0xC0CAF5), cursor: .hex(0xC0CAF5), selection: .hex(0x33467C),
        ansi: [0x15161E, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xA9B1D6,
               0x414868, 0xFF899D, 0x9FE044, 0xFABA4A, 0x8DB0FF, 0xC7A9FF, 0xA4DAFF, 0xC0CAF5],
        isDark: true)

    static let mocha = TerminalTheme(
        id: "mocha", name: "Catppuccin Mocha",
        background: .hex(0x1E1E2E), foreground: .hex(0xCDD6F4), cursor: .hex(0xF5E0DC), selection: .hex(0x45475A),
        ansi: [0x45475A, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xBAC2DE,
               0x585B70, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xA6ADC8],
        isDark: true)

    static let gruvbox = TerminalTheme(
        id: "gruvbox", name: "Gruvbox Dark",
        background: .hex(0x282828), foreground: .hex(0xEBDBB2), cursor: .hex(0xFABD2F), selection: .hex(0x504945),
        ansi: [0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
               0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2],
        isDark: true)

    static let latte = TerminalTheme(
        id: "latte", name: "Catppuccin Latte",
        background: .hex(0xEFF1F5), foreground: .hex(0x4C4F69), cursor: .hex(0xDC8A78), selection: .hex(0xCCD0DA),
        ansi: [0x5C5F77, 0xD20F39, 0x40A02B, 0xDF8E1D, 0x1E66F5, 0xEA76CB, 0x179299, 0xACB0BE,
               0x6C6F85, 0xD20F39, 0x40A02B, 0xDF8E1D, 0x1E66F5, 0xEA76CB, 0x179299, 0xBCC0CC],
        isDark: false)

    static let slate = TerminalTheme(
        id: "slate", name: "Slate",
        background: .hex(0x212B2E), foreground: .hex(0xE3E8EA), cursor: .hex(0xF08BD0), selection: .hex(0x3A4B51),
        ansi: [0x2E3A3E, 0xF2777A, 0x9BD674, 0xF5D76E, 0x6CB6FF, 0xC792EA, 0x5EC4E8, 0xD0D7DA,
               0x5B6B70, 0xFF8F8F, 0xB9EB95, 0xFFE38A, 0x8CC8FF, 0xDDB0FF, 0x8EDCF2, 0xF4F7F8],
        isDark: true)

    static let charcoal = TerminalTheme(
        id: "charcoal", name: "Charcoal",
        background: .hex(0x1E1E1E), foreground: .hex(0xD4D4D4), cursor: .hex(0xD4D4D4), selection: .hex(0x264F78),
        ansi: [0x2D2D2D, 0xF14C4C, 0x23D18B, 0xE5E510, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xCCCCCC,
               0x666666, 0xF66B6B, 0x4BE0A1, 0xF5F543, 0x5CA3F0, 0xE28CE2, 0x4FCAE6, 0xFFFFFF],
        isDark: true)

    static let dusk = TerminalTheme(
        id: "dusk", name: "Dusk",
        background: .hex(0x272B3D), foreground: .hex(0xDDE1F2), cursor: .hex(0xA6ACFF), selection: .hex(0x3E4466),
        ansi: [0x333851, 0xFF7B93, 0x9FE6A0, 0xFFD58A, 0x82AAFF, 0xC3A6FF, 0x89DDFF, 0xC8CDE3,
               0x4E5577, 0xFF9AAD, 0xB7F0B8, 0xFFE2A8, 0xA2C0FF, 0xD7C2FF, 0xA9E8FF, 0xF2F4FF],
        isDark: true)

    static let midnight = TerminalTheme(
        id: "midnight", name: "Midnight",
        background: .hex(0x0E1117), foreground: .hex(0xD6DEEB), cursor: .hex(0x7AA2F7), selection: .hex(0x2A3550),
        ansi: [0x1B2029, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC0CAF5,
               0x414868, 0xFF8FA3, 0xB9F27C, 0xFFC777, 0x8DB4FF, 0xD0B3FF, 0xA4E3FF, 0xE6EBFF],
        isDark: true)

    static let graphite = TerminalTheme(
        id: "graphite", name: "Graphite",
        background: .hex(0x18181B), foreground: .hex(0xE4E4E7), cursor: .hex(0xFAFAFA), selection: .hex(0x3F3F46),
        ansi: [0x27272A, 0xF87171, 0x4ADE80, 0xFACC15, 0x60A5FA, 0xC084FC, 0x22D3EE, 0xD4D4D8,
               0x52525B, 0xFCA5A5, 0x86EFAC, 0xFDE047, 0x93C5FD, 0xD8B4FE, 0x67E8F9, 0xFAFAFA],
        isDark: true)

    static let aurora = TerminalTheme(
        id: "aurora", name: "Aurora",
        background: .hex(0x0B1A1F), foreground: .hex(0xCDE7E3), cursor: .hex(0x5EEAD4), selection: .hex(0x134E4A),
        ansi: [0x12262C, 0xFF7A90, 0x5EEAD4, 0xFCD34D, 0x67B7F7, 0xC4A1FF, 0x2DD4BF, 0xCDE7E3,
               0x2F4A52, 0xFF9DAE, 0x99F6E4, 0xFDE68A, 0x93CCFA, 0xDCC5FF, 0x5EEAD4, 0xF0FDFA],
        isDark: true)

    static let daylight = TerminalTheme(
        id: "daylight", name: "Daylight",
        background: .hex(0xFFFFFF), foreground: .hex(0x1F2328), cursor: .hex(0x0969DA), selection: .hex(0xCCE0FF),
        ansi: [0x24292F, 0xCF222E, 0x1A7F37, 0x9A6700, 0x0969DA, 0x8250DF, 0x1B7C83, 0x6E7781,
               0x57606A, 0xA40E26, 0x2DA44E, 0x7D4E00, 0x218BFF, 0xA475F9, 0x3192AA, 0x8C959F],
        isDark: false)

    static let paper = TerminalTheme(
        id: "paper", name: "Paper",
        background: .hex(0xF6F6F4), foreground: .hex(0x24292F), cursor: .hex(0x0969DA), selection: .hex(0xCFE3FF),
        ansi: [0x24292F, 0xCF222E, 0x116329, 0x9A6700, 0x0969DA, 0x8250DF, 0x1B7C83, 0x6E7781,
               0x57606A, 0xA40E26, 0x1A7F37, 0x7D4E00, 0x218BFF, 0xA475F9, 0x3192AA, 0x8C959F],
        isDark: false)

    static let linen = TerminalTheme(
        id: "linen", name: "Linen",
        background: .hex(0xFAF6EE), foreground: .hex(0x3B3A36), cursor: .hex(0xD7752F), selection: .hex(0xEADFC8),
        ansi: [0x3B3A36, 0xC8453B, 0x5F8A2F, 0x9C6F12, 0x2F6DB5, 0x8E4FB0, 0x2C8586, 0x7D786D,
               0x6F6A60, 0xD9574C, 0x6E9E38, 0xB07E14, 0x3D7FCC, 0xA162C4, 0x3A9A9B, 0x9C978B],
        isDark: false)
}

extension NSColor {
    static func hex(_ v: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }
}

// MARK: - Formatting helpers

enum Fmt {
    static func bytes(_ b: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = b, i = 0
        while v >= 1024, i < units.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(Int(v)) B" : String(format: v >= 100 ? "%.0f %@" : "%.1f %@", v, units[i])
    }

    static func kb(_ kb: UInt64) -> String { bytes(Double(kb) * 1024) }

    static func rate(_ bytesPerSec: Double) -> String { bytes(bytesPerSec) + "/s" }

    /// Command run time: 120ms, 4.2s, 3m 05s, 1h 02m.
    static func duration(_ t: TimeInterval) -> String {
        if t < 1 { return "\(max(0, Int((t * 1000).rounded())))ms" }
        if t < 10 { return String(format: "%.1fs", t) }
        let s = Int(t.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%dm %02ds", s / 60, s % 60) }
        return String(format: "%dh %02dm", s / 3600, (s % 3600) / 60)
    }

    static func percent(_ f: Double, digits: Int = 0) -> String {
        String(format: "%.\(digits)f%%", f * 100)
    }

    static func uptime(_ seconds: Double) -> String {
        let s = Int(seconds)
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }
}
