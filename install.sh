#!/bin/bash
# PixelFocus installer.
#   From a clone:  ./install.sh
#   One-liner:     curl -fsSL https://raw.githubusercontent.com/lakkaramnaveen/pixelfocus/main/install.sh | bash
set -euo pipefail
REPO="https://github.com/lakkaramnaveen/pixelfocus.git"
BRANCH="${PIXELFOCUS_BRANCH:-main}"

say() { printf "\033[1;36m==>\033[0m %s\n" "$*"; }

if ! xcode-select -p >/dev/null 2>&1; then
  say "Xcode Command Line Tools are required. Starting their installer…"
  xcode-select --install || true
  echo "Re-run this script when the installation finishes."
  exit 1
fi

SRC=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "$(dirname "${BASH_SOURCE[0]}")/Package.swift" ]]; then
  SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  say "Downloading PixelFocus ($BRANCH)…"
  git clone --quiet --depth 1 --branch "$BRANCH" "$REPO" "$TMP/pixelfocus"
  SRC="$TMP/pixelfocus"
fi

say "Building…"
"$SRC/build.sh" >/dev/null

DEST="/Applications"
[[ -w "$DEST" ]] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }

# A clean quit clears the saved focus session (it means "turned off"); keep it so an update leaves
# focus as it was, like the in-app updater does. Without its "restored at" stamp: this restart is
# deliberate, and a restore less than a minute old would otherwise read as a crash loop.
SESSION_JSON=$(mktemp)
SESSION_HEX=""
if defaults export com.pixelfocus.app - 2>/dev/null | plutil -extract focusSession raw -o - - 2>/dev/null | base64 -d > "$SESSION_JSON" 2>/dev/null \
   && [[ -s "$SESSION_JSON" ]]; then
  plutil -remove restoredAt "$SESSION_JSON" >/dev/null 2>&1 || true
  SESSION_HEX=$(xxd -p "$SESSION_JSON" | tr -d '\n')
fi
rm -f "$SESSION_JSON"

if pgrep -x PixelFocus >/dev/null; then
  say "Stopping running PixelFocus…"
  # Graceful quit first (exit 0, so the crash-restart agent leaves it alone), then force.
  # Sent by the new build: it always exists, wherever the running copy was installed.
  "$SRC/build/PixelFocus.app/Contents/MacOS/PixelFocus" quit >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6; do pgrep -x PixelFocus >/dev/null || break; sleep 0.5; done
  pkill -x PixelFocus || true
  sleep 1
fi

say "Installing to $DEST/PixelFocus.app"
rm -rf "$DEST/PixelFocus.app"
ditto "$SRC/build/PixelFocus.app" "$DEST/PixelFocus.app"
xattr -dr com.apple.quarantine "$DEST/PixelFocus.app" 2>/dev/null || true

for BIN in /opt/homebrew/bin /usr/local/bin "$HOME/.local/bin"; do
  if [[ -d "$BIN" && -w "$BIN" ]]; then
    ln -sf "$DEST/PixelFocus.app/Contents/MacOS/PixelFocus" "$BIN/pixelfocus"
    say "Command-line tool: $BIN/pixelfocus"
    break
  fi
done

[[ -n "$SESSION_HEX" ]] && defaults write com.pixelfocus.app focusSession -data "$SESSION_HEX"

say "Launching…"
open "$DEST/PixelFocus.app"
echo
echo "PixelFocus is in your menu bar. Shortcuts: ⌃⌥⌘B toggle · ⌃⌥⌘P pin · ⌃⌥⌘C crop · ⌃⌥⌘Q quit"
