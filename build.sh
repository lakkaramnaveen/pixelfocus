#!/bin/bash
# Builds build/PixelFocus.app. Set UNIVERSAL=1 for an arm64+x86_64 binary,
# or SANITIZE=address|thread for a sanitizer-instrumented debug build.
#
# Signing (see RELEASING.md):
#   SIGN_IDENTITY=<name or SHA-1>  sign with that identity
#   otherwise the keychain's "Developer ID Application" identity, else "Apple Development",
#   else ad-hoc. A real identity gives the app a stable identity, so macOS keeps its
#   Accessibility permission across updates. SIGN_IDENTITY=- forces ad-hoc.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(cat VERSION)
if [[ -n "${SANITIZE:-}" ]]; then
  # Debug build with a sanitizer (address | thread | undefined) for crash/race hunting.
  swift build -c debug --sanitize="$SANITIZE"
  BIN=$(swift build -c debug --sanitize="$SANITIZE" --show-bin-path)/PixelFocus
elif [[ "${UNIVERSAL:-0}" == "1" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/PixelFocus
else
  swift build -c release
  BIN=$(swift build -c release --show-bin-path)/PixelFocus
fi
APP=build/PixelFocus.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PixelFocus"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>PixelFocus</string>
  <key>CFBundleDisplayName</key><string>PixelFocus</string>
  <key>CFBundleIdentifier</key><string>com.pixelfocus.app</string>
  <key>CFBundleExecutable</key><string>PixelFocus</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>com.pixelfocus.app</string>
    <key>CFBundleURLSchemes</key><array><string>pixelfocus</string></array>
  </dict></array>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PLIST

# Legacy SMAppService agent plist. Only kept so builds can cleanly unregister the agent that
# 1.6 development builds registered; "Open at Login" now writes ~/Library/LaunchAgents itself
# (see LoginItem.swift for why).
mkdir -p "$APP/Contents/Library/LaunchAgents"
cat > "$APP/Contents/Library/LaunchAgents/com.pixelfocus.app.agent.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.pixelfocus.app.agent</string>
  <key>BundleProgram</key><string>Contents/MacOS/PixelFocus</string>
  <key>AssociatedBundleIdentifiers</key><array><string>com.pixelfocus.app</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
PLIST
pick_identity() {
  local kind
  for kind in "Developer ID Application" "Apple Development"; do
    security find-identity -v -p codesigning 2>/dev/null | awk -v k="$kind" 'index($0, "\"" k) {print $2; exit}' | grep . && return
  done
  echo -
}
IDENTITY="${SIGN_IDENTITY:-$(pick_identity)}"
OPTS=(--force --deep)
# Hardened runtime (required for notarization). Not for sanitizer builds: library validation
# would refuse the sanitizer's runtime library.
[[ -z "${SANITIZE:-}" ]] && OPTS+=(--options runtime)
if [[ "$IDENTITY" == "-" ]]; then
  KIND="ad-hoc"
else
  KIND=$(security find-identity -v -p codesigning 2>/dev/null | grep -F "$IDENTITY" | sed -n 's/.*"\([^:]*\):.*/\1/p' | head -1)
  KIND="${KIND:-$IDENTITY}"
  # Developer ID builds get a secure timestamp (notarization requires it).
  [[ "$KIND" == "Developer ID Application" ]] && OPTS+=(--timestamp)
fi
codesign "${OPTS[@]}" --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($VERSION, signed: $KIND)"
