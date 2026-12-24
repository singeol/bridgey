# Releasing Bridgey

Bridgey publishes a signed Android APK and a macOS DMG from tags matching `v*`.
Without Apple secrets the Mac build uses an ad-hoc signature; when those
secrets are configured, the same workflow adds Developer ID signing and
notarization.

## Android signing

Create one long-lived release keystore and keep two offline backups. The same
key must sign every direct-download APK update.

Add these repository secrets under **Settings → Secrets and variables →
Actions**:

- `ANDROID_KEYSTORE_BASE64`: base64 text of the `.jks` file
- `ANDROID_STORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Google Play is optional for GitHub releases. If Bridgey is later published on
Google Play, enroll in Play App Signing and keep a separate upload key.

## macOS signing and notarization

Enroll in the Apple Developer Program and create a **Developer ID Application**
certificate. Export the certificate and private key from Keychain Access as a
password-protected `.p12` file.

Create an App Store Connect API key with access suitable for notarization, then
add these repository secrets:

- `MACOS_CERTIFICATE_BASE64`: base64 text of the `.p12`
- `MACOS_CERTIFICATE_PASSWORD`
- `MACOS_SIGNING_IDENTITY`: full `Developer ID Application: … (TEAMID)` name
- `APPLE_API_KEY_BASE64`: base64 text of the `AuthKey_….p8` file
- `APPLE_API_KEY_ID`
- `APPLE_API_ISSUER_ID`

The workflow imports the certificate into a temporary keychain, signs Bridgey
with Hardened Runtime and a secure timestamp, submits the DMG through
`notarytool`, staples the accepted ticket, and verifies it with Gatekeeper.

## Test the 0.6 release branch

Push `release/0.6` without a tag to run Build and Security. Run
`gh workflow run verify-android-release.yml --ref release/0.6` for the
signed APK. For new candidates, match artifacts to one commit and follow the
[0.6 acceptance checklist](testing-0.6.md). Mac build 28.1 only changes
the permission flow and can use the existing signed Android build 28
from `beeb78d`. Build 28 follows rc.3 (27) and
the published 0.7 alpha (26). Reserve a higher number for the
next release, including development releases on the 0.7 line.

For the stable 0.6 release, prepare its version, build number and release
notes on this branch and repeat the release checks. Tag the verified
release commit. Keep feature development on its own branch. After publication,
update the default branch's README, website and Homebrew cask using the
published macOS ZIP checksum.

## Publish

1. Update Android `versionName`/`versionCode` and macOS bundle versions.
2. Push the release branch and wait for Build and Security to pass.
3. Create and push an annotated tag such as `v0.1.0`.
4. The Release workflow creates the GitHub Release and attaches installers and
   checksums.

Release notes should retain the acknowledgement: “Built with the assistance of
OpenAI Codex.”
