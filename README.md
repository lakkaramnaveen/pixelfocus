# PixelFocus

Black out every pixel on your Mac **except what you're watching**: a video, a Chrome tab, or a cropped area. It saves battery on mini-LED and OLED displays and cuts distractions everywhere.

## Install (one line)

```bash
curl -fsSL https://raw.githubusercontent.com/lakkaramnaveen/pixelfocus/main/install.sh | bash
```

> Until `dev` is merged, install the latest version with
> `curl -fsSL https://raw.githubusercontent.com/lakkaramnaveen/pixelfocus/dev/install.sh | PIXELFOCUS_BRANCH=dev bash`

This builds from source, installs `PixelFocus.app` to `/Applications`, adds a `pixelfocus` terminal command, and launches it. On first launch, a welcome guide shows the shortcuts and turns on **Open at Login** (you can uncheck it).

Requires macOS 13 or later and Xcode Command Line Tools (the installer prompts you if they're missing).

From a clone: `./install.sh`. To remove everything: `./uninstall.sh`.

## Use

| Action | Shortcut | What it does |
|---|---|---|
| **Focus** | ⌃⌥⌘B | Turn on or off. Only the frontmost window stays lit, and the lit area follows as you switch windows. |
| **Pin** | ⌃⌥⌘P | Keep the current window lit even when you click elsewhere. |
| **Crop** | ⌃⌥⌘C | Drag a rectangle to keep only that area lit (e.g. just the video in a browser tab). Click a window instead to keep all of it. The crop moves with its window. |
| **Add window** | ⌃⌥⌘A | Keep several windows lit at once: press it in each window you want visible, and again in a lit window to remove it. Or hold ⇧ in Crop to pick several windows and areas (even on different displays), then press Return. |
| **Video** | ⌃⌥⌘V | Light *only the video player* (not the whole browser window). The lit area follows the player as you scroll. Needs Accessibility access; without it, the whole window stays lit. |
| **Deep Focus** | ⌃⌥⌘D | Restricted session for reading or studying: only the apps you choose can be used, Wi-Fi goes off, for 25 / 50 / 90 min or until you end it. |
| **Quit** | ⌃⌥⌘Q | Quit instantly. |
| **Exit** | double-click black | Turn focus mode off. |
| **Dock** | point at its edge | The Dock appears over the black (just its icons, magnified or not; no lit rectangle) while the pointer is on it, then goes dark again. |

Everything is also in the menu-bar icon. All shortcuts can be changed in **Settings**.

### Smart automation

- **Video plays → focus on.** When Chrome, Safari, IINA, VLC or another app plays a video, PixelFocus keeps that window lit and blacks out the rest. With Accessibility access it lights just the player. It turns off 20 s after the video stops. Default: only on battery. Turning it off yourself pauses this until that video ends.
- **On battery → focus on** (optional).

### Deep Focus (restricted mode)

For reading a book or deep work on one thing. Press ⌃⌥⌘D, tick the apps you want (the one you're in is preselected), pick a duration and whether to turn Wi-Fi off, then **Start**.

- Every other app is hidden as soon as it opens or is switched to, and you're put back in your allowed app. Nothing is quit; hidden apps come back afterwards.
- Wi-Fi stays off for the whole session (turning it on from Control Center is undone) and comes back on at the end.
- The blackout can't be turned off mid-session. To stop early, press ⌃⌥⌘D again or use **End Deep Focus Early…** in the menu-bar icon (the menu bar stays visible during a session), then confirm.
- It can't lock you out: password prompts and Force Quit (⌥⌘⎋) always work, and a crashed or restarted session resumes or cleans up after itself.

From the terminal or Shortcuts: `pixelfocus deep-focus 50` (locks to the front app), `pixelfocus deep-focus end`, `pixelfocus://deep-focus?value=25`.

### Per-app settings

Open the menu while an app is in front and choose **For ‹app› ▸**:

- **Whole window**: the default.
- **Video player only**: for browsers. Only the player stays lit (needs Accessibility access); without a player, the whole window.
- **Don't black out**: for calls, presenting or screen sharing.
- **Darkness**: per app, e.g. 80% for Terminal.

Manage them all in Settings → Apps, or script them: `pixelfocus app com.apple.Terminal window 80`.

### Power savings meter

Unplug, play a video, and choose **Measure Power Savings…** once. It switches the black on and off for about 32 s and compares battery draw under the same workload. From then on:

- the menu bar shows the energy saved next to the icon (all time by default; or today, or watts saved now),
- the menu and Settings show **this hour, today, last 7 days, last 30 days, this year and all time** (mWh / Wh / kWh), plus how much of a full battery charge that is,
- while on battery: live draw, watts saved and extra battery minutes.

### Settings

- Open at login
- Turn on focus mode automatically when the app starts
- Black out automatically when a video plays (Off / On battery / Always)
- Turn on automatically on battery, off when plugged in
- Light only the video player during automatic video focus (Accessibility status and a Grant button included)
- Measure power savings; view Wh saved today and in total
- Keep the menu bar visible (clock, battery, Wi-Fi)
- Darkness (50–100%)
- Margin around the focused window
- Clicks on the black area: blocked (default) or passed through
- Double-click black to exit
- On-screen hints
- More than one display: choose which are blacked out (menu → Black Out Displays)
- Custom shortcuts (any key plus ⌘, ⌃ or ⌥)

### Terminal

```bash
pixelfocus on | off | toggle
pixelfocus on 25                # timed: turns itself off after 25 min (also 1h)
pixelfocus pin | follow | crop | video | add
pixelfocus app <bundle-id> <window|video|off|remove> [darkness]
pixelfocus deep-focus [minutes|end]
pixelfocus darkness 80
pixelfocus displays             # list displays (numbered) and which are blacked out
pixelfocus display 2 off        # leave display 2 as it is (on: black it out again)
pixelfocus auto-video off | battery | always
pixelfocus measure
pixelfocus settings | status | quit | --version
```

### Shortcuts, Raycast, Alfred, Stream Deck

Every command is also a link, so you can use **Open URLs** in the Shortcuts app (or a Focus-mode automation):

```
pixelfocus://on        pixelfocus://off        pixelfocus://toggle
pixelfocus://pin       pixelfocus://crop       pixelfocus://video
pixelfocus://measure
pixelfocus://darkness?value=80                 pixelfocus://auto-video?value=always
pixelfocus://on?value=25
```

If the app isn't running, `pixelfocus on` starts it.

## Why it saves power

MacBook Pro **Liquid Retina XDR** displays are mini-LED: the backlight is split into local dimming zones, and zones showing pure black switch their LEDs nearly off. Blacking out everything around your video lowers display power, and the display is one of the biggest power draws on a laptop. OLED panels behave the same way, even per pixel. On a plain LCD (MacBook Air, older Macs) the backlight is global, so PixelFocus acts as a focus tool and lowering brightness is what saves power. Use **100%** darkness for the biggest savings.

## How it works

Black panels tile around the visible area, so that area is a real gap and clicks there behave normally. The panels sit above the menu bar and Dock but below pop-up menus, Spotlight and notifications. Window positions come from the window server, which needs no permission prompts. The Accessibility API is optional: with it, **Focus on Video** finds the player inside the page, and the front app's window events (another window focused with ⌘\`, a window opening, moving or resizing) light the right window at once instead of at the next poll. Polling adapts to what you're doing: fast while you drag windows, about once a second when idle, and none at all for a fixed crop. With focus mode on and idle, it uses about 0.2% CPU.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the design and its trade-offs.

Everything runs in user space. It never touches firmware, and quitting puts everything back (including Wi-Fi after Deep Focus).

**Works with macOS Focus, Shortcuts and Siri.** Add PixelFocus as a Focus filter (System Settings → Focus) to black out the screen during Work or Reading, or use its Shortcuts actions ("Turn on PixelFocus").

**Picture-in-picture stays lit.** A PiP video is never blacked out, whatever you focus on.

**How much did it save?** `pixelfocus savings` shows today, the last 7 days, this year and all time.

**Something off?** `pixelfocus doctor` checks signing, Accessibility, the login agent, shortcuts and updates, and says how to fix what it finds. To see what happened, PixelFocus logs launches, commands, display changes, updates and anything not answering to the system log, never what's on screen: `log show --last 1h --predicate 'subsystem == "com.pixelfocus.app"'` (or Console.app, filtered on `com.pixelfocus.app`).

**Updates itself.** *Check for Updates…* in the menu (or `pixelfocus update`) installs the latest release in place and restarts; it also checks about once a day (Settings → General).

**Light and reliable.** With focus mode off it uses no CPU at all. With it on, it uses about 0.5% CPU and almost no idle wakeups. With Open at Login on, it runs as a launch agent that macOS restarts if it ever crashes, with your blackout (same windows and areas) put back.

## Develop

```bash
make setup     # check the toolchain
make test      # unit tests (also: make sanitize)
make run       # build and run from the terminal
make smoke     # end-to-end test (briefly blacks out the screen)
make energy    # CPU and wakeups per state
```

See [CONTRIBUTING.md](CONTRIBUTING.md). CI runs the tests (plain and under Address and Thread Sanitizer), a universal build and the smoke test on every push. Tagging `vX.Y.Z` publishes a release zip.

> **Accessibility after updates:** builds are ad-hoc signed, so macOS treats each new version as a new app. After updating, re-enable PixelFocus in System Settings → Privacy & Security → Accessibility (remove the old entry first if it's listed).

## License

MIT
