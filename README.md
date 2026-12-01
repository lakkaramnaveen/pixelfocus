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
| **Quit** | ⌃⌥⌘Q | Quit instantly. |
| **Exit** | double-click black | Turn focus mode off. |

Everything is also in the menu-bar icon. All shortcuts can be changed in **Settings**.

### Settings

- Open at login
- Turn on focus mode automatically when the app starts
- Turn on automatically on battery, off when plugged in
- Keep the menu bar visible (clock, battery, Wi-Fi)
- Darkness (50–100%)
- Margin around the focused window
- Clicks on the black area: blocked (default) or passed through
- Double-click black to exit
- On-screen hints
- Custom shortcuts (any key plus ⌘, ⌃ or ⌥)

### Terminal

```bash
pixelfocus on | off | toggle
pixelfocus pin | follow | crop
pixelfocus settings | status | quit | --version
```

If the app isn't running, `pixelfocus on` starts it.

## Why it saves power

MacBook Pro **Liquid Retina XDR** displays are mini-LED: the backlight is split into local dimming zones, and zones showing pure black switch their LEDs nearly off. Blacking out everything around your video lowers display power, and the display is one of the biggest power draws on a laptop. OLED panels behave the same way, even per pixel. On a plain LCD (MacBook Air, older Macs) the backlight is global, so PixelFocus acts as a focus tool and lowering brightness is what saves power. Use **100%** darkness for the biggest savings.

## How it works

Black panels tile around the visible area, so that area is a real gap and clicks there behave normally. The panels sit above the menu bar and Dock but below pop-up menus, Spotlight and notifications. Window positions come from the window server, which needs no permission prompts. Polling adapts to what you're doing: fast while you drag windows, about once a second when idle, and none at all for a fixed crop. With focus mode on and idle, it uses about 0.2% CPU.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the design and its trade-offs.

Everything runs in user space. It never touches firmware or system settings, and quitting puts everything back.

## Develop

```bash
swift test                 # 29 unit tests over the pure core
scripts/smoke-test.sh      # end-to-end against the real app (briefly blacks out the screen)
./build.sh          # build/PixelFocus.app   (UNIVERSAL=1 for arm64+x86_64)
swift scripts/make-icon.swift   # regenerate the app icon
```

CI builds and tests every push. Tagging `vX.Y.Z` publishes a release zip.

## License

MIT
