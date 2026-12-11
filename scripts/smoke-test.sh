#!/bin/bash
# End-to-end smoke test against the real app (needs a logged-in GUI session).
# Drives the app through its CLI and inspects the window server for the mask panes.
# NOTE: this briefly blacks out the screen.
#   Usage: scripts/smoke-test.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"   # open -a needs an absolute path
BIN="$APP/Contents/MacOS/PixelFocus"
PASS=0; FAIL=0

check() {  # check <name> <expected> <actual>
  if [[ "$3" == "$2" ]]; then echo "  ✓ $1"; PASS=$((PASS+1))
  else echo "  ✗ $1 — expected '$2', got '$3'"; FAIL=$((FAIL+1)); fi
}

# Count PixelFocus mask panes (window layer 26 = statusBar + 1).
panes() {
  swift - <<'SWIFT' 2>/dev/null
import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
print(l.filter { ($0["kCGWindowOwnerName"] as? String) == "PixelFocus" && ($0["kCGWindowLayer"] as? Int) == 26 }.count)
SWIFT
}

echo "PixelFocus smoke test ($APP)"
# Remember a running installed copy so it can be restarted afterwards.
# Bundle path of a running PixelFocus other than $1 (argv[0] is relative under launchd, so ask lsof).
other_running_app() {
  local p path
  for p in $(pgrep -x PixelFocus); do
    path=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's|^n\(.*\)/Contents/MacOS/PixelFocus$|\1|p' | head -1)
    [[ -n "$path" && "$path" != "$1" ]] && { echo "$path"; return; }
  done
}
RESTART_APP=$(other_running_app "$APP")
# A clean quit clears the saved focus session: keep it, so the user's copy comes back as it was.
source scripts/session.sh
SESSION_BEFORE=$(session_carry)
# Quit gracefully (exit 0) so a crash-restart launch agent doesn't bring it back mid-test.
"$BIN" quit >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6; do pgrep -x PixelFocus >/dev/null || break; sleep 0.5; done
pkill -x PixelFocus; sleep 0.5
# The test shares the app's preferences domain: back them up and restore on exit.
PREFS_BACKUP=$(mktemp)
defaults export com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -data "$SESSION_BEFORE" "$PREFS_BACKUP"
trap 'pkill -x PixelFocus 2>/dev/null; defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null; rm -f "$PREFS_BACKUP"; [[ -n "$RESTART_APP" ]] && open -g "$RESTART_APP"' EXIT
trap 'exit 130' INT TERM; trap '' PIPE   # the EXIT cleanup runs however it ends
defaults write com.pixelfocus.app hasOnboarded -bool true   # skip welcome window
defaults write com.pixelfocus.app autoVideo -string off      # deterministic: no automation
defaults write com.pixelfocus.app autoOnBattery -bool false
defaults write com.pixelfocus.app deepFocusConfirmEnd -bool false   # no dialog when the test ends Deep Focus

check "version"            "$(cat VERSION)" "$("$BIN" --version)"
check "status when stopped" "not running"   "$("$BIN" status)"
check "stats when stopped"  "Today:"        "$("$BIN" stats | head -1 | cut -c1-6)"

"$BIN" on >/dev/null; sleep 2.5          # launches the app with the command
check "launch + on"        "on (follow)"    "$("$BIN" status)"
[[ "$(panes)" -ge 1 ]] && check "mask panes shown" ok ok || check "mask panes shown" ">=1" "$(panes)"

"$BIN" pin >/dev/null; sleep 0.5
S=$("$BIN" status)
# Pin needs a focused non-PixelFocus window; either outcome is valid in CI-less GUI sessions.
[[ "$S" == "on (pin)" || "$S" == "on (follow)" ]] && check "pin" ok ok || check "pin" "on (pin)" "$S"

"$BIN" follow >/dev/null; sleep 0.5
check "follow"             "on (follow)"    "$("$BIN" status)"

"$BIN" toggle >/dev/null; sleep 0.5
check "toggle off"         "off"            "$("$BIN" status)"
check "mask panes hidden"  "0"              "$(panes)"

"$BIN" toggle >/dev/null; sleep 0.5
check "toggle on"          "on (follow)"    "$("$BIN" status)"
check "stats from the app"  "4"              "$("$BIN" stats | grep -cE '^(Today|Streak|Last 7 days|Last 30 days):')"

