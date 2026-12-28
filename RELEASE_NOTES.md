# Bridgey 0.6.0 — Media controls and quick actions

You can now control music on your Mac from Android, send web links in
either direction and check your Mac’s battery without leaving your phone.

## Control playback from Android

Enable **Media controls** on both devices. In Bridgey on your Mac, open
**Settings → Media**, select a player and open its desktop app. Bridgey
keeps your selection if you open another player. Audio stays on the Mac.

- **Music and Spotify** support play, pause, previous, next, seeking and
  player volume. Allow Automation on the Mac when prompted. The Android
  app and system media panel show playback progress, the track and artist.
  Music can also provide artwork. Bridgey does not download Spotify artwork.
- **Yandex Music** is experimental. In the Mac app use **Open System Settings**
  to grant Bridgey access to Yandex Music. Android shows Previous,
  Play/Pause and Next in the app and a compact notification.
  Keep the player window visible. The Mac can
  accept a press even when the background player ignores it. Bridgey
  leaves window focus unchanged.
- **Pause on calls** is optional for Music and Spotify. It requires call
  status and notification forwarding from the phone.

## Quick actions

- Send a web link to your paired device and choose when to open it.
- Ping the other device or check your Mac’s battery on Android.
- Add the **Bridgey clipboard** tile in Android Quick Settings to send
  copied text to your Mac. Customize clipboard, call, link and Ping
  shortcuts on the Mac.

## Calls and notifications

- The Mac keeps the active call visible when a waiting call ends.
  Android checks call state before acting on call controls.
- Reconnecting restores active call notifications. Changes to an existing
  notification no longer repeat the alert sound. Old action buttons expire
  when their notification changes.

Thanks to the contributors who tested calls and improved notification handling
in [#19](https://github.com/singeol/bridgey/issues/19),
[#20](https://github.com/singeol/bridgey/pull/20),
[#21](https://github.com/singeol/bridgey/pull/21) and
[#22](https://github.com/singeol/bridgey/pull/22).

## Install or update

Install **Bridgey-Android.apk** over your current Android app. Quit Bridgey
on your Mac and replace it using **Bridgey-macOS.dmg** or **Bridgey-macOS.zip**.
Update both devices for the new controls. The APK uses the previous release
signing key. The Mac app is ad hoc signed and has no Apple notarization.

If you installed the 0.7 alpha, build 35 can replace it on Android.
The experimental Keynote controls from that alpha are absent from 0.6.0.

Call and notification behavior can vary by device. The
[Galaxy S23 installation report](https://github.com/singeol/bridgey/issues/54)
needs separate verification. Keep Play Protect enabled.

Built with the assistance of [OpenAI Codex](https://openai.com/codex/).
