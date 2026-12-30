# Bridgey roadmap

[Stable release](https://github.com/singeol/bridgey/releases/latest) ·
[How to test](https://bridgey.ai/testing/) · [Contributing](../CONTRIBUTING.md)

## 0.7 · Connect without typing an IP address

[0.6.0](https://github.com/singeol/bridgey/releases/tag/v0.6.0) connects over a shared local network.
The [connectivity preview](https://github.com/singeol/bridgey/tree/release/0.7)
is separate from the stable downloads. These are the checks we want to finish before release.

| Situation | What to try in the preview | What still needs testing |
| --- | --- | --- |
| Same Wi-Fi | Pick a nearby device, compare the code, confirm on the other device | First pairing, cancellation, sleep and reconnect |
| Discovery fails | Scan the Mac's QR code with the system camera or Bridgey | Portrait mode, expired codes and hotspots. The devices still need a working local route. |
| No shared network | Choose Bluetooth on Mac, then in Bridgey on Android 12+ | Transfer reliability, controls and return to Wi-Fi |
| Different networks | Approve a self-hosted relay for an existing pair | Mobile data, server outages and return to the same trusted Mac over LAN |

In the current preview, **Bluetooth** supports Ping, battery status, clipboard and music.
**Relay** supports Ping, battery status and clipboard. The goal is to support all
enabled features, including files, on both routes. Before sending additional
data through a relay, ask once on Android for that server and pair. Respect
the existing feature switches and let either side revoke access.

- [Connection guide](https://github.com/singeol/bridgey/blob/release/0.7/docs/connectivity.md)
- [Device test plan](https://github.com/singeol/bridgey/blob/release/0.7/docs/testing-0.7.md)
- [Run a relay on your own server (in Russian)](https://github.com/singeol/bridgey/blob/release/0.7/relay/README.md)

## Distribution and community

- [ ] Verify updates between GitHub and Google Play on a physical phone.
- [ ] Collect [closed test requests](https://bridgey.ai/testing/), run the test and document fixes.
- [ ] Sign and notarize the direct Mac download. Evaluate Mac App Store sandbox requirements separately.
- [ ] Record short demos with sample data, invite feedback from Android and Mac users and publish release notes with known limitations.

## Planned releases

These milestones describe priorities. Timing and scope can change as we test.

### v0.8.0 — remote input and presentations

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

### v0.9.0 — screen sharing, files and multiple devices

- [ ] Prototype view-only screen sharing in both directions with per-session consent, a visible indicator and a local stop button.
- [ ] Send multiple files and folders with a visible queue and deterministic conflict handling
- [ ] Resume verified transfers after network interruption or application restart
- [ ] Browse only Android folders explicitly granted through the system Storage Access Framework
- [ ] Upload to and download from granted folders without broad storage permissions
- [ ] Improve Finder, Quick Look, Downloads, and transfer-history integration
- [ ] Support multiple simultaneous trusted-device sessions with per-device settings
- [ ] Stress-test cancellation, reconnection, and multi-gigabyte transfers in both directions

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
