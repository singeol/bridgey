# Bridgey 0.6.0-rc.5 — Android media controls

Use Android build 30 with Mac build 29. This candidate is available for
device testing through GitHub Actions. The current stable download remains 0.5.0.

## Android build 30

Previous, Play/Pause and Next now use icons in the Android app. The
center button changes with the playback state. TalkBack labels are
available in English and Russian. Mac build 29 needs no update.

## Changes since rc.4

- Control Mac playback from Android Quick Settings and the notification
  shade. Track information may also appear on the lock screen.
- Playback progress advances between Mac updates, pauses with the player
  and follows track changes. Dragging holds the slider until release.
- Yandex Music volume uses the player's own 5% shortcuts. Seeking checks
  the reported position and can use two-second shortcuts when the player
  ignores direct changes. Leave the player window open and exit text fields.
  Some views and very long jumps may still be unavailable. A rejected
  command is reported on the phone.

## Set up Yandex Music

Choose **Yandex Music** in Mac Settings → Media to control the desktop
player from Android. Open its window and choose a track first. Enable
**Media controls** and click **Open System Settings…**. Mac build 28.1
opens settings even when macOS registers a request silently. In Privacy &
Security choose System & App Protection Override (macOS 27) or Accessibility
(earlier versions). Click **+** and select Bridgey. On macOS 27.3 or later
use **Choose Apps** and select only Yandex Music. Return to Bridgey to
refresh the player. Update both devices for all controls.

Try play/pause, previous, next and automatic pause for calls. Track details
and sliders depend on the accessible controls in the current view. This
experimental integration uses the desktop UI and can break after a player
update. Music and Spotify continue to use Automation.

## Call and notification fixes from rc.3

- The Mac keeps the first call visible after a waiting call ends. Updated
  notifications no longer repeat the alert sound.
- VoIP apps keep their own call controls. Android checks the phone state
  before answering, declining or hanging up a cellular call.
- Notification updates invalidate old action buttons. The Mac keeps Hang Up
  visible when the dialer offers more actions than fit on the call card.
- The Android listener reconciles removals after rebinding, cancels pending
  call updates on disconnect and sends active calls again after a reconnect.

## Try the 0.6 features

Enable Media controls on the Mac, select Music, Spotify or Yandex Music and open the
player. Test playback, seek, volume and optional pause during phone calls.
Try sending links in both directions, Ping, Mac battery status on Android,
the Bridgey clipboard tile and configurable Mac shortcuts.

## Before upgrading

Quit Bridgey on the Mac. Install the signed APK over the existing stable app
and replace the Mac app using the DMG or ZIP. The Mac build is ad-hoc signed
and not notarized. The 0.7 alpha includes Keynote controls that are absent
from 0.6. Android build 30 is newer than that alpha for Android installation purposes.

Follow the [device checklist](docs/testing-0.6.md). Test call waiting, a VoIP
call and reconnecting during a call. OEM-specific behavior and the Galaxy S23
installation report in [#54](https://github.com/singeol/bridgey/issues/54)
remain open. Keep Play Protect enabled.

Built with the assistance of [OpenAI Codex](https://openai.com/codex/).
