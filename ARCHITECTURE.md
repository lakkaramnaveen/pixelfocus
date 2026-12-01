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
| **Mask level = status bar + 1** | Covers windows, the Dock and the menu bar, but stays *below* pop-up menus, Spotlight, notifications and alerts, so menus opened from the visible window still show. |
| **CGWindowList, not the Accessibility API** | Window bounds and PIDs need no permission prompt, so it works right after install. The cost is polling, which `PollingPolicy` makes cheap. |
| **Adaptive polling** | 30 Hz only while the mouse is active (dragging windows), 4 Hz after changes, about 1.3 Hz idle, none for a fixed crop or while displays sleep. Measured idle CPU ≈ 0.2%. |
| **Carbon `RegisterEventHotKey`** | Global shortcuts without Accessibility permission. |
| **Pure core behind a `WindowSource` protocol** | All behavioral rules (pin survives minimize, closed target falls back to follow, our own windows don't flash the screen black) are unit-tested with a fake window server. |
| **One binary = app + CLI** | `pixelfocus on` talks to the running app over a distributed notification, or launches its own bundle. |
| **Video detection via power assertions** | Players hold a `PreventUserIdleDisplaySleep` / `NoDisplaySleepAssertion` while playing (Chrome: "Video Wake Lock"). Reading them needs no permission. There's no public change notification (the private one was verified not to fire), so it polls every 3 s, and only when automation could act. |
| **Measured, not guessed, savings** | Panel power depends on the panel, brightness and content, so a calibration A/B-tests the mask under the same workload and normalizes by the black fraction of the built-in display. |
| **The user always wins** | Automation only undoes what it did itself, and a manual "off" snoozes it until the triggering video or battery session ends. |
| **Accessibility only for the player, opt-in** | Element geometry inside a web page is only available via AX. Browsers don't tag `<video>` consistently (Chrome exposes a control-less `<video>` as an anonymous group), so `VideoCandidate.classify` collects three signals (explicit video role, player-like class/id, nested iframe document) and `VideoRegionFinder` prefers stronger evidence, then the innermost substantial match, then size. Scans are capped at 8k nodes (~0.1 s), run off the main thread, and only while video mode is on. Without permission, video focus degrades to pinning the window. |
| **Chromium `AXManualAccessibility`, scoped** | Chromium builds its web AX tree only on request, which costs it CPU. We set it while video mode needs it and clear it (only for apps where we set it) when video mode ends. |
| **Deep Focus hides, never quits** | `NSRunningApplication.hide()` on activate/launch needs no permission and loses no work. Returning the user uses `NSWorkspace.openApplication` because `activate()` from a background app is ignored on macOS 14+. System UI (loginwindow, SecurityAgent, …) is always allowed, so a session can't lock anyone out. |
| **Deep Focus is crash-safe** | The session is persisted *before* Wi-Fi is touched; on launch it resumes, or ends and restores Wi-Fi if expired. Wi-Fi is restored only if it was on before. Timing uses wall-clock dates, so sleep doesn't extend a session. |
| **`SMAppService` for Open at Login** | Modern API (macOS 13+). No helper app or LaunchAgent plist. |

## Behavior rules (see `HoleResolver`)

- **Follow**: the frontmost app's topmost main-sized window, plus overlapping popups. Off-screen helper windows (e.g. Chrome's) are ignored.
- **Pin / anchored crop**: tracks one window. If it's minimized or on another Space, it follows focus temporarily without losing the pin. If it's closed, it falls back to Follow and shows a hint.
- **Video**: like an anchored crop on the player's rect; `nil` rect means the whole window (player not found yet, or mid-scroll). Rescanned every 4 s and 0.4 s after scroll/click in that window.
- **Fixed crop**: a static rectangle, with zero polling.
- When PixelFocus itself is frontmost (Settings, crop picker), the previous hole is kept.

## Testing

- `swift test`: 71 unit tests over the core (resolver rules, window heuristics, layout, polling, geometry, shortcuts, commands, automation, player detection).
- `scripts/smoke-test.sh`: 17 end-to-end checks (incl. URL scheme and, when a video is playing, real video automation) against the real app through the CLI, inspecting the window server for mask panels. Runs in CI too.

## Known limitations

- The Dock is covered while focus mode is on (use ⌘-Tab, or turn it off).
- Deep Focus can't block websites inside an allowed browser (turn Wi-Fi off for that), and a force-quit PixelFocus leaves Wi-Fi off until it next launches or you switch it on.
- Focus on Video picks the largest player on screen; with two players visible it can't tell which one is playing.
- Picture-in-picture windows float on their own level and are not treated as the target window.
- Saving power from black pixels needs a mini-LED (XDR) or OLED display. On a plain LCD, lower the brightness.
