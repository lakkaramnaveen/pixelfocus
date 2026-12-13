# Releasing PixelFocus

## Everyday flow

1. Work on `dev`. Before a release run everything on a Mac with a GUI session:
   `make test sanitize smoke scenarios edge notifications latency` (the last five black out the screen for a few
   minutes; `edge` also drives the pointer and ⌘Tab, so leave the Mac alone while it runs).
2. Bump `VERSION`, update `CHANGELOG.md`, push `dev`, and wait for **CI** and **Compatibility**
   (macOS 26 and Intel) to pass.
3. Merge `dev` into `main`, tag `vX.Y.Z` on `main`, push the tag. CI builds the universal app,
   runs the smoke test, signs and notarizes it when the secrets below exist, and publishes
   `PixelFocus-X.Y.Z.zip` as a GitHub release. Installed copies offer the update within a day.

## Signing

`build.sh` picks the identity automatically: `SIGN_IDENTITY` if set, otherwise the keychain's
**Developer ID Application** identity, then **Apple Development**, then ad-hoc. Every build gets
the hardened runtime (except sanitizer builds).

| Signed with | Who can open it | Accessibility after updates | Update pinning |
|---|---|---|---|
| ad-hoc | only after "Open Anyway" in System Settings (Gatekeeper) | lost every update | none |
| Apple Development | your own Macs | kept (stable identity) | none |
| Developer ID + notarized | any Mac, no warning | kept | updates must come from the same team |

Why it matters: an ad-hoc signature changes with every build, so macOS treats each update as a
new app (Accessibility has to be allowed again) and browsers' downloads are blocked by Gatekeeper.

## Setting up Developer ID (one time)

Needs a paid Apple Developer Program membership.

1. **Certificate.** In Xcode → Settings → Accounts → Manage Certificates, add a
   **Developer ID Application** certificate (or create it at developer.apple.com). It lands in
   your login keychain; `./build.sh` now signs with it automatically.
2. **Local notarization.** Create an app-specific password at appleid.apple.com, then save it once:

   ```sh
   xcrun notarytool store-credentials pixelfocus --apple-id <your Apple ID> --team-id <TEAMID>
   NOTARY_PROFILE=pixelfocus scripts/notarize.sh
   ```
3. **CI.** Export the certificate with its private key as a `.p12` (Keychain Access → right-click →
   Export) and create an App Store Connect API key (Users and Access → Integrations → Keys, role
   *Developer*). Add these repository secrets (Settings → Secrets and variables → Actions):

   | Secret | Value |
   |---|---|
   | `DEVELOPER_ID_P12` | `base64 -i cert.p12` |
   | `DEVELOPER_ID_P12_PASSWORD` | the export password |
   | `NOTARY_KEY_P8` | `base64 -i AuthKey_XXXX.p8` |
   | `NOTARY_KEY_ID` | the key's ID |
   | `NOTARY_ISSUER` | the issuer ID shown above the keys |

   From the next tag on, releases are signed, notarized and stapled.

**Switching over:** the first Developer ID release is still accepted by older (ad-hoc) installs.
From then on, installed copies only accept updates signed by your team (`UpdateTrust`), so
keep the certificate safe. Users allow Accessibility once more after that first update, never again.
