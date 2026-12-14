#!/bin/bash
# How fast the black follows you: an app switch, ⌘` to the app's other window, turning focus on and
# off. Each is timed from the action to the first frame the black moves and to the frame it settles,
# read from the window server every ~4 ms, and checked to end on the right window.
#
#
# Uses two throwaway TextEdit documents (refuses to run if TextEdit is already open) and Finder;
# sends keys, so leave the Mac alone for the ~1 minute it runs. Restores
# preferences (animations included) and the installed copy.
#   Usage: scripts/latency.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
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
P="$TMP/probe"; H="$TMP/edge-helper"
source scripts/tool.sh
tool latency-probe "$P" || { echo "could not compile scripts/latency-probe.swift"; exit 1; }
tool edge-helper "$H" || { echo "could not compile scripts/edge-helper.swift"; exit 1; }
# The app in front now (usually your terminal): given back at the end, and used as "another app".
TERMAPP=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.localizedName)' 2>/dev/null)
case "$TERMAPP" in ""|TextEdit|PixelFocus) TERMAPP=Finder ;; esac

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
  # Gone before the preferences are put back: a copy still quitting writes its (cleared) session.
  for _ in $(seq 1 30); do pgrep -f "$B" >/dev/null || break; sleep 0.1; done; pkill -9 -f "$B" 2>/dev/null
  osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1
  # Ours (each test refuses to start with TextEdit open): a sheet left up can block quitting.
  for _ in $(seq 1 20); do pgrep -x TextEdit >/dev/null || break; sleep 0.1; done; pkill -x TextEdit 2>/dev/null
  defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null
  [[ -n "$RUNNING" ]] && open -g "$RUNNING"
  "$H" activate "$TERMAPP" >/dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT; trap 'exit 130' INT TERM; trap '' PIPE
defaults write com.pixelfocus.app hasOnboarded -bool true
defaults write com.pixelfocus.app showHints -bool false
defaults write com.pixelfocus.app autoVideo -string off
("$B" >/dev/null 2>&1 &); sleep 2
textedit_fresh   # no restored documents beside the test's (scripts/tool.sh)
osascript -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to activate' >/dev/null
sleep 1
osascript -e 'tell application "System Events" to tell process "TextEdit"' \
  -e 'set position of (first window whose subrole is "AXStandardWindow") to {120, 160}' -e 'set size of (first window whose subrole is "AXStandardWindow") to {520, 420}' \
  -e 'set position of window 2 to {900, 420}' -e 'set size of window 2 to {560, 420}' -e 'end tell' >/dev/null
# A Finder window of our own (closed at the end; yours are left alone).
FINDER_WIN=$(osascript -e 'tell application "Finder" to set w to make new Finder window' \
  -e 'tell application "Finder" to set bounds of w to {300, 300, 1100, 800}' -e 'tell application "Finder" to return id of w' 2>/dev/null)
close_finder() { [[ -n "$FINDER_WIN" ]] && osascript -e "tell application \"Finder\" to close window id $FINDER_WIN" >/dev/null 2>&1; }
trap 'close_finder; cleanup' EXIT
osascript -e 'tell application "TextEdit" to activate' >/dev/null
"$B" on >/dev/null; "$B" follow >/dev/null; sleep 1.5

PASS=0; FAIL=0
# run <name> <limit_ms> <undo action|-> <action…>: 6 tries. Times PixelFocus's part: from the moment
# the window server shows the new front window to the black's first move and to its settling.
run() {
  local name=$1 limit=$2 undo=$3; shift 3
  local lags=() settles=() bad=0 none=0
  for _ in 1 2 3 4 5 6; do
    read -r switched first settled ok < <("$P" "$@")
    if (( switched < 0 )); then none=$((none+1))
    else
      local base=$switched
      lags+=($(( first < 0 ? 9999 : first - base ))); settles+=($(( settled < 0 ? 9999 : settled - base )))
      (( ok == 1 )) || bad=$((bad+1))
    fi
    [[ "$undo" != - ]] && { "$P" $undo >/dev/null; }
    sleep 0.6
  done
  if (( ${#settles[@]} < 3 )); then echo "  ✗ $name: the switch happened only ${#settles[@]} of 6 times"; FAIL=$((FAIL+1)); return; fi
  local l s w; l=$(printf '%s\n' "${lags[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
  s=$(printf '%s\n' "${settles[@]}" | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}')
  w=$(printf '%s\n' "${settles[@]}" | sort -n | tail -1)
  [[ -n "${VERBOSE:-}" ]] && echo "    every try, ms after the window changed: starts ${lags[*]} · settled ${settles[*]}"
  local from="the window changes"; [[ "$1" == run || "$1" == hotkey ]] && from="the key or command"
  printf "  %-30s black starts moving %4s ms after %s, settled %4s ms (worst %s ms)\n" "$name" "$l" "$from" "$s" "$w"
  if (( bad == 0 && w <= limit )); then echo "  ✓ $name: right window, settled ≤ $limit ms"; PASS=$((PASS+1))
  else echo "  ✗ $name: $bad ended on the wrong window, worst settle $w ms (limit $limit)"; FAIL=$((FAIL+1)); fi
}
for anim in true false; do
  # Read at launch: restart the test copy with the setting.
  "$B" quit >/dev/null 2>&1; sleep 1; defaults write com.pixelfocus.app animations -bool $anim
  ("$B" >/dev/null 2>&1 &); sleep 2; "$P" activate TextEdit >/dev/null; "$B" on >/dev/null; "$B" follow >/dev/null; sleep 1
  echo "animations: $anim"
  run "next window (⌘\`)" 300 - cmdbacktick
  run "switch app (TextEdit→Finder)" 300 "activate TextEdit" activate Finder
  run "toggle (shortcut ⌃⌥⌘B)" 300 - hotkey
  "$B" on >/dev/null; sleep 0.5
  run "toggle (command line)" 400 - run "$B" toggle
  "$B" on >/dev/null; sleep 0.5
done
[[ -n "$MOUSE" ]] && osascript -l JavaScript -e "ObjC.import('CoreGraphics'); var h=\$.CGDisplayPixelsHigh(\$.CGMainDisplayID()); \$.CGWarpMouseCursorPosition({x:${MOUSE% *}, y:h-${MOUSE#* }})" >/dev/null 2>&1
echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
