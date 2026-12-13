#!/bin/bash
# Scenario matrix against the real app: every command, mode and transition, plus failure paths
# (crash restore, crash-loop guard, corrupted preferences, hostile messages). Goes further than
# smoke-test.sh; run both before a release.
# NOTE: blacks out the screen for a while. Doesn't touch Wi-Fi. Restores preferences and the
# installed copy afterwards.
#   Usage: scripts/scenarios.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
BIN="$APP/Contents/MacOS/PixelFocus"
D=com.pixelfocus.app
PASS=0; FAIL=0

check() {  # check <name> <expected> <actual>
  if [[ "$3" == "$2" ]]; then echo "  ✓ $1"; PASS=$((PASS+1))
  else echo "  ✗ $1 — expected '$2', got '$3'"; FAIL=$((FAIL+1)); fi
}
section() { echo; echo "$1"; }
st() { "$BIN" status 2>/dev/null; }
# Pin / add act on the window in front. Bring the terminal running this script to the front so
# those checks don't depend on what the person at the Mac is doing (desktop, a panel, another app).
# The app in front when the test started (usually your terminal), not guessed from TERM_PROGRAM
# (unset when run from an editor or an agent: nothing was brought forward, and pinning found no window).
FRONT_APP=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier)' 2>/dev/null)
# Pinning needs a window: with an app in front that has none (Finder showing only the desktop),
# the pin checks fail for the test's sake. Use the frontmost app that has a window instead.
wins() { osascript -e "tell application \"System Events\" to count windows of (first process whose bundle identifier is \"$1\")" 2>/dev/null || echo 0; }
if [[ -z "$FRONT_APP" || "$(wins "$FRONT_APP")" == 0 ]]; then
  FRONT_APP=$(osascript -l JavaScript -e 'const ps = Application("System Events").processes.whose({backgroundOnly: false})();
    let id = ""; for (const p of ps) { try { const b = p.bundleIdentifier(); if (b && b !== "com.apple.finder" && b !== "com.pixelfocus.app" && p.windows.length > 0) { id = b; break } } catch (e) {} } id' 2>/dev/null)
  echo "  (the app in front had no window: using ${FRONT_APP:-none})"
fi
front_terminal() {
  [[ -n "$FRONT_APP" && "$FRONT_APP" != com.pixelfocus.app ]] || return 0
  osascript -e "tell application id \"$FRONT_APP\" to activate" >/dev/null 2>&1 || true
  sleep 0.5
}
alive() { pgrep -x PixelFocus >/dev/null && echo yes || echo no; }
wait_running() { for _ in $(seq 1 80); do [[ "$(st)" != "not running" && "$(st)" != unknown* ]] && return; sleep 0.25; done; }
wait_stopped() { for _ in $(seq 1 40); do pgrep -x PixelFocus >/dev/null || return; sleep 0.25; done; pkill -x PixelFocus; sleep 0.5; }
# until_st <status>: wait (up to 2 s) until the status reads that, instead of a fixed sleep.
until_st() { for _ in $(seq 1 40); do [[ "$(st)" == "$1" ]] && return; sleep 0.05; done; }
hexjson() { printf '%s' "$1" | xxd -p | tr -d '\n'; }

# Mask panes (layer 26) and their alpha, straight from the window server.
panes() {
  swift - <<'SWIFT' 2>/dev/null
import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let p = l.filter { ($0["kCGWindowOwnerName"] as? String) == "PixelFocus" && ($0["kCGWindowLayer"] as? Int) == 26 }
let a = p.compactMap { $0["kCGWindowAlpha"] as? Double }.max() ?? 0
print("\(p.count) \(String(format: "%.1f", a))")
SWIFT
}
pane_count() { panes | cut -d' ' -f1; }
pane_alpha() { panes | cut -d' ' -f2; }

other_running_app() {
  local p path
  for p in $(pgrep -x PixelFocus); do
    path=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's|^n\(.*\)/Contents/MacOS/PixelFocus$|\1|p' | head -1)
    [[ -n "$path" && "$path" != "$1" ]] && { echo "$path"; return; }
  done
}

echo "PixelFocus scenarios ($APP)"
sleep 2   # a copy relaunched just before (e.g. by smoke-test.sh's cleanup) may still be starting
RESTART_APP=$(other_running_app "$APP")
# A clean quit clears the saved focus session: keep it, so the user's copy comes back as it was.
source scripts/session.sh
SESSION_BEFORE=$(session_carry)
# Quit until no copy has been running for 2 s in a row (an `open` may still be landing).
for _ in 1 2 3 4 5; do
  "$BIN" quit >/dev/null 2>&1 || true
  wait_stopped
  sleep 2
  pgrep -x PixelFocus >/dev/null || break
