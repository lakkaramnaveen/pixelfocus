#!/bin/bash
# Notification banners while focus is on: the banner must be lit (quickly), the rest of the screen
# must stay black the whole time, and its spot must turn black again once it leaves. (Banners are
# shown in a transparent full-screen window, which used to light the whole screen while one was up.)
#
# Posts real notifications (3 one by one, a burst of 3, one hovered, a flood of 20), and freezes
# and restarts Notification Center (macOS relaunches it at once) (from Script Editor; allow its notifications as banners, and turn off
# Do Not Disturb). Uses a throwaway TextEdit document (refuses to run if TextEdit is already open).
# Needs Accessibility for the terminal (to find the banner). Restores preferences and the installed copy.
#   Usage: scripts/notifications.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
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
swiftc -O -o "$P" scripts/notification-probe.swift 2>/dev/null || { echo "could not compile scripts/notification-probe.swift"; exit 1; }
swiftc -O -o "$H" scripts/edge-helper.swift 2>/dev/null || { echo "could not compile scripts/edge-helper.swift"; exit 1; }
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

("$B" >/dev/null 2>&1 &); sleep 2; "$B" on >/dev/null; "$B" follow >/dev/null
osascript -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to activate' >/dev/null
sleep 1
osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of (first window whose subrole is "AXStandardWindow") to {500, 250}' \
          -e 'tell application "System Events" to tell process "TextEdit" to set size of (first window whose subrole is "AXStandardWindow") to {500, 400}' >/dev/null
# Pointer on the document, away from where banners appear (hovering one keeps it up).
"$H" click 750 450 >/dev/null 2>&1; sleep 1.5

PASS=0; FAIL=0
for i in 1 2 3 burst hover; do
  read -r shown lit leak back held < <("$P" 200 900 "$i")
  echo "  notification $i: banner at ${shown} ms, lit at ${lit} ms, rest of screen unblacked for ${leak} ms, dark again ${back} ms after it left"
  if [[ "$i" == hover ]]; then
    if (( held == 1 )); then echo "  ✓ hovered banner stayed lit"; PASS=$((PASS+1)); else echo "  ✗ hovered banner went dark"; FAIL=$((FAIL+1)); fi
  fi
  if (( shown < 0 )); then echo "  ✗ no banner appeared (notifications for Script Editor off, or Do Not Disturb?)"; FAIL=$((FAIL+1)); continue; fi
  if (( lit >= 0 && lit - shown <= 300 )); then echo "  ✓ banner lit within 300 ms"; PASS=$((PASS+1)); else echo "  ✗ banner not lit within 300 ms"; FAIL=$((FAIL+1)); fi
  if (( leak <= 100 )); then echo "  ✓ rest of the screen stayed black"; PASS=$((PASS+1)); else echo "  ✗ rest of the screen was lit for $leak ms"; FAIL=$((FAIL+1)); fi
  if (( back >= 0 && back <= 400 )); then echo "  ✓ its spot black again"; PASS=$((PASS+1)); else echo "  ✗ its spot not black again within 400 ms"; FAIL=$((FAIL+1)); fi
  sleep 1
done
# How long the test copy takes to answer (it must never hang on Notification Center).
answer_ms() { local t0; t0=$(perl -MTime::HiRes=time -e 'printf "%d", time*1000'); "$B" status >/dev/null 2>&1
  echo $(( $(perl -MTime::HiRes=time -e 'printf "%d", time*1000') - t0 )); }
check_answers() {   # <name>: slowest of 5 status calls under 500 ms
  local worst=0 t; for _ in 1 2 3 4 5; do t=$(answer_ms); (( t > worst )) && worst=$t; sleep 0.3; done
  if (( worst < 500 )); then echo "  ✓ $1: answers in ≤ $worst ms"; PASS=$((PASS+1)); else echo "  ✗ $1: answered in $worst ms"; FAIL=$((FAIL+1)); fi
}

echo "  flood: 20 notifications at once"
"$P" 200 900 flood >"$TMP/flood" &
sleep 1; check_answers "during the flood"
wait; read -r shown lit leak back held <"$TMP/flood"
if (( leak <= 100 )); then echo "  ✓ rest of the screen stayed black"; PASS=$((PASS+1)); else echo "  ✗ rest of the screen lit for $leak ms"; FAIL=$((FAIL+1)); fi
sleep 3

echo "  Notification Center frozen with a banner up"
NCPID=$(pgrep -x NotificationCenter | head -1)
"$P" 200 900 >"$TMP/frozen" &
sleep 0.7; kill -STOP "$NCPID"
check_answers "while it's frozen"
kill -CONT "$NCPID"; wait
read -r shown lit leak back held <"$TMP/frozen"
if (( leak <= 100 )); then echo "  ✓ rest of the screen stayed black"; PASS=$((PASS+1)); else echo "  ✗ rest of the screen lit for $leak ms"; FAIL=$((FAIL+1)); fi
sleep 3

echo "  Notification Center restarted"
killall NotificationCenter 2>/dev/null
for _ in $(seq 1 50); do NEW=$(pgrep -x NotificationCenter | head -1); [[ -n "$NEW" && "$NEW" != "$NCPID" ]] && break; sleep 0.2; done
sleep 2
for i in first second; do
  read -r shown lit leak back held < <("$P" 200 900)
  echo "  $i after the restart: banner at ${shown} ms, lit at ${lit} ms, rest unblacked ${leak} ms, dark again ${back} ms after"
  limit=300; [[ $i == first ]] && limit=1600   # the first is found by polling, then it's watched again
  if (( shown >= 0 && lit >= 0 && lit - shown <= limit && leak <= 100 && back >= 0 && back <= 400 )); then
    echo "  ✓ $i banner handled"; PASS=$((PASS+1)); else echo "  ✗ $i banner"; FAIL=$((FAIL+1)); fi
  sleep 1
done
check_answers "after the restart"

[[ -n "$MOUSE" ]] && osascript -l JavaScript -e "ObjC.import('CoreGraphics'); var h=\$.CGDisplayPixelsHigh(\$.CGMainDisplayID()); \$.CGWarpMouseCursorPosition({x:${MOUSE% *}, y:h-${MOUSE#* }})" >/dev/null 2>&1
echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
