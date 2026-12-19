#!/bin/zsh
# Sign one DMG and its Sparkle feed using the app-specific key in the login Keychain.
set -euo pipefail
cd "${0:A:h:h}"
tools="$PWD/build/SourcePackages/artifacts/sparkle/Sparkle/bin"
app="$PWD/build/Release/Build/Products/Release/Beautiful Term.app"
info="$app/Contents/Info.plist"
read_info() { /usr/libexec/PlistBuddy -c "Print $1" "$info"; }
version=$(read_info CFBundleShortVersionString)
account=$(read_info CFBundleIdentifier)
dmg="BeautifulTerm-$version.dmg"
[[ -f "dist/$dmg" ]] || { echo "Build $dmg first" >&2; exit 1; }
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$(read_info SUPublicEDKey)" ]] ||
  { echo "The signing key does not match the app" >&2; exit 1; }

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp "dist/$dmg" "$stage/"
url="https://github.com/aakritsubedi/beautiful-terminal/releases/download/v$version/"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --download-url-prefix "$url" "$stage"
feed="$stage/appcast.xml"
"$tools/sign_update" --account "$account" --verify "$feed"
signature=$(python3 - "$feed" "$url$dmg" "$(read_info CFBundleVersion)" "$account" <<'PY'
import os, sys, xml.etree.ElementTree as ET
feed, url, build, bundle = sys.argv[1:]
channel = ET.parse(feed).find('channel')
item = channel.find('item')
archive = item.find('enclosure')
assert channel.findtext('{*}bundleIdentifier') == bundle
assert item.findtext('{*}version') == build
assert archive.get('url') == url
assert int(archive.get('length')) == os.path.getsize("dist/" + url.split("/")[-1])
print(next(value for name, value in archive.items() if name.endswith('}edSignature')))
PY
)
"$tools/sign_update" --account "$account" --verify "dist/$dmg" "$signature"
cp "$feed" dist/appcast.xml
(cd dist && shasum -a 256 "$dmg" > "$dmg.sha256")
echo "Verified $dmg and appcast.xml for v$version"
