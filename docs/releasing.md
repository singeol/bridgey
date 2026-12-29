# Releasing Bridgey

Bridgey publishes a signed Android APK and a macOS DMG from tags matching `v*`.
A tag without Apple credentials still produces an ad hoc Mac build.
Configuring Developer ID signing also requires notarization. See
[store preparation](store-preparation.md) before uploading either app.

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

The workflow uses a temporary keychain, Hardened Runtime and a secure
timestamp. It staples an accepted ticket to the app before packaging both
archives. It signs and notarizes the disk image separately and assesses
both the app and the disk image with Gatekeeper.

Once the updated workflow is on the default branch and all six secrets
are configured, run `gh workflow run release.yml --ref release/0.6` for a
Developer ID rehearsal. Manual runs require notarization and skip the
Android and GitHub publishing jobs. Never push a tag for a rehearsal.

## Test the 0.7 connectivity preview

Push `release/0.7` without a tag for Build and Security. Run
`gh workflow run verify-android-release.yml --ref release/0.7` for the
signed APK and AAB. Download the Android, Mac and relay artifacts for the
same commit. Check the checksums, application IDs, versions, signatures and
the [0.7 device checklist](testing-0.7.md) before considering a public release.
Keep this preview out of the stores until privacy disclosures cover the new
transports and the new Android permissions have been reviewed.

## Test the 0.6 release branch

Push `release/0.6` without a tag to run Build and Security. Run
`gh workflow run verify-android-release.yml --ref release/0.6` for the
signed APK and a separate AAB test artifact. The verifier checks the APK
and every bundle payload against the 0.5.0 signing certificate. For new
candidates, match artifacts to one commit and follow the
[0.6 acceptance checklist](testing-0.6.md). Version 0.6.0 uses build 35 on both platforms.
Reserve a higher number for the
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
