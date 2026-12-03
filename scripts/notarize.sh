#!/bin/bash
# Notarizes a Developer ID–signed PixelFocus.app with Apple and staples the ticket, so it opens
# on any Mac without a Gatekeeper warning. See RELEASING.md.
#   Usage: scripts/notarize.sh [path/to/PixelFocus.app]   (default: build/PixelFocus.app)
# Credentials, one of:
#   NOTARY_PROFILE=<name>   a profile saved with `xcrun notarytool store-credentials` (local)
#   NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER   an App Store Connect API key (CI)
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/PixelFocus.app}"

AUTHORITY=$(codesign -dv --verbose=2 "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)
if [[ "$AUTHORITY" != "Developer ID Application:"* ]]; then
  echo "error: $APP is signed by '${AUTHORITY:-ad-hoc}', not a Developer ID Application certificate." >&2
  echo "       Build with a Developer ID identity first (see RELEASING.md)." >&2
  exit 1
fi
codesign -dv "$APP" 2>&1 | grep -q 'flags=.*runtime' || { echo "error: hardened runtime is off" >&2; exit 1; }

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  AUTH=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${NOTARY_KEY_PATH:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
  AUTH=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
else
  echo "error: set NOTARY_PROFILE, or NOTARY_KEY_PATH + NOTARY_KEY_ID + NOTARY_ISSUER" >&2
  exit 1
fi

ZIP=$(mktemp -d)/PixelFocus-notarize.zip
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Submitting to Apple's notary service (usually 1–5 minutes)…"
xcrun notarytool submit "$ZIP" "${AUTH[@]}" --wait --timeout 30m
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"
rm -f "$ZIP"
echo "Notarized and stapled: $APP"
