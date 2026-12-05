#!/bin/bash
# Builds "Ufolio Browser.app" (Intel + Apple Silicon) and a drag-to-install DMG.
#
#   ./scripts/build-app.sh            → build/Ufolio Browser.app, UfolioBrowser-<version>.zip and HushBrowser-<version>.zip (the same update file; the old name keeps copies from before the rename updating) and UfolioBrowser-<version>.dmg
#   ./scripts/build-app.sh --no-dmg   → just the app
#   ./scripts/build-app.sh --quick    → just the app, for this Mac's own processor only (about twice
#                                       as fast; for local testing only, never for releases)
#
# Works with Apple's Command Line Tools; Xcode is not required.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(cat VERSION)"
APP_NAME="Ufolio Browser"
BUILD="build"
APP="$BUILD/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"

echo "→ Building Ufolio Browser $VERSION"
mkdir -p "$BUILD"

# Test hooks (benchmarks, the stress and leak tests, the smoothness meter) are only built in when
# asked for: UFOLIO_TESTS=1 ./scripts/build-app.sh. The app people download carries none of them.
TEST_FLAGS=()
if [ -n "${UFOLIO_TESTS:-}" ]; then TEST_FLAGS=(-D UFOLIO_TESTS); echo "  with test hooks"; fi

# --quick: only this Mac's processor (a test copy for this Mac). Releases always build both.
ARCHS="x86_64 arm64"
QUICK=""
if [ "${1:-}" = "--quick" ]; then ARCHS="$(uname -m)"; QUICK=1; echo "  quick build: $ARCHS only (local testing)"; fi

for ARCH in $ARCHS; do
  echo "  compiling for $ARCH"
  # -dead_strip: code nothing calls is left out of the app.
  swiftc -O -parse-as-library -sdk "$SDK" -target "$ARCH-apple-macos15.0" ${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"} \
    -Xlinker -dead_strip Sources/*.swift -o "$BUILD/Hush-$ARCH"
done
if [ -n "$QUICK" ]; then cp "$BUILD/Hush-$ARCHS" "$BUILD/Hush"
else lipo -create "$BUILD/Hush-x86_64" "$BUILD/Hush-arm64" -output "$BUILD/Hush"; fi
# The app ships without its internal symbol names (about half its size). A copy with them is kept
# beside the build, so a crash log's addresses can still be named: atos -o build/Hush-symbols -l <loaded at> <address>
cp "$BUILD/Hush" "$BUILD/Hush-symbols"
strip -x "$BUILD/Hush"

if [ ! -f Resources/AppIcon.icns ]; then
  echo "  drawing app icon"
  swift scripts/make-icon.swift "$PWD" >/dev/null
  iconutil -c icns "$BUILD/AppIcon.iconset" -o Resources/AppIcon.icns
fi

echo "  assembling app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$BUILD/Hush" "$APP/Contents/MacOS/Hush"
# A test build ("0.50.0-beta.1") gets a plain number as its build version, as macOS expects.
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/${VERSION%%-*}/g" Resources/Info.plist > "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp rules/youtube-ads.js "$APP/Contents/Resources/youtube-ads.js"   # YouTube ad blocking (updates itself, signed)
cp rules/youtube-shield.js "$APP/Contents/Resources/youtube-shield.js"   # YouTube shield (stops ads being planned; updates itself, signed)
cp rules/forcefield.json "$APP/Contents/Resources/forcefield.json"   # Force Field rules pack (updates itself, signed)
cp CHANGELOG.md "$APP/Contents/Resources/CHANGELOG.md"   # shown in What's New and Software Update
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Free "ad-hoc" signature: needed for Apple Silicon Macs to open the app at all.
codesign --force --deep --sign - "$APP"
codesign --verify --deep "$APP"

# The zip is what installed copies download when they update themselves.
# (Never for a quick build: it runs on this Mac's kind of processor only.)
if [ -z "$QUICK" ]; then
  ZIP="$BUILD/UfolioBrowser-$VERSION.zip"
  OLD_ZIP="$BUILD/HushBrowser-$VERSION.zip"
  rm -f "$ZIP" "$OLD_ZIP"
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
  # The same file under its old name: copies from before the rename only look for that one.
  # Identical bytes, so one signature covers both.
  cp "$ZIP" "$OLD_ZIP"
  echo "✓ $ZIP ($(du -h "$ZIP" | cut -f1)), also as $OLD_ZIP"
fi

if [ "${1:-}" != "--no-dmg" ] && [ -z "$QUICK" ]; then
  DMG="$BUILD/UfolioBrowser-$VERSION.dmg"
  rm -f "$DMG"
  if python3 -c "import dmgbuild" 2>/dev/null; then
    # The styled installer: drag Ufolio onto Applications over a custom background.
    echo "  making installer window"
    ART="$BUILD/dmg-art"
    swift scripts/make-dmg-background.swift "$ART" >/dev/null
    tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" -out "$ART/background.tiff" 2>/dev/null
    # (Through make-dmg.py: it adds the bookmark the macOS 26 Finder needs to show the picture.)
    python3 scripts/make-dmg.py scripts/dmg-settings.py "$APP_NAME" "$DMG" \
      app="$APP" background="$ART/background.tiff" >/dev/null
  else
    # Plain fallback when dmgbuild isn't installed (pip3 install dmgbuild).
    echo "  making plain installer disk image (install dmgbuild for the styled one)"
    STAGE="$BUILD/dmg"
    rm -rf "$STAGE"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
    rm -rf "$STAGE"
  fi
  echo "✓ $DMG ($(du -h "$DMG" | cut -f1))"
fi
echo "✓ $APP"
