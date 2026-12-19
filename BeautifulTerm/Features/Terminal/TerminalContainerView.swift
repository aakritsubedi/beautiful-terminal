import SwiftUI
import AppKit
import SwiftTerm

/// Hosts the session's long-lived SwiftTerm view. The NSView is owned by the
/// session, so switching tabs or modes never loses scrollback.
struct TerminalContainerView: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> NSView {
        let container = TerminalHostView()
        container.attach(session.terminalView)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? TerminalHostView)?.attach(session.terminalView)
    }
}

final class TerminalHostView: NSView {
    private weak var current: TerminalView?

    func attach(_ terminal: TerminalView) {
        guard current !== terminal else { return }
        current?.removeFromSuperview()
        terminal.removeFromSuperview()
        terminal.frame = bounds
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
        current = terminal
        DispatchQueue.main.async { [weak terminal] in
            terminal?.window?.makeFirstResponder(terminal)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let current { window?.makeFirstResponder(current) }
    }
}

/// Fig-style suggestion list drawn above the terminal at the caret.
/// Reads the observable state here and hands plain values to `SuggestionList`
/// so every change re-renders the rows.
struct AutocompletePopover: View {
    let session: TerminalSession
    let theme: TerminalTheme

    var body: some View {
        let state = session.completion
        let suggestions = state.suggestions
        let visible = state.isVisible && !suggestions.isEmpty && session.snippetForm == nil
        let selected = state.selected
        let query = state.query
        let caret = state.caretRect
        GeometryReader { geo in
            if visible {
                let width = min(420, geo.size.width - 12)
                let rows = min(suggestions.count, SuggestionList.maxRows)
                let height = CGFloat(rows) * SuggestionList.rowHeight + SuggestionList.chromeHeight(suggestions, selected)
                let fitsBelow = caret.maxY + 4 + height <= geo.size.height
                let y = fitsBelow ? caret.maxY + 4 : max(4, caret.minY - height - 4)
                let x = min(max(4, caret.minX - 30), max(4, geo.size.width - width - 6))
                SuggestionList(suggestions: suggestions, selected: selected, query: query, theme: theme) { s in
                    session.accept(s)
                }
                .frame(width: width, height: height)
                .offset(x: x, y: y)
                .transition(.opacity)
            }
        }
        .allowsHitTesting(visible)
    }
}

extension Suggestion.Kind {
    /// Badge colour in the suggestion list.
    var tint: Color {
        switch self {
        case .command: Color(nsColor: .systemGreen)
        case .subcommand: Color(red: 0.55, green: 0.36, blue: 0.96)
        case .option: Color(nsColor: .systemBlue)
        case .argument: Color(nsColor: .systemTeal)
        case .file: Color(nsColor: .systemGray)
        case .folder: Color(red: 0.30, green: 0.62, blue: 0.98)
        case .history: Color(nsColor: .systemIndigo)
        case .snippet: Color(nsColor: .systemOrange)
        }
    }

    var badgeSymbol: String {
        switch self {
        case .command: "chevron.right"
        case .subcommand: "dollarsign"
        case .option: "flag.fill"
        case .argument: "text.cursor"
        case .file: "doc.fill"
        case .folder: "folder.fill"
        case .history: "clock.arrow.circlepath"
        case .snippet: "curlybraces"
        }
    }

    var title: String {
        switch self {
        case .command: "Command"
        case .subcommand: "Subcommand"
        case .option: "Option"
        case .argument: "Argument"
        case .file: "File"
        case .folder: "Folder"
        case .history: "History"
        case .snippet: "Snippet"
        }
    }
}

struct SuggestionList: View {
    static let rowHeight: CGFloat = 27
    static let maxRows = 8
    static let footerHeight: CGFloat = 26

    /// Padding plus the description footer (only when the selection has one).
    static func chromeHeight(_ suggestions: [Suggestion], _ selected: Int) -> CGFloat {
        8 + footerHeight
    }

    let suggestions: [Suggestion]
    let selected: Int
    let query: String
    let theme: TerminalTheme
    let onPick: (Suggestion) -> Void

    private var current: Suggestion? { suggestions.indices.contains(selected) ? suggestions[selected] : nil }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, s in
                            SuggestionRow(suggestion: s, query: query, isSelected: index == selected)
                                .frame(height: Self.rowHeight)
                                .id(s.id)
                                .contentShape(Rectangle())
                                .onTapGesture { onPick(s) }
                        }
                    }
                    .padding(4)
                }
                .onChange(of: selected) { _, new in
                    if suggestions.indices.contains(new) { proxy.scrollTo(suggestions[new].id) }
                }
            }
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
            HStack(spacing: 8) {
                Text(footerText)
                    .font(.system(size: 11.5))
                    .italic(current?.detail?.isEmpty == false)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text("tab ↹")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.footerHeight)
        }
        .background(Color(nsColor: theme.panel), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(theme.isDark ? 0.14 : 0.16), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(theme.isDark ? 0.4 : 0.14), radius: 18, y: 8)
        .environment(\.colorScheme, theme.colorScheme)
    }

    private var footerText: String {
        guard let s = current else { return "" }
        if let d = s.detail, !d.isEmpty, d != s.display { return d }
        return s.kind.title
    }
}

private struct SuggestionRow: View {
    let suggestion: Suggestion
    let query: String
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(suggestion.kind.tint.gradient)
                .frame(width: 18, height: 18)
                .overlay {
                    Image(systemName: suggestion.kind.badgeSymbol)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                }
            (highlighted + argText)
                .font(.system(size: 13, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .background(isSelected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .foregroundStyle(isSelected ? Color.white : Color.primary)
    }

    private var argText: Text {
        guard let hint = suggestion.argHint else { return Text("") }
        return Text(" " + hint).foregroundColor(isSelected ? .white.opacity(0.7) : .secondary.opacity(0.8))
    }

    /// Bold the part of the suggestion the user already typed.
    private var highlighted: Text {
        let display = suggestion.display
        let (_, base) = CompletionEngine.splitPath(query)
        let needle = suggestion.kind == .file || suggestion.kind == .folder ? base : query
        if !needle.isEmpty, let r = display.range(of: needle, options: [.caseInsensitive, .anchored]) {
            return Text(display[r]).fontWeight(.bold) + Text(display[r.upperBound...])
        }
        return Text(display)
    }
}
