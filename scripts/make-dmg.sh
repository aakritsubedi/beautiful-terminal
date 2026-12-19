#!/bin/zsh
# Builds a Release copy of Beautiful Term and packages it as dist/BeautifulTerm-<version>.dmg.
#
#   scripts/make-dmg.sh                 # sign with your first "Apple Development" identity, or ad-hoc if none
#   SIGN_IDENTITY=- scripts/make-dmg.sh # force ad-hoc signing
#   SIGN_IDENTITY="Developer ID Application: …" scripts/make-dmg.sh
#
# Signing with a real certificate keeps the app's identity stable between builds, so macOS
# doesn't ask again for Keychain access to saved passwords after you install an update.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

APP_NAME="Beautiful Term"
DERIVED="$ROOT/build/Release"
DIST="$ROOT/dist"

if command -v xcodegen >/dev/null; then
  xcodegen generate --quiet
fi

echo "› Building Release…"
xcodebuild -project BeautifulTerm.xcodeproj -scheme BeautifulTerm -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$ROOT/build/SourcePackages" \
  -skipPackagePluginValidation -skipMacroValidation \
  build | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true

APP="$DERIVED/Build/Products/Release/$APP_NAME.app"
[[ -d "$APP" ]] || { echo "✗ Build failed: $APP not found" >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")

IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -nE 's/.*"(Apple Development: [^"]+)".*/\1/p' | head -1)
  [[ -n "$IDENTITY" ]] || IDENTITY="-"
fi
echo "› Signing with: ${IDENTITY/#-/ad-hoc}"
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "› Packaging DMG…"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

mkdir -p "$DIST"
DMG="$DIST/BeautifulTerm-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

echo "✓ $DMG ($(du -h "$DMG" | cut -f1))"
