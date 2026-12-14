#!/bin/bash
# Edge cases against the real app, driven like a user would (and worse): the front app killed,
# frozen or quitting, switch and window storms, no window at all, windows off screen, a command
# hammer, toggling mid-drag, clicks on the black, PixelFocus itself killed mid-drag. Every case
# checks the lit area against the front window in the window server, and that PixelFocus still
# answers within 0.5 s.
#
# Uses a throwaway TextEdit document (refuses to run if TextEdit is already open) plus Finder and
# your terminal, which are only brought to the front, never moved. Moves the pointer and sends
# ⌘Tab; don't touch the Mac for the ~1 minute it runs. Restores preferences and the installed copy.
#   Usage: scripts/edge-cases.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
B="$APP/Contents/MacOS/PixelFocus"
[[ -x "$B" ]] || { echo "build first: ./build.sh"; exit 1; }
pgrep -x TextEdit >/dev/null && { echo "TextEdit is open: close it first (this test opens and quits its own)."; exit 1; }

TMP=$(mktemp -d)
# The installed copy runs under a login agent that restarts it: test a copy of it from elsewhere,
# so stopping and starting the test copy can't race the agent (or leave the installed one quit).
if [[ "$APP" == /Applications/* || "$APP" == "$HOME/Applications/"* ]]; then
  ditto "$APP" "$TMP/copy/PixelFocus.app"; APP="$TMP/copy/PixelFocus.app"; B="$APP/Contents/MacOS/PixelFocus"
fi
H="$TMP/edge-helper"
source scripts/tool.sh
tool edge-helper "$H" || { echo "could not compile scripts/edge-helper.swift"; exit 1; }
# The app in front now (usually your terminal): given back at the end, and used as "another app".
TERMAPP=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.localizedName)' 2>/dev/null)
case "$TERMAPP" in ""|TextEdit|PixelFocus) TERMAPP=Finder ;; esac

# Hand the installed copy back as it was (focus on stays on).
INSTALLED=""
for p in $(pgrep -x PixelFocus); do
  path=$(lsof -a -p "$p" -d txt -Fn 2>/dev/null | sed -n 's|^n\(.*\)/Contents/MacOS/PixelFocus$|\1|p' | head -1)
  [[ -n "$path" && "$path" != "$APP" ]] && INSTALLED="$path"
done
source scripts/session.sh
SESSION_BEFORE=$(session_carry)
[[ -n "$INSTALLED" ]] && { "$INSTALLED/Contents/MacOS/PixelFocus" quit >/dev/null 2>&1; sleep 1; }
"$B" quit >/dev/null 2>&1; sleep 0.5
PREFS_BACKUP="$TMP/prefs.plist"
defaults export com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null || true
[[ -n "$SESSION_BEFORE" ]] && plutil -replace focusSession -data "$SESSION_BEFORE" "$PREFS_BACKUP"
cleanup() {
  "$B" quit >/dev/null 2>&1; sleep 0.5; pkill -f "$B" 2>/dev/null
  # Gone before the preferences are put back: a copy still quitting writes its (cleared) session.
  for _ in $(seq 1 30); do pgrep -f "$B" >/dev/null || break; sleep 0.1; done; pkill -9 -f "$B" 2>/dev/null
  pkill -CONT -x TextEdit 2>/dev/null; osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1
  # Ours (each test refuses to start with TextEdit open): a sheet left up can block quitting.
  for _ in $(seq 1 20); do pgrep -x TextEdit >/dev/null || break; sleep 0.1; done; pkill -x TextEdit 2>/dev/null
  defaults delete com.pixelfocus.app 2>/dev/null; defaults import com.pixelfocus.app "$PREFS_BACKUP" 2>/dev/null
  [[ -n "$INSTALLED" ]] && open -g "$INSTALLED"
  "$H" activate "$TERMAPP" >/dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT; trap 'exit 130' INT TERM; trap '' PIPE
defaults write com.pixelfocus.app hasOnboarded -bool true
defaults write com.pixelfocus.app showHints -bool false
defaults write com.pixelfocus.app autoVideo -string off
defaults write com.pixelfocus.app deepFocusWiFiOff -bool false

PASS=0; FAIL=0; PID=""
ok()  { echo "  ✓ $1"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
ms()  { perl -MTime::HiRes=time -e 'printf "%d", time*1000'; }
# lit <name> [settle] [nowin-ok]: the lit area matches the front window (or there is none to light).
lit() {
  sleep "${2:-0.6}"; local r; r=$("$H" check)
  case "$r" in
    OK*) ok "$1";;
    NOWIN*) if [[ -n "${3:-}" ]]; then ok "$1 (no window in front)"; else bad "$1 — $r"; fi;;
    *) sleep 2; local later; later=$("$H" check)   # slow, or stuck?
       case "$later" in OK*) later="right 2 s later";; *) later="still wrong 2 s later: $later";; esac
       bad "$1 — $r ($later)";;
  esac
}
# alive <name>: same process, answering quickly, focus on.
alive() {
  local t0 s t; t0=$(ms); s=$("$B" status 2>&1); t=$(( $(ms) - t0 ))
  local p; p=$(pgrep -f "$B" | head -1)
  if [[ "$s" == on* && "$p" == "$PID" && $t -lt 500 ]]; then ok "$1 (answered in $t ms)"
  else bad "$1 — status '$s' in $t ms, pid ${p:-none} (was $PID)"; fi
}
start_app() { ("$B" >/dev/null 2>&1 &); sleep 2; PID=$(pgrep -f "$B" | head -1); "$B" on >/dev/null; sleep 0.5; }
# A TextEdit document in front at a known place (System Events: TextEdit's own bounds are unreliable).
doc() {
  osascript -e 'tell application "TextEdit"
activate
if (count of documents) is 0 then make new document
end tell' -e 'delay 0.4' -e 'tell application "System Events" to tell process "TextEdit"' \
            -e 'set size of (first window whose subrole is "AXStandardWindow") to {586, 488}' -e 'set position of (first window whose subrole is "AXStandardWindow") to {400, 200}' -e 'end tell' >/dev/null
}
TITLE_X=700; TITLE_Y=212   # on the document's title bar at {400, 200}

echo "PixelFocus edge cases ($APP)"
textedit_fresh   # no restored documents beside the test's (scripts/tool.sh)

echo "1. Front app force-killed"
doc; start_app; lit "document lit"
kill -9 "$(pgrep -x TextEdit)"; lit "after kill -9, the next app is lit" 1.0 nowin; alive "after kill -9"

echo "2. Front app quits before any app switch"
"$B" quit >/dev/null; sleep 1; doc; start_app; lit "document lit (front app read at launch)"
osascript -e 'tell application "TextEdit" to quit saving no'; lit "after quit" 1.0 nowin; alive "after quit"

echo "3. Frozen front app, reached with a real ⌘Tab"
doc; "$H" activate "$TERMAPP"; "$H" activate TextEdit; sleep 0.3
TE=$(pgrep -x TextEdit); kill -STOP "$TE"
for _ in 1 2 3 4 5; do "$H" activate "$TERMAPP"; sleep 0.3; "$H" cmdtab; sleep 0.3; done
alive "with a frozen app in front"; lit "frozen app's window lit"
kill -CONT "$TE"; sleep 1; lit "thawed"; alive "after thaw"

echo "4. App switch storm"
STORM=60 "$H" activate TextEdit "$TERMAPP" Finder; lit "60 random switches end on the document"; alive "after the storm"

echo "5. Window storm"
osascript -e 'tell application "TextEdit"
activate
repeat 15 times
make new document
end repeat
end tell' >/dev/null; lit "15 windows opened"
osascript -e 'tell application "TextEdit"
repeat while (count of documents) > 1
close document 1 saving no
end repeat
end tell' >/dev/null; doc; lit "14 closed"; alive "after the window storm"

echo "6. No window in front, then one appears"
osascript -e 'tell application "TextEdit" to close every document saving no' >/dev/null; "$H" activate TextEdit
lit "app without windows" 0.6 nowin
osascript -e 'tell application "TextEdit" to make new document' >/dev/null; lit "new window lit at once" 0.4; alive "no-window case"

echo "7. Minimize and restore"
doc
osascript -e 'tell application "System Events" to tell process "TextEdit" to set value of attribute "AXMinimized" of (first window whose subrole is "AXStandardWindow") to true' >/dev/null
lit "minimized" 1.0 nowin
osascript -e 'tell application "TextEdit" to set miniaturized of window 1 to false' >/dev/null; "$H" activate TextEdit; lit "restored" 1.0

echo "8. Off screen and oversized"
osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of (first window whose subrole is "AXStandardWindow") to {-300, 200}' >/dev/null; lit "half off the left edge"
osascript -e 'tell application "System Events" to tell process "TextEdit"' -e 'set position of (first window whose subrole is "AXStandardWindow") to {0, 30}' -e 'set size of (first window whose subrole is "AXStandardWindow") to {4000, 3000}' -e 'end tell' >/dev/null
lit "bigger than the screen"
doc; lit "back to normal"

echo "9. Command hammer (300 random commands, 10 at a time)"
CMDS=(on off toggle follow pin "darkness 50" "darkness 100" status stats doctor "darkness 0" "darkness 101" "on 0" bogus)
for _ in $(seq 1 30); do
  for _ in $(seq 1 10); do "$B" ${CMDS[$((RANDOM % ${#CMDS[@]}))]} >/dev/null 2>&1 & done; wait
done
[[ "$(pgrep -f "$B" | head -1)" == "$PID" ]] && ok "same process after the hammer" || bad "PixelFocus restarted or died during the hammer"
"$B" on >/dev/null; "$B" follow >/dev/null; "$B" darkness 100 >/dev/null; "$H" activate TextEdit; lit "after the hammer"; alive "after the hammer"

echo "10. Toggling during a drag"
doc; ("$H" drag $TITLE_X $TITLE_Y 2 &); for _ in $(seq 1 20); do "$B" toggle >/dev/null; sleep 0.08; done; wait
[[ "$("$B" status)" == on* ]] || "$B" on >/dev/null
lit "after 20 toggles mid-drag" 0.8; alive "after toggles mid-drag"

echo "11. Front app relaunched (new pid)"
osascript -e 'tell application "TextEdit" to quit saving no'; sleep 1; doc; lit "relaunched app lit"

echo "12. Dragging a frozen app's window (the window server moves it anyway)"
doc; TE=$(pgrep -x TextEdit); kill -STOP "$TE"; "$H" drag $TITLE_X $TITLE_Y 1; lit "lit area followed the frozen window"
alive "after dragging a frozen window"; kill -CONT "$TE"; sleep 1; lit "thawed"

echo "13. Clicks on the black"
# A black spot away from the document at {400, 200}, and from anything lit on purpose (a
# picture-in-picture video in the corner would rightly take the click).
doc; sleep 0.3
read -r BX BY <<<"$("$H" blackspot)"
[[ "$BX" == none ]] && { bad "no black spot to click"; BX=0; BY=0; }
"$H" click $BX $BY 1; sleep 0.5
FR=$(osascript -e 'tell application "System Events" to get name of first process whose frontmost is true')
[[ "$FR" == TextEdit ]] && ok "a click on black leaves the app in front" || bad "a click on black brought $FR to the front"
lit "after a click on black"
"$H" click $BX $BY 2; sleep 0.6
[[ "$("$B" status)" == off* ]] && ok "a double-click on black turns focus off" || bad "double-click on black: $("$B" status)"
"$B" on >/dev/null; lit "back on"

echo "14. PixelFocus killed mid-drag"
doc; ("$H" drag $TITLE_X $TITLE_Y 2 &); sleep 0.5; kill -9 "$PID"; wait; sleep 1
start_app; lit "relaunched, lit again"; alive "relaunched"

echo "15. Front app hidden (⌘H): the app that comes forward is lit; shown again, it's lit"
"$B" follow >/dev/null
for i in 1 2 3; do
  doc; sleep 0.3
  # Only TextEdit (never "Hide Others": that would hide your apps).
  osascript -e 'tell application "System Events" to set visible of process "TextEdit" to false' >/dev/null
  lit "hidden ($i): the next app in front is lit" 0.3 nowin-ok
  doc; lit "shown again ($i)" 0.3
done
alive "after hiding and showing"

echo "16. Twelve windows added (Add Current Window): every one lit, the black tiled around them"
for _ in $(seq 1 12); do osascript -e 'tell application "TextEdit" to make new document' >/dev/null; done
osascript -e 'tell application "TextEdit" to activate' >/dev/null; sleep 1.5
osascript >/dev/null <<'OSA'
tell application "System Events" to tell process "TextEdit"
  set ws to (windows whose subrole is "AXStandardWindow")
  set i to 0
  repeat with w in ws
    if i < 12 then
      set position of w to {20 + (i mod 4) * 425, 60 + (i div 4) * 340}
      set size of w to {380, 300}
    end if
    set i to i + 1
  end repeat
end tell
OSA
"$B" follow >/dev/null
# By position (each has its own): raising one reorders the rest, so going by index would raise
# some twice, and names repeat ("Untitled" from before); adding an added window removes it.
for i in $(seq 0 11); do
  x=$((20 + (i % 4) * 425)); y=$((60 + (i / 4) * 340))
  osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to perform action \"AXRaise\" of (first window whose position is {$x, $y})" \
            -e 'tell application "TextEdit" to activate' >/dev/null
  sleep 0.4; "$B" add >/dev/null
done
sleep 1.2
WANT=12
[[ "$("$B" status)" == "on (multi $WANT)" ]] && ok "all $WANT windows added" || bad "status $("$B" status), $WANT windows"
R=$(swift - <<'SWIFT' 2>/dev/null
import CoreGraphics
let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
func r(_ d: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: d[kCGWindowBounds as String] as! CFDictionary)! }
let panes = l.filter { ($0[kCGWindowOwnerName as String] as? String) == "PixelFocus" && ($0[kCGWindowLayer as String] as? Int) == 26 }.map(r)
let wins = l.filter { ($0[kCGWindowOwnerName as String] as? String) == "TextEdit" && ($0[kCGWindowLayer as String] as? Int) == 0 }.map(r)
  .filter { $0.width == 380 && $0.height == 300 }   // the twelve
let black = wins.filter { w in panes.contains { $0.contains(CGPoint(x: w.midX, y: w.midY)) } }.count
var overlaps = 0
for i in panes.indices { for j in panes.indices where j > i { let x = panes[i].intersection(panes[j]); if !x.isNull && x.width > 0.5 && x.height > 0.5 { overlaps += 1 } } }
print("\(black) \(overlaps) \(panes.count)")
SWIFT
)
read -r BLACK OVERLAPS NPANES <<<"$R"
[[ "$BLACK" == 0 ]] && ok "none of them black ($NPANES black panes)" || bad "$BLACK added windows black"
[[ "$OVERLAPS" == 0 ]] && ok "no black panes overlap (they'd show darker at partial darkness)" || bad "$OVERLAPS overlapping panes"
"$B" follow >/dev/null; alive "after twelve added windows"

echo
echo "Passed $PASS, failed $FAIL"
[[ $FAIL -eq 0 ]]
