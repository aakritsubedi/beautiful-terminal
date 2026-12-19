import Foundation

/// Shell integration for SSH sessions: once the remote shell is up, the app types
/// a one-line installer (hidden from the screen) that
///  - reports each finished command's exit status (OSC 133;D) and the working
///    directory (OSC 7), which drive the status bar and path completion, and
///  - optionally replaces the server's plain prompt with a modern two-line one:
///
///        ec2-user@ip-172-31-5-10 ~/app on main* took 4s ✘ 1
///        ❯
///
/// Nothing is written to the server; it only lasts for the session.
enum ShellIntegration {
    enum Mode: String, CaseIterable, Identifiable {
        /// Integration plus the modern prompt.
        case modernPrompt
        /// Integration only; the server's own prompt is kept.
        case integrationOnly
        case off

        var id: String { rawValue }

        var label: String {
            switch self {
            case .modernPrompt: "Modern prompt"
            case .integrationOnly: "Keep the server's prompt"
            case .off: "Off"
            }
        }
    }

    enum Shell: String { case bash, zsh }

    /// Typed at the start of the installer line; finds its echo in the output.
    static let sentinel = "__bssh_i=1"
    /// Printed by the installer when it has finished.
    static let readyMarker: [UInt8] = Array("\u{1b}]7777;bssh-ready\u{07}".utf8)

