# Bridgey

[![Bridgey connects Android and Mac over Wi-Fi](website/assets/bridgey-preview.png)](https://bridgey.ai/)

**Share a window, send files and use your Android phone as a Mac trackpad and keyboard.**
Bridgey runs on your phone and in the Mac menu bar. No account, telemetry or cloud service required.

[Try the interactive demo](https://bridgey.ai/#try) · [Setup guide](https://bridgey.ai/docs/) · [Privacy](https://bridgey.ai/privacy/) · [Join the Google Play test list](https://bridgey.ai/testing/)

## Help test Bridgey 0.11 on Google Play

Have an Android 8+ phone and an Apple silicon Mac running macOS 13 or later?
[Request a test invitation](https://bridgey.ai/testing/) from the email address
you use in Google Play. Keep your address and pairing codes out of public issues.

We’re looking for at least 12 volunteers. When the test opens, follow the invitation to join in Google Play and stay
enrolled for at least 14 consecutive days. Try sending a file over Wi-Fi,
pairing by QR code and reconnecting after sleep. Tell us where you got stuck.
Use the [matching Mac build](https://bridgey.ai/testing/mac/) if your invitation specifies a test version.

## Install Bridgey 0.11.0

| Device | Stable download | Requires |
| --- | --- | --- |
| Android phone | [Android APK](https://github.com/singeol/bridgey/releases/download/v0.11.0/Bridgey-Android.apk) | Android 8 or later |
| Mac | [macOS DMG](https://github.com/singeol/bridgey/releases/download/v0.11.0/Bridgey-macOS.dmg) | Apple silicon, macOS 13 or later |

**Update both devices to 0.11.0.** Install over your current apps to keep your saved pairs. The APK is signed. The Mac app has an ad hoc signature and has not been notarized by Apple.
[Release notes and SHA-256 checksums](https://github.com/singeol/bridgey/releases/tag/v0.11.0)

<details>
<summary>Install the Mac app with Homebrew</summary>

```sh
brew tap singeol/bridgey https://github.com/singeol/bridgey.git
brew install --cask singeol/bridgey/bridgey
```

If Homebrew asks you to trust the cask, run
`brew trust --cask singeol/bridgey/bridgey` and repeat the install command.

</details>

1. Open Bridgey on both devices on the same Wi-Fi network. On your Mac, click the menu bar icon.
2. Select a nearby device. Compare the six digits, then confirm on the other device.
3. Copy text on Android, choose **Send clipboard**, then press **⌘V** on the Mac.

If discovery fails, scan the Mac’s QR code and confirm a new pair on both screens.
For nearby devices without Wi-Fi, select **Bluetooth** on Mac, then on Android 12+.
Across networks, you can [host a relay](https://github.com/singeol/bridgey/blob/v0.11.0/relay/README.md)
for a trusted pair. Relay starts with Ping, battery and clipboard. Approve
additional features on your phone before sending files or notifications.
Mobile data charges may apply.
[Download the relay package](https://github.com/singeol/bridgey/releases/download/v0.11.0/bridgey-relay.tar.gz) · [SHA-256](https://github.com/singeol/bridgey/releases/download/v0.11.0/SHA256SUMS-Relay.txt)

[Can't find your device?](https://bridgey.ai/docs/#troubleshooting)

## Share a screen or control a device

Use the same local network for both features. [Follow the walkthrough](https://bridgey.ai/docs/#sharing).

- **Mac → Android** — share a window or an entire display. Change the source and drag the controls between monitors. The phone can rotate during playback. Locking it pauses the stream.
- **Android → Mac** — start the share on the phone and confirm Android’s prompt. The Mac viewer opens automatically. Choose Speed or Quality. Compatible hardware supports adaptive H.265 up to 30 FPS without audio.
- **Control your Mac** — grant a trusted phone access to the pointer, keyboard and slide controls. Stop on Mac or press Control-Option-Escape to revoke access.
- **Control your phone** — on Android 14+, you can approve taps and swipes from the Mac for one full-screen session. This uses Android Accessibility. Lock the phone or stop the share to end control.

Viewing alone gives no control. Review [permissions](docs/settings.md) before granting access.

## What you can do

| [Send a file](https://bridgey.ai/docs/#files) | [Open a link](https://bridgey.ai/docs/#links) | [Control music](https://bridgey.ai/docs/#media) |
| :---: | :---: | :---: |
| <img src="website/assets/screens/02-files-dark.png" width="216" alt="Transfer progress on Android"> | <img src="website/assets/screens/03-links-dark.png" width="216" alt="Sending a web link to Mac"> | <img src="website/assets/screens/06-spotify-dark.png" width="216" alt="Android controls for Spotify on Mac"> |

Screenshots use sample data. [See the full gallery in light and dark mode](https://bridgey.ai/#screens).

- **Messages and calls** — reply to supported notifications on Mac. Choose whether to allow call controls. Audio stays on the phone or headset.
- **Music** — pick Music or Spotify on the Mac, then change tracks, seek and adjust player volume from Android. Yandex Music has three experimental buttons and may miss commands when covered.
- **Everyday tools** — check battery levels, ping a paired device or ring a misplaced phone. [Choose what each device can access](docs/settings.md).

## What changed in 0.11.0

New sessions combine P-256 and ML-KEM-768 for key establishment.
Device signatures remain P-256. For a saved pair with 0.7, you may
approve an older encrypted LAN session without post-quantum protection
each time for up to 30 days after first launch of the updated client.
The first successful hybrid connection closes that option for the pair.
The protocol has not received an independent security audit.
[Security model](https://github.com/singeol/bridgey/blob/v0.11.0/SECURITY.md)

### File transfers

[Explore the charts](https://bridgey.ai/benchmarks/). The new binary format
reduced sender bytes by 24.9–26.5% in this test. Each direction has its own
timing boundaries. Compare builds within a row.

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

## Roadmap

The next checks cover real networks, large files, slide controls across
presentation apps and update paths through Google Play.
For the source matching the downloads, check out [v0.11.0](https://github.com/singeol/bridgey/tree/v0.11.0).

[Roadmap and experiments](docs/roadmap.md) · [Documentation index](docs/README.md) · [Build from source](CONTRIBUTING.md)

## Help improve Bridgey

[Report a bug](https://github.com/singeol/bridgey/issues/new) with both app versions and the steps to reproduce it. Please [report security issues privately](SECURITY.md).

If Bridgey helps you, star this repository so you can find it again.

## Credits

Bridgey is designed and developed by Semyon Mikhailov with the assistance of
[OpenAI Codex](https://openai.com/codex/). Product decisions, testing, and
release responsibility remain with the project maintainer.

[![Build](https://github.com/singeol/bridgey/actions/workflows/ci.yml/badge.svg)](https://github.com/singeol/bridgey/actions/workflows/ci.yml)
[![Security](https://github.com/singeol/bridgey/actions/workflows/security.yml/badge.svg)](https://github.com/singeol/bridgey/actions/workflows/security.yml)
[![Latest release](https://img.shields.io/github/v/release/singeol/bridgey)](https://github.com/singeol/bridgey/releases/latest)
[![License: MIT](https://img.shields.io/github/license/singeol/bridgey)](LICENSE)
