#!/bin/bash
# One-command install (or update) for Island.
#
#   From a clone:   ./scripts/install.sh
#   Without one:    curl -fsSL https://raw.githubusercontent.com/gaoluyi040207-debug/island-notch/main/scripts/install.sh | bash
#
# It checks your Mac, builds Island from source, installs it to ~/Applications, connects it to
# Claude Code (and Codex, if installed) and starts it. Run it again at any time to update.
#
# Options:
#   --no-hooks    don't connect Claude Code / Codex (you can do it later in Settings → Integrations)
#   --no-launch   don't start Island at the end
# Environment:
#   ISLAND_DIR    where to clone the source when not run from a clone (default ~/.island-notch/src)
#   INSTALL_DIR   where to install Island.app (default ~/Applications)
#   SIGN_ID       code-signing identity (default: your Apple Development certificate, else ad hoc)
set -euo pipefail

REPO_URL="https://github.com/gaoluyi040207-debug/island-notch.git"
HOOKS=1
LAUNCH=1
for arg in "$@"; do
  case "$arg" in
    --no-hooks) HOOKS=0 ;;
    --no-launch) LAUNCH=0 ;;
    -h|--help) sed -n '2,17p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)" >&2; exit 64 ;;
  esac
done

step() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
fail() { printf '\n\033[31mError:\033[0m %s\n' "$1" >&2; exit "${2:-1}"; }

# 1. Requirements -------------------------------------------------------------------------------
step "Checking your Mac"
[ "$(uname -s)" = "Darwin" ] || fail "Island only runs on macOS."
MACOS="$(sw_vers -productVersion)"
[ "${MACOS%%.*}" -ge 14 ] || fail "Island needs macOS 14 Sonoma or later (this Mac has $MACOS)."
echo "macOS $MACOS ✓"

if ! xcrun --find swift >/dev/null 2>&1; then
  fail "The Swift compiler isn't installed. Run:

    xcode-select --install

then follow the dialog that appears, and run this installer again." 2
fi
SWIFT_VERSION="$(swift --version 2>/dev/null | sed -n 's/.*Swift version \([0-9][0-9.]*\).*/\1/p' | head -1)"
echo "Swift ${SWIFT_VERSION:-?} ✓"
command -v git >/dev/null || fail "git isn't installed. Run: xcode-select --install" 2

# 2. Source ---------------------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)"
if [ -f "$SCRIPT_DIR/../Package.swift" ] && grep -q IslandReplica "$SCRIPT_DIR/../Package.swift"; then
  SRC="$(cd "$SCRIPT_DIR/.." && pwd)"
  step "Using the source in $SRC"
else
  SRC="${ISLAND_DIR:-$HOME/.island-notch/src}"
  if [ -d "$SRC/.git" ]; then
    step "Updating the source in $SRC"
    git -C "$SRC" pull --ff-only
  else
    step "Downloading the source to $SRC"
    mkdir -p "$(dirname "$SRC")"
    git clone --depth 1 "$REPO_URL" "$SRC"
  fi
fi
cd "$SRC"

# 3. Build and install ----------------------------------------------------------------------------
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
export INSTALL_DIR
APP="$INSTALL_DIR/Island.app"

# Only the copy being replaced counts, not other builds that happen to be running.
WAS_RUNNING=0
if pgrep -qf "$APP/Contents/MacOS/Island"; then
  WAS_RUNNING=1
fi

step "Building Island (the first build takes a few minutes)"
./scripts/build-app.sh

if [ "$WAS_RUNNING" = 1 ]; then
  step "Restarting Island to load the new version"
  pkill -f "$APP/Contents/MacOS/Island" || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -qf "$APP/Contents/MacOS/Island" || break; sleep 0.5; done
fi

# 4. Connect agents -------------------------------------------------------------------------------
if [ "$HOOKS" = 1 ]; then
  step "Connecting Claude Code and Codex"
  "$APP/Contents/MacOS/Island" --install-hooks || fail "Couldn't install the hooks (see above). Island is installed; you can retry in Settings → Integrations."
fi

# 5. Launch ---------------------------------------------------------------------------------------
if [ "$LAUNCH" = 1 ] || [ "$WAS_RUNNING" = 1 ]; then
  step "Starting Island"
  open "$APP"
fi

cat <<EOF

$(printf '\033[32m')✓ Island is installed$(printf '\033[0m') at $APP

Next:
  • Look for Island in the notch at the top of your screen.
  • Restart any Claude Code or Codex sessions that were already running.
  • Try it without a real agent:   $SRC/scripts/demo.sh sessions
  • Check the connection:          "$APP/Contents/MacOS/Island" --hooks-status
  • Update later:                  run this installer again
EOF
