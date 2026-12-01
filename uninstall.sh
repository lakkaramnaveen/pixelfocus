#!/bin/bash
# Removes PixelFocus, its login item, CLI link and preferences.
set -uo pipefail
for APP in "/Applications/PixelFocus.app" "$HOME/Applications/PixelFocus.app"; do
  if [[ -d "$APP" ]]; then
    "$APP/Contents/MacOS/PixelFocus" uninstall >/dev/null 2>&1 || true
    sleep 1
    pkill -x PixelFocus 2>/dev/null || true
    rm -rf "$APP" && echo "Removed $APP"
  fi
done
for L in /opt/homebrew/bin/pixelfocus /usr/local/bin/pixelfocus "$HOME/.local/bin/pixelfocus"; do
  [[ -L "$L" ]] && rm -f "$L" && echo "Removed $L"
done
launchctl bootout "gui/$(id -u)/com.pixelfocus.app.login" >/dev/null 2>&1 || true
launchctl bootout "gui/$(id -u)/com.pixelfocus.app.agent" >/dev/null 2>&1 || true   # 1.6 dev builds
rm -f "$HOME/Library/LaunchAgents/com.pixelfocus.app.agent.plist"
rm -f "$HOME/Library/LaunchAgents/com.pixelfocus.app.login.plist"
defaults delete com.pixelfocus.app >/dev/null 2>&1 || true
echo "PixelFocus uninstalled."
