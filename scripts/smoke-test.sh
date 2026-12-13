#!/bin/bash
# End-to-end smoke test against the real app (needs a logged-in GUI session).
# Drives the app through its CLI and inspects the window server for the mask panes.
# NOTE: this briefly blacks out the screen.
#   Usage: scripts/smoke-test.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"   # open -a needs an absolute path
# The installed copy: test a copy of it, so it's restarted afterwards like any running copy
# (tested in place, it was left not running).
if [[ "$APP" == /Applications/* || "$APP" == "$HOME/Applications/"* ]]; then
  COPY=$(mktemp -d); ditto "$APP" "$COPY/PixelFocus.app"; APP="$COPY/PixelFocus.app"
fi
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
# Wait for the test copy to be gone first: its last write (the session, cleared as it quits)
# could otherwise land after the restore, and your copy would come back off.
trap 'pkill -x PixelFocus 2>/dev/null; for _ in $(seq 1 30); do pgrep -x PixelFocus >/dev/null || break; sleep 0.1; done; pkill -9 -x PixelFocus 2>/dev/null; defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null; rm -f "$PREFS_BACKUP"; [[ -n "${COPY:-}" ]] && rm -rf "$COPY"; [[ -n "$RESTART_APP" ]] && open -g "$RESTART_APP"' EXIT
trap 'exit 130' INT TERM; trap '' PIPE   # the EXIT cleanup runs however it ends
defaults write com.pixelfocus.app hasOnboarded -bool true   # skip welcome window
defaults write com.pixelfocus.app autoVideo -string off      # deterministic: no automation
defaults write com.pixelfocus.app autoOnBattery -bool false
defaults write com.pixelfocus.app deepFocusConfirmEnd -bool false   # no dialog when the test ends Deep Focus

check "version"            "$(cat VERSION)" "$("$BIN" --version)"
check "status when stopped" "not running"   "$("$BIN" status)"
check "stats when stopped"  "Today:"        "$("$BIN" stats | head -1 | cut -c1-6)"

# wait_for <status> [tries]: until the status reads that (every 50 ms, up to 2 s), not a fixed sleep.
wait_for() { for _ in $(seq 1 "${2:-40}"); do [[ "$("$BIN" status 2>/dev/null)" == "$1" ]] && return; sleep 0.05; done; }
"$BIN" on >/dev/null; wait_for "on (follow)" 100   # launches the app with the command
check "launch + on"        "on (follow)"    "$("$BIN" status)"
[[ "$(panes)" -ge 1 ]] && check "mask panes shown" ok ok || check "mask panes shown" ">=1" "$(panes)"
# The panes are only pictures: assistive apps (VoiceOver) must not list them as windows.
AXW=$(osascript -e "tell application \"System Events\" to count windows of (first process whose unix id is $(pgrep -x PixelFocus | head -1))" 2>/dev/null)
check "panes hidden from Accessibility" "0" "${AXW:-?}"
# Its log: what the launch above wrote is there (only its own subsystem is read).
LOGTEXT=$("$BIN" log 5 2>/dev/null)   # whole, then searched: grep -q would cut the pipe short (pipefail)
[[ "$LOGTEXT" == *"launched"* ]] && check "log shows the launch" ok ok || check "log shows the launch" "a 'launched' line" "none"

"$BIN" pin >/dev/null; wait_for "on (pin)" 10
S=$("$BIN" status)
# Pin needs a focused non-PixelFocus window; either outcome is valid in CI-less GUI sessions.
[[ "$S" == "on (pin)" || "$S" == "on (follow)" ]] && check "pin" ok ok || check "pin" "on (pin)" "$S"

"$BIN" follow >/dev/null; wait_for "on (follow)"
check "follow"             "on (follow)"    "$("$BIN" status)"

"$BIN" toggle >/dev/null; wait_for off
check "toggle off"         "off"            "$("$BIN" status)"
check "mask panes hidden"  "0"              "$(panes)"

"$BIN" toggle >/dev/null; wait_for "on (follow)"
check "toggle on"          "on (follow)"    "$("$BIN" status)"
# Another app posting a command (no token: see CommandChannel) must be ignored.
osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("com.pixelfocus.command", "off", $(), true)' >/dev/null 2>&1
sleep 0.4
check "a command from another app is ignored" "on (follow)" "$("$BIN" status)"
check "stats from the app"  "4"              "$("$BIN" stats | grep -cE '^(Today|Streak|Last 7 days|Last 30 days):')"

"$BIN" darkness 80 >/dev/null
for _ in $(seq 1 40); do [[ "$(defaults read com.pixelfocus.app opacity 2>/dev/null)" == 0.8 ]] && break; sleep 0.05; done
check "darkness 80"        "0.8"            "$(defaults read com.pixelfocus.app opacity)"
check "darkness out of range rejected" "2" "$("$BIN" darkness 20 >/dev/null 2>&1; echo $?)"
defaults write com.pixelfocus.app opacity -float 1

open -g -a "$APP" "pixelfocus://off"; wait_for off
check "URL scheme off"     "off"            "$("$BIN" status)"
open -g -a "$APP" "pixelfocus://on"; wait_for "on (follow)"
check "URL scheme on"      "on (follow)"    "$("$BIN" status)"
"$BIN" off >/dev/null; wait_for off

# Timed focus: on <minutes> shows the time left; any off ends it.
"$BIN" on 25 >/dev/null; wait_for "on (follow) · 25 min left"
check "on 25 (timed)"      "on (follow) · 25 min left" "$("$BIN" status)"
"$BIN" off >/dev/null; wait_for off; "$BIN" on >/dev/null; wait_for "on (follow)"
check "off ends the timer" "on (follow)"    "$("$BIN" status)"
check "on 0 rejected (exit 2)" "2"          "$("$BIN" on 0 >/dev/null 2>&1; echo $?)"
"$BIN" off >/dev/null; wait_for off

# Deep Focus (Wi-Fi left alone): blocks turning off, ends cleanly, restores the previous state.
defaults write com.pixelfocus.app deepFocusWiFiOff -bool false
"$BIN" deep-focus 5 >/dev/null
for _ in $(seq 1 40); do [[ "$("$BIN" status)" == *"deep focus"* ]] && break; sleep 0.05; done
S=$("$BIN" status)
[[ "$S" == *"deep focus"* ]] && check "deep focus starts" ok ok || check "deep focus starts" "…deep focus…" "$S"
"$BIN" off >/dev/null; sleep 0.3   # refused: nothing to wait for
S=$("$BIN" status)
[[ "$S" == *"deep focus"* ]] && check "off refused during deep focus" ok ok || check "off refused during deep focus" "…deep focus…" "$S"
"$BIN" deep-focus end >/dev/null; wait_for off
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

# Stopped by a signal (launchd stopping the login agent, `kill`) during Deep Focus: it must still
# end it properly, so the apps it hid come back (and Wi-Fi would be turned back on).
hidden_apps() { osascript -l JavaScript -e 'ObjC.import("AppKit"); var a=$.NSWorkspace.sharedWorkspace.runningApplications, o=[]; for (var i=0;i<a.count;i++){var x=a.objectAtIndex(i); if (x.activationPolicy==0 && x.hidden) o.push(ObjC.unwrap(x.localizedName));} o.sort().join(",")'; }
HIDDEN_BEFORE=$(hidden_apps)
defaults write com.pixelfocus.app deepFocusWiFiOff -bool false
"$BIN" deep-focus 5 >/dev/null
for _ in $(seq 1 40); do [[ "$("$BIN" status)" == *"deep focus"* ]] && break; sleep 0.05; done
sleep 0.5
echo "  (hidden by Deep Focus: $(hidden_apps))"
kill -TERM "$(pgrep -f "$BIN" | head -1)" 2>/dev/null
for _ in $(seq 1 40); do pgrep -f "$BIN" >/dev/null || break; sleep 0.1; done
sleep 0.3
check "SIGTERM during Deep Focus: hidden apps back" "$HIDDEN_BEFORE" "$(hidden_apps)"
defaults delete com.pixelfocus.app deepFocusWiFiOff 2>/dev/null || true
"$BIN" quit >/dev/null; wait_for "not running"
check "quit"               "not running"    "$("$BIN" status)"
check "unknown command exits 2" "2" "$("$BIN" bogus >/dev/null 2>&1; echo $?)"
# Regression (1.9.0): empty or ":"-only commands used to crash the parser.
check "empty command exits 2"   "2" "$("$BIN" "" >/dev/null 2>&1; echo $?)"
check "colon command exits 2"   "2" "$("$BIN" ":" >/dev/null 2>&1; echo $?)"

echo "Passed $PASS, failed $FAIL"
[[ $FAIL -eq 0 ]]
