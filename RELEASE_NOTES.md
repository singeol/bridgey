# Bridgey 0.6.0-rc.3 — calls and notifications

Use build 27 on both devices. This candidate is available for device testing
through GitHub Actions. The current stable download remains 0.5.0.

## Changes since rc.2

- The Mac keeps the first call visible after a waiting call ends. Updated
  notifications no longer repeat the alert sound.
- VoIP apps keep their own call controls. Android checks the phone state
  before answering, declining or hanging up a cellular call.
- Notification updates invalidate old action buttons. The Mac keeps Hang Up
  visible when the dialer offers more actions than fit on the call card.
- The Android listener reconciles removals after rebinding, cancels pending
  call updates on disconnect and sends active calls again after a reconnect.

## Try the 0.6 features

Enable Media controls on the Mac, select Music or Spotify and open the
player. Test playback, seek, volume and optional pause during phone calls.
Try sending links in both directions, Ping, Mac battery status on Android,
the Bridgey clipboard tile and configurable Mac shortcuts.

## Before upgrading

Quit Bridgey on the Mac. Install the signed APK over the existing stable app
and replace the Mac app using the DMG or ZIP. The Mac build is ad-hoc signed
and not notarized. The 0.7 alpha includes Keynote controls that are absent
from 0.6. Build 27 is newer than that alpha for Android installation purposes.

Follow the [device checklist](docs/testing-0.6.md). Test call waiting, a VoIP
call and reconnecting during a call. OEM-specific behavior and the Galaxy S23
installation report in [#54](https://github.com/singeol/bridgey/issues/54)
remain open. Keep Play Protect enabled.

Built with the assistance of [OpenAI Codex](https://openai.com/codex/).
