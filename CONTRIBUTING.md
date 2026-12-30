# Contributing to Bridgey

For installation and pairing, see the [user guide](https://bridgey.ai/docs/).
For feature plans, start with the [roadmap](docs/roadmap.md).

## Before you start

- Reproduce issues on the affected version. Include both app versions, the OS versions, connection type, expected result and what happened. Use sample data and remove personal information.
- Report security problems [privately](SECURITY.md). Keep pairing codes, signing keys and relay setup codes out of reports.
- Check out `v0.6.0` to reproduce the stable release. Use `release/0.7` for QR, Bluetooth and relay work. The default branch also contains separate experiments.
- Run the commands below from the repository root in separate shells. In a pull request, list the checks you ran and identify anything still waiting for real devices.

## Repository

```text
android/              Kotlin + Jetpack Compose application and core tests
macos/                Swift + SwiftUI menu-bar application
protocol/             Machine-readable, platform-independent schemas
docs/architecture.md  Components, ownership, and delivery sequence
docs/protocol.md      Version 1 wire protocol
SECURITY.md            Threat model and cryptographic design
```

## Build and run

### Android

Use Android Studio with JDK 17 and Android SDK 36. Open `android/`,
let Android Studio use its bundled JDK, then run the `app` configuration on an
Android 8.0+ device. You can also build from the command line with the Gradle Wrapper.

```bash
cd android
./gradlew :app:lintDebug :app:testDebugUnitTest :app:assembleDebug
```

Release APKs are signed by GitHub Actions using repository secrets. Never
commit an Android keystore.

### macOS

Use macOS 13+, Swift 5.10+, and Xcode for producing a signed app.
The discovery/menu-bar target can also be compiled and tested as a Swift
package.

```bash
cd macos
swift test -Xswiftc -warnings-as-errors
./build-app.sh
open .build/debug/Bridgey.app
```

The `.app` bundle is required for Notification Center integration. The raw
SwiftPM executable remains useful for core diagnostics, but macOS does not
register it as a notification-capable application.

Use the packaging script to create local release archives.

```bash
cd macos
./package-release.sh
```

The current pipeline uses an ad-hoc macOS signature. Users may need to approve
the app in Privacy & Security until Developer ID signing and notarization are
configured.

## Website and docs

The site is static. Run `python3 -m http.server 8000 --bind 127.0.0.1 --directory website`
and open http://127.0.0.1:8000/. Run `python3 ci/test_website.py` before submitting changes.
Keep the home page and help text in sync across languages. Use only emulator
screenshots with fictional content. Never capture personal notifications or real tracks.

## Automated releases

Pull requests and pushes to `main` build both clients. Tags matching `v*`
attach a signed Android APK, a macOS DMG/ZIP, and SHA-256 checksums to a GitHub
Release.

After publishing a stable release, update the version and ZIP checksum in
`Casks/bridgey.rb` using the published release's `SHA256SUMS-macOS.txt`.
Check the executable's architectures before changing the cask's requirements.

Release maintainers use the following GitHub Actions secrets. See [release instructions](docs/releasing.md).

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_STORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Back up the original Android keystore and passwords permanently. Every future
update must be signed with the same key.

Local-network discovery works best on real devices on the same Wi-Fi network.
The macOS executable may require local-network permission when prompted.

## Development principles

- Core routes envelopes and lifecycle events. It does not understand plugin
  payloads.
- Every plugin declares capabilities and owns its message types.
- Logs may include state transitions, message IDs, and peer IDs, but never
  secrets or clipboard/notification contents.
- No data learned through Bonjour/mDNS is trusted before authenticated pairing.
- Protocol changes are documented in `docs/protocol.md` before implementation.

Suggested debug log categories are `DISCOVERY`, `PAIRING`, `TRANSPORT`, and
`PLUGIN`. See [the architecture](docs/architecture.md), [wire protocol](docs/protocol.md),
the [security model](SECURITY.md), and [security testing](docs/security-testing.md).

## Pull requests

Keep changes narrowly scoped and independently testable. New plugin proposals
should define capabilities, message schemas, permissions, privacy impact, and
failure behavior. By contributing, you agree that your contribution is
licensed under the MIT License.