done
PREFS_BACKUP=$(mktemp)
defaults export $D "$PREFS_BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -data "$SESSION_BEFORE" "$PREFS_BACKUP"
# Gone before the preferences are put back: a copy still quitting writes its (cleared) session.
trap 'pkill -x PixelFocus 2>/dev/null; for _ in $(seq 1 30); do pgrep -x PixelFocus >/dev/null || break; sleep 0.1; done; pkill -9 -x PixelFocus 2>/dev/null; defaults delete '$D' 2>/dev/null; defaults import '$D' "$PREFS_BACKUP" 2>/dev/null; rm -f "$PREFS_BACKUP"; [[ -n "$RESTART_APP" ]] && open -g "$RESTART_APP"' EXIT
trap 'exit 130' INT TERM; trap '' PIPE   # the EXIT cleanup runs however it ends
fresh_prefs() {
  defaults delete $D 2>/dev/null
  defaults write $D hasOnboarded -bool true
  defaults write $D autoVideo -string off
  defaults write $D autoOnBattery -bool false
  defaults write $D autoCheckUpdates -bool false
  defaults write $D deepFocusWiFiOff -bool false     # never touch the tester's Wi-Fi
  defaults write $D deepFocusConfirmEnd -bool false  # no dialog when the test ends Deep Focus
  defaults write $D showHints -bool false
}
fresh_prefs

# ---------------------------------------------------------------------------------------------
section "1. Command line (app not running)"
check "help exits 0"              "0" "$("$BIN" help >/dev/null; echo $?)"
check "version"                   "$(cat VERSION)" "$("$BIN" --version)"
check "status when stopped"       "not running" "$(st)"
check "off when stopped: no launch" "no" "$("$BIN" off >/dev/null; sleep 0.5; alive)"
check "quit when stopped: no launch" "no" "$("$BIN" quit >/dev/null; sleep 0.5; alive)"
for bad in bogus ":" ":::" "darkness 49" "darkness 101" "darkness abc" "darkness" "deep-focus 0" \
           "deep-focus 721" "deep-focus soon" "auto-video sometimes" "login maybe" "update later" \
           "on 0" "on 721" "on 13h" "on soon" "on -5" "on 2.5" \
           "app" "app com.x" "app nodots window" "app com.x sideways" "app com.x remove 80" "app com.x window 30"; do
  # shellcheck disable=SC2086
  check "rejects '$bad' (exit 2)" "2" "$("$BIN" $bad >/dev/null 2>&1; echo $?)"
done
check "rejects empty string arg" "2" "$("$BIN" "" >/dev/null 2>&1; echo $?)"
check "savings works while stopped" "yes" "$("$BIN" savings | grep -qE '^All time|Not measured' && echo yes || echo no)"
check "doctor works while stopped" "yes" "$("$BIN" doctor | grep -q '^Running *no' && echo yes || echo no)"

# ---------------------------------------------------------------------------------------------
section "2. Launch with a command, modes"
front_terminal
"$BIN" on >/dev/null; wait_running; sleep 1
check "on launches the app"       "on (follow)" "$(st)"
[[ "$(pane_count)" -ge 1 ]] && check "black panes shown" ok ok || check "black panes shown" ">=1" "$(pane_count)"
"$BIN" pin >/dev/null; until_st "on (pin)";      check "pin"                  "on (pin)" "$(st)"
"$BIN" pin >/dev/null; sleep 0.3; until_st "on (pin)";      check "pin again stays pinned" "on (pin)" "$(st)"
"$BIN" follow >/dev/null; until_st "on (follow)";   check "follow"               "on (follow)" "$(st)"
"$BIN" add >/dev/null; until_st "on (pin)";      check "add → pin"            "on (pin)" "$(st)"
"$BIN" add >/dev/null; sleep 0.3; until_st "on (follow)";      check "add again → removed"  "on (follow)" "$(st)"
"$BIN" toggle >/dev/null; until_st "off";   check "toggle off"           "off" "$(st)"
check "panes hidden when off"     "0" "$(pane_count)"
"$BIN" add >/dev/null; until_st "on (pin)";      check "add while off turns on, pinned" "on (pin)" "$(st)"
"$BIN" off >/dev/null; until_st "off";      check "off clears the mode" "off" "$(st)"
"$BIN" on >/dev/null; until_st "on (follow)";       check "on after pin starts in follow" "on (follow)" "$(st)"
for i in 1 2 3 4 5; do "$BIN" toggle >/dev/null; done; sleep 1
check "5 rapid toggles end on"    "off" "$(st)"
"$BIN" on >/dev/null; sleep 0.5

