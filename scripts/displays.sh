#!/bin/bash
# More than one display (different sizes, aspect ratios, pixel densities, edges not lined up):
# a grid of points across every display is checked after each change: the window in focus lit,
# everything else black (scripts/display-check.swift). Needs a second display; ~40 s.
# Cases: the window on each display, straddling both, in the external display's corners,
# switching between windows on different displays, and "black out only the built-in display".
# Uses a throwaway TextEdit document (refuses to run if TextEdit is already open). Restores
# preferences and the installed copy.
#   Usage: scripts/displays.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"
APP="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"
B="$APP/Contents/MacOS/PixelFocus"
[[ -x "$B" ]] || { echo "build first: ./build.sh"; exit 1; }
pgrep -x TextEdit >/dev/null && { echo "TextEdit is open: close it first (this test opens and quits its own)."; exit 1; }

# Displays in window-server coordinates (top-left origin): "x y w h builtin" per line.
SCREENS=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var s=$.NSScreen.screens, H=s.objectAtIndex(0).frame.size.height, o=[];
for (var i=0;i<s.count;i++){var f=s.objectAtIndex(i).frame; var n=s.objectAtIndex(i).deviceDescription.objectForKey("NSScreenNumber");
o.push([f.origin.x, H-f.origin.y-f.size.height, f.size.width, f.size.height, $.CGDisplayIsBuiltin(n.unsignedIntValue)?1:0].join(" "));} o.join("\n")')
(( $(echo "$SCREENS" | wc -l) >= 2 )) || { echo "only one display: connect another to run this test"; exit 0; }
read -r X1 Y1 W1 H1 _ <<<"$(echo "$SCREENS" | sed -n 1p)"
read -r X2 Y2 W2 H2 _ <<<"$(echo "$SCREENS" | sed -n 2p)"
echo "Displays: $(echo "$SCREENS" | tr '\n' ';')"

