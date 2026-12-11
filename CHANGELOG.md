# Changelog

## Unreleased
- **Typing no longer blacks out your document.** As you type, macOS can show a small input bubble by the text cursor (input source, dictation, Writing Tools). It lives in a mostly clear 280×168 window of the app, stacked over the document, and PixelFocus lit that instead of the document: most of the window you were typing in went black (measured on TextEdit, macOS 27; any text app can show it). When a smaller window of the app sits partly over a larger one, PixelFocus now asks Accessibility which one is focused and lights that, and the bubble isn't lit beside it. The answer is kept while the app's windows stay as they are. When the app can't answer (frozen, busy, just relaunched) PixelFocus keeps lighting the window it last named, wherever it's dragged, or, if it never answered, both windows, so the one you're in is never blacked out; it asks again after 0.25, 0.5, 1, 2 s, never at once (so a frozen app can't slow PixelFocus: dragging a frozen app's window stays at full pace). It found 12 of the 38 edge cases failing on 1.15.0's code.
- **Mission Control, App Exposé and Show Desktop are no longer covered.** The black stayed over them, hiding every thumbnail but the front window's and the Spaces bar. It now steps aside while one is up (usually within 15–180 ms; up to ~0.3 s when macOS announces it late) and comes back as it closes: 50–70 ms after Mission Control or App Exposé, and 0.15–0.45 s after Show Desktop, which nothing announces (checked every 0.1 s, only while it's up), on the window you land on. Not in Deep Focus. On every display; Stage Manager is unchanged (not tested).
- Tests: **`make spaces`** (`scripts/spaces.sh`): a window going full screen into its own Space, ⌃← / ⌃→ between Spaces, leaving full screen, native window tabs (⌃Tab, the black mustn't move): 10/10. **`make overview`** (`scripts/overview.sh`): Mission Control, App Exposé and Show Desktop, timed. The on-screen test scripts now test a copy when pointed at the installed app (as `notifications.sh` did), run their cleanup however they end (Ctrl-C, piped into `head`), and judge the window you're in by Accessibility focus, not just the topmost.
- **Half the idle polling with Accessibility access.** Once the front app reports its own window changes (1.15.0), polls only need to catch other apps' pop-ups, picture-in-picture windows and system dialogs, so in follow mode the idle and deep-idle checks run half as often (every 1.5 s and 3 s). Fast rates while you work are unchanged; without Accessibility access, nothing changes.
- **Closing a window is seen at once.** Closing the front app's last window (⌘W) changes no focus, so with the slower polls its spot could stay lit for up to 3 s. Each of the front app's windows now reports its closing.
- **Window events never delay a switch.** The new app is lit first; registering for its window events (which waits on the app) comes after.
- **A frozen app can't freeze PixelFocus.** Registering for a not-responding app's window events waited out a 0.1 s timeout for each of 7 events: switching to a frozen (or paused) app blocked PixelFocus for 0.73 s. It now gives up at the first timeout and tries again after 0.5 s and 1.5 s, which also catches apps still launching when they come to the front.
- **A window opened just as its app hangs can't stall PixelFocus either.** The short timeout was set on the app but not on its windows, so registering a window for its closing waited PixelFocus's general 0.5 s limit (measured on a paused app). Each window now gets the same 0.1 s limit, and the app's other windows are skipped once one doesn't answer.
- **Pop-ups right after a window change show at once.** A window event (⌘\`, a new window, a close) refreshed the lit area but left the next check where it was, up to 1.5 s away at idle, so another app's pop-up or system dialog appearing just after it could stay dark that long (1.4 s measured). The faster 4×/s checks that follow any change now start right away: 0.18–0.23 s.
- **Dragging a window costs a fifth less.** While the pointer drags a window, PixelFocus already follows it at the pointer's pace; the app's own "window moved" reports (with Accessibility access) refreshed it again, later. Those are skipped while the mouse drives the drag: 71 → 2 extra refreshes in a 2 s drag, 369 → 292 in all. The refreshes after the drag settles still run. Checked with a stress run over Chrome, Stickies, Terminal and TextEdit (random resizes, corner and title-bar drags, app switches, minimize): every lit area correct within 0.3 s.
- **No more LaunchServices round trip on every refresh.** Asking which app is in front read `NSRunningApplication.processIdentifier` and `isTerminated`, and on current macOS each of those can refetch the app's details from LaunchServices with a synchronous call: up to 120 a second while dragging, and once per poll at idle (waking a second process too). The front app's pid is now kept from the switch notification, and a quit app is forgotten when macOS announces it. Corner patches that only move (every step of a drag) are no longer redrawn. In a profiled 3 s drag: LaunchServices calls 25 → 0, time in refresh −17%.
- **Focus stats and energy history are safe with any system calendar.** Days were keyed in the system's calendar, which breaks outside the Gregorian one: a Chinese leap month repeats a month number, so two different days shared one entry, and when the year count restarts (a Japanese era, the Chinese 60-year cycle) keeping "the newest days" would have thrown away the new ones and kept the old. Keys are now always Gregorian, in your time zone; history saved by older versions is converted once (Gregorian systems: nothing changes).
- **`install.sh` keeps focus on when it was on.** It quits the running copy before replacing it, and a clean quit means "turned off", so updating this way turned focus off. It now keeps the saved session, like the in-app updater.
- **An update right after a crash recovery no longer turns focus off.** After a crash, PixelFocus restores your session and notes when, so a session that crashes again within a minute isn't retried. An update (in-app or `install.sh`) within that minute carried the note along and was taken for that crash loop. A deliberate restart now drops it.
- **Switching windows within an app (⌘`) lights the new window ~2× sooner**: 9–18 ms after it comes forward, was ~30. The app announces the switch a few ms before the window server shows it, and the quick re-checks after the announcement were handed a window list read at the announcement (it's reused for 20 ms, so one refresh's lists cost one read). After a window event the list is now read anew, and re-checked at 6 and 12 ms. Only then: reading it anew on every refresh was tried too and cost ~35 % more CPU while dragging a window, for nothing visible (measured: no change in drag CPU as shipped).
- **Faster transitions.** Measured end to end on screen (new `make latency`): the black moves ~10 ms after an app switch and ~30 ms after ⌘` or the on/off shortcut; the rest was animation, now shorter (slide 0.12 → 0.08 s, fade 0.22 → 0.15 s): turning focus on or off settles in ~150 ms instead of ~200. The first "on" after launch took 74–84 ms before anything showed (creating the black panes and setting up window watching); the panes are now made shortly after launch and the watching set up after the black is shown: 15 ms.
- **Notifications no longer light up the whole screen.** macOS shows notification banners in a transparent window that covers the entire display, and PixelFocus lit it like any pop-up: for each notification the blackout vanished for about 5 seconds. Now only the banner itself is lit, the moment it appears (it was hidden under the black until then), and its spot goes dark again about 50 ms after it leaves (was 0.6–0.75 s). Stacked banners and a banner you're hovering stay lit. In Deep Focus, banners stay hidden. The same rule fixes other system UI that draws an invisible full-screen layer under the black, measured on macOS 27: opening Spotlight lit the whole screen (now only its search field), and so did the few seconds after taking a screenshot with ⇧⌘4 or ⇧⌘5. Screen-sharing borders and window-snapping previews are handled alike. New test: `make notifications`.
- **`pixelfocus deep-focus` takes the same lengths as `on`**: `deep-focus 1h` and `deep-focus 45m` work now (they were refused), and `deep-focus +30` is refused like `on +30`.
- **`pixelfocus app` refuses a bundle ID with characters no bundle ID has.** The terminal accepted, say, `com.a.b|window|0.9` and reported success, but the running app reads `|` as a separator: it dropped the rule, or set a different one for another app.
- Tests: **`make edge`** (`scripts/edge-cases.sh`), 38 edge cases against the real app: the front app killed, frozen or quitting before any switch, switch and window storms, no window, off-screen and oversized windows, a command hammer, toggling mid-drag, a frozen app's window dragged, clicks on the black, PixelFocus killed mid-drag. All pass.
- Tests: `smoke-test.sh`, `scenarios.sh` and `energy.sh` put the installed copy back *on* if it was on. They quit it before backing up preferences, and a clean quit clears the saved focus session, so it came back off.
- Tests: 218 unit tests; address and thread sanitizers clean; soak 50/50 seeds.

## 1.15.0
- **Smarter focus time.** Walking away doesn't count: after 5 minutes without keyboard or mouse input, the time since your last input is dropped (a playing video still counts: watching is focus). Counting resumes when you're back.
- **Session summary.** Turning focus off after 5 minutes or more shows how long you focused and your streak ("Focused 42 min · 3-day streak").
- **Break reminder.** After 50 minutes of focus without a pause, one gentle hint suggests a short break. Stepping away for 5 minutes (or turning focus off that long) counts as a break. Settings → General.
- **`pixelfocus stats`** (also `pixelfocus://stats` and the Shortcuts action *Get Focus Stats*, "How long did I focus with PixelFocus"): today's focus and the time left to the daily goal, your streak and best streak, and the last 7 and 30 days. Works when PixelFocus isn't running too.
- **Wi-Fi sign-in pages and system prompts are never blacked out.** The Wi-Fi sign-in page (hotels, cafés, airports), Wi-Fi and administrator password prompts, Touch ID, passkey, permission and "downloaded from the Internet" dialogs come from background system helpers that never become the front app, so following focus missed them. They now stay lit in every mode, Deep Focus included.
- **Browser pop-ups stay lit.** Pop-ups and bubbles that float above normal windows (Chrome's permission and extension bubbles, "always on top" windows) used to be lit only if they looked like a picture-in-picture video. Now every floating window is lit in every mode (in Deep Focus, only the allowed apps' ones). In follow mode, the front app's pop-ups placed beside its window are lit too.
- **Point at the Dock to see it.** While focus mode is on, moving the pointer to the Dock's edge lights the Dock (auto-hiding or not, at the bottom or on a side); it goes dark again half a second after you move away. Costs nothing until the pointer gets there. Settings → Blackout → *Show the Dock when you point at it*.
- **Focus on Video picks the playing video.** With two players on a page, the one showing a "Pause" button (YouTube, Vimeo, Twitch, native controls; several languages) wins over a bigger paused one.
- **Smooth transitions.** The lit area slides to the next window, and the blackout fades in and out. Never while you drag or resize a window, and off with Reduce Motion. Settings → Blackout → *Animate switching windows*.
- **Focus stats.** The menu shows today's focus time and your streak ("Focused today: 1 h 20 min · 3-day streak"), and how much is left to keep it going. A day counts with 25 min of focus; time with the display asleep doesn't count.
- **Timed focus.** `pixelfocus on 25` (or `on 1h`, `pixelfocus://on?value=25`, the menu's *Turn On For ▸ 25 / 50 / 90 min*, or the Shortcuts action *Turn On PixelFocus for a While*) blacks out the screen and turns it back off when the time is up. While on, *Turn Off In ▸* sets an end time, and `pixelfocus status` shows the time left ("on (follow) · 12 min left"). Turning focus off yourself ends the session; time asleep counts, and a crash restart keeps the same end time (a session that ran out meanwhile stays off). During Deep Focus, Deep Focus decides when focus ends.
- **Pop-ups no longer black out the page.** Chrome's address-bar suggestions, extension pop-ups, permission prompts and sign-in pop-ups are big enough to look like windows, so PixelFocus lit only the pop-up and blacked out the page behind it. A smaller window of the same app lying (almost) entirely inside the window below it is now treated as that window's pop-up: both stay lit.
- Fixes: window-owner lookups are cached (they ran for every window on every refresh, up to 30 times a second while dragging); the black panes slide only when each stays on its display and overlaps where it was (no sweep across screens); Dock sizes read from its preferences are sanity-checked. `scripts/energy.sh` no longer leaves a test copy running behind a Deep Focus dialog.
- Leaner refresh: one window-server query sorted into every list in a single pass (`WindowSnapshot`), one pass for extra lit windows, dead code removed. `scripts/energy.sh` measures each state after it settles (`SETTLE`, default 10 s), so it reports the steady state rather than the burst after a switch.
- **Focus time survives a crash.** Focus time is saved every 30 s instead of only when a stretch ends, so a crash, force quit or power loss loses at most half a minute, not the whole session. When the display sleeps, time counts up to your last input, not the wait before the display turned off.
- **Break reminders don't interrupt films, and aren't silenced by hiding hints.** While you're only watching a video, the reminder waits until you're back at the keyboard or mouse. It has its own setting, so it shows even with on-screen hints turned off.
- **A timed session's summary is no longer hidden.** When `pixelfocus on 25` ran out, "Focus session done" replaced the session summary at once. It's now one message: "Focus session done · Focused 25 min · daily goal reached · 3-day streak". The summary also says when a session took you past the daily goal.
- **An interrupted update no longer leaves a hidden copy of the app behind.** Updates unpack into a hidden folder beside the app; if a crash, power loss or force quit interrupted one, that full copy stayed in /Applications for good. Leftovers older than an hour are now removed at launch.
- **Crop picker with several displays:** moving the pointer to another display no longer leaves the previous window's highlight behind, so two windows never look picked at once.
- **The installer quits a running PixelFocus cleanly wherever it's installed.** It used the copy in the install folder to ask the app to quit; when there was none (first install, or the app running from ~/Applications), it force-killed the app instead. It now asks through the new build.
- **Shortcut recorder catches every clash.** It compared shortcuts by their label too, which depends on the keyboard layout, so the same key under another layout slipped through, and PixelFocus then blamed "another app" for the shortcut it couldn't register. Only the key and modifiers are compared now.
- **Turning off Open at Login no longer kills PixelFocus.** When the login agent had started the app (after login, or after opening it from Finder), unticking *Open at Login* (Settings, menu or `pixelfocus login off`) unloaded the agent, and launchd stopped the app on the spot, without cleaning up: mid-Deep Focus, Wi-Fi could stay off. It now only removes the login item for the next login, and the app keeps running.
- **Session lengths are checked inside the app too.** The CLI and links already rejected lengths outside 1–720 minutes, but a Shortcuts variable could pass any number to *Turn On PixelFocus for a While* or *Start Deep Focus* (e.g. a 69-day Deep Focus). The app now refuses those with a hint.
- **A link can't uninstall PixelFocus.** `pixelfocus://uninstall` removed the login item and quit, and any web page can open a `pixelfocus://` link after one click on the browser's prompt. Uninstalling is now only a terminal command (`pixelfocus uninstall`, `./uninstall.sh`).
- **The app in front comes from the switch itself.** PixelFocus read macOS's cached "frontmost app", which it updates from the same notification PixelFocus reacts to, so right after a switch it could still name the previous app. It now keeps the app named in each switch notification (`FrontApp`), for the lit window, per-app rules, pin, crop and Deep Focus.
- **Chrome's toolbar stays lit in full screen.** In full screen Chrome shows its tabs and address bar as a separate thin window docked above the page, which PixelFocus skipped (thin windows are usually helper strips), so Chrome's tabs and address bar went black. A thin window of the same app lined up with the window and touching it is now lit with it.
- **Focus on Video follows the video into picture in picture.** When the focused video went into picture in picture, the page kept its lit spot, though it only showed Chrome's "playing in picture in picture" placeholder. Now only the PiP window stays lit, and closing PiP lights the player in the page again. A PiP Deep Focus keeps dark doesn't count.
- **Clicking a picture-in-picture video doesn't move the light.** Pausing or skipping in Chrome's PiP brings Chrome to the front, so PixelFocus lit the Chrome page behind the PiP (only a placeholder) and blacked out the window you were working in. When the switch comes from a click on the PiP and the PiP has focus, the window you were in stays lit; clicking a Chrome window or switching with ⌘Tab lights Chrome as usual. Needs Accessibility access (as Focus on Video does); without it, nothing changes.
- **`make windows`**: a live check of the menu bar and toolbar around a Chrome window that's small, zoomed, filled and full screen (pointer at the top too). It borrows your front Chrome window (nothing is opened or closed), then puts it back and checks every Chrome window is where it was.
- **Instant window changes inside an app.** Switching windows with ⌘\` (or a window opening, moving or resizing without the mouse) has no app switch to react to, so it showed at the next poll: 160–420 ms. With Accessibility access, PixelFocus now listens to the front app's window events and relights at once (75–110 ms, most of it the slide), and newly launched apps light 50–140 ms after their window appears. It never sets the setting that makes Chrome and Electron apps build their full accessibility tree. Without Accessibility access, polling works as before.
- **A zoom no longer leaves the menu bar lit.** While a window zooms or resizes on its own, each refresh started a slide toward the window's in-between size; the final layout was then set over a slide still running, which carried the menu bar's pane off the screen. Laying out at once now replaces any slide in progress, and windows that move or resize without the mouse (zoom, window-manager shortcuts) are followed like a drag, without sliding.
- **The Dock blends into the black.** Pointing at the Dock lit a full-width rectangle of desktop around it, and with magnification on, a Dock that stays shown cut the magnified icons and their name labels off at its top. Now the Dock appears over black (black panes sit just under the Dock, above every window): only its icons and shelf show, magnified icons and labels included. The Dock's own auto-show and clicks work as before.
- **Faster, smoother switching.** The lit area's slide is shorter (0.12 s, was 0.18 s) and eases out, so the window you switch to is uncovered almost at once: fully lit in a median 136 ms after ⌘Tab (was 184 ms). While you drag or resize a window, the lit area follows every drag event (up to 120 a second) instead of a 30 Hz timer, which roughly halves the black edge on a moving window.
- Tests: 217 unit tests; smoke test and scenario matrix cover timed focus (including a session running out live).

## 1.14.0
- **macOS Focus filter.** In System Settings → Focus → (Work, Reading, Do Not Disturb…) → Focus Filters, add PixelFocus: the screen blacks out when that Focus starts and comes back when it ends (unless you had PixelFocus on already). Optionally light only the playing video.
- **Shortcuts and Siri.** Actions for Turn On / Off / Toggle, Focus on Video, Start / End Deep Focus, Get Status and Get Energy Saved, plus ready-made phrases ("Turn on PixelFocus", "How much energy did PixelFocus save").
- **Video automation follows picture-in-picture.** When an automatically focused video goes into PiP, PixelFocus follows the window you work in (the PiP stays lit, the browser goes dark), and goes back to the player when the PiP closes.
- **Battery automation can wait for a low charge**: "Start at 40% battery or less" (or any level from 10 to 90%), instead of only "as soon as I unplug".
- **Black out only the built-in display** (Settings → Blackout): external monitors stay normal, since they don't run on the battery.
- **Savings chart**: energy saved per day for the last 30 days in Settings → Power savings, with the exact value on hover.
- **Deep Focus leaves Wi-Fi on by default.** Turning it off stops music streaming, calls and syncing, so it's now an explicit choice, with a warning when on.
- Tests: 148 unit tests.

## 1.13.2
- **Picture-in-picture also appears over a cropped area.** A fixed crop used to do no checking at all, so a PiP opened later stayed black until your next click. It now checks every 3 s (one cheap window lookup; nothing is redrawn unless a PiP appeared or closed). Measured: PiP lit 3.3 s after opening with no clicks; 0.05% CPU in crop mode.
- System picture-in-picture (Safari, TV, QuickTime) verified live: it's a PIPAgent window on layer 19, now covered by a test.

## 1.13.1
- **Deep Focus brings back every app it hid, even after a restart.** The list of apps it hid is now saved with the session, so if PixelFocus crashes or updates itself mid-session, those apps still come back when the session ends (tested: forced kill during a session, automatic restart, end → all apps visible again).

## 1.13.0
- **Picture-in-picture stays lit.** A PiP video (Chrome, Edge, Brave, Arc, Firefox, or Safari and other apps through macOS's own PiP) is never blacked out, in every focus mode: watch in the corner while you work in another window, and everything else stays dark.
- One window-server query per refresh now serves both normal and PiP windows, so the new check costs no extra energy (measured: 0.1% CPU, no idle wakeups with a PiP open).
- **Deep Focus stays strict:** only the allowed apps' PiP stays lit during a session; a blocked app's video goes dark.
- PiP areas are padded like windows, so rounded corners never clip the video with a large padding setting; a PiP is never mistaken for the area to keep while PixelFocus's own windows are in front.
- New randomized property tests (black-out geometry, corner rounding, the resolver, PiP recognition) and `make soak`, which runs them over 50 seeds.
- Tests: 134 unit tests.

## 1.12.0
- **`pixelfocus savings`** prints the energy focus mode has saved (now, today, last 7 days, this year, all time) and how much of a full charge that is. It works even when the app isn't running.
- Tests: 123 unit tests; the scenario matrix covers `savings`.

## 1.11.0
- **`pixelfocus doctor`** checks the setup in one go and says how to fix what's wrong: version and architecture, how the app is signed, whether Accessibility is allowed (video player focus), the login agent, shortcuts another app has taken, whether energy savings were measured, and update status. Works (in part) even when the app isn't running.
- Tests: 119 unit tests; the scenario matrix covers `doctor`.

## 1.10.0
- **Signing, ready for Developer ID.** Builds now use the hardened runtime and are signed with the best identity in the keychain: Developer ID, then Apple Development, then ad-hoc. With a real identity macOS keeps PixelFocus's Accessibility permission across updates. `scripts/notarize.sh` and the CI release job notarize and staple automatically once the Developer ID secrets exist; see the new **RELEASING.md**.
- **Updates are pinned to the developer.** A Developer ID–signed PixelFocus only installs updates signed by the same team, so even a compromised GitHub release can't push a build that runs. Signatures are checked in-process with the Security framework.
- **Deep Focus can't be ended silently.** `pixelfocus deep-focus end` and `pixelfocus://deep-focus?value=end` ask for the same confirmation as the menu (scripts can opt out with `defaults write com.pixelfocus.app deepFocusConfirmEnd -bool false`).
- **Tested on Intel and macOS 26.** A new Compatibility workflow runs the tests, a universal build and the smoke test on an Intel Mac (macOS 15) and on macOS 26 for every push: all pass.
- Tests: 115 unit tests.

## 1.9.1
- **Accessibility after updates.** macOS drops PixelFocus's Accessibility access with every update (it can even still look switched on). If it worked before an update and doesn't now, PixelFocus says so once, and *Fix It* clears the stale entry and asks again, instead of video focus silently lighting the whole window.
- **Hardening from a full code review** (every file read again, then attacked):
  - *Crash:* the power measurement used the wall clock; a time-sync jump during its 32 s could index before the first phase. Now uses a monotonic clock.
  - *Crash loop:* a corrupted saved Deep Focus session (absurd end time) overflowed on every launch. Restored sessions are now validated and dropped if implausible (Wi-Fi is still turned back on); time formatting can't overflow.
  - *Crash:* a NaN darkness in the saved settings trapped when Settings opened. All saved numbers (darkness, padding, Deep Focus length, per-app darkness, energy history) are clamped or dropped on load.
  - *Possible crash / hang:* the video scanner walked the page recursively on a 512 KB background stack (a deeply nested page could overflow it) and waited up to macOS's 6 s per call on a frozen app. It's now iterative, every accessibility call times out after 0.5 s, and a scan gives up after 2 s.
  - *Invisible dialogs:* "Install and Restart" and the Accessibility reminder opened *under* the blackout while focus was on, blocking the app unseen. Every dialog now opens above it.
  - *Energy:* the Settings window kept a 1 s timer running forever after being closed once; windows are now released on close. The menu is no longer rebuilt (with a window-list query) on every state change, only when it opens.
  - Crop picker cancels cleanly if displays change or you switch apps while it's open, and can't get stuck when no display is attached. Deep Focus stops retrying Wi-Fi every 5 s when macOS refuses (admin-only Wi-Fi).
  - Verified: whole app under Thread and Address Sanitizer with video focus, update check and a flood of hostile and rapid commands: no findings; launched with NaN/huge values in every preference: no crash; no leaks in PixelFocus; idle wakeups 0/s in every state.
- **Scenario matrix** (`make scenarios`, `scripts/scenarios.sh`): 74 end-to-end checks against the real app: every command and its error cases, all modes and transitions, darkness read back from the window server, per-app rules, URL links, Deep Focus, crash restore and the crash-loop guard, corrupted preferences, hostile and rapid messages. Stored settings outside what the app can set now fall back to their defaults.
- CI: actions moved to their Node 24 versions (no more deprecation warnings).
- Tests: 114 unit tests.

## 1.9.0
- **Updates from inside the app.** *Check for Updates…* in the menu (or `pixelfocus update`) looks for the newest GitHub release; when there is one the menu shows *Update to x.y.z…*, and *Install and Restart* downloads it, checks it (bundle id, version, intact code signature, GitHub download URL), swaps it in and restarts. The old app stays untouched if anything looks off. Focus comes back as it was. `pixelfocus update install` does it without asking, for scripts.
- Automatic check about once a day (Settings → General, on by default). It's an anonymous request to GitHub's public API; nothing about you is sent.
- **Fixed a crash:** an empty command or one made only of colons (`pixelfocus ""`, or the same sent as a message to the running app by any process) crashed the parser.
- **Hardening pass:** fuzz tests now feed 40,000+ random and hostile inputs to every parser and decoder (commands, URLs, versions, release JSON, saved settings) plus NaN/infinite geometry. The app was also run with every saved preference corrupted, flooded with hostile messages and 600 rapid commands, and checked for leaks (none in PixelFocus).
- Tests: 110 unit tests; smoke test checks the crash inputs.

## 1.8.1
- **Add Current Window (⌃⌥⌘A) now also removes.** Pressing it in a window that's already lit takes it back out of the set; the menu item reads "Remove Current Window" then. Removing down to one window pins it, removing the last goes back to following focus.
- **Focus survives a crash.** If PixelFocus ever quits unexpectedly, the login agent restarts it within seconds, and now the blackout comes back with the same windows and areas instead of the screen staying fully lit. Windows closed in the meantime drop out. If it crashes again within a minute of restoring, it starts with focus off, so a bad session can't cause a crash loop. A normal quit or turning focus off clears the saved session.
- **Unplugging a display no longer leaves everything black.** A fixed area (one not attached to a window) on a disconnected display is dropped: a selection with other parts keeps them, and if nothing is left PixelFocus follows the focused window again.
- Tests: 99 unit tests.

## 1.8.0
- **Several areas at once.** Keep more than one window or area lit, e.g. a video next to a terminal, or windows on two displays:
  - **Crop (⌃⌥⌘C)**: hold ⇧ while clicking windows or dragging areas to pick several, then press Return. Picks can be on different displays; ⇧-clicking a picked window removes it.
  - **Add Current Window (⌃⌥⌘A)**, also in the menu and as `pixelfocus add`: adds the window you're in to what's already visible (starting from follow mode, it pins the first one).
  - Each part tracks its own window. A closed window drops out of the set; a minimized one comes back when restored. When nothing is left, PixelFocus goes back to following focus. Rounded corners apply to each window, but never black out part of another lit area.
- Tests: 93 unit tests (multi-area tiling without overlaps, overlapping areas, corner handling, per-part tracking).

## 1.7.0
- **Per-app settings.** Each app can have its own behavior: *Whole window*, *Video player only* (browsers: only the player stays lit, and it follows you between windows) or *Don't black out* (calls, presenting), plus its own darkness. Set them from the menu bar (**For ‹app› ▸**), in Settings → Apps (with suggestions: browsers → video player, Zoom/Teams/FaceTime → don't black out), or with `pixelfocus app <bundle-id> <window|video|off|remove> [darkness]`.
- **Rounded corners.** The black now follows the window's rounded corners instead of leaving the desktop showing in them (Settings → "Match rounded window corners"; radius taken from macOS). Corners on a screen edge, crops and video players stay square.
- **Energy saved, over time.** Settings and the menu show this hour, today, last 7 days, last 30 days, this year and all time, in mWh, Wh or kWh, plus the share of a full charge of this Mac's battery. A counter next to the menu bar icon shows the all-time total (or today, or watts saved now, or nothing). Savings now count on the charger too, and history goes back about two years. Existing data carries over.
- **Darkness slider** in the menu, dragged like Control Center's brightness slider; the black dims live while you drag.
- **Fix**: in follow mode, Chrome could light only a thin strip at the top of the screen. Chrome keeps its full-screen toolbar as a separate 1728×158 window, reported as on screen even from another desktop. Long thin windows are no longer treated as windows.
- **Fix**: pinning or video mode no longer drops to "follow" when a window enters or leaves full screen (Chrome replaces the window when it does); PixelFocus re-targets the app's new window and re-finds the player.

## 1.6.1
- **Fix (important)**: during Deep Focus the black covered the menu bar (with "Keep Menu Bar" off, the default), so **End Deep Focus Early…** couldn't be reached. With "Until I end it", only a restart got you out, and a force quit didn't help because the crash-restart agent resumes the session. The menu bar now always stays visible during Deep Focus, and pressing ⌃⌥⌘D mid-session opens the "End early?" confirmation.
- **Fix**: ending video mode switched off Chrome's accessibility mode, which could break a screen reader, password manager or other assistive tool that relied on it. Chrome doesn't report whether it was already on, so PixelFocus now leaves it on.
- **Fix**: `pixelfocus uninstall` during Deep Focus removed the login item before the "End Deep Focus?" confirmation. Choosing "Keep Focusing" then left PixelFocus no longer opening at login. It now confirms first.

## 1.6.0
- **Restarts itself after a crash.** "Open at Login" is now a per-user launch agent (`~/Library/LaunchAgents/com.pixelfocus.app.login.plist`, `KeepAlive` on crash only). A crash (verified with `kill -SEGV`) is back within 1–7 s, which matters most mid-Deep Focus; a normal quit is respected. Opening the app from Finder hands it over to the agent, so it's protected however it was started, and if launchd can't start it the app simply keeps running. Existing login items migrate automatically on first launch. New CLI command: `pixelfocus login on|off`.
  - Why not `SMAppService.agent`: it pins the job to the code signature it was registered with, and ad-hoc builds change signature every build, so after an update launchd refused to start it (`EX_CONFIG`). Found while testing an update; never released.
- **Video mode is about 800× cheaper per check.** It remembers the player element and re-reads only its frame (0.1 ms instead of a ~80 ms page walk). A full scan still runs after a click (it may switch tabs) and every 30 s.
- **Fix**: with two windows of the same size (e.g. both maximized), video mode could scan the wrong window. Windows are now matched exactly by window id.
- **Less polling**: video checks back off up to 32 s when there's no player; window checks drop to 1.5 s after a minute of no changes.
- Measured cost (`make energy`): 0% CPU with focus off; about 0.5% with focus on, in video mode or in Deep Focus; idle wakeups ≈ 0/s.
- Verified: no leaks from PixelFocus code (`leaks`, after 75 on/pin/follow/video/off cycles; the only leaked memory is ~26 KB of Apple's own App Intents XPC objects, and it doesn't grow); no Address or Thread Sanitizer reports in the full app or the tests.
- **Developers**: `make setup | test | sanitize | run | smoke | energy | install`, a CONTRIBUTING guide, `.editorconfig`, a `SANITIZE=` build option, and sanitizer runs in CI.
- **Scripts**: the smoke test and energy script now fully restore your settings (`defaults import` merges, so the domain is cleared first) and restart your installed copy afterwards.
- **Uninstall** removes the login agent even when the app isn't running.

## 1.5.0
- **Deep Focus** (⌃⌥⌘D, menu, `pixelfocus deep-focus [minutes|end]`, `pixelfocus://deep-focus?value=50`): a restricted session for reading or studying. Choose the allowed apps (the current one is preselected), a duration (25 / 50 / 90 min / until you end it), and whether Wi-Fi goes off.
  - Any other app is hidden the moment it activates or launches (⌘-Tab, Dock, Spotlight), and you're returned to your allowed app. Nothing is quit, so nothing is lost; hidden apps come back when the session ends.
  - Wi-Fi is switched off and kept off (switching it back on from Control Center is undone within 5 s). It's turned back on at the end, but only if it was on before.
  - Turning focus mode off, double-clicking the black and the quit shortcut are refused during a session; ending early is in the menu, behind a confirmation.
  - If every allowed app gets quit, the first one is relaunched instead of leaving a black screen.
  - Safe by design: password prompts, Force Quit (⌥⌘⎋) and other system UI always work. The session is saved, so after a crash or restart it resumes, or ends and restores Wi-Fi if time is up.
- Tests: 71 unit tests; smoke test covers Deep Focus.

## 1.4.0
- **Focus on Video** (⌃⌥⌘V, menu, `pixelfocus video`, `pixelfocus://video`): lights *only the video player*, not the whole browser window. On a typical watch page the player is half the window or less (about 50% in the test page), so that much more of the screen goes black than with pinning. Works in Safari and Chromium browsers (Chrome, Edge, Brave, Arc) and on embedded players in iframes.
- The lit area **follows the player**: it re-checks every 4 s and right after you scroll or click in that window, showing the whole window while you scroll so the video is never hidden.
- **Automatic video focus** uses it too (Settings → Video), so a video that starts on battery lights just the player.
- Needs **Accessibility** access (Settings shows the status and a Grant button). Without it, everything falls back to lighting the whole window, as before. Chromium's accessibility tree is switched on only while video mode is active and switched back off afterwards.
- Tests: 65 unit tests, including the player-detection rules, with a real Chrome capture as a fixture.

## 1.3.0
- **Auto focus for video**: when a video plays (Chrome, Safari, IINA, VLC… any app holding a display wake lock), PixelFocus turns on, keeps the player's window lit, and turns off 20 s after the video stops. Modes: Off / On battery (default) / Always. Turning it off yourself snoozes it until that video ends. Command-line tools (caffeinate) and menu-bar utilities are ignored.
- **Power savings meter**: live battery draw in the menu, *measured* watts saved (a ~32 s A/B calibration that toggles the mask under the same workload), estimated extra battery minutes, and Wh saved per day and in total. Only the built-in display counts, since external screens don't run on the battery.
- **URL scheme** for Shortcuts, Raycast, Alfred and Stream Deck: `pixelfocus://on`, `…/crop`, `…/darkness?value=80`, `…/auto-video?value=always`, etc.
- **CLI**: `darkness <50-100>`, `auto-video <off|battery|always>`, `measure`. One shared, tested `Command` parser serves the CLI, URLs and IPC.
- **Fix**: `pixelfocus off`/`quit` reported "not running" while the app was running (Swift `where` clause bound to only the last pattern; caught by a compiler warning).
- **Fix**: turning focus mode off during a crop or power measurement could leave the mask permanently hidden.
- **Fix**: after a user snooze, the next video never auto-started if nothing re-checked when the first one ended.
- **Fix**: `pixelfocus:toggle` (no slashes) links failed on macOS 15, because Foundation versions disagree on opaque URLs (caught by CI on an older macOS).
- Tests: 54 unit tests (commands, battery parsing, savings model, automation rules) and a 17-check end-to-end smoke test, including real video detection when a video is playing.

## 1.2.0
- **Architecture**: decision logic moved into a pure `PixelFocusCore` (HoleResolver, WindowSelector, MaskLayout, PollingPolicy), with 29 unit tests and an end-to-end smoke test in CI.
- **Battery**: adaptive polling (30 Hz only while dragging, about 1.3 Hz idle, none for a fixed crop or while displays sleep). Idle CPU ≈ 0.2%.
- **Fix**: context menus, dropdowns, Spotlight and notifications were hidden under the black. The mask now sits just above the menu bar and below menus.
- **Fix**: a pinned or cropped window that is minimized or moved to another Space no longer blacks out the whole screen; it follows focus until the window returns.
- **Fix**: opening PixelFocus's own windows no longer blacks out the visible area.
- **Fix**: the CLI launched the copy of the app in /Applications instead of its own bundle.
- **Fix**: the Open at Login toggle could re-trigger itself.
- **Fix**: display sleep/wake now pauses tracking and rebuilds the mask.
- **New**: Keep menu bar visible (clock, battery, Wi-Fi).
- **New**: Turn on automatically on battery, off when plugged in.
- **New**: the crop picker highlights the window under the cursor; right-click cancels.
- **New**: `pixelfocus status`.

## 1.1.0
- Crop, pin, Settings window, customizable shortcuts, Open at Login, welcome guide, installer, CI.

## 1.0.0
- First release: black out everything except the focused window.
