#!/bin/bash
# Mission Control, App Exposé and Show Desktop: the black steps aside while one is up (it covered
# every window thumbnail but the front window's) and comes back, on the right window, after.
#
# Uses a throwaway TextEdit document (refuses to run if TextEdit is already open); opens each
# through Mission Control.app, so leave the Mac alone for the ~30 s it runs. Restores
# preferences and the installed copy.
#   Usage: scripts/overview.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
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
tool overview-probe "$P" || { echo "could not compile scripts/overview-probe.swift"; exit 1; }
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
osascript -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to activate' >/dev/null
sleep 1
osascript -e 'tell application "System Events" to tell process "TextEdit"' \
  -e 'set position of (first window whose subrole is "AXStandardWindow") to {500, 250}' -e 'set size of (first window whose subrole is "AXStandardWindow") to {520, 420}' -e 'end tell' >/dev/null
"$B" on >/dev/null; "$B" follow >/dev/null; sleep 1.5

PASS=0; FAIL=0
# The Dock restarted while PixelFocus runs (its settings changed, an update, a crash): Mission
# Control is announced by the new Dock, which must be found and watched again: the Dock is
# restarted after the three cases, and Mission Control checked once more (not with ONLY=).
CASES=("Mission Control:" "App Exposé:2" "Show Desktop:1")
[[ -z "${ONLY:-}" ]] && CASES+=("restart" "Mission Control:")
for m in "${CASES[@]}"; do
  if [[ "$m" == restart ]]; then
    echo "  (restarting the Dock)"; killall Dock; sleep 3; continue
  fi
  name=${m%%:*}; arg=${m#*:}
  [[ -n "${ONLY:-}" && "$name" != "$ONLY" ]] && continue
  osascript -e 'tell application "TextEdit" to activate' >/dev/null; sleep 1
  if [[ -n "${DEBUG:-}" ]]; then DEBUG=1 "$P" $arg >"$TMP/out" 2>"$TMP/timeline"; sed 's/^/   /' "$TMP/timeline"; read -r shown aside stayed back ok right <"$TMP/out"
  else read -r shown aside stayed back ok right < <("$P" $arg); fi
  echo "  $name: up at ${shown} ms, black out of the way ${aside} ms later, back ${back} ms after it closed, on the right window ${right} ms after that"
  # Usually 15–180 ms; up to ~320 ms when macOS announces it late (measured, macOS 27).
  if (( shown >= 0 && aside >= 0 && aside <= 350 && stayed == 1 )); then echo "  ✓ $name: black out of the way within 350 ms, and stayed so"; PASS=$((PASS+1))
  else echo "  ✗ $name: aside ${aside} ms, stayed ${stayed}"; FAIL=$((FAIL+1)); fi
  # Show Desktop: nothing announces its end (checked every 0.1 s), and its windows slide back
  # after it, up to ~1 s.
  backlimit=400; limit=400; [[ "$arg" == 1 ]] && { backlimit=500; limit=1300; }
  if (( back >= 0 && back <= backlimit && ok == 1 && back + right <= limit )); then echo "  ✓ $name: black back, on the right window, within $limit ms"; PASS=$((PASS+1))
  else echo "  ✗ $name: back ${back} ms, right window ${ok} (${right} ms later)"; FAIL=$((FAIL+1)); fi
  sleep 1
done
echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
