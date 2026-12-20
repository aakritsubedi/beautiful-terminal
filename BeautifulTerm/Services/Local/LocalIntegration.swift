import Foundation

enum HistoryPolicy {
    static func allows(_ text: String, exclusions: String = "") -> Bool {
        guard !text.isEmpty, text.first?.isWhitespace == false, text.utf8.count < 8192,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return false }
        let lower = text.lowercased()
        return !([
            "password",
            "passwd",
            "passphrase",
            "secret",
            "token",
            "api_key",
            "apikey",
            "api-key",
            "authorization:",
            "private key",
            "--pass",
            " -p ",
            "bearer ",
            "credential",
            "sshpass",
        ] + exclusions.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            .contains { !$0.isEmpty && lower.contains($0) }
    }
}

enum LocalIntegration {
    static let bash = #"""
    [ ! -r /etc/profile ] || . /etc/profile
    for __bt_profile in ~/.bash_profile ~/.bash_login ~/.profile; do
      if [ -r "$__bt_profile" ]; then . "$__bt_profile"; break; fi
    done
    unset __bt_profile
    __bt_done() { local rc=$?; printf '\033]133;D;%s\007' "$rc"; return "$rc"; }
    printf '\033]7778;%s\007' "$(compgen -a | tr '\n' ' ')"
    PROMPT_COMMAND="__bt_done${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
    """#
    static let zsh = #"""
    __bt_done() { local rc=$?; printf '\033]133;D;%s\007' "$rc"; return "$rc"; }
    __bt_begin() { printf '\033]133;C\007'; }
    printf '\033]7778;%s\007' "${(kj: :)aliases}"
    precmd_functions=(__bt_done ${precmd_functions:#__bt_done})
    preexec_functions=(__bt_begin ${preexec_functions:#__bt_begin})
    """#
    static let fish = #"""
    printf '\033]7778;%s\007' (string join ' ' (functions -n))
    function __bt_done --on-event fish_prompt
      printf '\033]133;D;%s\007' $status
    end
    function __bt_begin --on-event fish_preexec
      printf '\033]133;C\007'
    end
    """#
    static func prepare(_ launch: inout LocalShellLaunch, enabled: Bool = true) throws -> URL? {
        guard enabled else { return nil }
        let name = (launch.executable as NSString).lastPathComponent
        if name == "fish" {
            launch.args = ["-C", fish]; return nil
        }
        guard name == "zsh" || name == "bash" else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        if name == "bash" {
            let file = dir.appendingPathComponent("bashrc")
            try bash.write(to: file, atomically: true, encoding: .utf8)
            launch.execName = "bash"
            launch.args = ["--rcfile", file.path, "-i"]
        } else {
            let original = launch.environment.first { $0.hasPrefix("ZDOTDIR=") }
            for file in [".zshenv", ".zprofile", ".zshrc"] {
                var body = "typeset __bt_tmp=$ZDOTDIR\nif [[ -n $__BT_ORIGINAL ]]; then export ZDOTDIR=$__BT_ORIGINAL; else unset ZDOTDIR; fi\n[[ ! -r \"${ZDOTDIR:-$HOME}/\(file)\" ]] || source \"${ZDOTDIR:-$HOME}/\(file)\"\n"
                if file == ".zshrc" {
                    body += "unset __BT_ORIGINAL __bt_tmp\n" + zsh
                } else {
                    body += "export __BT_ORIGINAL=$ZDOTDIR\nexport ZDOTDIR=$__bt_tmp\n"
                }
                try body.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
            }
            launch.environment.removeAll { $0.hasPrefix("ZDOTDIR=") || $0.hasPrefix("__BT_ORIGINAL=") }
            launch.environment.append("ZDOTDIR=" + dir.path)
            if let original {
                launch.environment.append("__BT_ORIGINAL=" + String(original.dropFirst(8)))
            }
        }
        return dir
    }
}
