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
# App Intents (Shortcuts, Siri, Focus filter) need the compiler's "constant values" for the
# intent types. Ask for them explicitly, with the protocol list Xcode uses, so this works with
# either SwiftPM build system and any Swift 5.9+ toolchain. PF_BUILD_SYSTEM=native|swiftbuild
# forces one (for testing both).
BUILD_SYSTEM=()
[[ -n "${PF_BUILD_SYSTEM:-}" ]] && BUILD_SYSTEM=(--build-system "$PF_BUILD_SYSTEM")
CONST_FLAGS=(-Xswiftc -emit-const-values
             -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file
             -Xswiftc -Xfrontend -Xswiftc "$PWD/scripts/appintents-protocols.json")
SCRATCH=.build   # where the release build's products and const values live
if [[ -n "${SANITIZE:-}" ]]; then
  # Debug build with a sanitizer (address | thread | undefined) for crash/race hunting.
  swift build -c debug --sanitize="$SANITIZE"
  BIN=$(swift build -c debug --sanitize="$SANITIZE" --show-bin-path)/PixelFocus
elif [[ "${UNIVERSAL:-0}" == "1" ]]; then
  # One ordinary build per architecture, joined with lipo. (A single multi-arch `swift build`
  # goes through a different engine that drops the const-value flags.)
  # Each architecture gets its own build folder: the build systems share one otherwise, and
  # slices (and const values) would overwrite each other.
  SLICES=()
  for ARCH in arm64 x86_64; do
    ARGS=(-c release --arch "$ARCH" --scratch-path ".build/arch-$ARCH" ${BUILD_SYSTEM[@]+"${BUILD_SYSTEM[@]}"} "${CONST_FLAGS[@]}")
    swift build "${ARGS[@]}"
    SLICES+=("$(swift build "${ARGS[@]}" --show-bin-path)/PixelFocus")
  done
  SCRATCH=".build/arch-$(uname -m)"
  BIN=$(mktemp -d)/PixelFocus
  lipo -create "${SLICES[@]}" -output "$BIN"
else
  # The same flags for --show-bin-path: they can change the output folder.
  ARGS=(-c release ${BUILD_SYSTEM[@]+"${BUILD_SYSTEM[@]}"} "${CONST_FLAGS[@]}")
  swift build "${ARGS[@]}"
  BIN=$(swift build "${ARGS[@]}" --show-bin-path)/PixelFocus
fi
APP=build/PixelFocus.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PixelFocus"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"   # privacy manifest

# App Intents metadata (Shortcuts actions, Siri phrases, the Focus filter): macOS only finds them
# through Contents/Resources/Metadata.appintents, which Xcode normally generates. Here the Swift
# Build system (default since Swift 6.2) emits the compiler's constant values, and Xcode's
# appintentsmetadataprocessor turns them into the metadata. Without either, the app still works;
# it just has no Shortcuts actions (the CLI and URL scheme cover the same commands).
# The app module's const values from the release build, wherever the build system put them
# (newest wins; unchanged files aren't rewritten by an incremental build, so no time filter).
CONSTS=$(find "$SCRATCH" -name 'PixelFocus*.swiftconstvalues' -not -name 'PixelFocusCore*' 2>/dev/null \
         | grep -iE '/release/' | xargs ls -t 2>/dev/null | head -1 || true)
if [[ -n "$CONSTS" ]] && xcrun --find appintentsmetadataprocessor >/dev/null 2>&1; then
  WORK=$(mktemp -d)
  find "$PWD/Sources/PixelFocus" -name '*.swift' > "$WORK/sources.txt"
  [[ "$CONSTS" = /* ]] || CONSTS="$PWD/$CONSTS"
  echo "$CONSTS" > "$WORK/consts.txt"
  xcrun appintentsmetadataprocessor --quiet-warnings --force \
    --output "$APP/Contents/Resources" \
    --toolchain-dir "$(dirname "$(dirname "$(dirname "$(xcrun --find swift)")")")" \
    --module-name PixelFocus --sdk-root "$(xcrun --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | sed -n 's/Build version //p')" \
    --platform-family macOS --deployment-target 13.0 --target-triple "$(uname -m)-apple-macos13.0" \
    --source-file-list "$WORK/sources.txt" --swift-const-vals-list "$WORK/consts.txt" \
    --binary-file "$APP/Contents/MacOS/PixelFocus" >"$WORK/log" 2>&1 \
    || { echo "warning: App Intents metadata failed (no Shortcuts actions):"; tail -3 "$WORK/log"; }
  rm -rf "$WORK"
else
  echo "warning: no App Intents metadata (needs Xcode's appintentsmetadataprocessor); Shortcuts actions unavailable"
fi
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