"$BIN" darkness 80 >/dev/null; sleep 0.5
check "darkness 80"        "0.8"            "$(defaults read com.pixelfocus.app opacity)"
check "darkness out of range rejected" "2" "$("$BIN" darkness 20 >/dev/null 2>&1; echo $?)"
defaults write com.pixelfocus.app opacity -float 1

open -g -a "$APP" "pixelfocus://off"; sleep 1
check "URL scheme off"     "off"            "$("$BIN" status)"
open -g -a "$APP" "pixelfocus://on"; sleep 1
check "URL scheme on"      "on (follow)"    "$("$BIN" status)"
"$BIN" off >/dev/null; sleep 0.5

# Timed focus: on <minutes> shows the time left; any off ends it.
"$BIN" on 25 >/dev/null; sleep 0.7
check "on 25 (timed)"      "on (follow) · 25 min left" "$("$BIN" status)"
"$BIN" off >/dev/null; sleep 0.5; "$BIN" on >/dev/null; sleep 0.5
check "off ends the timer" "on (follow)"    "$("$BIN" status)"
check "on 0 rejected (exit 2)" "2"          "$("$BIN" on 0 >/dev/null 2>&1; echo $?)"
"$BIN" off >/dev/null; sleep 0.5

# Deep Focus (Wi-Fi left alone): blocks turning off, ends cleanly, restores the previous state.
defaults write com.pixelfocus.app deepFocusWiFiOff -bool false
"$BIN" deep-focus 5 >/dev/null; sleep 1
S=$("$BIN" status)
[[ "$S" == *"deep focus"* ]] && check "deep focus starts" ok ok || check "deep focus starts" "…deep focus…" "$S"
"$BIN" off >/dev/null; sleep 0.5
S=$("$BIN" status)
[[ "$S" == *"deep focus"* ]] && check "off refused during deep focus" ok ok || check "off refused during deep focus" "…deep focus…" "$S"
"$BIN" deep-focus end >/dev/null; sleep 1
check "deep focus ends, focus back off" "off" "$("$BIN" status)"
defaults delete com.pixelfocus.app deepFocusWiFiOff 2>/dev/null || true

# Video automation: only verifiable when a regular app holds a display wake lock right now.
if pmset -g assertions | grep -q "Video Wake Lock"; then
  "$BIN" auto-video always >/dev/null
  sleep 7      # poll (3 s) + start delay (2 s)
  S=$("$BIN" status)   # "video" when Accessibility is granted, else the whole-window pin fallback
  # A video playing in picture-in-picture is followed in "follow" mode instead (the PiP stays lit).
  PIP=$(swift -e 'import AppKit
    let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    print(l.contains { w in let layer = w["kCGWindowLayer"] as? Int ?? 0
      return layer > 0 && layer < 24 && (w["kCGWindowOwnerName"] as? String ?? "") != "PixelFocus"
        && ((w["kCGWindowBounds"] as? [String: Double])?["Width"] ?? 0) >= 120 } ? "yes" : "no")' 2>/dev/null || echo no)
  if [[ "$PIP" == yes && "$S" == "on (follow)" ]]; then check "auto-on for playing video (in PiP: follow)" ok ok
  else
    [[ "$S" == "on (pin)" || "$S" == "on (video)" ]] && check "auto-on for playing video" ok ok \
      || check "auto-on for playing video" "on (pin|video)" "$S"
  fi
  "$BIN" off >/dev/null; sleep 4
  check "user off is respected (snooze)" "off" "$("$BIN" status)"
  "$BIN" auto-video off >/dev/null
else
  echo "  - video automation skipped (no video playing)"
fi

"$BIN" quit >/dev/null; sleep 1
check "quit"               "not running"    "$("$BIN" status)"
check "unknown command exits 2" "2" "$("$BIN" bogus >/dev/null 2>&1; echo $?)"
# Regression (1.9.0): empty or ":"-only commands used to crash the parser.
check "empty command exits 2"   "2" "$("$BIN" "" >/dev/null 2>&1; echo $?)"
check "colon command exits 2"   "2" "$("$BIN" ":" >/dev/null 2>&1; echo $?)"

echo "Passed $PASS, failed $FAIL"
[[ $FAIL -eq 0 ]]
