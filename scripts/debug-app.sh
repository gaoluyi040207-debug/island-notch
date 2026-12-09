#!/bin/bash
# Rebuilds and relaunches a regular-app debug copy (~/Applications/IslandDebug.app) for live screenshots.
set -e
cd "$(dirname "$0")/.."
pkill -f "/Contents/MacOS/Island$" || true; sleep 0.5
./scripts/build-app.sh >/dev/null
D=~/Applications/IslandDebug.app
rm -rf "$D" && ditto --noextattr build/Island.app "$D"
plutil -remove LSUIElement "$D/Contents/Info.plist"
plutil -replace IslandDebugRegular -bool true "$D/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.island.replica.debug "$D/Contents/Info.plist"
xattr -cr "$D"; codesign --force --sign - "$D" 2>/dev/null
open "$D"; sleep 1.5
echo "relaunched"