# ---------------------------------------------------------------------------------------------
section "3. Darkness (read back from the panes' real alpha)"
"$BIN" darkness 70 >/dev/null; sleep 0.7;  check "darkness 70 → alpha 0.7" "0.7" "$(pane_alpha)"
"$BIN" darkness 0.5 >/dev/null; sleep 0.7; check "darkness 0.5 → alpha 0.5" "0.5" "$(pane_alpha)"
"$BIN" darkness 100 >/dev/null; sleep 0.7; check "darkness 100 → alpha 1.0" "1.0" "$(pane_alpha)"
check "darkness persisted"        "1" "$(defaults read $D opacity)"

# ---------------------------------------------------------------------------------------------
section "4. Per-app rules (for the app in front: $(lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*="\(.*\)"/\1/p'))"
FRONT=$(lsappinfo info -only bundleid "$(lsappinfo front)" | sed -n 's/.*="\(.*\)"/\1/p')
if [[ -n "$FRONT" && "$FRONT" != "$D" ]]; then
  "$BIN" app "$FRONT" off >/dev/null; sleep 1
  check "rule 'off' pauses the blackout" "0" "$(pane_count)"
  check "…but focus mode stays on"       "on (follow)" "$(st)"
  "$BIN" app "$FRONT" window 60 >/dev/null; sleep 1
  check "rule darkness 60 → alpha 0.6"    "0.6" "$(pane_alpha)"
  "$BIN" app "$FRONT" remove >/dev/null; sleep 1
  check "rule removed → global darkness"  "1.0" "$(pane_alpha)"
else
  echo "  - skipped (no regular app in front)"
fi

# ---------------------------------------------------------------------------------------------
section "5. URL scheme (sent to this copy)"
open -g -a "$APP" "pixelfocus://off"; sleep 1;                    check "pixelfocus://off" "off" "$(st)"
open -g -a "$APP" "pixelfocus:on"; sleep 1;                       check "pixelfocus:on (opaque form)" "on (follow)" "$(st)"
open -g -a "$APP" "pixelfocus://darkness?value=80"; sleep 1;      check "darkness link → alpha 0.8" "0.8" "$(pane_alpha)"
open -g -a "$APP" "pixelfocus://darkness?value=5"; sleep 1;       check "out-of-range link ignored" "0.8" "$(pane_alpha)"
open -g -a "$APP" "pixelfocus://darkness?value=0x5A"; sleep 1;    check "hexadecimal link ignored (not 90 %)" "0.8" "$(pane_alpha)"
open -g -a "$APP" "pixelfocus://nonsense"; sleep 1;               check "unknown link: still running" "yes" "$(alive)"
"$BIN" darkness 100 >/dev/null

# ---------------------------------------------------------------------------------------------
section "6. Deep Focus (Wi-Fi untouched)"
"$BIN" off >/dev/null; sleep 0.5
"$BIN" deep-focus 5 >/dev/null; sleep 1.5
S=$(st); [[ "$S" == "on"*"deep focus"* ]] && check "starts and turns focus on" ok ok || check "starts and turns focus on" "on … deep focus" "$S"
check "menu bar kept visible (session)" "yes" "$([[ "$(st)" == *"left"* ]] && echo yes || echo no)"
"$BIN" off >/dev/null; sleep 0.5;      S=$(st); [[ "$S" == on* ]] && check "off refused" ok ok || check "off refused" "on…" "$S"
"$BIN" toggle >/dev/null; sleep 0.5;   S=$(st); [[ "$S" == on* ]] && check "toggle refused" ok ok || check "toggle refused" "on…" "$S"
"$BIN" deep-focus 10 >/dev/null; sleep 0.5; S=$(st); [[ "$S" == *"5 min left"* || "$S" == *"4 min left"* ]] && check "second start doesn't reset the timer" ok ok || check "second start doesn't reset the timer" "…5 min left" "$S"
check "session persisted"         "yes" "$(defaults read $D deepFocusSession >/dev/null 2>&1 && echo yes || echo no)"
"$BIN" deep-focus end >/dev/null; sleep 1
check "ends, focus back off"      "off" "$(st)"
check "session record cleared"    "no" "$(defaults read $D deepFocusSession >/dev/null 2>&1 && echo yes || echo no)"

