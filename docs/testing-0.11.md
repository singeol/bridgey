# Validation before 0.11.0

The development branches form one history. Each stage has its own build
number. Use synthetic data, a blank document and a spare paired device
for first-pairing checks. Keep release builds and test logs separate.
Do not post identifiers, raw screenshots, credentials or private content.

| Branch | Build | What to verify |
| --- | --- | --- |
| release/0.8 | 56 | Mandatory hybrid session establishment and saved trust |
| release/0.9 | 57 | Authenticated binary blocks and transfer measurements |
| release/0.10 | 58 | View-only LAN sharing, both directions |
| release/0.11 | 59 | LAN touchpad, keyboard and slide controls |
| release/0.11 | 60 | Settings navigation and app languages |
| release/0.11 | 61 | Adaptive HEVC, JPEG fallback and trusted 0.7 migration |
| release/0.11 | 62 | Display and window selection, invitation prompts and menu bar controls |
| release/0.11 | Mac 63 + Android 62 | Local preview gallery, persistent controls and switching during a session |
| release/0.11 | 64 | Bounded gallery, resizable viewer, phone-initiated viewing and optional gestures |
| release/0.11 | 65 | Mac to Android viewing across rotation, lock and return to the foreground |
| release/0.11 | Mac 66 + Android 65 | Move sharing controls between monitors and switch sources |
| release/0.11 | Mac 67 + Android 65 | Check permission to send pointer and keyboard events before accepting control |
| release/0.11 | 68 | Matched 0.11.0 builds for both platforms |

## Device results recorded on 2027-01-02

Pre-release testing on a Samsung Galaxy S25+ and an Apple silicon Mac confirmed
LAN reconnection, H.265 viewing, pausing while the phone was locked, rotation,
window switching and moving the sharing controls between monitors. With Mac 67
and Android 65, the user confirmed pointer movement between displays, drag,
double-click, secondary click, TextEdit and VS Code terminal text entry and
stopping control on loss of connection. A full quit and relaunch on macOS 27.3
was needed after granting input permission. These observations refer to
development builds. They do not certify every case below on build 68.

## Automated checks

- Build the Swift package, run XCTest with warnings as errors on a Mac
  with Xcode, run Android unit tests and lint and build release variants.
- Run `./ci/test-interop.sh` on macOS. This uses a Kotlin JVM and a
  Swift peer over loopback. The LAN scenario transports a synthetic frame
  and validates a start, pointer motion, Unicode input and stop with no
  capture or OS event injection.
- Run `python3 ci/benchmarks.py --check`, `python3 ci/test_website.py`,
  `python3 ci/test_localizations.py` and `python3 ci/test_package_release.py`.
- Obtain independent review of [the hybrid handshake](protocol.md) and
  [security assumptions](../SECURITY.md) before release.

## Physical devices

Record both build numbers, OS versions, route, direction and result for
each case. Use the list below to track outstanding coverage and repeat regressions.

1. Verify that two stable 55 clients still reconnect. Upgrade just one
   to 62. Confirm there is no automatic v2 connection. On the updated
   client, tap the saved 0.7 peer, cancel once and then allow one session.
   Verify the 0.7 LAN label, ping and a small file. Verify another attempt
   requires approval. Repeat with the other client upgraded first. Reject
   unknown v2 devices. Upgrade the second client and check that the saved
   identity, grants and pair survive. Once connected over v3, verify that
   the 0.7 option cannot return, even after relaunch.
   Test LAN discovery, both QR readers and first pairing on a spare pair.
   Check reconnect and ping in each direction on LAN, Bluetooth and Relay.
2. Repeat [transfer measurements](benchmarks.md) over real networks.
   Include both small and multi-gigabyte files, digest verification,
   cancellation, interruption, cleanup, permission withdrawal and LAN
   recovery. Check that LAN transfers do not resume over mobile data on
   their own. Keep physical measurements separate from the local dataset.
3. On LAN, share each screen in turn. Decline an offer, deny the OS prompt,
   then retry and accept. Confirm silent viewing, local indicators,
   rotation and stopping from either endpoint. Stop through system controls
   and interrupt the network. Confirm capture, preview and indicators end.
   A reconnect must never restart capture. Check Bluetooth and Relay do
   not offer sharing even with extended Relay access.
   Test both H.265 presets with continuous motion for a minute in each
   direction. Check the viewer frame rate, latency, text legibility and
   recovery under congestion. Compare to a static screen. With a 58–60
   viewer verify JPEG. After a codec failure verify that resuming with
   JPEG requires a fresh offer and local capture approval.
   On Mac choose a single test window and cover it with a different
   window. Only the chosen window should appear on the phone. Close the
   chosen window before accepting a new offer and check that capture
   does not start. Test each display with a second monitor attached.
   Confirm the floating controls are absent from the stream. Stop once
   with the floating button and once from the menu after hiding the bar.
   With Mac 63, wait ten seconds and confirm the bar remains. Switch from
   a test window to a different window, then to a display. Verify the last
   frame freezes during selection, thumbnails never reach Android, and
   the next source plays without a second invitation. Try Cancel and Stop
   in the picker. Disconnect with the picker open and verify no restart.
   On Android check the invitation from Settings, then from the background.
   Tapping a notification should prompt before showing frames. Decline,
   cancel from Mac, and let an offer expire. Check the invitation clears
   each time. With notifications disabled check the in-app prompt.
   In build 64, open the gallery with many windows on two monitors.
   Check the tabs, search and footer after thumbnail loading and resize.
   On Android start a view-only share and cancel the system prompt. The
   Mac should stay closed. Approve a fresh share. Verify automatic viewing,
   resize, and no effect from clicks. End it by closing the viewer.
   On Android 14+ approve Control from Mac for one full-display session.
   Open a non-sensitive test app manually. Check tap and swipe positions
   at multiple window sizes and check that black bars ignore input.
   Check Stop, phone lock, rotation, loss of LAN and disabling the service.
   Confirm that the next share defaults to view-only and that older
   peers, Bluetooth and Relay never offer control.
   With both devices on 65, share a Mac window. On Android rotate twice,
   lock for longer than the ten-second ACK deadline and unlock. Check the
   pause symbol on Mac and that the same source returns without an offer.
   Repeat with a display and with Bridgey in the background. Try switching
   sources during a pause. Stop on Mac while locked, then unlock and check
   that nothing restarts. Repeat with LAN loss and with a closed source.
   Check Android 65 with Mac 64 using motion to trigger a fresh keyframe.
   On Mac 66 share a window on a secondary display. Check the controls
   appear on the display containing most of the window. Drag the grip
   to the other display and release near its Dock. Hide and reopen the bar,
   switch sources and check that Stop remains visible at the chosen position.
   End the session and share again to check that the position resets.
4. Follow the [remote input checks](testing-remote-input.md). Revoke access
   mid-drag and reconnect to the same Mac. Confirm no queued text, pointer
   movement or held buttons survive. Check old peers never offer control.
5. Repeat the [0.7 regression checks](testing-0.7.md) on matched builds.
   Verify the update path with release signatures, including permissions
   retained across updates and new functions initially disabled.

## Before external testing

Before a Play submission, review the accessibility service and disclosure,
record the consent flow and complete the
[AccessibilityService declaration](https://support.google.com/googleplay/android-developer/answer/10964491).
Review the privacy policy, Play data safety answers, MediaProjection
foreground service declaration and review instructions against the actual
build. Update the Mac companion download and record known limitations.
Resolve release blockers before a public announcement or closed test.
