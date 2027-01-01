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
each case. The tests below are pending until verified on hardware.

1. Verify that two stable 55 clients still reconnect. Upgrade just one
   to 59 and confirm a mixed v2/v3 connection fails closed. Upgrade the
   second client and check that the saved identity, grants and pair survive.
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
4. Follow the [remote input checks](testing-remote-input.md). Revoke access
   mid-drag and reconnect to the same Mac. Confirm no queued text, pointer
   movement or held buttons survive. Check old peers never offer control.
5. Repeat the [0.7 regression checks](testing-0.7.md) on matched builds.
   Verify the update path with release signatures, including permissions
   retained across updates and new functions initially disabled.

## Before external testing

Review the privacy policy, Play data safety answers, MediaProjection
foreground service declaration and review instructions against the actual
build. Update the Mac companion download and record known limitations.
Resolve release blockers before a public announcement or closed test.