# ---------------------------------------------------------------------------------------------
section "6b. Timed focus (on <minutes>)"
"$BIN" off >/dev/null; sleep 0.5
"$BIN" on 25 >/dev/null; until_st "on (follow) · 25 min left";    check "on 25"                     "on (follow) · 25 min left" "$(st)"
"$BIN" on 1h >/dev/null; until_st "on (follow) · 1 h 00 min left";    check "on 1h sets a new end time" "on (follow) · 1 h 00 min left" "$(st)"
open -g -a "$APP" "pixelfocus://on?value=50"; sleep 1; check "link on?value=50"   "on (follow) · 50 min left" "$(st)"
"$BIN" on >/dev/null; sleep 0.3; until_st "on (follow) · 50 min left";       check "plain on keeps the timer"  "on (follow) · 50 min left" "$(st)"
kill -9 "$(pgrep -x PixelFocus)"; wait_stopped
open -g "$APP"; wait_running; sleep 1
check "crash restart keeps the end time" "on (follow) · 50 min left" "$(st)"
"$BIN" toggle >/dev/null; until_st "off";   check "toggle off ends the session" "off" "$(st)"
"$BIN" on >/dev/null; until_st "on (follow)";       check "next on is untimed"        "on (follow)" "$(st)"
"$BIN" off >/dev/null; sleep 0.5
# Under a minute left reads "< 1 min" (same format as Deep Focus).
"$BIN" on 1 >/dev/null; until_st "on (follow) · < 1 min left";     check "on 1"                      "on (follow) · < 1 min left" "$(st)"
# Running out: the same timer, from a saved session ending in 10 s (a slow launch can take a few) (not a minute's wait).
"$BIN" quit >/dev/null; wait_stopped
SOON=$(printf '{"mode":{"follow":{}},"timerEndsAt":%d}' $(( $(date +%s) - 978307200 + 10 )))   # seconds since 2001
defaults write $D focusSession -data "$(hexjson "$SOON")"
open -g "$APP"; wait_running; until_st "on (follow) · < 1 min left"   # restored a moment after launch
S=$(st); [[ "$S" == "on (follow) · < 1 min left" ]] && check "a session ending in 10 s is restored" ok ok || check "a session ending in 10 s is restored" "on (follow) · < 1 min left" "$S"
for _ in $(seq 1 150); do [[ "$(st)" == off ]] && break; sleep 0.1; done
check "turns itself off when time is up" "off" "$(st)"
check "no session record once done" "no" "$(defaults read $D focusSession >/dev/null 2>&1 && echo yes || echo no)"
"$BIN" quit >/dev/null; wait_stopped
# Ran out while the app was down (end = 2001-01-01), or a corrupted end date: start off, not black.
defaults write $D focusSession -data "$(hexjson '{"mode":{"follow":{}},"timerEndsAt":0}')"
open -g "$APP"; wait_running; sleep 1;  check "expired timed session not restored" "off" "$(st)"
"$BIN" quit >/dev/null; wait_stopped
defaults write $D focusSession -data "$(hexjson '{"mode":{"follow":{}},"timerEndsAt":1e300}')"
open -g "$APP"; wait_running; sleep 1;  check "absurd end time not restored" "off" "$(st)"
"$BIN" deep-focus 5 >/dev/null; sleep 1.5
"$BIN" on 25 >/dev/null; sleep 0.5; S=$(st)
[[ "$S" == *"deep focus"* && "$S" != *"25 min left"* ]] && check "on 25 during Deep Focus: Deep Focus decides" ok ok \
  || check "on 25 during Deep Focus: Deep Focus decides" "…deep focus… (no timer)" "$S"
"$BIN" deep-focus end >/dev/null; until_st "off"; check "focus off after Deep Focus" "off" "$(st)"

