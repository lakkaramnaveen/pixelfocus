#!/usr/bin/env bash
# Measures PixelFocus's own cost in each state: CPU (from CPU-time delta) and idle wakeups/s
# (from the kernel's cumulative counter). Usage: scripts/energy.sh [seconds-per-state]
# Uses build/PixelFocus.app; briefly blacks out the screen. Measured with the app already in front
# (nothing is switched); ENERGY_APP="Google Chrome" brings that app forward first.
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
STATUS_BEFORE=$([[ -n "$RESTART_APP" ]] && "$RESTART_APP/Contents/MacOS/PixelFocus" status 2>/dev/null || echo "not running")
echo "your copy: ${RESTART_APP:-none running} ($STATUS_BEFORE)" >&2
# A clean quit clears the saved focus session: keep it, so the user's copy comes back as it was.
source scripts/session.sh
SESSION_BEFORE=$(session_carry)
"$B" quit >/dev/null 2>&1 || true; sleep 1
# A copy that didn't quit (e.g. a dialog open) must not be measured or left behind.
pkill -f "$B" 2>/dev/null || true; sleep 0.5
# Measure the app, not its on-screen hints; put the user's preferences back afterwards.
PREFS_BACKUP=$(mktemp)
defaults export com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -data "$SESSION_BEFORE" "$PREFS_BACKUP" || true
# Quit, and kill if a dialog blocks quitting: the test build must never be left running.
cleanup() {
  set +e   # under `set -e`, pkill finding nothing ended the cleanup before your copy came back
  "$B" quit >/dev/null 2>&1; sleep 0.5; pkill -f "$B" 2>/dev/null
  # Gone before the preferences are put back: a copy still quitting writes its (cleared) session.
  for _ in $(seq 1 30); do pgrep -f "$B" >/dev/null || break; sleep 0.1; done; pkill -9 -f "$B" 2>/dev/null
  defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null; rm -f "$PREFS_BACKUP"
  if [[ -n "$RESTART_APP" ]]; then
    open -g "$RESTART_APP"
    # Back as it was: it reads the carried-over session at launch (wait for it to answer).
    for _ in $(seq 1 50); do case "$("$RESTART_APP/Contents/MacOS/PixelFocus" status 2>/dev/null)" in on*|off*) break;; esac; sleep 0.1; done
    echo "your copy: $("$RESTART_APP/Contents/MacOS/PixelFocus" status 2>/dev/null) (was: $STATUS_BEFORE)" >&2
  fi
}
trap cleanup EXIT; trap 'exit 130' INT TERM; trap '' PIPE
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

APP_TO_FOCUS="${ENERGY_APP:-$(osascript -e 'tell application "System Events" to name of first process whose frontmost is true')}"
echo "PixelFocus energy, ${SECS}s per state (target: $APP_TO_FOCUS)"
sleep 3   # let launch settle
measure "focus off"
[[ -n "${ENERGY_APP:-}" ]] && { osascript -e "tell application \"$APP_TO_FOCUS\" to activate"; sleep 0.5; }
"$B" on >/dev/null; sleep "$SETTLE"; measure "focus on, follow, idle"
"$B" video >/dev/null; sleep "$SETTLE"; measure "video mode"
"$B" off >/dev/null; "$B" deep-focus 5 >/dev/null 2>&1; sleep "$SETTLE"; measure "deep focus"
"$B" deep-focus end >/dev/null
