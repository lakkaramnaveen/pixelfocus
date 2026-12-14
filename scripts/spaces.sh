#!/bin/bash
# Spaces and tabs: a window going full screen (its own Space), switching Spaces with ⌃← / ⌃→ (as
# between desktops), leaving full screen, and native window tabs (⌃Tab). Each checks the lit area
# against the front window in the window server, and times how long that takes.
#
# Uses throwaway TextEdit documents (refuses to run if TextEdit is already open) and your Space
# shortcuts (⌃← / ⌃→, System Settings › Keyboard › Shortcuts › Mission Control); sends keys, so leave
# the Mac alone for the ~40 s it runs. Restores preferences and the installed copy.
#   Usage: scripts/spaces.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
B="$APP/Contents/MacOS/PixelFocus"
[[ -x "$B" ]] || { echo "build first: ./build.sh"; exit 1; }
pgrep -x TextEdit >/dev/null && { echo "TextEdit is open: close it first (this test opens and quits its own)."; exit 1; }

TMP=$(mktemp -d)
# The installed copy runs under a login agent that restarts it: test a copy of it from elsewhere,
# so stopping and starting the test copy can't race the agent (or leave the installed one quit).
if [[ "$APP" == /Applications/* || "$APP" == "$HOME/Applications/"* ]]; then
  ditto "$APP" "$TMP/copy/PixelFocus.app"; APP="$TMP/copy/PixelFocus.app"; B="$APP/Contents/MacOS/PixelFocus"
fi
H="$TMP/edge-helper"
source scripts/tool.sh
tool edge-helper "$H" || { echo "could not compile scripts/edge-helper.swift"; exit 1; }
tool banner-check "$TMP/banner-check" || { echo "could not compile scripts/banner-check.swift"; exit 1; }
# banner <where>: a notification banner arrives; all of it lit while it's up (≤ 60 ms: one look or two
# as it first slides in), the window stays lit.
banner() {
  local partly n; read -r partly n < <("$TMP/banner-check" - 2>"$TMP/banner-why")
  if (( n >= 1 && partly <= 60 )); then ok "$1: the banner lit while it was up (partly black $partly ms)"
  elif (( n == 0 )); then bad "$1: no banner came (Do Not Disturb or a Focus on?)"
  else bad "$1: part of the banner black for $partly ms ($(cat "$TMP/banner-why"))"; fi
}
# The app in front now (usually your terminal): given back at the end, and used as "another app".
TERMAPP=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.localizedName)' 2>/dev/null)
case "$TERMAPP" in ""|TextEdit|PixelFocus) TERMAPP=Finder ;; esac

# Hand the installed copy back as it was (focus on stays on).
INSTALLED=""
for p in $(pgrep -x PixelFocus); do
  path=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's|^n\(.*\)/Contents/MacOS/PixelFocus$|\1|p' | head -1)
  [[ -n "$path" && "$path" != "$APP" ]] && INSTALLED="$path"
done
source scripts/session.sh
SESSION_BEFORE=$(session_carry)
[[ -n "$INSTALLED" ]] && { "$INSTALLED/Contents/MacOS/PixelFocus" quit >/dev/null 2>&1; sleep 1; }
"$B" quit >/dev/null 2>&1; sleep 0.5
PREFS_BACKUP="$TMP/prefs.plist"
defaults export com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -data "$SESSION_BEFORE" "$PREFS_BACKUP"
cleanup() {
  "$B" quit >/dev/null 2>&1; sleep 0.5; pkill -f "$B" 2>/dev/null
  # Gone before the preferences are put back: a copy still quitting writes its (cleared) session.
  for _ in $(seq 1 30); do pgrep -f "$B" >/dev/null || break; sleep 0.1; done; pkill -9 -f "$B" 2>/dev/null
  pkill -CONT -x TextEdit 2>/dev/null; osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1
  # Ours (each test refuses to start with TextEdit open): a sheet left up can block quitting.
  for _ in $(seq 1 20); do pgrep -x TextEdit >/dev/null || break; sleep 0.1; done; pkill -x TextEdit 2>/dev/null
  defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null
  [[ -n "$INSTALLED" ]] && open -g "$INSTALLED"
  "$H" activate "$TERMAPP" >/dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT; trap 'exit 130' INT TERM; trap '' PIPE
defaults write com.pixelfocus.app hasOnboarded -bool true
defaults write com.pixelfocus.app showHints -bool false
defaults write com.pixelfocus.app autoVideo -string off
defaults write com.pixelfocus.app deepFocusWiFiOff -bool false

PASS=0; FAIL=0
ok()  { echo "  ✓ $1"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
ms()  { perl -MTime::HiRes=time -e 'printf "%d", time*1000'; }
# settle <name> <limit_ms> <expected front window, e.g. "TextEdit 500,250 520x420"; * = any>:
# from now, how long until the front window is the expected one and the lit area matches it.
settle() {
  local t0 r; t0=$(ms)
  while :; do
    r=$("$H" check)
    case "$r" in OK\ $3) break;; esac
    (( $(ms) - t0 > 3000 )) && break
    sleep 0.03
  done
  local t=$(( $(ms) - t0 ))
  case "$r" in
    OK\ $3) if (( t <= $2 )); then ok "$1 (right in $t ms: ${r#* })"; else bad "$1: right only after $t ms (limit $2)"; fi;;
    *) bad "$1 — $r (expected: $3)";;
  esac
}
fullscreen() {   # <true|false>: the front TextEdit window
  osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to set value of attribute \"AXFullScreen\" of (first window whose subrole is \"AXStandardWindow\") to $1" >/dev/null 2>&1
}

("$B" >/dev/null 2>&1 &); sleep 2; PID=$(pgrep -f "$B" | head -1)
# TextEdit opens its own document and, on some systems, a small dialog at launch: dismiss both, so
# the one document made here is what's in front.
# It can come late, so wait for it up to 3 s.
dialogs() { osascript -e 'tell application "System Events" to tell process "TextEdit" to count (windows whose subrole is "AXDialog")' 2>/dev/null || echo 0; }
textedit_fresh   # no restored documents beside the test's (scripts/tool.sh)
osascript -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to activate' >/dev/null
for _ in $(seq 15); do (( $(dialogs) > 0 )) && { "$H" key 53; sleep 0.3; break; }; sleep 0.2; done
osascript -e 'tell application "TextEdit" to close every document saving no' -e 'tell application "TextEdit" to make new document' \
  -e 'tell application "TextEdit" to activate' >/dev/null
sleep 0.8
(( $(dialogs) > 0 )) && { "$H" key 53; sleep 0.3; }
# Placed and checked (a document still opening can miss the first move or resize).
doc_frame() {
  osascript -e 'tell application "System Events" to tell process "TextEdit"' -e 'set w to first window whose subrole is "AXStandardWindow"' \
    -e 'set {px, py} to position of w' -e 'set {sx, sy} to size of w' -e 'return (px as text) & "," & (py as text) & " " & (sx as text) & "x" & (sy as text)' -e 'end tell' 2>/dev/null
}
for _ in 1 2 3 4 5; do
  osascript -e 'tell application "System Events" to tell process "TextEdit"' \
    -e 'set position of (first window whose subrole is "AXStandardWindow") to {500, 250}' -e 'set size of (first window whose subrole is "AXStandardWindow") to {520, 420}' \
    -e 'set position of (first window whose subrole is "AXStandardWindow") to {500, 250}' -e 'end tell' >/dev/null
  sleep 0.3; [[ "$(doc_frame)" == "500,250 520x420" ]] && break
done
"$B" on >/dev/null; "$B" follow >/dev/null; sleep 1
DOC="TextEdit $(doc_frame)"
settle "document lit" 600 "$DOC"
read -r _ _ SW SH <<<"$(osascript -e 'tell application "Finder" to get bounds of window of desktop' | tr -d ',')"

echo "1. Full screen (its own Space)"
fullscreen true; sleep 1.5   # the animation
FULL=$("$H" check | awk '{print $2, $3, $4}')
[[ "$FULL" == TextEdit\ 0,* ]] && ok "the document is full screen ($FULL)" || bad "not full screen: $FULL"
settle "full-screen window lit" 1500 "$FULL"
banner "full screen"
settle "full-screen window lit after the banner" 300 "$FULL"
echo "2. ⌃← to the desktop, ⌃→ back"
"$H" key 123 ta; sleep 1.0    # the slide between Spaces
settle "on the desktop: the app in front there is lit" 800 "*"
[[ "$("$H" check)" != *"$FULL"* ]] && ok "really left the full-screen Space" || bad "⌃← didn't leave the full-screen Space (shortcut off?)"
"$H" key 124 ta; sleep 1.0
settle "full-screen Space again" 800 "$FULL"
echo "3. Leaving full screen"
fullscreen false; sleep 1.8
settle "document lit again, back in place" 1500 "$DOC"
banner "on the desktop"

echo "4. Native tabs (⌃Tab)"
osascript -e 'tell application "TextEdit" to make new document' >/dev/null; sleep 0.6
osascript -e 'tell application "System Events" to tell process "TextEdit" to click menu item "Merge All Windows" of menu "Window" of menu bar 1' >/dev/null 2>&1
sleep 1
TABS=$("$H" check | awk '{print $2, $3, $4}')
osascript -e 'tell application "System Events" to tell process "TextEdit" to get value of attribute "AXTabs" of (first window whose subrole is "AXStandardWindow")' >/dev/null 2>&1 \
  && ok "merged into one window with tabs ($TABS)" || echo "  (could not confirm tabs through Accessibility)"
settle "tabs merged: the window lit" 800 "$TABS"
before=$("$H" panes); flicker=0
for _ in 1 2 3 4 5 6; do
  "$H" key 48 t
  for _ in 1 2 3 4 5 6 7 8; do [[ "$("$H" panes)" != "$before" ]] && flicker=$((flicker+1)); sleep 0.025; done
  sleep 0.2
done
settle "after 6 tab switches: the window lit" 300 "$TABS"
(( flicker == 0 )) && ok "the black never moved while switching tabs" || bad "the black changed $flicker times while switching tabs (same window frame)"

echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