TMP=$(mktemp -d)
if [[ "$APP" == /Applications/* || "$APP" == "$HOME/Applications/"* ]]; then
  ditto "$APP" "$TMP/copy/PixelFocus.app"; APP="$TMP/copy/PixelFocus.app"; B="$APP/Contents/MacOS/PixelFocus"
fi
P="$TMP/display-check"; H="$TMP/edge-helper"
source scripts/tool.sh
tool display-check "$P" || { echo "could not compile scripts/display-check.swift"; exit 1; }
tool edge-helper "$H" || { echo "could not compile scripts/edge-helper.swift"; exit 1; }
tool arrange-displays "$TMP/arrange-displays" || { echo "could not compile scripts/arrange-displays.swift"; exit 1; }
tool menubar-check "$TMP/menubar-check" || { echo "could not compile scripts/menubar-check.swift"; exit 1; }
# The app in front now (usually your terminal): given back at the end, and used as "another app".
TERMAPP=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.localizedName)' 2>/dev/null)
case "$TERMAPP" in ""|TextEdit|PixelFocus) TERMAPP=Finder ;; esac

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
stop_copy() {
  "$B" quit >/dev/null 2>&1; sleep 0.3
  for _ in $(seq 1 30); do pgrep -f "$B" >/dev/null || break; sleep 0.1; done; pkill -9 -f "$B" 2>/dev/null
}
cleanup() {
  pkill -f "$TMP/arrange-displays" 2>/dev/null   # puts the displays back
  stop_copy
  osascript -e 'tell application "TextEdit" to quit saving no' >/dev/null 2>&1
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
start_copy() {
  ("$B" >/dev/null 2>&1 &)
  for _ in $(seq 1 50); do case "$("$B" status 2>/dev/null)" in on*|off*) break;; esac; sleep 0.1; done
  "$B" on >/dev/null; "$B" follow >/dev/null
}
start_copy

dialogs() { osascript -e 'tell application "System Events" to tell process "TextEdit" to count (windows whose subrole is "AXDialog" or name is "Open")' 2>/dev/null || echo 0; }
textedit_fresh   # no restored documents beside the test's (scripts/tool.sh)
osascript -e 'tell application "TextEdit" to make new document' -e 'tell application "TextEdit" to activate' >/dev/null
for _ in $(seq 15); do (( $(dialogs) > 0 )) && { "$H" key 53; sleep 0.3; break; }; sleep 0.2; done
sleep 0.5

PASS=0; FAIL=0
ok()  { echo "  ✓ $1"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
# place <x> <y> <w> <h>: the front document there (macOS may adjust it: the real frame is read back).
place() {
  osascript -e 'tell application "System Events" to tell process "TextEdit"' \
    -e "set position of (first window whose subrole is \"AXStandardWindow\") to {$1, $2}" \
    -e "set size of (first window whose subrole is \"AXStandardWindow\") to {$3, $4}" \
    -e "set position of (first window whose subrole is \"AXStandardWindow\") to {$1, $2}" -e 'end tell' >/dev/null
}
front_frame_once() {
  osascript -e 'tell application "System Events" to tell process "TextEdit"' \
    -e 'set ws to (windows whose subrole is "AXStandardWindow" and value of attribute "AXMain" is true)' \
    -e 'if ws is {} then set ws to (windows whose subrole is "AXStandardWindow")' \
    -e 'set w to item 1 of ws' \
    -e 'set {px, py} to position of w' -e 'set {sx, sy} to size of w' \
    -e 'return (px as text) & " " & (py as text) & " " & (sx as text) & " " & (sy as text)' -e 'end tell'
}
# The main document window's frame, once two readings 0.2 s apart agree: while windows switch,
# Accessibility can briefly give a mix (seen: the document's position with the size of TextEdit's
# 280×168 text-input bubble).
front_frame() {
  local a b
  a=$(front_frame_once)
  for _ in 1 2 3 4 5 6; do sleep 0.2; b=$(front_frame_once); [[ "$a" == "$b" ]] && break; a=$b; done
  echo "$a"
}
# judge <name> [cover]: the front document lit, the rest black, within 0.8 s (and still 1 s later).
judge() {   # <name> [all|builtin|except:n]: checked twice, 1 s apart, with TextEdit in front
  local f r1 r2 t1 t2 try
  # Something else can come forward meanwhile (here: the terminal, as soon as anyone types in it).
  # PixelFocus then rightly lights that instead, so TextEdit is brought back and it's checked
  # again, up to 3 times, rather than counted as a failure.
  for try in 1 2 3; do
    sleep 0.8; f=$(front_frame)
    # Right after a raise, Accessibility can report the window as 0×0 for a moment: read it again.
    for _ in 1 2 3 4 5; do read -r _ _ fw fh <<<"$f"; (( fw > 0 && fh > 0 )) && break; sleep 0.2; f=$(front_frame); done
    if [[ "$(front_name)" != TextEdit ]]; then
      (( try < 3 )) && { textedit_front; continue; }
      bad "$1: $(front_name) is in front, not TextEdit"; return
    fi
    r1=$("$P" $f "${2:-all}"); t1=$(echo "$r1" | sed -n 's/^TOTAL //p')
    sleep 1; r2=$("$P" $f "${2:-all}"); t2=$(echo "$r2" | sed -n 's/^TOTAL //p')
    if [[ "$(front_name)" != TextEdit ]] && (( try < 3 )); then textedit_front; continue; fi
    break
  done
  if [[ "$t1" == 0 && "$t2" == 0 ]]; then ok "$1 (window $f)"
  else bad "$1 (window $f): $(echo "$r1" | grep -v '^TOTAL' | grep -v ': 0 wrong' | tr '\n' ' ')${t2:+ · 1 s later: $t2 wrong}"
    # What was on screen, to tell a missing pane from a misplaced one (DEBUG=1).
    [[ -n "${DEBUG:-}" ]] && swift - <<'SWIFT' 2>/dev/null | sed 's/^/      /'
import CoreGraphics
for d in CGWindowListCopyWindowInfo([], kCGNullWindowID) as! [[String: Any]] where (d[kCGWindowOwnerName as String] as? String) == "PixelFocus" && (d[kCGWindowLayer as String] as? Int) == 26 {
  print("pane \(CGRect(dictionaryRepresentation: d[kCGWindowBounds as String] as! CFDictionary)!) on screen \(d[kCGWindowIsOnscreen as String] as? Bool ?? false) alpha \(d[kCGWindowAlpha as String]!)")
}
for d in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]] where (d[kCGWindowOwnerName as String] as? String) == "TextEdit" {
  print("TextEdit layer \(d[kCGWindowLayer as String]!) \(CGRect(dictionaryRepresentation: d[kCGWindowBounds as String] as! CFDictionary)!)")
}
for d in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]] where (1...25).contains(d[kCGWindowLayer as String] as? Int ?? 0) {
  print("floating \(d[kCGWindowOwnerName as String] ?? "?") layer \(d[kCGWindowLayer as String]!) \(CGRect(dictionaryRepresentation: d[kCGWindowBounds as String] as! CFDictionary)!)")
}
SWIFT
    [[ -n "${DEBUG:-}" ]] && echo "      AX: $(osascript -e 'tell application "System Events" to tell process "TextEdit" to get {name, subrole, position, size} of every window' 2>&1)"
    [[ -n "${DEBUG:-}" ]] && echo "      AX focused/main: $(osascript -l JavaScript -e 'const p=Application("System Events").processes.byName("TextEdit"); function f(a){ try { const w=p.attributes.byName(a).value(); return w.name()+" @"+w.position(); } catch(e){ return "?"; } } f("AXFocusedWindow")+" | "+f("AXMainWindow")' 2>&1)"
    [[ -n "${DEBUG:-}" ]] && { sleep 3; echo "      3 s later: $("$P" $f "${2:-all}" | sed -n 's/^TOTAL //p') wrong"; }
  fi
}
# TextEdit in front, checked (an activation can be refused while another app is busy coming forward).
front_name() { osascript -l JavaScript -e 'ObjC.import("AppKit"); ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.localizedName)' 2>/dev/null; }
textedit_front() {
  for _ in 1 2 3 4 5; do
    [[ "$(front_name)" == TextEdit ]] && return 0
    "$H" activate TextEdit >/dev/null 2>&1; sleep 0.4
  done
  echo "  (TextEdit didn't come to the front: $(front_name) is)"; return 1
}
textedit_front

place $((X1 + 300)) $((Y1 + 200)) 600 450;                         judge "on the built-in display: the external one all black"
place $((X2 + W2 / 2 - 350)) $((Y2 + 250)) 700 500;                judge "on the external display: the built-in one all black"
# Across the boundary (2× and 1×): with "Displays have separate Spaces" on, macOS keeps a window on
# one display and refuses the move; then there's nothing to check.
place $((X2 - 300)) $((Y2 + 200)) 700 450; sleep 0.3
read -r FX _ FW _ <<<"$(front_frame)"
if (( FX < X2 && FX + FW > X2 )); then judge "straddling both displays (2× and 1×)"
else echo "  - straddling both displays: macOS kept the window on one display (separate Spaces), skipped"; fi
place $((X2)) $((Y2 + 40)) 640 420;                                judge "in the external display's top-left corner"
place $((X2 + W2 - 640)) $((Y2 + H2 - 420)) 640 420;              judge "in the external display's bottom-right corner"
place $((X1 + W1 - 640)) $((Y1 + H1 - 430)) 640 420;              judge "in the built-in display's bottom-right corner, next to the external one"

# Two documents, one on each display: switching between them (⌘`) moves the light across. (TextEdit
# may also bring back documents of its own from before: they're in the cycle too, and judged alike.)
front_title() { osascript -e 'tell application "System Events" to tell process "TextEdit" to get name of (first window whose subrole is "AXStandardWindow")'; }
DOC_A=$(front_title)
osascript -e 'tell application "TextEdit" to make new document' >/dev/null; sleep 0.6
place $((X2 + 200)) $((Y2 + 150)) 560 400; sleep 0.3
DOC_B=$(front_title)
# ⌘` doesn't move between displays, and a click on the other display can just make that display
# active (measured, macOS 27, separate Spaces): raise each window (Accessibility's AXRaise, what
# Mission Control and window switchers use) and check the light moves across.
raise() {
  osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to perform action \"AXRaise\" of (first window whose name is \"$1\")" \
            -e 'tell application "System Events" to tell process "TextEdit" to set frontmost to true' >/dev/null
}
for i in 1 2 3 4; do
  if (( i % 2 )); then raise "$DOC_A"; else raise "$DOC_B"; fi
  judge "switching between windows on different displays ($i)"
done

# Pinned on one display, focus moved to the other: the pinned window stays lit, and the focused
# one is black like the rest.
frame_of() {
  osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to set w to first window whose name is \"$1\"" \
    -e 'tell application "System Events" to tell process "TextEdit" to set {px, py} to position of w' \
    -e 'tell application "System Events" to tell process "TextEdit" to set {sx, sy} to size of w' \
    -e 'return (px as text) & " " & (py as text) & " " & (sx as text) & " " & (sy as text)'
}
raise "$DOC_B"; sleep 0.8
"$B" pin >/dev/null; sleep 0.5
raise "$DOC_A"; sleep 1.2
PF=$(frame_of "$DOC_B")
r=$("$P" $PF all) && ok "pinned on the monitor, focus on the built-in display: only the pinned window lit ($PF)" \
  || bad "pinned across displays ($PF): $(echo "$r" | grep -v ': 0 wrong' | tr '\n' ' ')"
[[ "$("$B" status)" == "on (pin)"* ]] && ok "still pinned after the focus moved" || bad "status after pin: $("$B" status)"
"$B" follow >/dev/null; sleep 0.3
judge "back to following: the focused window on the built-in display lit"

# Crop (drag in the picker, shown on every display): an area on the monitor, and one across both.
for area in "$((X2 + 272)) 300 $((X2 + 672)) 600" "$((X2 - 228)) 400 $((X2 + 222)) 700"; do
  read -r cx1 cy1 cx2 cy2 <<<"$area"
  "$B" crop >/dev/null; sleep 1.2
  "$H" dragline $cx1 $cy1 $cx2 $cy2; sleep 1.2
  where=$( (( cx1 < X2 )) && echo "across both displays" || echo "on the monitor")
  st=$("$B" status)
  r=$("$P" $cx1 $cy1 $((cx2 - cx1)) $((cy2 - cy1)) all)
  [[ "$st" == "on (crop)" && $? == 0 && "$(echo "$r" | sed -n 's/^TOTAL //p')" == 0 ]] \
    && ok "crop $where: just that area lit ($cx1,$cy1 to $cx2,$cy2)" || bad "crop $where ($st): $(echo "$r" | grep -v ': 0 wrong' | tr '\n' ' ')"
done
"$B" follow >/dev/null; sleep 0.3

# One display switched off (menu: Black Out Displays; here its command): left as is, the others
# still blacked out. Then on again. Display 2 is the external one here.
place $((X1 + 300)) $((Y1 + 200)) 600 400
"$B" display 2 off >/dev/null;                                     judge "display 2 switched off: left as is, display 1 still black" except:2
place $((X2 + 300)) $((Y2 + 200)) 600 400;                        judge "display 2 off, window moved onto it" except:2
LIST=$("$B" displays)
[[ "$(echo "$LIST" | sed -n 2p)" == *"left as is" && "$(echo "$LIST" | sed -n 1p)" == *"blacked out" ]] \
  && ok "listed: $(echo "$LIST" | tr '\n' ';')" || bad "listing: $(echo "$LIST" | tr '\n' ';')"
# Kept by the display's identity across a restart.
stop_copy; start_copy; textedit_front
place $((X1 + 300)) $((Y1 + 200)) 600 400;                        judge "display 2 still off after a restart" except:2
"$B" display 2 on >/dev/null;                                      judge "display 2 switched back on: black again"
out=$("$B" display 9 off 2>&1); rc=$?
[[ $rc == 1 && "$out" == "No display 9"* ]] && ok "a display that doesn't exist: said so, exit 1" || bad "display 9: exit $rc, '$out'"
judge "a display that doesn't exist: nothing changes"

# Displays rearranged while it runs (the monitor moved to the left, above, lower): everything is
# laid out again for the new arrangement. Undone by macOS when the helper exits.
screens2() {
  osascript -l JavaScript -e 'ObjC.import("AppKit"); var s=$.NSScreen.screens, H=s.objectAtIndex(0).frame.size.height;
  var f=s.objectAtIndex(1).frame; [f.origin.x, H-f.origin.y-f.size.height, f.size.width, f.size.height].join(" ")'
}
for layout in left above right-low; do
  "$TMP/arrange-displays" "$layout" 30 >/dev/null & ARR=$!
  sleep 3.5   # windows are moved for the new arrangement, and the front app can change meanwhile
  read -r AX AY AW AH <<<"$(screens2)"
  textedit_front; place $((X1 + 300)) $((Y1 + 200)) 600 400;                    judge "monitor moved $layout: window on the built-in display"
  textedit_front; place $((AX + AW / 2 - 300)) $((AY + AH / 2 - 200)) 600 400;  judge "monitor moved $layout: window on the monitor"
  kill $ARR 2>/dev/null; wait $ARR 2>/dev/null
  sleep 2.5
done
# The monitor switched to other shapes and densities while it runs: 5:4, 4:3, 16:10, and 2x.
for mode in "1280 1024 1" "1024 768 1" "1440 900 1" "1024 576 2"; do
  "$TMP/arrange-displays" mode $mode 40 >"$TMP/mode" & ARR=$!
  sleep 4   # the monitor takes a moment to switch
  if ! kill -0 $ARR 2>/dev/null; then echo "  -  monitor at ${mode// /×}: $(cat "$TMP/mode") (skipped)"; continue; fi
  read -r AX AY AW AH <<<"$(screens2)"
  label="monitor at ${AW}×${AH}@${mode##* }x"
  textedit_front; place $((X1 + 300)) $((Y1 + 200)) 600 400;           judge "$label: window on the built-in display"
  textedit_front; place $((AX + 40)) $((AY + 60)) 560 380;             judge "$label: window in the monitor's top-left"
  textedit_front; place $((AX + AW - 600)) $((AY + AH - 420)) 560 380; judge "$label: window in the monitor's bottom-right"
  kill $ARR 2>/dev/null; wait $ARR 2>/dev/null
  sleep 4
done
read -r AX AY AW AH <<<"$(screens2)"
[[ "${AW}×${AH}" == "${W2}×${H2}" ]] && ok "monitor back at ${AW}×${AH}" || bad "monitor not back: ${AW}×${AH} (was ${W2}×${H2})"
[[ "$AX $AY" == "$X2 $Y2" ]] && ok "displays back where they were ($AX,$AY)" || bad "displays not back: monitor at $AX,$AY (was $X2,$Y2)"
place $((X1 + 300)) $((Y1 + 200)) 600 400;                        judge "after the rearranging, on the built-in display"

# The monitor unplugged and plugged back in (here: mirroring the built-in display, which leaves one
# display, then undone) with display 2 switched off: one display covered while it's away, and
# back, it's still left as is (kept by the display's identity, not its place in the list).
"$B" display 2 off >/dev/null
"$TMP/arrange-displays" mirror 30 >/dev/null & ARR=$!
sleep 4
n=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSScreen.screens.count')
if [[ "$n" == 1 ]]; then
  textedit_front; place $((X1 + 300)) $((Y1 + 200)) 600 400;    judge "monitor unplugged: the one display left as usual"
  [[ "$("$B" displays | wc -l | tr -d ' ')" == 1 ]] && ok "monitor unplugged: one display listed" || bad "listing while unplugged: $("$B" displays | tr '\n' ';')"
else
  echo "  -  monitor unplugged: macOS kept $n displays while mirroring (skipped)"
fi
kill $ARR 2>/dev/null; wait $ARR 2>/dev/null
sleep 5
textedit_front; place $((X1 + 300)) $((Y1 + 200)) 600 400;      judge "monitor back: still left as is, the built-in display black" except:2
[[ "$("$B" displays | sed -n 2p)" == *"left as is" ]] && ok "monitor back: listed as left as is" || bad "monitor back: $("$B" displays | tr '\n' ';')"
"$B" display 2 on >/dev/null;                                    judge "monitor back, switched on again: black"

# Each display has its own menu bar (Displays have separate Spaces): black with the rest, or, with
# Keep Menu Bar Visible, every one of them left as is and the black starting right under it
# (33 pt on the notched built-in display, 30 on a plain one).
textedit_front; place $((X1 + 300)) $((Y1 + 200)) 600 400; sleep 1
mb=$("$TMP/menubar-check" covered) && ok "menu bars blacked out on every display" || bad "menu bars: $(echo "$mb" | tr '\n' ' ')"
stop_copy; defaults write com.pixelfocus.app keepMenuBar -bool true; start_copy
textedit_front; place $((X1 + 300)) $((Y1 + 200)) 600 400; sleep 1
mb=$("$TMP/menubar-check" kept) && ok "Keep Menu Bar Visible: every display's menu bar, black right under each ($(echo "$mb" | sed -E 's/^menu bar ([0-9]+),.* ([0-9]+)x([0-9]+):.*/\2x\3/' | tr '\n' ' '))" || bad "Keep Menu Bar Visible: $(echo "$mb" | tr '\n' ' ')"
judge "Keep Menu Bar Visible: the rest as usual"
stop_copy; defaults write com.pixelfocus.app keepMenuBar -bool false; start_copy

# Only the built-in display blacked out (the setting): the external one untouched.
stop_copy; defaults write com.pixelfocus.app builtInOnly -bool true; start_copy
textedit_front
place $((X2 + 300)) $((Y2 + 200)) 600 400;                        judge "built-in only: window on the external display" builtin
place $((X1 + 300)) $((Y1 + 200)) 600 400;                        judge "built-in only: window on the built-in display" builtin

echo "Passed $PASS, failed $FAIL"
(( FAIL == 0 ))
