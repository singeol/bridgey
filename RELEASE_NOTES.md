# Bridgey 0.6.0-rc.7 — Mac playback controls

Use Android 0.6.0-rc.7.2 (34) with macOS 0.6.0-rc.7 (32). This candidate is available for device
testing through GitHub Actions. The stable download remains 0.5.0.

## Android 0.6.0-rc.7.2

- When you release the playback or volume slider in Music or Spotify, the
  app and Android media session hold the new value while the Mac catches up.
  A rejected or unconfirmed change returns to the latest player reading.
- Playback advances more smoothly between updates from the Mac.

## Android 0.6.0-rc.7.1

- The app and notification report when the Mac accepts a Yandex Music
  button press. Playback may stay unchanged in the background. Bring the
  player to the front if needed. Bridgey leaves your window focus alone.
- Changing players clears old command results. The Mac build is unchanged.

## Changes since rc.6

- Choose a single player on the Mac. Android now sends explicit Play and
  Pause requests for Music and Spotify. Commands for a previously selected
  player are discarded when both devices use build 32 or later.
- Music artwork appears in the Android app and is available to the system
  media panel when the player supplies it. No artwork is downloaded.
- After an Apple event succeeds the Mac samples playback again to catch
  delayed track changes. The three Yandex Music buttons are unchanged.

## Changes in rc.6

- Yandex Music has three controls in Bridgey and in a compact Android
  notification. Previous and Next flank a single Play/Pause button whose
  icon stays the same. The desktop app sometimes reports an earlier track
  and playback state. Bridgey omits these details, progress, seek, volume
  and automatic pause on calls. Update the Mac to stop older shortcuts
  and automatic pause. Android also filters data from older Mac versions.
- Music and Spotify retain their Android media session, track details,
  progress, seek, player volume and optional pause on calls. The Android
  app can show artwork when Music supplies it.

## Set up Yandex Music

Open the desktop player and select a track. In Bridgey on your Mac enable
**Media controls**, choose **Yandex Music** and click **Open System Settings…**.
Under Privacy & Security choose System & App Protection Override on macOS 27
or Accessibility on earlier versions. Add Bridgey if needed. On macOS 27.3
or later use **Choose Apps** and select only Yandex Music. Keep the player
window open. Allow Android notifications to use the three buttons in the shade.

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

Enable Media controls on the Mac and select Music or Spotify. Open the
player. Test playback, seek, volume and optional pause during phone calls.
For Yandex Music test the three buttons in the app and notification.
Try sending links in both directions, Ping, Mac battery status on Android,
the Bridgey clipboard tile and configurable Mac shortcuts.

## Before upgrading

Quit Bridgey on the Mac. Install the signed APK over the existing stable app
and replace the Mac app using the DMG or ZIP. The Mac build is ad-hoc signed
and not notarized. The 0.7 alpha includes Keynote controls that are absent
from 0.6. Android build 34 is newer than that alpha for Android installation purposes.

Follow the [device checklist](docs/testing-0.6.md). Test call waiting, a VoIP
call and reconnecting during a call. OEM-specific behavior and the Galaxy S23
installation report in [#54](https://github.com/singeol/bridgey/issues/54)
remain open. Keep Play Protect enabled.

Built with the assistance of [OpenAI Codex](https://openai.com/codex/).
