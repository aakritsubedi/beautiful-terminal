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
    private var wheelMonitor: Any?
    private var scrollerObservation: NSKeyValueObservation?
    private var wheel = TerminalWheel()

    func attach(_ terminal: TerminalView) {
        guard current !== terminal else { return }
        current?.removeFromSuperview()
        terminal.removeFromSuperview()
        terminal.autoresizingMask = []
        addSubview(terminal)
        current = terminal
        fitTerminal()
        wheel = TerminalWheel()
        // SwiftTerm reserves the gutter and updates its scroller as the buffer changes.
        // A disabled scroller otherwise looks like a full-height draggable thumb.
        if let scroller = terminal.subviews.compactMap({ $0 as? NSScroller }).first {
            scrollerObservation = scroller.observe(\.isEnabled, options: [.initial, .new]) { bar, _ in
                bar.isHidden = UserDefaults.standard.bool(forKey:"hideScroll") || !bar.isEnabled
            }
            scroller.target = self
            scroller.action = #selector(scrollBarChanged(_:))
        }
        DispatchQueue.main.async { [weak terminal] in
            (terminal as? DeveloperTerminal)?.session?.focusTerminal()
        }
    }

    override func layout() {
        super.layout()
        fitTerminal()
    }

    private func fitTerminal() {
        // SwiftUI creates a zero-sized host when reattaching a tab. Resizing
        // SwiftTerm then would shrink its buffers and send a 1×1 PTY resize.
        guard let current, current.frame != bounds else { return }
        let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        guard bounds.width >= gutter + 2 * current.caretFrame.width,
              bounds.height >= max(1, current.caretFrame.height) else { return }
        current.frame = bounds
    }

    @objc private func scrollBarChanged(_ bar: NSScroller) {
        guard let current, current.canScroll else { return }
        switch bar.hitPart {
        case .decrementPage: current.pageUp()
        case .incrementPage: current.pageDown()
        case .decrementLine: current.scrollUp(lines: 1)
        case .incrementLine: current.scrollDown(lines: 1)
        case .knob, .knobSlot: current.scroll(toPosition: bar.doubleValue)
        default: break
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let wheelMonitor {
            NSEvent.removeMonitor(wheelMonitor)
            self.wheelMonitor = nil
        }
        guard window != nil else { return }
        (current as? DeveloperTerminal)?.session?.focusTerminal()
        // SwiftTerm's scrollWheel is not overridable. Only consume events that
        // actually hit this terminal, never a drawer, popover or other pane.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let terminal = self.current, let window = self.window,
                  event.window === window, let content = window.contentView,
                  let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
                  hit === terminal || hit.isDescendant(of: terminal) else { return event }
            self.handleWheel(event, in: terminal)
            return nil
        }
    }

    private func handleWheel(_ event: NSEvent, in view: TerminalView) {
        let term = view.getTerminal()
        let size = view.getOptimalFrameSize().size
        let lineHeight = size.height / CGFloat(max(1, term.rows))
        if event.phase == .began || event.phase == .cancelled { wheel = TerminalWheel() }
        let lines = wheel.lines(delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                rowHeight: lineHeight)
        scroll(lines: lines, at: view.convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags)
    }

    func scroll(lines: Int, at point: NSPoint, modifiers: NSEvent.ModifierFlags) {
        guard let view = current, lines != 0 else { return }
        let term = view.getTerminal()
        if view.allowMouseReporting && term.mouseMode != .off && !modifiers.contains(.shift) {
            let size = view.getOptimalFrameSize().size
            let lineHeight = size.height / CGFloat(max(1, term.rows))
            let y = view.bounds.height - point.y
            let gutter = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            let cellWidth = max(1, (size.width - gutter) / CGFloat(max(1, term.cols)))
            // Legacy X10 reports encode the one-based coordinate plus 32 in a byte.
            let col = max(0, min(term.cols - 1, 222, Int(point.x / cellWidth)))
            let row = max(0, min(term.rows - 1, 222, Int(y / max(1, lineHeight))))
            let flags = term.encodeButton(button: lines > 0 ? 4 : 5, release: false, shift: false,
                                          meta: modifiers.contains(.option),
                                          control: modifiers.contains(.control))
            for _ in 0..<abs(lines) {
                term.sendEvent(buttonFlags: flags, x: col, y: row, pixelX: Int(point.x), pixelY: Int(y))
            }
        } else if term.isCurrentBufferAlternate {
            // Editors without mouse reporting own their history. Send cursor keys
            // in the mode negotiated by the program, never to the normal shell.
            let arrow = (term.applicationCursor ? "\u{1b}O" : "\u{1b}[") + (lines > 0 ? "A" : "B")
            view.send(txt: String(repeating: arrow, count: abs(lines)))
        } else if view.canScroll {
            if lines > 0 { view.scrollUp(lines: lines) }
            else { view.scrollDown(lines: -lines) }
        }
    }
}

/// Accumulate sub-row trackpad movement instead of jumping a row per event.
struct TerminalWheel {
    private var remainder: CGFloat = 0

    mutating func lines(delta: CGFloat, precise: Bool, rowHeight: CGFloat) -> Int {
        guard delta.isFinite, delta != 0 else { return 0 }
        if !precise || delta.sign != remainder.sign { remainder = 0 }
        let distance = precise ? delta / max(1, rowHeight) : delta * 3
        let total = min(12, max(-12, distance + remainder))
        let lines = Int(total)
        remainder = total - CGFloat(lines)
        return lines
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
                if !session.ghost.isEmpty {
                    Text(session.ghost).font(Font(session.terminalView.font)).foregroundStyle(Color(nsColor:theme.foreground).opacity(0.45)).lineLimit(1)
                        .offset(x:caret.minX,y:caret.minY).allowsHitTesting(false)
                }
                let width = max(1,min(420, geo.size.width - 12))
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
