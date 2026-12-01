# Changelog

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
