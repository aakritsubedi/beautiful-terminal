import SwiftUI
import AppKit

// Panels drawn inside the terminal (password prompts, host key checks, snippet
// forms). They use the terminal's own font and colours and sit right under the
// prompt, so they read as part of the session rather than as dialogs.

/// The terminal theme's colours and font, for inline panels.
struct TermStyle {
    let theme: TerminalTheme
    var fontSize: CGFloat

    var font: Font { .system(size: fontSize, design: .monospaced) }
    var bold: Font { .system(size: fontSize, weight: .semibold, design: .monospaced) }
    var small: Font { .system(size: max(10, fontSize - 1.5), design: .monospaced) }

    var background: Color { theme.swiftUIBackground }
    var fg: Color { theme.swiftUIForeground }
    var dim: Color { theme.swiftUIForeground.opacity(0.55) }
    var faint: Color { theme.swiftUIForeground.opacity(0.32) }
    var border: Color { theme.swiftUIForeground.opacity(0.22) }
    var focus: Color { theme.color(theme.isDark ? 11 : 3) }
    var accent: Color { theme.color(theme.isDark ? 14 : 6) }
    var green: Color { theme.color(theme.isDark ? 10 : 2) }
    var red: Color { theme.color(theme.isDark ? 9 : 1) }
    var magenta: Color { theme.color(theme.isDark ? 13 : 5) }
}

/// A box with its title set into the top border:
///
///     ╭ database ───────────╮
///     │ postgres            │
///     ╰─────────────────────╯
struct TermBox<Content: View>: View {
    let title: String
    var detail: String? = nil
    var focused = false
    let style: TermStyle
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .font(style.font)
            .foregroundStyle(style.fg)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(focused ? style.focus : style.border, lineWidth: 1)
            )
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    Text(title).foregroundStyle(focused ? style.focus : style.dim)
                    if let detail { Text(detail).foregroundStyle(style.faint) }
                }
                .font(style.small)
                .padding(.horizontal, 5)
                .background(style.background)
                .offset(x: 9, y: -style.fontSize * 0.62)
            }
            .padding(.top, style.fontSize * 0.62)
    }
}

/// `enter run • tab next • esc cancel`: keys in the accent colour, labels dimmed.
struct KeyHints: View {
    let hints: [(String, String)]
    let style: TermStyle

    var body: some View {
        hints.enumerated().reduce(Text("")) { text, item in
            let (i, (key, label)) = item
            let sep = i == 0 ? Text("") : Text("  •  ").foregroundColor(style.faint)
            return text + sep + Text(key).foregroundColor(style.focus) + Text(" " + label).foregroundColor(style.dim)
        }
        .font(style.small)
        .lineLimit(1)
    }
}

/// A clickable key hint, e.g. `⏎ trust`, for actions that also have a key.
struct TermAction: View {
    let key: String
    let label: String
    let style: TermStyle
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if !key.isEmpty { Text(key).foregroundStyle(tint ?? style.focus) }
                Text(label).foregroundStyle(hovering ? style.fg : style.dim)
            }
            .font(style.small)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(hovering ? style.fg.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Places a panel just below the terminal's caret when it fits, otherwise
/// against the bottom edge, like a TUI drawn under the prompt.
struct InlinePlacement<Panel: View>: View {
    let session: TerminalSession
    /// Padding around the terminal view inside its container.
    let inset: EdgeInsets
    /// Painted behind the panel so terminal text doesn't show through.
    let background: Color
    @ViewBuilder var panel: () -> Panel
    @State private var panelHeight: CGFloat = 0
    @State private var anchorY: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let gap = session.fontSize * 0.6
            let below = inset.top + anchorY + gap
            let fits = below + panelHeight + inset.bottom <= geo.size.height
            let y = fits ? below : max(inset.top, geo.size.height - panelHeight - inset.bottom - 4)
            panel()
                .padding(.leading, inset.leading)
                .padding(.trailing, inset.trailing + 12)
                .padding(.vertical, 6)
                .frame(width: geo.size.width, alignment: .topLeading)
                .background(background)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                .offset(y: y - 6)
                .transition(.opacity)
        }
        .onAppear { anchorY = session.caretRect().maxY }
    }
}

