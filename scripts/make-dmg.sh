#!/bin/zsh
# Builds a Release copy of Beautiful Term and packages it as dist/BeautifulTerm-<version>.dmg.
#
#   scripts/make-dmg.sh                 # sign with your first "Apple Development" identity, or ad-hoc if none
#   SIGN_IDENTITY=- scripts/make-dmg.sh # force ad-hoc signing
#   SIGN_IDENTITY="Developer ID Application: …" scripts/make-dmg.sh
#   SKIP_BUILD=1 scripts/make-dmg.sh    # repackage the last Release build (e.g. to tweak the DMG window)
#
# The DMG opens as a styled install window: background art from scripts/dmg/make-background.swift
# (including the first-launch steps), with the app and an Applications link laid out by Finder.
# Laying out needs Finder automation (macOS asks once); without it the DMG is still built, just as
# a plain window.
#
# Open-source licence notices ship inside the app (Contents/Resources/ThirdPartyNotices.txt); they
# are regenerated from the package checkouts before each build.
#
# Signing with a real certificate keeps the app's identity stable between builds, so macOS
# doesn't ask again for Keychain access to saved passwords after you install an update.
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

APP_NAME="Beautiful Term"
DERIVED="$ROOT/build/Release"
DIST="${DIST:-$ROOT/dist}"

NOTICES="$ROOT/BeautifulTerm/Resources/ThirdPartyNotices.txt"

if [[ -z "${SKIP_BUILD:-}" ]]; then
  # Licence texts of every Swift package the app links, bundled as an app resource.
  {
    print "Beautiful Term includes the following open-source software."
    for notice in "$ROOT"/build/SourcePackages/checkouts/*/{LICENSE*,NOTICE*}(.N); do
      printf '\n\n==== %s (%s) ====\n\n' "${notice:h:t}" "${notice:t}"
      cat "$notice"
    done
  } > "$NOTICES"

  if command -v xcodegen >/dev/null; then
    xcodegen generate --quiet
  fi

  IDENTITY="${SIGN_IDENTITY:-}"
  if [[ -z "$IDENTITY" ]]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
      | sed -nE 's/.*"(Apple Development: [^"]+)".*/\1/p' | head -1)
    [[ -n "$IDENTITY" ]] || IDENTITY="-"
  fi
  echo "› Building Release with ${IDENTITY/#-/ad-hoc}…"
  xcodebuild -project BeautifulTerm.xcodeproj -scheme BeautifulTerm -configuration Release \
    -destination 'generic/platform=macOS' ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64' \
    -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$ROOT/build/SourcePackages" \
    -disableAutomaticPackageResolution -skipPackagePluginValidation -skipMacroValidation \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" build \
    | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
fi

APP="$DERIVED/Build/Products/Release/$APP_NAME.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
lipo "$APP/Contents/MacOS/$APP_NAME" -verify_arch arm64 x86_64
codesign --verify --strict --deep "$APP"
[[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]] || { echo "Missing updater framework" >&2; exit 1; }
[[ -f "$APP/Contents/Resources/${NOTICES:t}" ]] || echo "! The app is missing ${NOTICES:t}; rebuild without SKIP_BUILD" >&2

echo "› Packaging DMG…"
# Window content size and icon centres; keep in step with scripts/dmg/make-background.swift.
WIN_W=680 WIN_H=420 ICON_SIZE=100 TITLE_BAR=32
APP_POS="170, 190" APPS_POS="510, 190"

WORK=$(mktemp -d)
MOUNT=""
cleanup() {
  [[ -n "$MOUNT" ]] && hdiutil detach "$MOUNT" -quiet -force 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

STAGE="$WORK/stage"
mkdir -p "$STAGE/.background"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

swift "$ROOT/scripts/dmg/make-background.swift" "$WORK/art" "$VERSION"
tiffutil -cathidpicheck "$WORK/art/background.png" "$WORK/art/background@2x.png" \
  -out "$STAGE/.background/background.tiff" 2>/dev/null

RW="$WORK/rw.dmg"
SIZE_MB=$(( $(du -sm "$STAGE" | cut -f1) + 32 ))
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -size "${SIZE_MB}m" -ov "$RW" >/dev/null
MOUNT=$(hdiutil attach "$RW" -readwrite -noverify -noautoopen | sed -nE 's|^/dev/[^[:space:]]+[[:space:]]+Apple_HFS[[:space:]]+(.*)$|\1|p')
[[ -d "$MOUNT" ]] || { echo "Could not mount the working image" >&2; exit 1; }

# Finder writes the window layout into the volume's .DS_Store. The volume is addressed by its mount
# point, not its name, so other mounted copies of the DMG don't get in the way. Bounds include the title bar.
if osascript - "$MOUNT" >/dev/null <<APPLESCRIPT
on run argv
  set volRoot to (POSIX file (item 1 of argv)) as alias
  tell application "Finder"
    tell folder volRoot
      open
      set w to container window
      set current view of w to icon view
      set toolbar visible of w to false
      set statusbar visible of w to false
      set bounds of w to {200, 120, 200 + $WIN_W, 120 + $WIN_H + $TITLE_BAR}
      set opts to icon view options of w
      set arrangement of opts to not arranged
      set icon size of opts to $ICON_SIZE
      set text size of opts to 13
      set background picture of opts to file ".background:background.tiff"
      set position of item "$APP_NAME.app" of w to {$APP_POS}
      set position of item "Applications" of w to {$APPS_POS}
      repeat with hiddenName in {".background", ".fseventsd"}
        if exists item hiddenName then set position of item hiddenName of w to {900, 900}
      end repeat
      select {}
      close
      open
      update without registering applications
      delay 1
      close
    end tell
  end tell
end run
APPLESCRIPT
then
  for _ in {1..20}; do [[ -f "$MOUNT/.DS_Store" ]] && break; sleep 0.5; done
else
  echo "! Finder layout skipped (allow Terminal to control Finder in System Settings › Privacy › Automation)" >&2
fi

# The disk icon goes in after Finder is done: Finder drops .VolumeIcon.icns while laying out.
cp "$APP/Contents/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
SetFile -a C "$MOUNT" 2>/dev/null || true

rm -rf "$MOUNT/.fseventsd"
chmod -Rf go-w "$MOUNT" 2>/dev/null || true
sync
hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -quiet -force
MOUNT=""

mkdir -p "$DIST"
DMG="$DIST/BeautifulTerm-$VERSION.dmg"
rm -f "$DMG"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null

echo "✓ $DMG ($(du -h "$DMG" | cut -f1))"
