#!/bin/bash
# Launch with damaged preferences: each key the app reads set to the wrong type, garbage data or
# an extreme value, one at a time. PixelFocus must start, answer, and turn on every time, falling
# back to the default for that setting. Your preferences are backed up and put back.
# NOTE: this briefly blacks out the screen, ~2 minutes.
#   Usage: scripts/prefs-fuzz.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
BIN="$APP/Contents/MacOS/PixelFocus"
P=com.pixelfocus.app
PASS=0; FAIL=0

other_running_app() {
  local p path
  for p in $(pgrep -x PixelFocus); do
    path=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's|^n\(.*\)/Contents/MacOS/PixelFocus$|\1|p' | head -1)
    [[ -n "$path" && "$path" != "$1" ]] && { echo "$path"; return; }
  done
}
RESTART_APP=$(other_running_app "$APP")
source scripts/session.sh
SESSION_BEFORE=$(session_carry)
"$BIN" quit >/dev/null 2>&1 || true
[[ -n "$RESTART_APP" ]] && "$RESTART_APP/Contents/MacOS/PixelFocus" quit >/dev/null 2>&1
for _ in 1 2 3 4 5 6; do pgrep -x PixelFocus >/dev/null || break; sleep 0.5; done
pkill -x PixelFocus; sleep 0.5
BACKUP=$(mktemp)
defaults export $P "$BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -data "$SESSION_BEFORE" "$BACKUP"
stop() { "$BIN" quit >/dev/null 2>&1; for _ in $(seq 1 30); do pgrep -f "$BIN" >/dev/null || break; sleep 0.1; done; pkill -9 -f "$BIN" 2>/dev/null; }
trap 'stop; defaults delete $P 2>/dev/null; defaults import $P "$BACKUP" 2>/dev/null; rm -f "$BACKUP"; [[ -n "$RESTART_APP" ]] && open -g "$RESTART_APP"' EXIT
trap 'exit 130' INT TERM; trap '' PIPE

case_() {   # <name> <defaults write arguments…>
  local name=$1; shift
  defaults delete $P 2>/dev/null; defaults import $P "$BACKUP"
  defaults write $P hasOnboarded -bool true; defaults write $P autoVideo -string off; defaults write $P autoOnBattery -bool false
  defaults write $P "$@"
  ("$BIN" >/dev/null 2>&1 &)
  local st=""
  for _ in $(seq 1 40); do st=$("$BIN" status 2>/dev/null); [[ "$st" == on* || "$st" == off* ]] && break; sleep 0.1; done
  "$BIN" on >/dev/null 2>&1; "$BIN" follow >/dev/null 2>&1; sleep 0.5
  local after=$("$BIN" status 2>/dev/null)
  if [[ "$after" == "on (follow)"* ]] && pgrep -f "$BIN" >/dev/null; then echo "  ✓ $name (started $st)"; PASS=$((PASS+1))
  else echo "  ✗ $name: started '$st', after on '$after'"; FAIL=$((FAIL+1)); fi
  stop
}

echo "PixelFocus with damaged preferences ($APP)"
case_ "darkness a word"                 opacity -string lots
case_ "darkness 1e30"                   opacity -float 1e30
case_ "margin -500"                     padding -float -500
case_ "switched-off displays a string"  uncoveredDisplays -string x
case_ "switched-off displays a dict"    uncoveredDisplays -dict a b
case_ "app rules garbage"               appRules -data deadbeef
case_ "app rules a string"              appRules -string '[[[['
case_ "focus stats garbage"             focusStats -data 00ff00ff
case_ "energy model wrong JSON"         savingsModel -data 7b2278223a317d
case_ "shortcuts garbage"               hotKeys -data 5b7b7d5d
case_ "shortcuts a string"              hotKeys -string nope
case_ "menu bar counter an emoji"       menuBarCounter -string '🤯'
case_ "auto video a number"             autoVideo -int 99
case_ "deep focus 999999999 min"        deepFocusMinutes -int 999999999
case_ "battery threshold -40"           autoOnBatteryBelow -int -40
case_ "saved session garbage"           focusSession -data 0102
case_ "last update check a string"      lastUpdateCheck -string yesterday
echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
