# Architecture

PixelFocus has a deliberately small surface: **a pure, unit-tested core** that makes every decision, and **thin AppKit adapters** that carry those decisions out.

```
┌────────────────────────── PixelFocus (app target) ─────────────────────────────┐
│ main.swift ── CLI ⇄ DistributedNotification ⇄ AppDelegate (composition root)   │
│                                               │                                │
│  StatusMenu · SettingsView · OnboardingView · HUD · CropSelector               │
│  HotKeyCenter (Carbon) · PowerMonitor (IOKit) · LoginItem (SMAppService)       │
│  MediaMonitor (power assertions) · PowerMeter (AppleSmartBattery)              │
│  VideoLocator (Accessibility, background queue)                                │
│  DeepFocusController (app hiding, Wi-Fi via CoreWLAN, persisted session)       │
│                                               ▼                                │
│                                  FocusController                               │
│          timers · notifications · mouse monitor · sleep/wake · displays        │
│                 │                        │                    │                │
│      SystemWindowSource            MaskController         Settings             │
│      (CGWindowList)             (black NSPanels)        (UserDefaults)         │
└─────────────────┼────────────────────────┼─────────────────────────────────────┘
                  ▼                        ▼
┌─────────────────────────── PixelFocusCore (pure, tested) ──────────────────────┐
│  HoleResolver   mode + window snapshot → visible hole (+ mode transitions)     │
│  WindowSelector which window is "the one you're looking at"                    │
│  MaskLayout     screens + hole → black rectangles                              │
│  PollingPolicy  how often to look (adaptive, battery-aware)                    │
│  AutomationPolicy  when to switch on/off by itself (video, battery, snooze)    │
│  SavingsModel · BatteryReading  measured watts saved, daily Wh                 │
│  Command        one parser for CLI, URL scheme and IPC                         │
│  VideoRegionFinder  accessibility nodes → the video player's rectangle         │
│  DeepFocusSession   allowed apps, timing, Wi-Fi restore rules (Codable)        │
│  Geometry · HotKey · FocusMode                                                 │
└────────────────────────────────────────────────────────────────────────────────┘
```

## Key decisions