    /// The shells we know how to integrate with, from a login shell path such as `/bin/bash`.
    static func supportedShell(_ path: String) -> Shell? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n") else { return nil }
        let name = (trimmed as NSString).lastPathComponent
        return Shell(rawValue: name.hasPrefix("-") ? String(name.dropFirst()) : name)
    }

    /// The line typed into the shell (ends with Return).
    static func installCommand(for shell: Shell, modernPrompt: Bool) -> String {
        " \(sentinel); eval \(ansiCQuoted(script(for: shell, modernPrompt: modernPrompt))); printf '\\033]7777;bssh-ready\\007'\r"
    }

    static func script(for shell: Shell, modernPrompt: Bool) -> String {
        let body = switch shell {
        case .bash: modernPrompt ? bashCommon + bashPrompt : bashCommon + bashPlain
        case .zsh: modernPrompt ? zshCommon + zshPrompt : zshCommon + zshPlain
        }
        return body + (shell == .bash ? bashForgetInstaller : "") + "unset __bssh_i\n"
    }

    /// Quotes text as a `$'…'` string, which both bash and zsh decode.
    static func ansiCQuoted(_ s: String) -> String {
        var out = "$'"
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "'": out += "\\'"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "'"
    }

    // MARK: - bash

    // No `!` anywhere: interactive bash and zsh would treat it as history expansion.
    private static let sharedHelpers = #"""
    __bssh_first=1
    __bssh_start=
    __bssh_z=
    __bssh_utf=
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) __bssh_utf=1;; esac
    __bssh_fmt() {
      if [ "$1" -lt 60 ]; then printf '%ss' "$1"
      elif [ "$1" -lt 3600 ]; then printf '%sm %ss' $(($1/60)) $(($1%60))
      else printf '%sh %sm' $(($1/3600)) $(($1%3600/60)); fi
    }

    """#

    private static let bashCommon = sharedHelpers + #"""
    __bssh_precmd() {
      local ec=$?
      printf '\033]133;D;%s\007\033]7;file://%s%s\007' "$ec" "${HOSTNAME%%.*}" "$PWD"
      __bssh_render "$ec"
      __bssh_start=
      return $ec
    }
    case ";${PROMPT_COMMAND:-};" in *";__bssh_precmd;"*) ;; *) PROMPT_COMMAND="__bssh_precmd${PROMPT_COMMAND:+;$PROMPT_COMMAND}";; esac

    """#

    private static let bashPlain = #"""
    __bssh_render() { :; }

    """#

    /// Every untrusted value (directory, branch) goes into the prompt through a
    /// variable, so bash never runs `$(…)` found in a folder or branch name.
    private static let bashPrompt = #"""
    __bssh_render() {
      local ec=$1 E=$'\001\033[' M=$'m\002' p= d=$PWD b= t= c=32 u=32 s='>' x='x'
      if [ -n "$__bssh_utf" ]; then s='❯'; x='✘'; fi
      if [ -n "$__bssh_first" ]; then __bssh_first=; else p=$'\n'; fi
      case "$d" in "$HOME") d='~';; "$HOME"/*) d="~${d#"$HOME"}";; esac
      [ "${EUID:-1}" = 0 ] && u=31
      p="$p${E}${u}${M}${USER:-$(id -un 2>/dev/null)}@${HOSTNAME%%.*}${E}0${M} ${E}1;36${M}${d}${E}0${M}"
      if command -v git >/dev/null 2>&1; then
        b=$(git symbolic-ref --short -q HEAD 2>/dev/null || git rev-parse --short -q HEAD 2>/dev/null)
        if [ -n "$b" ]; then
          p="$p ${E}2${M}on${E}0${M} ${E}1;35${M}${b}${E}0${M}"
          git diff --quiet --ignore-submodules HEAD -- >/dev/null 2>&1 || p="$p${E}33${M}*${E}0${M}"
        fi
      fi
      if [ -n "$__bssh_start" ]; then
        t=$((SECONDS - __bssh_start))
        [ "$t" -ge 2 ] && p="$p ${E}2${M}took${E}0${M} ${E}33${M}$(__bssh_fmt "$t")${E}0${M}"
      fi
      if [ "$ec" -ne 0 ]; then p="$p ${E}31${M}${x} ${ec}${E}0${M}"; c=31; fi
      __bssh_ps1="$p"$'\n'"${E}1;${c}${M}${s}${E}0${M} "
    }
    PS1='${__bssh_ps1}'
    PS0='${__bssh_z:$((__bssh_start=SECONDS)):0}'

    """#

    /// Removes the installer line from this shell's history, but only if it is
    /// really the last entry (with HISTCONTROL=ignorespace it never got there).
    private static let bashForgetInstaller = #"""
    __bssh_hist() {
      local n
      n=$(HISTTIMEFORMAT= history 1 2>/dev/null)
      case "$n" in *__bssh_i=1*)
        n=${n#"${n%%[0-9]*}"}; n=${n%%[^0-9]*}
        [ -n "$n" ] && history -d "$n" 2>/dev/null;;
      esac
    }
    __bssh_hist; unset -f __bssh_hist

    """#

    // MARK: - zsh

    private static let zshCommon = sharedHelpers + #"""
    __bssh_preexec() { __bssh_start=$SECONDS; }
    __bssh_precmd() {
      local ec=$?
      printf '\033]133;D;%s\007\033]7;file://%s%s\007' "$ec" "${HOST%%.*}" "$PWD"
      __bssh_render "$ec"
      __bssh_start=
      return $ec
    }
    precmd_functions=(__bssh_precmd ${precmd_functions:#__bssh_precmd})
    preexec_functions=(__bssh_preexec ${preexec_functions:#__bssh_preexec})

    """#

    private static let zshPlain = #"""
    __bssh_render() { :; }

    """#

    /// Prompt escapes are expanded after variables, so `%` in a branch name is doubled.
    private static let zshPrompt = #"""
    __bssh_render() {
      local ec=$1 p= b= t= c=green u=green s='>' x='x'
      if [[ -n $__bssh_utf ]]; then s='❯'; x='✘'; fi
      if [[ -n $__bssh_first ]]; then __bssh_first=; else p=$'\n'; fi
      (( EUID == 0 )) && u=red
      p+="%F{$u}%n@%m%f %B%F{cyan}%~%f%b"
      if (( ${+commands[git]} )); then
        b=$(git symbolic-ref --short -q HEAD 2>/dev/null || git rev-parse --short -q HEAD 2>/dev/null)
        if [[ -n $b ]]; then
          p+=" %F{8}on%f %B%F{magenta}${b//\%/%%}%f%b"
          git diff --quiet --ignore-submodules HEAD -- >/dev/null 2>&1 || p+="%F{yellow}*%f"
        fi
      fi
      if [[ -n $__bssh_start ]]; then
        t=$(( SECONDS - __bssh_start ))
        (( t >= 2 )) && p+=" %F{8}took%f %F{yellow}$(__bssh_fmt $t)%f"
      fi
      if (( ec )); then p+=" %F{red}$x $ec%f"; c=red; fi
      __bssh_ps1="$p"$'\n'"%B%F{$c}$s%f%b "
    }
    setopt prompt_subst
    PROMPT='${__bssh_ps1}'
    RPROMPT=

    """#
}

/// Hides the installer while it runs: holds the shell's output from the moment
/// the line is typed until the ready marker arrives, then shows only what came
/// before the echoed line plus whatever follows the marker (the new prompt).
struct InstallerOutputFilter {
    private let sentinel: [UInt8]
    private let marker: [UInt8]
    private(set) var isActive = false
    private var held: [UInt8] = []

    init(sentinel: String = " " + ShellIntegration.sentinel, marker: [UInt8] = ShellIntegration.readyMarker) {
        self.sentinel = Array(sentinel.utf8)
        self.marker = marker
    }

    mutating func begin() {
        isActive = true
        held = []
    }

    /// Returns the bytes to show now, and whether the installer has finished.
    mutating func process(_ bytes: ArraySlice<UInt8>) -> (show: [UInt8], finished: Bool) {
        guard isActive else { return (Array(bytes), false) }
        held += bytes
        guard let m = Self.find(marker, in: held[...]) else { return ([], false) }
        isActive = false
        // Output that arrived before the echo (a late banner line) stays; the
        // original prompt line is cleared so the new prompt takes its place.
        var show: [UInt8] = []
        if let s = Self.find(sentinel, in: held[..<m]) {
            show += held[..<s]
        }
        show += Array("\r\u{1b}[2K".utf8)
        show += held[(m + marker.count)...]
        held = []
        return (show, true)
    }

    /// Gives up (the installer never reported back): everything held is shown as is.
    mutating func abandon() -> [UInt8] {
        isActive = false
        defer { held = [] }
        return held
    }

    static func find(_ needle: [UInt8], in hay: ArraySlice<UInt8>) -> Int? {
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }
        let first = needle[0]
        var i = hay.startIndex
        let last = hay.endIndex - needle.count
        while i <= last {
            if hay[i] == first, hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
            i += 1
        }
        return nil
    }
}

/// Parses `OSC 7` payloads (`file://host/path`, possibly not percent-encoded).
enum WorkingDirectoryReport {
    static func path(from payload: String) -> String? {
        guard payload.hasPrefix("file://") else { return payload.hasPrefix("/") ? payload : nil }
        let rest = payload.dropFirst("file://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let raw = String(rest[slash...])
        return raw.removingPercentEncoding ?? raw
    }
}