/// Runs a handler for key presses in the terminal's window while a panel is
/// shown. Return true to consume the event.
struct PanelKeyMonitor: ViewModifier {
    let window: () -> NSWindow?
    let handle: (_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard let w = window(), event.window === w, w.attachedSheet == nil else { return event }
                    let code = event.keyCode, mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    let consumed = MainActor.assumeIsolated { handle(code, mods) }
                    return consumed ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

extension View {
    func panelKeys(window: @escaping () -> NSWindow?,
                   handle: @escaping (_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool) -> some View {
        modifier(PanelKeyMonitor(window: window, handle: handle))
    }
}

/// SwiftUI also calls `onSubmit` when a text field loses focus (the window
/// deactivates, another view takes focus). Actions that connect or run
/// something check this first, so they only happen on Return.
enum SubmitGuard {
    @MainActor static var isReturnKey: Bool {
        guard let e = NSApp.currentEvent, e.type == .keyDown else { return false }
        return KeyCode.isReturn(e.keyCode)
    }
}

extension View {
    /// `onSubmit` that ignores focus changes and fires only on Return or Enter.
    func onReturn(_ action: @escaping () -> Void) -> some View {
        onSubmit { if SubmitGuard.isReturnKey { action() } }
    }
}

enum KeyCode {
    static let tab: UInt16 = 48
    static let returnKey: UInt16 = 36
    static let enter: UInt16 = 76
    static let escape: UInt16 = 53
    static let down: UInt16 = 125
    static let up: UInt16 = 126

    static func isReturn(_ code: UInt16) -> Bool { code == returnKey || code == enter }
}

// MARK: - Password / passphrase

struct CredentialInline: View {
    let session: TerminalSession
    let kind: TerminalSession.SecretKind
    let message: String?
    let style: TermStyle
    @State private var secret = ""
    @State private var remember = true
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message {
                Text("✕ \(message)").font(style.font).foregroundStyle(style.red)
            }
            TermBox(title: kind == .password ? "password" : "key passphrase",
                    detail: "\(session.host.username)@\(session.host.hostname)", focused: true, style: style) {
                SecureField("", text: $secret, prompt: Text(kind == .password ? "Password" : "Passphrase").foregroundStyle(style.faint))
                    .textFieldStyle(.plain)
                    .font(style.font)
                    .focused($focused)
                    .onReturn(submit)
                    .onExitCommand { session.disconnect() }
            }
            .frame(maxWidth: 520)
            HStack(spacing: 14) {
                Button { remember.toggle() } label: {
                    HStack(spacing: 6) {
                        Text(remember ? "[x]" : "[ ]").foregroundStyle(remember ? style.green : style.dim)
                        Text("save in Keychain").foregroundStyle(style.dim)
                    }
                    .font(style.small)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                KeyHints(hints: [("enter", "connect"), ("esc", "cancel")], style: style)
            }
        }
        .onAppear { focused = true }
    }

    private func submit() {
        guard !secret.isEmpty else { return }
        session.submitSecret(secret, remember: remember)
        secret = ""
    }
}

// MARK: - Host key

/// First-connection (or changed) host key check, worded like OpenSSH's.
struct HostKeyInline: View {
    let prompt: HostKeyPrompt
    let style: TermStyle
    let decide: (Bool) -> Void

    private var isMismatch: Bool { prompt.previousFingerprint != nil }
    private var identity: String { HostKeyStore.identity(host: prompt.host, port: prompt.port) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isMismatch {
                Text("⚠ The host key for \(identity) has changed.").font(style.bold).foregroundStyle(style.red)
                Text("This can mean the server was reinstalled, or that someone is intercepting the connection.")
                    .foregroundStyle(style.dim)
            } else {
                Text("The authenticity of \(identity) can't be established.").foregroundStyle(style.fg)
                Text("This is the first time you're connecting to this server.").foregroundStyle(style.dim)
            }
            HStack(spacing: 0) {
                Text("\(prompt.keyType) fingerprint  ").foregroundStyle(style.dim)
                Text(prompt.fingerprint).foregroundStyle(isMismatch ? style.red : style.accent).textSelection(.enabled)
            }
            .padding(.top, 4)
            if let prev = prompt.previousFingerprint {
                HStack(spacing: 0) {
                    Text("previously".padding(toLength: prompt.keyType.count + 13, withPad: " ", startingAt: 0)).foregroundStyle(style.dim)
                    Text(prev).foregroundStyle(style.dim).textSelection(.enabled)
                }
            }
            HStack(spacing: 6) {
                Text(isMismatch ? "Trust the new key?" : "Trust this server and connect?").foregroundStyle(style.fg)
                TermAction(key: "⏎", label: isMismatch ? "trust new key" : "trust", style: style,
                           tint: isMismatch ? style.red : style.green) { decide(true) }
                TermAction(key: "esc", label: "cancel", style: style) { decide(false) }
            }
            .padding(.top, 6)
        }
        .font(style.font)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Connection status

/// A one-line bar across the bottom of the terminal for connection problems.
struct TerminalActionBar: View {
    enum Tone { case error, neutral, warning }
    let tone: Tone
    let title: String
    let detail: String?
    let actions: [(key: String, label: String, perform: () -> Void)]
    let style: TermStyle
    /// Bound to ⌘R.
    var primary: (() -> Void)? = nil

    private var color: Color {
        switch tone {
        case .error: style.red
        case .warning: style.focus
        case .neutral: style.dim
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(style.bold).foregroundStyle(style.fg)
            if let detail, !detail.isEmpty {
                Text(detail).font(style.small).foregroundStyle(style.dim).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 12)
            ForEach(Array(actions.enumerated()), id: \.offset) { _, a in
                TermAction(key: a.key, label: a.label, style: style, action: a.perform)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background {
            if let primary {
                Button("", action: primary).keyboardShortcut("r", modifiers: .command).opacity(0).frame(width: 0, height: 0)
            }
        }
        .background(style.theme.swiftUIChrome)
        .overlay(alignment: .top) { Rectangle().fill(style.border).frame(height: 1) }
    }
}
