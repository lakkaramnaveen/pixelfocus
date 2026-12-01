# PixelFocus

Black out every pixel on your Mac **except the window you're watching** — a video, a Chrome tab, a terminal — to save battery and cut distractions.

## Why it saves power

MacBook Pros with a **Liquid Retina XDR** (mini‑LED) display dim their backlight in thousands of local zones. When a zone shows pure black, its LEDs turn (nearly) off, so blacking out everything around your video draws measurably less power than showing a bright desktop. On OLED displays the effect is even stronger. On a plain LCD (MacBook Air, older Macs) the backlight is global, so black pixels save little. There, PixelFocus is a focus tool, and lowering brightness is what saves power.

For maximum savings, combine PixelFocus with lower brightness, and use **100%** blackout strength.

## Features

- Menu‑bar app (no Dock icon)
- Global hotkey **⌃⌥⌘B** to toggle (no Accessibility permission needed)
- **Follow focus**: the visible "hole" tracks whichever window is frontmost
- **Pin window**: keep one window visible (e.g. your YouTube tab) even if you click elsewhere
- Works on multiple displays and in full‑screen Spaces; clicks pass through the black area
- Terminal control: `PixelFocus on | off | toggle`
- Overlay is excluded from screenshots and screen recordings

## Build & run

Requires macOS 13+ and Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/lakkaramnaveen/pixelfocus.git
cd pixelfocus
./build.sh
open build/PixelFocus.app
```

Optional: copy `build/PixelFocus.app` to `/Applications` and add it to **System Settings → General → Login Items**.

### Terminal control

```bash
alias pixelfocus=/Applications/PixelFocus.app/Contents/MacOS/PixelFocus
pixelfocus on
pixelfocus off
pixelfocus toggle
```

## How it works

1. One borderless, click‑through, black `NSWindow` covers each screen above normal windows.
2. `CGWindowListCopyWindowInfo` finds the frontmost app's top window (or the pinned window) several times per second.
3. A `CAShapeLayer` mask with even‑odd fill cuts a hole exactly where that window is, so it shows through.

It doesn't touch firmware or system settings, and it's 100% user‑space. Quit it and everything returns to normal.

## License

MIT
