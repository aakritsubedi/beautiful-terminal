import Foundation

/// Mirrors the shell's current input line by observing the bytes the user sends
/// to the PTY. It understands the common readline/zle editing keys; anything it
/// can't model (history recall, shell-side Tab completion, Ctrl-R…) marks the line
/// as *unreliable* until the next Enter / Ctrl-C so we never suggest on stale state.
struct LineTracker: Equatable {
    enum Event: Equatable {
        /// The user pressed Enter; carries the line if it was tracked reliably.
        case submitted(String?)
        case interrupted
    }

    private(set) var chars: [Character] = []
    private(set) var cursor: Int = 0
    private(set) var isReliable = true
    private var inBracketedPaste = false

    var line: String { String(chars) }
    var textBeforeCursor: String { String(chars[..<cursor]) }
    var isAtEnd: Bool { cursor == chars.count }
    var isEmpty: Bool { chars.isEmpty }

    mutating func reset() {
        chars = []
        cursor = 0
        isReliable = true
        inBracketedPaste = false
    }

    /// Text inserted by us (accepting a suggestion) goes through the same path.
    @discardableResult
    mutating func feed(_ bytes: some Sequence<UInt8>) -> [Event] {
        let scalars = Array(String(decoding: Array(bytes), as: UTF8.self).unicodeScalars)
        var events: [Event] = []
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            switch s.value {
            case 0x0D, 0x0A: // Enter
                if inBracketedPaste {
                    // Multi-line paste: the shell will execute lines; we can't follow.
                    isReliable = false
                    i += 1
                    continue
                }
                events.append(.submitted(isReliable ? line : nil))
                reset()
            case 0x03: // ^C
                events.append(.interrupted)
                reset()
            case 0x7F, 0x08: // Backspace
                if cursor > 0 {
                    chars.remove(at: cursor - 1)
                    cursor -= 1
                }
            case 0x01: cursor = 0 // ^A
            case 0x05: cursor = chars.count // ^E
            case 0x02: cursor = max(0, cursor - 1) // ^B
            case 0x06: cursor = min(chars.count, cursor + 1) // ^F
            case 0x0B: chars.removeSubrange(cursor...) // ^K
            case 0x15: // ^U
                chars.removeSubrange(..<cursor)
                cursor = 0
            case 0x17: deleteWordBackward() // ^W
            case 0x04: // ^D: delete char under cursor (or EOF on empty line)
                if cursor < chars.count { chars.remove(at: cursor) }
            case 0x0C: break // ^L clear screen: line unchanged
            case 0x09, 0x12, 0x13, 0x10, 0x0E, 0x19, 0x14, 0x18, 0x1F:
                // Tab (shell completion), ^R/^S (search), ^P/^N (history), ^Y yank,
                // ^T transpose, ^X prefix, ^_ undo: can't model faithfully.
                isReliable = false
            case 0x1B: // ESC sequence
                i = handleEscape(scalars, at: i)
                continue
            default:
                if s.value >= 0x20 {
                    insert(Character(s))
                }
            }
            i += 1
        }
        return events
    }

    private mutating func insert(_ c: Character) {
        // Combine with previous scalar when it forms a grapheme (e.g. accents).
        chars.insert(c, at: cursor)
        cursor += 1
    }

    private mutating func deleteWordBackward() {
        var j = cursor
        while j > 0, chars[j - 1] == " " { j -= 1 }
        while j > 0, chars[j - 1] != " " { j -= 1 }
        chars.removeSubrange(j..<cursor)
        cursor = j
    }

    /// Returns the index just past the escape sequence.
    private mutating func handleEscape(_ s: [Unicode.Scalar], at start: Int) -> Int {
        var i = start + 1
        guard i < s.count else { return i } // lone ESC (vi mode / dismiss): ignore
        let intro = s[i]
        if intro == "[" || intro == "O" {
            i += 1
            var params = ""
            while i < s.count, (0x30...0x3F).contains(s[i].value) {
                params.unicodeScalars.append(s[i]); i += 1
            }
            while i < s.count, (0x20...0x2F).contains(s[i].value) { i += 1 }
            guard i < s.count else { return i }
            let final = s[i]
            i += 1
            switch (final, params) {
            case ("D", ""): cursor = max(0, cursor - 1)
            case ("C", ""): cursor = min(chars.count, cursor + 1)
            case ("H", ""), ("~", "1"), ("~", "7"): cursor = 0
            case ("F", ""), ("~", "4"), ("~", "8"): cursor = chars.count
            case ("~", "3"): if cursor < chars.count { chars.remove(at: cursor) }
            case ("~", "200"): inBracketedPaste = true
            case ("~", "201"): inBracketedPaste = false
            case ("D", "1;3"), ("D", "1;5"): moveWordBackward()
            case ("C", "1;3"), ("C", "1;5"): moveWordForward()
            case ("A", _), ("B", _): isReliable = false // history
            default: break // function keys etc. don't affect the line
            }
            return i
        }
        // Meta / Alt-<key>
        switch intro {
        case "b": moveWordBackward()
        case "f": moveWordForward()
        case "\u{7F}", "\u{08}": deleteWordBackward()
        case "d":
            var j = cursor
            while j < chars.count, chars[j] == " " { j += 1 }
            while j < chars.count, chars[j] != " " { j += 1 }
            chars.removeSubrange(cursor..<j)
        default:
            isReliable = false
        }
        return i + 1
    }

    private mutating func moveWordBackward() {
        while cursor > 0, chars[cursor - 1] == " " { cursor -= 1 }
        while cursor > 0, chars[cursor - 1] != " " { cursor -= 1 }
    }

    private mutating func moveWordForward() {
        while cursor < chars.count, chars[cursor] == " " { cursor += 1 }
        while cursor < chars.count, chars[cursor] != " " { cursor += 1 }
    }
}