| Decision | Why |
|---|---|
| **Tiled panels, not one masked window** | Up to 4 black panels per display leave a *real* gap, so clicks, scrolling and hover in the visible window behave natively, with no hit-testing tricks. |
| **Mask level = status bar + 1** | Covers windows, the Dock and the menu bar, but stays *below* pop-up menus, Spotlight and alerts, so menus opened from the visible window still show. Notification banners are *under* it (layer 21 on macOS 26/27), so they're lit as holes (next row). |
| **CGWindowList, not the Accessibility API** | Window bounds and PIDs need no permission prompt, so it works right after install. The cost is polling, which `PollingPolicy` makes cheap. |
| **Adaptive polling** | 30 Hz only while the mouse is active (dragging windows), 4 Hz after changes, about 1.3 Hz idle, about 0.7 Hz after a minute without changes, none for a fixed crop or while displays sleep. Measured idle CPU ≈ 0.2%. |
| **Carbon `RegisterEventHotKey`** | Global shortcuts without Accessibility permission. |
| **Pure core behind a `WindowSource` protocol** | All behavioral rules (pin survives minimize, closed target falls back to follow, our own windows don't flash the screen black) are unit-tested with a fake window server. |
| **One binary = app + CLI** | `pixelfocus on` talks to the running app over a distributed notification, or launches its own bundle. |
| **Video detection via power assertions** | Players hold a `PreventUserIdleDisplaySleep` / `NoDisplaySleepAssertion` while playing (Chrome: "Video Wake Lock"). Reading them needs no permission. There's no public change notification (the private one was verified not to fire), so it polls every 3 s, and only when automation could act. |
| **Measured, not guessed, savings** | Panel power depends on the panel, brightness and content, so a calibration A/B-tests the mask under the same workload and normalizes by the black fraction of the built-in display. |
| **The user always wins** | Automation only undoes what it did itself, and a manual "off" snoozes it until the triggering video or battery session ends. |
| **Accessibility only for the player, opt-in** | Element geometry inside a web page is only available via AX. Browsers don't tag `<video>` consistently (Chrome exposes a control-less `<video>` as an anonymous group), so `VideoCandidate.classify` collects three signals (explicit video role, player-like class/id, nested iframe document) and `VideoRegionFinder` prefers stronger evidence, then the innermost substantial match, then size. Scans are capped at 8k nodes (~0.1 s), run off the main thread, and only while video mode is on. Without permission, video focus degrades to pinning the window. |
| **Chromium `AXManualAccessibility`: on, never off** | Chromium builds its web AX tree only on request. We set it the first time video mode needs it and never clear it. Chrome doesn't let us read the attribute, so we can't know whether a screen reader or another assistive tool already relies on it, and clearing it would break that tool. No CPU difference in Chrome was measurable either way. |
| **Deep Focus hides, never quits** | `NSRunningApplication.hide()` on activate/launch needs no permission and loses no work. Returning the user uses `NSWorkspace.openApplication` because `activate()` from a background app is ignored on macOS 14+. System UI (loginwindow, SecurityAgent, …) is always allowed, so a session can't lock anyone out. |
| **Deep Focus is crash-safe** | The session is persisted *before* Wi-Fi is touched; on launch it resumes, or ends and restores Wi-Fi if expired. Wi-Fi is restored only if it was on before. Timing uses wall-clock dates, so sleep doesn't extend a session. |
| **Focus survives a crash** | `focusSession` in defaults holds the current `FocusMode` (Codable; a video's moving player rect is stored as nil) and is written only when it changes; it is removed when focus turns off, which includes every normal quit. Found at launch → the last run ended unexpectedly → restore. `restoredAt` guards against crash loops: a crash within 60 s of a restore starts with focus off. |
| **In-place updates** | `Updater` GETs the public latest-release JSON (ephemeral session, User-Agent `PixelFocus/<version>` only). The zip must come from this repo's GitHub download path; it is unpacked beside the installed app (same volume), verified (bundle id, version = tag, `codesign --verify --deep --strict`), then swapped in with `replaceItemAt`. Under the login agent the app exits 75 so `KeepAlive` starts the new binary (a helper process would be killed with the job); otherwise a small shell waits for the exit and `open`s it. The focus-session record is kept on the way out, so the blackout returns. |
| **Per-app rules applied on activation** | `AppRules` (pure) maps a bundle id to a behavior and darkness. The app applies the front app's rule on every activation and state change (idempotent): darkness → an opacity override, "don't black out" → mask hidden while that app is in front (the mode is kept), "video player only" → follow mode becomes video mode for that app only, and reverts when another app comes forward. Deep Focus always blacks out. |
| **Rounded corners as tiny click-through panes** | macOS windows have rounded corners (radius from AppKit, 16 pt on macOS 26+, 10 pt before), so a rectangular hole shows the desktop in four corners. `MaskLayout.cornerPatches` adds r×r panes drawn black outside a quarter circle. They ignore the mouse, so corner-dragging to resize still works, and they're skipped on screen edges, for crops and for video players. |
| **Multi-area = list of targets** | `FocusMode.multi([FocusTarget])`, each a window or an (anchored or fixed) crop, resolved independently: on screen → lit, hidden → skipped for now, closed → dropped. `MaskLayout` cuts each hole out of the pieces left by the previous ones, so panes never overlap (a few per hole). Corner patches that would land on another lit area are dropped. |
| **Strips are not windows** | Windows more than 5:1 are toolbars (Chrome's full-screen toolbar is a separate 1728×158 window listed as on screen even from other desktops). They're never chosen as the main window and never merged into the hole. |
| **Open at Login = plain per-user launch agent** | `~/Library/LaunchAgents/com.pixelfocus.app.login.plist` with `KeepAlive {SuccessfulExit: false}`: launchd starts PixelFocus at login and restarts it after a crash, but not after a normal quit (exit 0). Not `SMAppService`: `.mainApp` can't restart, and `.agent` pins the job to the registering code signature, which ad-hoc builds change on every build (after an update, spawn failed with `EX_CONFIG`). A copy opened from Finder hands over (`launchctl kickstart`, then waits until launchd reports the agent's pid); the agent's instance waits for it to exit. If launchd can't start the agent, the Finder copy keeps running, so there's never zero instances. Only copies in /Applications or ~/Applications hand over, so dev builds run as themselves. |
| **Video rescans: cached element + backoff** | The player's `AXUIElement` is cached, so a recheck is one AX read (0.1 ms) instead of a page walk (~80 ms). A full scan runs on clicks (they may switch tabs) and every 30 s. With no player, the wait doubles up to 32 s (`RescanBackoff`). |
| **Dock reveal without a mouse monitor** | A 2-pt, 1 %-black strip on the Dock's edge (above the mask) gets `mouseEntered` from the window server, so nothing runs until the pointer gets there. The Dock's area then becomes a real hole (the Dock's own auto-show trigger needs the pointer) and an 8 Hz check closes it 0.5 s after the pointer leaves. Size: the `visibleFrame` band, or for an auto-hiding Dock an estimate from `com.apple.dock` tile/magnified size. Edges shared with another display get no strip. |
| **Playing player = "Pause" button inside it** | Players label their play/pause button with its *action*, so a "Pause" button (YouTube's "Pause (k)", native controls, several languages) inside a candidate means it's playing; that beats evidence kind and size. Collected during the same walk (two more attributes per node), so no extra scan. |
| **Slides and fades, pane by pane** | A window switch animates each pane to its new frame (0.18 s) when the tiling keeps its shape; otherwise it jumps. Never while dragging (the hole must stick to the window), never for the Dock, and never with Reduce Motion. Fades use a generation counter so a fade-out finishing after focus came back on doesn't hide it. |
| **Notification banners lit where they are** | Notification Center shows banners in a transparent window covering the whole display (layer 21). Lit like any pop-up, it lit the whole screen for as long as a banner stayed up (measured: ~5.4 s each). Floating windows covering ≥ 90 % of a display are overlays (`WindowSnapshot.overlays`), never lit as a whole; for Notification Center's, `NotificationBannerLocator` finds the banners through Accessibility (subrole `AXNotificationCenter…`, cached until Notification Center reports a change) and lights just those; without Accessibility, the top-right corner where banners appear. A second `WindowEventWatcher` on Notification Center (window created/destroyed, layout changed) lights a banner as it appears and darkens its spot ~50 ms after it leaves, instead of at the next poll. Deep Focus keeps banners dark (they're not an allowed app's). |
| **Stepping aside for Mission Control, App Exposé, Show Desktop** | Each puts a full-display `com.apple.WindowManager` window at layer 18–19, below the mask, present only then (`WindowSnapshot.systemOverview`). While one is up the black is hidden at once (the overview animates itself) and the mode kept; not in Deep Focus. The Dock announces Mission Control and App Exposé (a selection change on its list), so a third `WindowEventWatcher` on the Dock re-checks then and over the next second (the window can come ~0.3 s after). Nothing announces Show Desktop, so while an overview is up it's re-checked every 0.1 s. It counts as gone once it stays gone 30 ms (one snapshot mid-animation can miss it), and its windows, which slide back moved by the window server (no event), are re-checked for ~1 s after. |
| **Window-event registration off the main thread** | Registering an `AXObserver` for the front app is a round trip to it per notification and per window (each up to the 0.1 s timeout). It runs on a serial background queue; the main thread only adds the observer's run-loop source (callbacks arrive on the main thread) and keeps all state. A generation counter, bumped by every `attach` and `stop`, undoes registrations that finish for an app you've already left; `stop` removes the run-loop source at once and tells the app later. |
| **The focused window, not the topmost** | macOS's text-input bubble by the cursor lives in a mostly clear 280×168 window of the app, stacked over the document: the topmost main-sized window, so it was lit and the document blacked out. When the topmost candidate is smaller than, and partly over, another of the app's windows, `WindowSelector.mainWindow` asks Accessibility for the focused window and uses it (and doesn't light the bubble as a pop-up). The answer is cached under a hash of the app's window stack (ids and frames), so it's asked only when that changes; no answer, or one matching no window (from a moment ago, mid-drag), is retried with a per-app backoff (0.25, 0.5, 1, 2 s; per app, not per stack: a frozen window being dragged makes a new stack each step, and asking each time waited out a 0.1 s timeout per step), and meanwhile the window the app last named is followed by id, or, if it never answered, both windows are lit. |
| **One window query, one pass** | Each refresh makes one `CGWindowListCopyWindowInfo` call (~0.3 ms, by far the biggest cost) and `WindowSnapshot.classify` (pure, tested) sorts it into the normal, picture-in-picture, pop-up and system-dialog lists in one pass; the lists are reused for 20 ms. Bundle ids are cached per PID. Measured idle: ~0.15–0.4 % CPU. |
| **Focus time = input or video, paced by a pure state machine** | `FocusPacer` turns on/off, display sleep and 30-s ticks (seconds since the last input from `CGEventSource`, no permission; "is a video playing" asked only once input stops) into `record` and `suggestBreak` events. Away ≥ 5 min drops the time since the last input; a 5-min pause is a break. `FocusTracker` (app) runs the timer and stores `FocusStats`, so `FocusController` only reports on/off and sleep. |
| **Focus stats per local day** | `FocusStats` (pure) splits sessions at midnight and keeps ~400 days. Recorded when focus turns off or displays sleep (a sleeping display isn't focus). Streak: days with ≥ 25 min, not broken until today is over. |
| **AX ↔ window-server matching by id** | `_AXUIElementGetWindow` (private but long-stable; used by Rectangle, yabai and AltTab) gives the exact window id. Frames alone are ambiguous: two maximized windows share one. Frame matching remains only as a fallback. |

## Behavior rules (see `HoleResolver`)

- **Follow**: the frontmost app's topmost main-sized window, plus overlapping popups. A main-sized window lying ≥ 90 % inside a bigger window of the same app below it (address-bar suggestions, extension and sign-in popups) is a popup of that window, not the main window. Off-screen helper windows (e.g. Chrome's) are ignored.
- **Pin / anchored crop**: tracks one window. If it's minimized or on another Space, it follows focus temporarily without losing the pin. If it's closed, it falls back to Follow and shows a hint.
- **Video**: like an anchored crop on the player's rect; `nil` rect means the whole window (player not found yet, or mid-scroll). Rescanned every 4 s and 0.4 s after scroll/click in that window.
- **Fixed crop**: a static rectangle, with zero polling.
- **Always lit, in every mode**: picture-in-picture videos, floating windows below the mask (layers 1–25: pop-ups, bubbles, "always on top"; not the Dock), and system dialogs from background helpers (`SystemDialogs.bundleIDs`: Wi-Fi sign-in, password, Touch ID, permission prompts) at any level below the mask. In Deep Focus, floating windows only from allowed apps; system dialogs always. In follow mode, the front app's windows above its main window that weren't merged into it (pop-ups placed beside it) are lit too.
- When PixelFocus itself is frontmost (Settings, crop picker), the previous hole is kept.

## Testing

- `swift test`: 218 unit tests over the core (resolver rules, window heuristics, layout, polling, geometry, shortcuts, commands, automation, player detection).
- `swift test --sanitize=address|thread`: the same suite under sanitizers (also in CI). `SANITIZE=thread ./build.sh` instruments the whole app.
- `scripts/energy.sh`: CPU and idle wakeups per state.
- `scripts/smoke-test.sh`: 27 end-to-end checks (incl. URL scheme and, when a video is playing, real video automation) against the real app through the CLI, inspecting the window server for mask panels. Runs in CI too.
- `scripts/scenarios.sh`: 98 checks over every command, mode and failure path (crash restore, crash-loop guard, corrupted preferences, hostile messages).
- `scripts/latency.sh`: how fast the black follows, timed from the window server (`scripts/latency-probe.swift`, ~5 ms samples): an app switch, ⌘` to another window, the on/off shortcut and the CLI toggle, with animations on and off. Measured: ~10 ms after an app switch, ~10–18 ms after ⌘` (the app announces it ~4 ms before the window server reorders; the list is read anew after a window event and re-checked at 6, 12, 25, 60 and 120 ms), ~30 ms after the shortcut (6–9 ms to reach the app, 2–5 ms handling, a display frame), then the slide (0.08 s) or fade (0.15 s).
- `scripts/notifications.sh`: real notifications over a throwaway TextEdit window (3 single, a burst of 3, one hovered, a flood of 20, with Notification Center frozen, and after it's restarted), sampled every 20 ms (`scripts/notification-probe.swift`): the banner lit within 300 ms, the rest of the screen black throughout, its spot black again within 400 ms of it leaving.
- `scripts/spaces.sh`: a throwaway TextEdit document taken full screen (its own Space), ⌃← / ⌃→ between Spaces, out of full screen, then merged into native tabs and switched with ⌃Tab (the black mustn't move): the right window lit within limits.
- `scripts/overview.sh`: Mission Control, App Exposé and Show Desktop opened through Mission Control.app, sampled every ~5 ms (`scripts/overview-probe.swift`): the black out of the way within 350 ms and staying so, back on the window you're in after.
- `scripts/edge-cases.sh`: 38 checks driven like a user (and worse) with a throwaway TextEdit: the front app killed, frozen (reached with a real ⌘Tab) or quitting before any switch, switch and window storms, no window in front, minimized, off-screen and oversized windows, a 300-command hammer, toggling mid-drag, dragging a frozen app's window, clicks on the black, PixelFocus killed mid-drag. Each checks the lit area against the front window in the window server (`scripts/edge-helper.swift`) and that the app answers within 0.5 s.

## Known limitations

- The Dock is covered while focus mode is on, until you point at its edge (or use ⌘-Tab).
- Deep Focus can't block websites inside an allowed browser (turn Wi-Fi off for that), and a force-quit PixelFocus leaves Wi-Fi off until it next launches or you switch it on.
- Focus on Video prefers the player showing a "Pause" button (the one playing). Players without accessible controls (a bare `<video>`) give no such signal; among those it picks the largest.
- Picture-in-picture windows float on their own level and are not treated as the target window.
- Saving power from black pixels needs a mini-LED (XDR) or OLED display. On a plain LCD, lower the brightness.