# ---------------------------------------------------------------------------------------------
section "7. Crash restore and crash-loop guard"
front_terminal
"$BIN" pin >/dev/null; until_st "on (pin)";        check "pinned before crash" "on (pin)" "$(st)"
kill -9 "$(pgrep -x PixelFocus)"; wait_stopped
open -g "$APP"; wait_running; sleep 1
check "relaunch after crash restores" "on (pin)" "$(st)"
kill -9 "$(pgrep -x PixelFocus)"; wait_stopped
open -g "$APP"; wait_running; sleep 1
check "crash right after restore: starts off" "off" "$(st)"
"$BIN" on >/dev/null; sleep 0.5; "$BIN" quit >/dev/null; wait_stopped
open -g "$APP"; wait_running; sleep 1
check "normal quit: nothing restored" "off" "$(st)"
check "no session record after quit"  "no" "$(defaults read $D focusSession >/dev/null 2>&1 && echo yes || echo no)"

# ---------------------------------------------------------------------------------------------
section "8. Corrupted preferences"
"$BIN" quit >/dev/null; wait_stopped
defaults write $D opacity -float nan
defaults write $D padding -float 1e30
defaults write $D deepFocusMinutes -int 999999
defaults write $D hotKeys -data deadbeef
defaults write $D appRules -data "$(hexjson '[{"bundleID":"","name":"x","behavior":"window","darkness":1e308}]')"
defaults write $D deepFocusSession -data "$(hexjson '{"allowedBundleIDs":[],"startedAt":0,"endsAt":1e300,"wifiOff":false,"wifiWasOn":false}')"
defaults write $D savingsModel -data "$(hexjson '{"wattsPerFullCoverage":1e308,"lifetimeWh":-5}')"
defaults write $D focusSession -data "$(hexjson '{"mode":{"crop":{"anchor":null,"rect":[[1e300,1e300],[5,5]]}}}')"
defaults write $D lastUpdateCheck -string garbage
open -g "$APP"; wait_running; sleep 2
check "launches with corrupted prefs" "yes" "$(alive)"
check "bogus Deep Focus session dropped" "no" "$(defaults read $D deepFocusSession >/dev/null 2>&1 && echo yes || echo no)"
"$BIN" on >/dev/null; sleep 0.7
check "NaN darkness falls back to 100%" "1.0" "$(pane_alpha)"
"$BIN" settings >/dev/null; sleep 1.5; check "Settings opens with corrupted prefs" "yes" "$(alive)"
"$BIN" quit >/dev/null; wait_stopped; fresh_prefs

# ---------------------------------------------------------------------------------------------
section "9. Hostile and rapid messages"
open -g "$APP"; wait_running
swift - <<'SWIFT' 2>/dev/null
import Foundation
let c = DistributedNotificationCenter.default()
let n = Notification.Name("com.pixelfocus.command")
for h in ["", ":", ":::", "app:", "app:|||", "darkness:nan", "darkness:-inf", "deep-focus:-1", "update:bogus",
          String(repeating: "x", count: 100_000), "\u{0}", "login:", "auto-video:"] {
    c.postNotificationName(n, object: h, userInfo: nil, deliverImmediately: true)
}
let cmds = ["on", "off", "toggle", "pin", "follow", "add", "darkness:0.7", "darkness:1.0", "on", "add"]
for i in 0..<600 { c.postNotificationName(n, object: cmds[i % cmds.count], userInfo: nil, deliverImmediately: true) }
RunLoop.current.run(until: Date().addingTimeInterval(1))
SWIFT
sleep 3
check "alive after hostile + 600 rapid messages" "yes" "$(alive)"
S=$(st); [[ "$S" == on* || "$S" == off ]] && check "still answers status" ok ok || check "still answers status" "on…|off" "$S"

# ---------------------------------------------------------------------------------------------
section "10. Other commands"
check "savings reports from the running app" "yes" "$("$BIN" savings | grep -qE '^All time|Not measured' && echo yes || echo no)"
D_OUT=$("$BIN" doctor)
check "doctor reports from the running app" "yes" "$(grep -q '^Accessibility' <<<"$D_OUT" && grep -q '^Shortcuts' <<<"$D_OUT" && echo yes || echo no)"
"$BIN" measure >/dev/null; sleep 1.5;  check "measure (refuses on AC, or runs)" "yes" "$(alive)"
"$BIN" update >/dev/null; sleep 6;     check "update check" "yes" "$(alive)"
"$BIN" video >/dev/null; sleep 1.5;    S=$(st); check "video command survives" "yes" "$(alive)"
"$BIN" off >/dev/null; sleep 0.5
"$BIN" quit >/dev/null; wait_stopped;  check "quit" "not running" "$(st)"

echo; echo "Passed $PASS, failed $FAIL"
[[ $FAIL -eq 0 ]]

