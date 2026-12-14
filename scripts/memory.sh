#!/bin/bash
# Memory: works PixelFocus hard for a while (every mode, darkness, toggles, app switches,
# notifications), then checks it with Apple's `leaks` (no leaked blocks) and that its memory
# settled (footprint growth from warm-up to the end ≤ 3 MB: caches fill once, then stay).
# Uses a throwaway TextEdit document; switches between it and the terminal. Restores
# preferences and the installed copy.
#   Usage: scripts/memory.sh [rounds (default 150)] [path/to/PixelFocus.app]
set -uo pipefail
cd "$(dirname "$0")/.."
ROUNDS="${1:-150}"
APP="${2:-build/PixelFocus.app}"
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
H="$TMP/edge-helper"
source scripts/tool.sh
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

("$B" >/dev/null 2>&1 &)
# Up and answering ("not running" also exits 0, so check what it says).
for _ in $(seq 1 50); do case "$("$B" status 2>/dev/null)" in on*|off*) break;; esac; sleep 0.1; done
"$B" on >/dev/null; "$B" follow >/dev/null
textedit_fresh   # no restored documents beside the test's (scripts/tool.sh)
osascript -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to activate' >/dev/null
sleep 1
osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of (first window whose subrole is "AXStandardWindow") to {500, 250}' \
          -e 'tell application "System Events" to tell process "TextEdit" to set size of (first window whose subrole is "AXStandardWindow") to {500, 400}' >/dev/null
# Pointer on the document, away from where banners appear (hovering one keeps it up).
"$H" click 750 450 >/dev/null 2>&1; sleep 0.5

PASS=0; FAIL=0
ok()  { echo "  ✓ $1"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
PID=$(pgrep -f "$B" | head -1)
# Physical footprint (what Activity Monitor shows), in KB.
footprint() { command footprint -p "$PID" 2>/dev/null | awk '/phys_footprint:/ { m = ($3 ~ /^G/) ? 1048576 : ($3 ~ /^M/) ? 1024 : 1; printf "%d", $2 * m; exit }'; }
round() {
  local i=$1
  for c in on pin follow video follow "darkness 80" "darkness 100" add add toggle toggle; do "$B" $c >/dev/null 2>&1; done
  if (( i % 2 )); then "$H" activate "$TERMAPP" >/dev/null 2>&1; else osascript -e 'tell application "TextEdit" to activate' >/dev/null 2>&1; fi
  (( i % 25 == 0 )) && osascript -e "display notification \"memory round $i\" with title \"PixelFocus test\"" >/dev/null 2>&1
  sleep 0.05
}
echo "Warm-up (20 rounds)"
for i in $(seq 1 20); do round "$i"; done; sleep 2
BASE=$(footprint); echo "  footprint after warm-up: $((BASE / 1024)) MB"
echo "Workload ($ROUNDS rounds)"
t0=$(date +%s)
for i in $(seq 1 "$ROUNDS"); do round "$i"; done
"$B" on >/dev/null; "$B" follow >/dev/null; sleep 3
END=$(footprint); echo "  footprint at the end: $((END / 1024)) MB ($(( $(date +%s) - t0 )) s of work)"
pgrep -f "$B" >/dev/null && ok "still running after $ROUNDS rounds" || bad "PixelFocus died during the workload"
(( END - BASE <= 3072 )) && ok "memory settled (+$(( (END - BASE) )) KB)" || bad "memory grew $(( (END - BASE) / 1024 )) MB over the workload"
L=$(leaks "$PID" 2>/dev/null | awk '/leaks for/ {print $3; exit}')
[[ "$L" == 0 ]] && ok "no leaks (Apple's leaks tool)" || bad "leaks: ${L:-could not run} ($(leaks "$PID" 2>/dev/null | grep -m3 "LEAK:" | tr '\n' ' '))"
echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
