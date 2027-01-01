# Bridgey roadmap

[Stable release](https://github.com/singeol/bridgey/releases/latest) ·
[How to test](https://bridgey.ai/testing/) · [Contributing](../CONTRIBUTING.md)

## 0.7 · Connect without typing an IP address

[Bridgey 0.7.0](https://github.com/singeol/bridgey/releases/tag/v0.7.0) is available for Android and Mac.
Update both devices. These checks guide follow-up work across different phones and networks.

| Situation | What to try | Regression checks |
| --- | --- | --- |
| Same Wi-Fi | Pick a nearby device, compare the code, confirm on the other device | First pairing, cancellation, sleep and reconnect |
| Discovery fails | Scan the Mac's QR code with the system camera or Bridgey | Portrait mode, expired codes and hotspots. The devices still need a working local route. |
| No shared network | Choose Bluetooth on Mac, then in Bridgey on Android 12+ | Transfer reliability, controls and return to Wi-Fi |
| Different networks | Approve a self-hosted relay for an existing pair | Mobile data, server outages and return to the same trusted Mac over LAN |

With **0.7.0 on both devices**, Bluetooth supports file transfers, links,
media controls, Find Device, notifications, replies and calls. Relay starts
with Ping, battery status and clipboard. To use the other features through
a relay, approve that server for that pair on Android. Each device's feature
switches still apply. Earlier previews may offer fewer features.

- [Connection guide](https://github.com/singeol/bridgey/blob/v0.7.0/docs/connectivity.md)
- [Device test plan](https://github.com/singeol/bridgey/blob/v0.7.0/docs/testing-0.7.md)
- [Run a relay on your own server (in Russian)](https://github.com/singeol/bridgey/blob/v0.7.0/relay/README.md)

## Distribution and community

- [ ] Verify updates between GitHub and Google Play on a physical phone.
- [ ] Collect [closed test requests](https://bridgey.ai/testing/), run the test and document fixes.
- [ ] Sign and notarize the direct Mac download. Evaluate Mac App Store sandbox requirements separately.
- [ ] Record short demos with sample data, invite feedback from Android and Mac users and publish release notes with known limitations.

## Planned releases

The order below reflects our priorities. Version numbers may change as we test.

### v0.8.0 — post-quantum protection for device connections

Bridgey currently uses ephemeral P-256 key agreement and AES-GCM for feature
data. The first upgrade will protect how the phone and Mac establish a
session key over LAN, Bluetooth and Relay. This work is planned for both clients.

- [ ] Evaluate a hybrid key exchange using [ML-KEM (NIST FIPS 203)](https://csrc.nist.gov/pubs/fips/203/final) and classical key agreement through maintained libraries on Android and macOS.
- [ ] Keep first-pairing confirmation and verify saved peer identities on reconnect. Document upgrades from older clients and prevent silent fallback to a weaker mode.
- [ ] Integrate the selected handshake into first pairing and subsequent sessions. Keep authenticated encryption for file chunks and other feature data.
- [ ] Test first pairing on LAN and Bluetooth, then reconnect trusted devices over all three routes. Cover upgrades and mixed versions across Kotlin and Swift. Measure connection time and handshake size.
- [ ] Document what the negotiated mode protects. Track device signatures separately from session key establishment and review the design before release.

### v0.9.0 — faster file transfers and public benchmarks

- [ ] Measure both directions over local Wi-Fi, Bluetooth and a self-hosted relay before tuning the transfer protocol. Repeat the same tests after each change.
- [ ] Reduce bytes sent per file and time spent waiting for acknowledgements. Profile encoding, chunk sizes, buffering and memory use with encryption enabled.
- [ ] Verify each received file against its SHA-256 digest. Test cancellation, partial-file cleanup, reconnects and multi-gigabyte transfers. An interrupted LAN transfer must never resume on mobile data without consent.

Generate the website charts and README comparison from one versioned dataset.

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

- [ ] Prototype view-only sharing from Android to Mac and from Mac to Android.
- [ ] Ask for consent each session, show a persistent sharing indicator and provide a local stop button.
- [ ] Stop sharing on disconnect. Keep permission to view a screen separate from permission to control it.

### v0.11.0 — touchpad, keyboard and presentations

- [ ] Use Android as an opt-in macOS touchpad and keyboard
- [ ] Support pointer movement, clicks, scrolling, dragging, and bounded text input
- [x] Start and end a Keynote slideshow and step backward or forward from Android
- [ ] Add a laser pointer
- [ ] Request macOS Accessibility access only when remote input is explicitly enabled
- [ ] Require a visible active-session indicator and an immediate local stop control
- [ ] Rate-limit remote input and keep a private audit log of remote-control sessions
- [ ] Grant remote-control capabilities independently for every trusted device

In the earlier 0.7.0-alpha.1 Keynote experiment, open a presentation in Keynote. On
the Mac, enable **Keynote remote** in Bridgey Settings, open the Bridgey menu
for the connected phone, then choose **Allow Keynote remote for this connection**.
Approve macOS Automation access when prompted. The phone shows the slideshow
controls and the Mac menu bar displays **Keynote** while the remote is active.
**End slideshow** on Android ends playback. **Stop Keynote remote** on the
Mac revokes this phone's control. Reconnecting requires a new grant.

The Keynote experiment is separate from the 0.7 connectivity builds.

### Later — file management and multiple devices

- [ ] Send multiple files and folders with a visible queue and deterministic conflict handling
- [ ] Resume verified transfers after network interruption or application restart
- [ ] Browse only Android folders explicitly granted through the system Storage Access Framework
- [ ] Upload to and download from granted folders without broad storage permissions
- [ ] Improve Finder, Quick Look, Downloads, and transfer-history integration
- [ ] Support multiple simultaneous trusted-device sessions with per-device settings

### v1.0.0 — stable local companion

- [ ] Freeze and document the Bridgey Protocol v1 compatibility contract
- [ ] Preserve trust, settings, and local history through supported upgrades and migrations
- [ ] Recover reliably after sleep, Wi-Fi changes, process restarts, and interrupted transfers
- [ ] Run long-lived, malformed-input, fuzz, and cross-platform integration tests
- [ ] Publish a tested Android/OEM and macOS compatibility matrix
- [ ] Complete security, privacy, accessibility, and English/Russian localization reviews
- [ ] Explain every optional permission in onboarding and provide local-data reset controls
- [ ] Publish checksums, SBOM/provenance, diagnostics guidance, and user/developer documentation
- [ ] Provide a clear update path and repeatable Android and macOS release packaging

Developer ID signing and notarization remain desirable when an Apple Developer
membership is available, but do not prevent a documented open-source v1.0.

## Experiments

### USB tethering — experimental

The goal is to share an Android phone's internet connection with a Mac over a
USB cable. With **USB tethering** enabled on the phone, the planned macOS
driver will present it as an Ethernet adapter.

- [x] Verify two-way Ethernet over USB with an Android phone in RNDIS tethering mode.
  The macOS prototype received a DHCP offer from a Samsung phone on 2026-12-06.
- [ ] Expose the USB connection as a macOS network interface, let macOS obtain
  a lease and DNS settings, and verify internet access through that interface.
- [ ] Test unplugging the phone, turning tethering off and on, and coexistence
  with Wi-Fi and VPNs before selecting a release.

The prototype runs separately from the app. A release version and date are
open. See the [USB test and driver plan](usb-tethering.md).

### Automation and communication

- [ ] Add locally configured actions for lock, sleep, screensaver, volume, and launching an app
- [ ] Permit custom automation only through a local allowlist. Never expose a remote shell
- [ ] Add Android Device Controls/widgets and browser integrations for link handoff
- [ ] Add a privacy-preserving connection health and diagnostics view
- [ ] Evaluate full SMS conversations, new-message sending, and optional contact names as a
      separately consented plugin and distribution flavor
- [ ] Keep notification-based message replies as the permission-light fallback

Screen sharing must display a persistent local indicator and require explicit
confirmation for each session. Full SMS access depends on distribution-policy
approval, a privacy policy, prominent disclosure, retention controls, and a
separate permission review. Neither experimental capability blocks v1.0.

### Longer-term ideas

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

## Earlier milestones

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

In 0.6.0, enable **Media controls** and choose one player on the Mac
under **Settings → Media**. Music and Spotify support seeking, player
volume and playback controls in Bridgey and the Android media panel.
Only Music provides artwork. Yandex Music has three experimental buttons
and may ignore presses when its window is covered.

See [tested devices and remaining checks](https://github.com/singeol/bridgey/blob/v0.6.0/docs/testing-0.6.md).
Call and notification behavior can vary across Android devices.
