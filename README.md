# Bridgey

[![Build](https://github.com/singeol/bridgey/actions/workflows/ci.yml/badge.svg)](https://github.com/singeol/bridgey/actions/workflows/ci.yml)
[![Security](https://github.com/singeol/bridgey/actions/workflows/security.yml/badge.svg)](https://github.com/singeol/bridgey/actions/workflows/security.yml)
[![Latest release](https://img.shields.io/github/v/release/singeol/bridgey)](https://github.com/singeol/bridgey/releases/latest)
[![License: MIT](https://img.shields.io/github/license/singeol/bridgey)](LICENSE)

[Website and documentation](https://bridgey.ai/) ·
[Download the latest release](https://github.com/singeol/bridgey/releases/latest)

Bridgey is an open-source, local-first bridge between Android and macOS. It aims
to provide a small, native and extensible subset of Apple Continuity and KDE
Connect without accounts, telemetry, or a mandatory cloud service. A Linux
client can later implement the same public protocol without Android changes.

## [Bridgey 0.11.0](https://github.com/singeol/bridgey/releases/tag/v0.11.0)

Update **both** the [Android app](https://github.com/singeol/bridgey/releases/download/v0.11.0/Bridgey-Android.apk)
and the [Mac app](https://github.com/singeol/bridgey/releases/download/v0.11.0/Bridgey-macOS.dmg).
Choose a nearby device, scan the Mac’s QR code or connect over Bluetooth.
For different networks, you can [host a relay](relay/README.md).
See the [release notes](RELEASE_NOTES.md) for upgrade instructions and limitations.

Share a window or display on LAN and use your phone as a trackpad,
keyboard or presentation remote. Control is optional. [Join the test list](https://bridgey.ai/testing/)
or [explore the benchmark charts](https://bridgey.ai/benchmarks/).

## Core features

- Explicit two-device pairing with a shared verification code
- Persistent TCP connections with application-layer AES-GCM encryption and pinned peer signing identities
- Plain-text and HTML clipboard synchronization with a safe payload limit
- Streaming file transfer with progress and cancellation
- Android notification forwarding to native macOS notifications
- Android battery status on macOS
- Find Device in both directions
- Start a phone call from selected text or the macOS clipboard

## Roadmap

Our goal for 1.0 is a reliable, secure connection between Android and macOS.
The [milestones](#milestones) below track development and outstanding validation.

| Version | Priority |
| --- | --- |
| 0.7 · Released | QR pairing, Bluetooth, self-hosted Relay and automatic return to Wi-Fi |
| 0.8 | Post-quantum protection for session keys |
| 0.9 | Faster file transfers, lower data usage and public benchmarks on GitHub and bridgey.ai |
| 0.10 | View-only screen sharing in both directions |
| 0.11 | Use the phone as a Mac touchpad and keyboard, then add presentation controls |

**0.11.0 · build 68 on both platforms.** On Mac, use **Windows**
or **Displays** to choose a source. Drag the six dots or the source label
to move the controls to another monitor. Bridgey keeps that position
until you stop sharing. With build 65 or later on both devices, you
can rotate the phone while watching your Mac. Locking the phone pauses
the stream. Return to Bridgey on the same LAN connection to continue.
**Stop** ends the session on both devices.

To share in the other direction, select **Show phone
screen on Mac** and approve the system prompt. The resizable viewer
opens on the paired Mac when the first frame arrives.

Viewing is the default. For direct taps and swipes, turn on **Control
from Mac** for this session, review the disclosure and approve full
display sharing on Android 14 or later. Open a test app on the phone.
Stop sharing to end access. See the [security notes](SECURITY.md) and
[validation checklist](docs/testing-0.11.md).

| Devices | What to expect |
| --- | --- |
| Mac 61–68 + Android 61–68 | Hybrid connections. LAN sharing targets 30 FPS with compatible H.265 hardware. |
| 61–68 + 58–60 | Hybrid connections. LAN sharing uses JPEG. |
| 61–68 + 56–57 | Hybrid connections with the features supported by both devices. |
| 61–68 + 55 | For an existing pair, select the old device on the updated one and confirm a single encrypted LAN session without post-quantum protection. |
| 55 + 55 | The public 0.7 apps continue to work together. |

The 30-day migration period starts the first time you open build 61 or
later. It ends early for each pair when it connects using the hybrid
protocol. New pairings require both devices to support the same protocol.
The app never retries a failed hybrid connection with the old protocol.

### v0.7.0 — more ways to connect

See the [connection guide](docs/connectivity.md) and [device checks](docs/testing-0.7.md).

**Upgrading from 0.7.0 (build 55)?** Install 0.11.0 over the previous version
to keep your pairing. Both apps use private discovery and a hybrid handshake. Nearby devices see a temporary label such as Mac · 86be. Check the
same six digits before accepting. Your chosen name appears on the paired device
after authentication. Saved pairs can reconnect when both sides upgrade.
Settings has a manual update check. Google Play installs use Play. Direct installs
look for a newer stable GitHub release. No installer runs in the background.

Select a nearby device on either screen. Compare the six digits on both
screens and confirm on the other device. Cancel if the codes differ.
If the device is missing, choose **Show QR code** on the Mac. Scan it with
the phone camera or **Scan QR code** in Bridgey. If the browser opens, tap
**Open Bridgey**. For a first pairing by QR, confirm the matching codes
on both devices. Neither device asks for an IP address.
You can choose **Bluetooth** or **Show QR code** while the Mac reconnects.
Choosing either pauses automatic retries and keeps the existing pairing.

With no shared network, select **Bluetooth** in Bridgey on the Mac, then
on Android 12 or later. Keep the phone screen on during discovery.
Approve access and compare the pairing codes if prompted. When the same
trusted Mac reappears on the local network, Android checks whether it can
reach the Mac and tries to reconnect directly.
Bluetooth supports Ping, battery status, clipboard, media controls and file
transfers. Build 52 adds Find Device, web links, Android notifications with
supported actions and replies, and calls from Mac. Each device can turn off
features for a pair. With a build 51 peer, only the first five are available.
Opening a link takes a tap. Call audio stays on the phone. Build 53 keeps your
call status preference and restores confirmation on Android for outgoing calls.
Turn on **Direct dialing from Mac** separately if you want to skip confirmation.

Choose **File** on either device and keep them close. Leave **File transfer**
enabled on both devices. A transfer stays on Bluetooth when Wi-Fi comes back.
After a disconnect, use **Retry** to restart from the beginning. Prefer Wi-Fi
for large files.

For different networks, Bridgey supports a [self-hosted relay](relay/README.md)
for one pair. On a Linux host with Docker Compose, a public DNS name pointing
to it and free TCP port 443, run `cd relay` and `./setup.sh relay.example.org`.
Replace the example domain. Paste the private setup code on your locally
connected Mac under **Settings → Paired devices → Use my own relay** and
approve the server on Android. New and existing relays start with Ping,
battery and clipboard. For files, notifications and replies, calling, media
controls, links and Find Device, open the paired Mac in Android settings
and confirm **More features over relay**. Both devices must allow each
feature. The choice is saved for that pair and server. Mobile data charges
may apply. The [deployment guide in Russian](relay/README.md)
covers setup, verification, key rotation and removal.

## Earlier milestones and setup notes

### v0.2.1 — settings and quality

- [x] Synchronize feature availability between connected devices
- [x] Add a native macOS Settings window and clearer unavailable-feature states
- [x] Add lint, unit-test, CodeQL, dependency-review, and Dependabot workflows
- [x] Audit build tools, libraries, and refresh GitHub Actions
- [x] Migrate Android to AGP 9 and built-in Kotlin in a separately validated change
- [x] Complete device testing of settings changes and publish the patch release

### v0.3.0 — reliability

- [x] Add Android–macOS protocol integration tests with deterministic generated identities
- [x] Add malformed-message, interrupted-transfer, and reconnect test scenarios
- [x] Improve simultaneous transfer history, retry, and recovery behavior
- [x] Add structured diagnostics that can be exported without private content

### v0.4.0 — platform integration

- [x] Add an Android share target for sending files and text to a trusted device
- [x] Add drag-and-drop file sending on macOS
- [x] Add richer clipboard content after text synchronization is fully hardened
- [x] Improve accessibility, localization readiness, and first-run guidance

### v0.5.0 — notifications and communication

- [x] Synchronize notification dismissal/removal state between Android and macOS
- [x] Support notification action buttons and inline replies when Android exposes them
- [x] Add per-application notification filters and a private local history
- [x] Research SMS viewing/replies and document the permission-safe notification-action scope
- [x] Show live call state with explicit Answer, Decline, and Hang Up controls
- [x] Start a validated phone call from selected macOS text or the clipboard

### v0.6.0 — media and quick actions

- [x] Control Music/Spotify on macOS from Android: play/pause, previous/next, seek, and player volume
- [x] Control Yandex Music with Previous, Play/Pause and Next through macOS Accessibility
- [x] Show bounded now-playing metadata and local Music artwork when exposed by the player
- [x] Optionally pause the selected player while a phone call is ringing or active
- [x] Send and explicitly open web links in either direction
- [x] Add a lightweight Ping action separate from Find Device
- [x] Show Mac battery status on Android
- [x] Add an Android Quick Settings tile and configurable macOS shortcuts
- [ ] Complete multi-OEM stabilization of the v0.5 call and notification lifecycle

See [device checks and known limitations](docs/testing-0.6.md) for the
tested configurations and remaining call and notification checks.

Enable **Media controls** on Mac and choose the player under **Media**.
Music and Spotify use Automation. For **Yandex Music** (experimental), open
the desktop player, choose a track and click **Open System Settings…**.
In **Privacy & Security**, choose **System & App Protection Override** on
macOS 27 or **Accessibility** on earlier versions. Click **+** and select
Bridgey if needed. On macOS 27.3 or later use **Choose Apps** to allow
only Yandex Music. Return to Bridgey and click **Refresh player**.

For Yandex Music, Bridgey exposes only Previous, Play/Pause and Next.
The same combined Play/Pause icon appears in the app and in a compact
notification. The desktop window can return outdated playback details,
so Bridgey skips metadata, sliders and automatic pause on calls.

For Music and Spotify, Android can display track information in Quick
Settings and on the lock screen. Controls disappear on disconnect or
when media is disabled. Browser tabs are unsupported. Artwork is
optional, local-only, and currently limited to Music. Additional Android
devices still need physical testing.

## Milestones

### v0.8.0 — post-quantum protection for device connections

Development build 56 requires both clients to use [protocol v3](docs/protocol.md).
It combines ephemeral P-256 and ML-KEM-768 for each session. Existing pairs
retain their signing identities. The previous 0.7 release used v2.

- [x] Evaluate a hybrid key exchange using [ML-KEM (NIST FIPS 203)](https://csrc.nist.gov/pubs/fips/203/final) and classical key agreement through maintained libraries on Android and macOS.
- [x] Keep first-pairing confirmation and verify saved peer identities on reconnect. Document upgrades from older clients and prevent silent fallback to a weaker mode.
- [x] Integrate the selected handshake into first pairing and subsequent sessions. Keep authenticated encryption for file chunks and other feature data.
- [ ] Test first pairing on LAN and Bluetooth, then reconnect trusted devices over all three routes. Cover upgrades and mixed versions across Kotlin and Swift. Measure connection time and handshake size.
- [x] Document the hybrid session keys and the separate P-256 device signatures.
- [ ] Obtain independent review of the handshake and implementation before relying on the protocol for sensitive workflows.

### v0.9.0 — faster file transfers and public benchmarks

- [ ] Measure both directions over local Wi-Fi, Bluetooth and a self-hosted relay before tuning the transfer protocol. Repeat the same tests after each change.
- [x] Reduce application bytes per file with authenticated binary blocks. Compare both directions in the [loopback benchmarks](website/benchmarks/index.html).
- [ ] Profile acknowledgements, encoding, buffers and peak memory on physical devices.
- [ ] Verify each received file against its SHA-256 digest. Test cancellation, partial-file cleanup, reconnects and multi-gigabyte transfers. An interrupted LAN transfer must never resume on mobile data without consent.

<!-- loopback:start -->
#### Encrypted transfers on one Mac · 2 MiB per sample

Median useful MiB/s over five runs. These are localhost protocol profiles.
The measurements exclude physical Wi-Fi, Bluetooth radio and internet latency.

| Profile | Direction | Build 56 | Build 57 | 0.11.0 (68) | Sender bytes saved vs 56 |
| --- | --- | ---: | ---: | ---: | ---: |
| LAN | Android → Mac | 37.8 | 44.1 | 43.4 | 25.4% |
| LAN | Mac → Android | 40.1 | 149.7 | 146.4 | 26.5% |
| Bluetooth | Android → Mac | 4.1 | 6.5 | 6.1 | 24.9% |
| Bluetooth | Mac → Android | 17.5 | 30.3 | 27.7 | 26.0% |
| Relay | Android → Mac | 30.1 | 41.4 | 43.3 | 25.4% |
| Relay | Mac → Android | 21.9 | 63.8 | 64.4 | 26.5% |

[Measurements](website/benchmarks/loopback.csv) · [Method and reproduction](docs/benchmarks.md)
<!-- loopback:end -->

Use one versioned dataset for both the website and README.

| Where | What readers will get |
| --- | --- |
| GitHub repository | A repeatable benchmark command, test procedure, sanitized CSV or JSON results by build, and a comparison table linked from the README. |
| [bridgey.ai](https://bridgey.ai/) | Charts comparing routes, directions and releases, including time to finish, useful throughput and network traffic. Link each chart to the source measurements and methodology. |

Run repeated transfers of identical synthetic files on the same devices.
Report file size, app and OS versions, connection type, network conditions,
run count, median and range. Measure useful throughput from file bytes and
elapsed time through verified receipt. Report network bytes separately.
Keep loopback tests separate from physical-device results and flag failed
runs. QR starts a connection, so count the route that carries the file.

### v0.10.0 — screen sharing

- [x] Prototype view-only sharing from Android to Mac and from Mac to Android on direct LAN.
- [x] Choose Speed (up to 960 px, 1.8 Mbps) or Quality (up to 1600 px, 5 Mbps) before starting H.265 sharing. The bitrate adapts to frame acknowledgements. A static desktop may send very few frames.
- [ ] Check OS permission denial, rotation and recovery on physical devices.
- [x] Ask for consent each session, show a persistent sharing indicator and provide a local stop button.
- [x] Stop sharing on disconnect. Keep permission to view a screen separate from permission to control it.

### v0.11.0 — touchpad, keyboard and presentations

- [x] Use Android as an opt-in macOS touchpad and keyboard
- [x] Support pointer movement, clicks, scrolling, dragging, and bounded text input
- [x] Add presentation actions for previous/next, start/full screen, escape, and laser pointer
- [x] Gate remote input on its own explicit opt-in even if Accessibility is already granted
- [x] Require a visible active-session indicator and an immediate local stop control
- [x] Rate-limit remote input and keep a private audit log of remote-control sessions
- [x] Grant remote-control capabilities independently for every trusted device
- [ ] Run the [remote input checks](docs/testing-remote-input.md) on physical devices.

Both screen sharing and remote input require a direct LAN connection.
To use the touchpad, enable remote control on both devices and allow
the individual phone on the Mac. In Bridgey on Mac, check **Remote
control → Pointer and keyboard**. Build 67 checks whether macOS allows
Bridgey to send input before accepting a session.

Review Bridgey under **Privacy & Security → System & App Protection
Override** on macOS 27 or **Accessibility** on earlier versions.
On macOS 27.3, a grant limited to selected apps can work for a media
player while macOS still blocks system-wide pointer and keyboard events.
Only allow control of the entire Mac if you trust Bridgey and need this
feature. [Review the scope of this permission](https://support.apple.com/en-us/149699).
You can keep selected-app access and use screen sharing independently.

If input still appears unavailable after a grant, quit and reopen Bridgey on the Mac.
On the Mac, Stop or Control-Option-Escape revokes that phone's grant.
Screen sharing alone grants no control in either direction.

### Settings in build 60

Choose a language or follow the system under Settings on either device.
Open Paired devices for individual grants and Relay setup. App notifications
on Android lists launcher apps and known notification sources. Search by
name or package and turn off forwarding for an app before its first alert.

On the Mac, App notifications lists sources of forwarded alerts seen
during this run and remembers muted apps across restarts. A local switch
hides future alerts and keeps them out of notification history on this Mac.
To prevent forwarding altogether, turn the app off on Android. Live call
controls have their own permission. No installed-app inventory is exported.

### Later — file management and multiple devices

- [ ] Send multiple files and folders with a visible queue and deterministic conflict handling
- [ ] Resume verified transfers after network interruption or application restart
- [ ] Browse only Android folders explicitly granted through the system Storage Access Framework
- [ ] Upload to and download from granted folders without broad storage permissions
- [ ] Improve Finder, Quick Look, Downloads, and transfer-history integration
- [ ] Support multiple simultaneous trusted-device sessions with per-device settings

### Further experiments — automation and communication

- [ ] Add locally configured actions for lock, sleep, screensaver, volume, and launching an app
- [ ] Permit custom automation only through a local allowlist; never expose a remote shell
- [ ] Add Android Device Controls/widgets and browser integrations for link handoff
- [ ] Add a privacy-preserving connection health and diagnostics view
- [ ] Evaluate full SMS conversations, new-message sending, and optional contact names as a
      separately consented plugin and distribution flavor
- [ ] Keep notification-based message replies as the permission-light fallback

Screen sharing must display a persistent local indicator and require explicit
confirmation for each session. Full SMS access depends on distribution-policy
approval, a privacy policy, prominent disclosure, retention controls, and a
separate permission review. Neither experimental capability blocks v1.0.

### v1.0.0 — stable local companion

- [ ] Freeze and document the Bridgey Protocol v1 compatibility contract
- [ ] Preserve trust, settings, and local history through supported upgrades and migrations
- [ ] Recover reliably after sleep, Wi-Fi changes, process restarts, and interrupted transfers
- [ ] Run long-lived, malformed-input, fuzz, and cross-platform integration tests
- [ ] Publish a tested Android/OEM and macOS compatibility matrix
- [ ] Complete security, privacy, accessibility and localization reviews in all seven languages
- [ ] Explain every optional permission in onboarding and provide local-data reset controls
- [ ] Publish checksums, SBOM/provenance, diagnostics guidance, and user/developer documentation
- [ ] Provide a clear update path and repeatable Android and macOS release packaging

Developer ID signing and notarization remain desirable when an Apple Developer
membership is available, but do not prevent a documented open-source v1.0.

### Beyond KDE Connect

Bridgey should keep its local-first scope while developing capabilities that
are more explicit and auditable than a simple feature-for-feature clone:

- [ ] One-time remote permissions, including grants limited to a single session or time window
- [ ] A private per-device audit log for remote input, automation, files, and sensitive actions
- [ ] Resumable content-addressed transfers with end-to-end integrity verification
- [ ] Image and file clipboard handoff with explicit user interaction on Android
- [ ] Temporary guest pairing without a permanent trust record
- [ ] Home, Work, and Public Network profiles with conservative defaults on unfamiliar networks
- [ ] A documented plugin SDK so future clients can extend the public protocol safely

### After v1.0 / exploratory

- [ ] Linux client using the public Bridgey protocol
- [ ] Windows and iOS clients where platform restrictions permit useful background behavior
- [ ] Optional accounts for recovery without making accounts mandatory
- [ ] Full Android screen control only after a separate accessibility and abuse review
- [ ] Contacts and call-history synchronization only as separately consented plugins
- [ ] Developer ID signing, notarization, and a polished macOS updater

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

Requirements: Android Studio with JDK 17 and Android SDK 36. Open `android/`,
let Android Studio use its bundled JDK, then run the `app` configuration on an
Android 8.0+ device. From the command line, use the versioned Gradle Wrapper:

```bash
cd android
./gradlew :app:lintDebug :app:testDebugUnitTest :app:assembleDebug
```

Release APKs are signed by GitHub Actions using repository secrets. Never
commit an Android keystore.

### macOS

Requirements: macOS 13+, Swift 5.10+, and Xcode for producing a signed app.
The discovery/menu-bar target can also be compiled and tested as a Swift
package:

```bash
cd macos
./build-app.sh
open .build/debug/Bridgey.app
```

The `.app` bundle is required for Notification Center integration. The raw
SwiftPM executable remains useful for core diagnostics, but macOS does not
register it as a notification-capable application.

Create local release archives with:

```bash
cd macos
./package-release.sh
```

The current pipeline uses an ad-hoc macOS signature. Users may need to approve
the app in Privacy & Security until Developer ID signing and notarization are
configured.

## Automated releases

Pull requests and pushes to `main` and the release branches from 0.6 through 0.11 build both clients. Tags matching `v*`
attach a signed Android APK, a macOS DMG/ZIP, and SHA-256 checksums to a GitHub
Release.

Configure these GitHub Actions secrets before creating the first tag:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_STORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Back up the original Android keystore and passwords permanently. Every future
update must be signed with the same key.

Local-network discovery works best on real devices on the same Wi-Fi network.
The macOS executable may require local-network permission when prompted.

## Permissions and privacy

Bridgey asks for access only when the related feature needs it:

- Camera access is optional and used only when
  you choose to scan a pairing QR code. The scanner runs on the phone.
- Bluetooth access is optional. Only choosing Bluetooth starts advertising
  on Mac or requests Nearby devices access on Android 12 and newer.
- Android notifications let the foreground connection, transfer progress,
  received files, and Find Device controls remain visible.
- Android notification access is optional and is used only to forward a
  notification's application name, title, and text to the paired Mac.
- **Call status and controls** requests `READ_PHONE_STATE` to distinguish
  ringing from active calls and `ANSWER_PHONE_CALLS` to answer, decline or
  hang up. **Direct dialing from Mac** independently requests `CALL_PHONE`.
  Both options start off on a new install. Bridgey does not request contacts
  or call-log access.
- macOS local-network access is required for Bonjour discovery and direct
  encrypted connections to Android devices.
- macOS notifications are optional and are requested only when the user enables
  Android notification display on the Mac.
- File access is scoped to a file selected by the user and the Bridgey receive
  directory (`Downloads/Bridgey`).
- Bridgey requests permission to control Yandex Music only from the local
  Media settings. On macOS 27.3 and later you can
  [limit control to Yandex Music](https://support.apple.com/en-us/149699).
  On earlier releases the permission grants system-wide control.

Bridgey does not request location, contacts, SMS, call-log, camera, microphone,
screen recording, Input Monitoring, or Full Disk Access.
Permission denial disables only the corresponding optional integration.

## Settings

Open **Settings** on Android or the gear menu on macOS to:

- change the name advertised to nearby Bridgey devices;
- enable Clipboard, File transfer, Notification forwarding, Battery status,
  Find Device, and Calls from Mac globally;
- override those features for each trusted device or forget its trust record;
- choose the macOS folder used for received files;
- start the macOS app automatically at login.

To call from macOS, copy a phone number and press **Call** in Bridgey or
`Control-Option-P`. In applications that expose macOS Services, select a phone
number and choose **Services → Call with Bridgey**. By default, tap the
Android notification to review the number in the phone dialer. Enabling
**Direct dialing from Mac** lets the paired Mac start a validated call
immediately. Bridgey always requires confirmation for numbers that Android
identifies as emergency numbers.

Bridgey can also handle `tel:` links from browsers. In macOS Settings, press
**Use Bridgey for phone links** once; this explicit action makes Bridgey the
default phone-link handler. Browsers still show their external-application
confirmation before opening Bridgey and sending the validated number.

To see live calls on Mac, enable **Call status and controls** on Android
and allow calls and notification forwarding for the pair and the calling app.
Turning off call controls removes the floating panel and the menu controls.
Missed call alerts follow ordinary notification filters. Live calls do not
enter Bridgey’s notification history. The panel works across Spaces without
taking focus. Hiding it leaves the controls in the menu bar.

Connected devices exchange their effective feature state over the encrypted
session. A feature is available only when both devices enable it, so controls
and battery status update immediately on the other device. A file transfer
already accepted is allowed to finish, while disabling Find Device stops a
currently playing alert. Android received files remain in `Download/Bridgey`;
this uses scoped `MediaStore` access and avoids requesting broad storage
permission.

Recent file transfers remain visible until cleared. An outgoing transfer that
fails or is interrupted can be retried after the devices reconnect; retrying
creates a new transfer and starts from byte zero so that integrity verification
remains simple and deterministic. Each client keeps at most 20 completed or
interrupted entries in memory.

Settings can export a structured diagnostics JSON file. It contains bounded
event metadata, application/platform versions, feature states, connection
state, and transfer counts. It never includes clipboard text, notification
content, file names, network addresses, or device/session/transfer identifiers.

## Development principles

- Core routes envelopes and lifecycle events; it does not understand plugin
  payloads.
- Every plugin declares capabilities and owns its message types.
- Logs may include state transitions, message IDs, and peer IDs, but never
  secrets or clipboard/notification contents.
- No data learned through Bonjour/mDNS is trusted before authenticated pairing.
- Protocol changes are documented in `docs/protocol.md` before implementation.

Suggested debug log categories are `DISCOVERY`, `PAIRING`, `TRANSPORT`, and
`PLUGIN`. See [the architecture](docs/architecture.md), [wire protocol](docs/protocol.md),
the [security model](SECURITY.md), and [security testing](docs/security-testing.md).

## Contributing

Keep changes narrowly scoped and independently testable. New plugin proposals
should define capabilities, message schemas, permissions, privacy impact, and
failure behavior. By contributing, you agree that your contribution is
licensed under the MIT License.

## Credits

Bridgey is designed and developed by Semyon Mikhailov with the assistance of
[OpenAI Codex](https://openai.com/codex/). Product decisions, testing, and
release responsibility remain with the project maintainer.
