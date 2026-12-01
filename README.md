# PixelFocus

Black out every pixel on your Mac **except what you're watching**: a video, a Chrome tab, or a cropped area. It saves battery on mini-LED and OLED displays and cuts distractions everywhere.

## Install (one line)

```bash
curl -fsSL https://raw.githubusercontent.com/lakkaramnaveen/pixelfocus/main/install.sh | bash
```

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
pixelfocus settings | quit | --version
```

If the app isn't running, `pixelfocus on` starts it.

## Why it saves power

MacBook Pro **Liquid Retina XDR** displays are mini-LED: the backlight is split into local dimming zones, and zones showing pure black switch their LEDs nearly off. Blacking out everything around your video lowers display power, and the display is one of the biggest power draws on a laptop. OLED panels behave the same way, even per pixel. On a plain LCD (MacBook Air, older Macs) the backlight is global, so PixelFocus acts as a focus tool and lowering brightness is what saves power. Use **100%** darkness for the biggest savings.

## How it works

- Up to four borderless black panels per display surround the visible area. The visible area is a real gap, so clicks there always reach the app underneath.
- `CGWindowListCopyWindowInfo` gives the frontmost window's position about 10 times per second. It needs no Screen Recording or Accessibility permission.
- Global shortcuts use Carbon `RegisterEventHotKey`, which needs no Accessibility permission either.
- Open at Login uses `SMAppService`.
- The black panels are hidden from screenshots and screen recordings.

Everything runs in user space. It never touches firmware or system settings, and quitting puts everything back.

## Develop

```bash
swift test          # unit tests (geometry, shortcuts)
./build.sh          # build/PixelFocus.app   (UNIVERSAL=1 for arm64+x86_64)
swift scripts/make-icon.swift   # regenerate the app icon
```

CI builds and tests every push. Tagging `vX.Y.Z` publishes a release zip.

## License

MIT
