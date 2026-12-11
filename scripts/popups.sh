#!/bin/bash
# Pop-ups of apps that aren't the window in focus: each must be lit (quickly) and stay lit while
# it's up. Script dialogs and alerts (`osascript`: an app with no bundle id, which takes the front),
# a dialog of a background app (System Events), and a notification banner over them. ~20 s.
# Uses a throwaway TextEdit document (refuses to run if TextEdit is already open); each dialog
# closes itself after a few seconds. Restores preferences and the installed copy.
#   Usage: scripts/popups.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
B="$APP/Contents/MacOS/PixelFocus"
[[ -x "$B" ]] || { echo "build first: ./build.sh"; exit 1; }
pgrep -x TextEdit >/dev/null && { echo "TextEdit is open: close it first (this test opens and quits its own)."; exit 1; }

TMP=$(mktemp -d)
# The installed copy runs under a login agent that restarts it: test a copy of it from elsewhere,
# so stopping and starting the test copy can't race the agent.
if [[ "$APP" == /Applications/* || "$APP" == "$HOME/Applications/"* ]]; then
  ditto "$APP" "$TMP/copy/PixelFocus.app"; APP="$TMP/copy/PixelFocus.app"; B="$APP/Contents/MacOS/PixelFocus"
fi
P="$TMP/popup-check"; H="$TMP/edge-helper"
source scripts/tool.sh
tool popup-check "$P" || { echo "could not compile scripts/popup-check.swift"; exit 1; }
tool banner-check "$TMP/banner-check" || { echo "could not compile scripts/banner-check.swift"; exit 1; }
tool edge-helper "$H" || { echo "could not compile scripts/edge-helper.swift"; exit 1; }
case "${TERM_PROGRAM:-}" in
  Apple_Terminal) TERMAPP=Terminal ;; iTerm.app) TERMAPP=iTerm2 ;; *) TERMAPP=Finder ;;
esac

# Whatever copy is running now is handed back afterwards, as it was (focus on stays on).
RUNNING=""
for p in $(pgrep -x PixelFocus); do
  RUNNING=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's|^n\(.*\)/Contents/MacOS/PixelFocus$|\1|p' | head -1)
done
source scripts/session.sh
SESSION_BEFORE=$(session_carry)
[[ -n "$RUNNING" ]] && { "$RUNNING/Contents/MacOS/PixelFocus" quit >/dev/null 2>&1; sleep 1; }
"$B" quit >/dev/null 2>&1; sleep 0.5
PREFS_BACKUP="$TMP/prefs.plist"
defaults export com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -data "$SESSION_BEFORE" "$PREFS_BACKUP"
MOUSE=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var p=$.NSEvent.mouseLocation; Math.round(p.x)+" "+Math.round(p.y)')
cleanup() {
  "$B" quit >/dev/null 2>&1; sleep 0.5; pkill -f "$B" 2>/dev/null
  osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1
  defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null
  [[ -n "$RUNNING" ]] && open -g "$RUNNING"
  "$H" activate "$TERMAPP" >/dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT; trap 'exit 130' INT TERM; trap '' PIPE
defaults write com.pixelfocus.app hasOnboarded -bool true
defaults write com.pixelfocus.app showHints -bool false
defaults write com.pixelfocus.app autoVideo -string off

("$B" >/dev/null 2>&1 &)
# Up and answering ("not running" also exits 0, so check what it says).
for _ in $(seq 1 50); do case "$("$B" status 2>/dev/null)" in on*|off*) break;; esac; sleep 0.1; done
"$B" on >/dev/null; "$B" follow >/dev/null
osascript -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to activate' >/dev/null
sleep 1
osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of (first window whose subrole is "AXStandardWindow") to {500, 250}' \
          -e 'tell application "System Events" to tell process "TextEdit" to set size of (first window whose subrole is "AXStandardWindow") to {500, 400}' >/dev/null
# Pointer on the document, away from where banners appear (hovering one keeps it up).
"$H" click 750 450 >/dev/null 2>&1; sleep 0.5

PASS=0; FAIL=0
ok()  { echo "  ✓ $1"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
# popup <name> <owner> <script>: runs the AppleScript (a dialog closing itself after 3 s) and checks it.
popup() {
  (osascript -e "$3" >/dev/null 2>&1 &)
  read -r seen lit black < <("$P" 2.6 "$2")
  if (( seen < 0 )); then bad "$1: never appeared"
  elif (( lit < 0 )); then bad "$1: black the whole time"
  elif (( lit <= 300 && black <= 60 )); then ok "$1: lit $lit ms after it appeared, stayed lit"
  else bad "$1: lit after $lit ms (limit 300), then partly black for $black ms"; fi
  sleep 0.8   # gone (gave up after 3 s)
  osascript -e 'tell application "TextEdit" to activate' >/dev/null; sleep 0.4
}
popup "script dialog (osascript, no bundle id)" osascript 'display dialog "PixelFocus test dialog" giving up after 3'
popup "script alert (osascript)" osascript 'display alert "PixelFocus test alert" message "from a script" giving up after 3'
popup "a background app's dialog (System Events)" "System Events" 'tell application "System Events" to display dialog "PixelFocus test" giving up after 3'
popup "a dialog asking for text" osascript 'display dialog "Name?" default answer "PixelFocus" giving up after 3'
# A banner arriving while a script dialog is up: both lit.
(osascript -e 'display dialog "PixelFocus test dialog" giving up after 4' >/dev/null 2>&1 &); sleep 0.5
read -r partly n < <("$TMP/banner-check" - 2>"$TMP/why")
(( n >= 1 && partly <= 60 )) && ok "a banner over a script dialog: lit (partly black $partly ms)" || bad "a banner over a script dialog: partly black $partly ms, banners $n ($(cat "$TMP/why"))"
echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
