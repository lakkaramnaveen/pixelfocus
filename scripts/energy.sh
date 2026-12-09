#!/usr/bin/env bash
# Measures PixelFocus's own cost in each state: CPU (from CPU-time delta) and idle wakeups/s
# (from the kernel's cumulative counter). Usage: scripts/energy.sh [seconds-per-state]
# Uses build/PixelFocus.app; briefly blacks out the screen and activates Chrome if present.
set -euo pipefail
cd "$(dirname "$0")/.."
SECS=${1:-30}
# Wait this long after each switch: for 8 s after a change PixelFocus checks windows 4×/s on
# purpose, so measuring right away reports the transition, not the steady state.
SETTLE=${SETTLE:-10}
B="$PWD/build/PixelFocus.app/Contents/MacOS/PixelFocus"
[[ -x "$B" ]] || { echo "build first: ./build.sh"; exit 1; }
# Bundle path of a running PixelFocus other than $1 (argv[0] is relative under launchd, so ask lsof).
other_running_app() {
  local p path
  for p in $(pgrep -x PixelFocus); do
    path=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's|^n\(.*\)/Contents/MacOS/PixelFocus$|\1|p' | head -1)
    if [[ -n "$path" && "$path" != "$1" ]]; then echo "$path"; return 0; fi
  done
  return 0   # none: not an error (under `set -e` a false test here used to end the script silently)
}
RESTART_APP=$(other_running_app "${B%/Contents/MacOS/PixelFocus}")
# A clean quit clears the saved focus session: keep it, so the user's copy comes back as it was.
SESSION_BEFORE=$(defaults export com.pixelfocus.app - 2>/dev/null | plutil -extract focusSession xml1 -o - - 2>/dev/null || true)
"$B" quit >/dev/null 2>&1 || true; sleep 1
# A copy that didn't quit (e.g. a dialog open) must not be measured or left behind.
pkill -f "$B" 2>/dev/null || true; sleep 0.5
# Measure the app, not its on-screen hints; put the user's preferences back afterwards.
PREFS_BACKUP=$(mktemp)
defaults export com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -xml "$SESSION_BEFORE" "$PREFS_BACKUP"
# Quit, and kill if a dialog blocks quitting: the test build must never be left running.
trap '"$B" quit >/dev/null 2>&1; sleep 0.5; pkill -f "$B" 2>/dev/null; defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null; rm -f "$PREFS_BACKUP"; [[ -n "$RESTART_APP" ]] && open -g "$RESTART_APP"' EXIT
defaults write com.pixelfocus.app showHints -bool false
defaults write com.pixelfocus.app autoVideo -string off
defaults write com.pixelfocus.app deepFocusWiFiOff -bool false   # never cut the network
defaults write com.pixelfocus.app deepFocusConfirmEnd -bool false   # no dialog when the test ends Deep Focus
("$B" >/dev/null 2>&1 &); sleep 3
PID=$(pgrep -f "$B" | head -1)

cputime() { ps -o time= -p "$PID" | awk -F'[:.]' '{ if (NF==3) print $1*60+$2+$3/100; else print $1*3600+$2*60+$3+$4/100 }'; }
wakeups() { top -l 1 -pid "$PID" -stats pid,idlew 2>/dev/null | awk -v p="$PID" '$1==p {gsub(/\+/,"",$2); print $2}'; }
measure() {
  local c0 w0 c1 w1; c0=$(cputime); w0=$(wakeups); sleep "$SECS"; c1=$(cputime); w1=$(wakeups)
  awk -v n="$1" -v c="$(echo "$c1 - $c0" | bc)" -v w="$((w1 - w0))" -v s="$SECS" \
    'BEGIN { printf "  %-30s CPU %5.2f%%   idle wakeups %4.1f/s\n", n, c/s*100, w/s }'
}

APP_TO_FOCUS="Google Chrome"; osascript -e "id of application \"$APP_TO_FOCUS\"" >/dev/null 2>&1 || APP_TO_FOCUS="Finder"
echo "PixelFocus energy, ${SECS}s per state (target: $APP_TO_FOCUS)"
sleep 3   # let launch settle
measure "focus off"
osascript -e "tell application \"$APP_TO_FOCUS\" to activate"; sleep 0.5
"$B" on >/dev/null; sleep "$SETTLE"; measure "focus on, follow, idle"
"$B" video >/dev/null; sleep "$SETTLE"; measure "video mode"
"$B" off >/dev/null; "$B" deep-focus 5 >/dev/null 2>&1; sleep "$SETTLE"; measure "deep focus"
"$B" deep-focus end >/dev/null
