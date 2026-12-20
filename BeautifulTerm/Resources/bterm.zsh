#!/bin/zsh -f
# Installed by Beautiful Term. Keep this file next to the application resources.
set -eu
usage() {
  print 'Usage: bterm [directory] | --new-window [directory] | --workspace NAME | --ssh HOST'
}
fail() { print -u2 -r -- "bterm: $1"; exit 1 }
script=${0:A}
app=${script:h:h:h}
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --install)
    [[ -d "$app/Contents/MacOS" ]] || fail "Install from the built Beautiful Term app."
    target="$HOME/.local/bin/bterm"
    /bin/mkdir -p "$HOME/.local/bin"
    [[ ! -e "$target" && ! -L "$target" ]] || fail "$target already exists."
    /bin/ln -s "$script" "$target"
    print -r -- "$target"
    exit 0 ;;
  --ssh|--workspace)
    (( $# == 2 )) && [[ -n "$2" ]] || fail "A name is required."
    mode=${1#--}
    value="$2" ;;
  *)
    mode=tab
    if [[ "${1:-}" == --new-window ]]; then mode=window; shift; fi
    if [[ "${1:-}" == -- ]]; then shift; fi
    (( $# <= 1 )) || fail "Expected one directory."
    value="${1:-.}"
    [[ -d "$value" ]] || fail "Not a directory: $value"
    value=${value:A} ;;
esac
[[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] || fail "Newlines are not supported."
[[ -x "$app/Contents/MacOS/Beautiful Term" ]] || fail "Beautiful Term is unavailable."
umask 077
root="$HOME/Library/Caches/com.beautifulssh.app/Launch"
/bin/mkdir -p "$root"
file=$(/usr/bin/mktemp "$root/request.XXXXXXXXXXXX")
print -rn -- "$mode"$'\n'"$value" > "$file"
/usr/bin/open -a "$app" "$file"
