#!/bin/bash
# Builds Island.app (release) into ./build, signs it and installs it to ~/Applications.
#
# Signing: your "Apple Development" certificate when the keychain has one (override with SIGN_ID=...),
# otherwise ad hoc. macOS remembers privacy permissions (Accessibility for window tiling) by signing
# identity, so with a certificate they survive rebuilds; an ad-hoc build must be allowed again each time.
# Install: iCloud-synced folders (like Documents) tag the bundle with Finder info, which breaks the
# signature check macOS runs before granting permissions, so the app runs from ~/Applications instead.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
swift build -c "$CONFIG" --arch arm64 --arch x86_64 2>/dev/null || swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path 2>/dev/null)"
[ -x "$BIN/IslandReplica" ] || BIN="$(swift build -c "$CONFIG" --arch arm64 --arch x86_64 --show-bin-path)"

STAGE="$(mktemp -d)"
APP="$STAGE/Island.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/Fonts"
cp "$BIN/IslandReplica" "$APP/Contents/MacOS/Island"
cp "$BIN/island-bridge" "$APP/Contents/Helpers/island-bridge"
cp "$BIN/island-fan-helper" "$APP/Contents/Helpers/island-fan-helper"
cp Resources/Fonts/*.otf "$APP/Contents/Resources/Fonts/"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key><string>Island</string>
  <key>CFBundleName</key><string>Island</string>
  <key>CFBundleExecutable</key><string>Island</string>
  <key>CFBundleIdentifier</key><string>local.island.replica</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Island controls your terminal app to jump to the right session, and Music or Spotify to show and control what's playing.</string>
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>Island shows your upcoming events and meeting links in the notch. Your events stay on your Mac.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}"
SIGN_ID="${SIGN_ID:--}"
xattr -cr "$APP"
codesign --force --sign "$SIGN_ID" "$APP/Contents/Helpers/island-bridge"
codesign --force --sign "$SIGN_ID" "$APP/Contents/Helpers/island-fan-helper"
codesign --force --sign "$SIGN_ID" "$APP"
mkdir -p build && rm -rf build/Island.app
ditto --noextattr --noqtn "$APP" build/Island.app
rm -rf "$STAGE"
echo "Built build/Island.app (signed: ${SIGN_ID/#-/ad hoc})"

INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_DIR/Island.app"
ditto --noextattr --noqtn build/Island.app "$INSTALL_DIR/Island.app"
xattr -d com.apple.FinderInfo "$INSTALL_DIR/Island.app" 2>/dev/null || true
codesign --verify --deep --strict "$INSTALL_DIR/Island.app"
# Make the installed copy the one macOS opens (and asks permissions for), not the build copy.
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSR" -u "$PWD/build/Island.app" 2>/dev/null || true
"$LSR" -f "$INSTALL_DIR/Island.app"
echo "Installed $INSTALL_DIR/Island.app"
