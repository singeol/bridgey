# Bridgey 0.6.0 device acceptance

The release uses **Android 0.6.0 (35)** and **macOS 0.6.0 (35)**. The 0.7
alpha has a lower Android build number (26). Upgrading from that alpha
removes its experimental Keynote controls.

## Android 0.6.1-rc.1 panel regression checks

Pair Android build 36 with the 0.6.0 Mac app. The published 0.6.0 tag
and the Mac player integration are unchanged.

- Start playback, pause, and resume with the Android panel. Hide the
  panel from the app. A new track or volume update must not restore it.
  Show it again from the app. Neither action should change Mac audio.
- Dismiss a paused panel or the Yandex Music notification. Verify the app
  still controls the player. A stale action must not hide another player.
- Quit the selected player completely on the Mac, disable media or disconnect.
  After the phone learns of the change, there should be no active Bridgey
  session or media notification (42460). Keep the connection service
  notification (42458) separate. Check the Samsung lock screen and shade.
- Simulate missing media updates with the transport still connected. The
  panel expires after 30 seconds. A new valid sample restores the controls.
  Repeated identical samples must renew the timeout.

## Candidate downloads

On the `release/0.6` branch, get `Bridgey-Android-release-candidate` from
**Verify Android Release** and `Bridgey-macOS-release-candidate` from **Build**.
Extract the artifacts and run `shasum -a 256 -c SHA256SUMS-Android.txt` and
`shasum -a 256 -c SHA256SUMS-macOS.txt` in their respective folders.
Use the signed APK and the Mac app from either the DMG or ZIP. The Mac
candidate uses an ad-hoc signature. If installation is blocked, record the OS
version and warning. Leave device protection enabled.

## Install and setup

1. Install the signed APK over 0.5.0 and replace the Mac app, quitting its old
   process first. Trust and settings should survive; do not delete app data.
2. Keep both devices on the same LAN. Confirm automatic secure reconnect.
3. On Mac, Settings → Features: enable **Media controls**, then Media: choose
   **Music** or **Spotify** and accept Automation for that app. For **Yandex
   Music**, open the desktop player with a track selected, choose it in
   Bridgey and click **Open System Settings…**. In Privacy & Security go to
   **System & App Protection Override** (macOS 27) or **Accessibility**
   (earlier versions). Click **+** and select Bridgey if needed. On macOS
   27.3 or later use **Choose Apps** to allow only Yandex Music. Return to
   Bridgey and verify the status, then click **Refresh player**. Media is
   off by default. Record the player version and interface language.
4. On Android, expand Quick Settings, edit tiles, and add **Bridgey clipboard**.
5. On Mac, Settings → Keyboard shortcuts: keep the default Control+Option+C
   (clipboard) and Control+Option+P (call), or choose different letter keys.
   Assign Link/Ping if wanted. The optional Shift modifier applies to all four.

## New features

| Check | Expected result |
| --- | --- |
| Start a track in Music; repeat in Spotify | Android shows player, title, artist, playback state, position and volume; periodic updates arrive within about 10 seconds |
| Play/pause, next/previous, seek, player volume | Only the selected Mac player changes; a command is acknowledged, rejected, or times out within 8 seconds, never stuck on Sending |
| Drag seek and volume twice in quick succession in Music and Spotify | The card and media session follow the last gesture without jumping back to the old value. Playback continues while waiting. A rejection restores the Mac reading. If accepted but unconfirmed, check the reading again after two seconds |
| Yandex Music on My Vibe and in a playlist | Previous, Play/Pause and Next control only the player. The center icon stays combined. No track, artist, playback state, artwork, progress, seek or volume is shown |
| Yandex Music in the notification shade | A compact notification has the same available icons, with TalkBack labels. There is no Bridgey media session or remote volume. Check both notification sizes and themes |
| Press once with Yandex Music behind another window | The Mac keeps focus on the other window. The phone reports that macOS accepted the press, without claiming playback changed. No retry. Check the app and notification, then bring the player forward manually and try again |
| Switch players while a command is pending | A late reply cannot appear under a different player. Link and media feedback remain separate |
| Android build 35 paired with an older Mac running Yandex Music | Ignore stale track data, artwork, slider controls and Play/Pause state. Update the Mac before testing calls |
| Open the Android player with Music or Spotify in light and dark themes | Previous and next flank a larger play or pause icon. The center icon follows playback. TalkBack announces each action in English and Russian |
| Expand Android Quick Settings with Music or Spotify playing | A single Mac media card shows transport controls. Pause, play, previous, next and seek operate the selected player with Bridgey in the background |
| Play for 30 seconds in Music and Spotify, pause and resume | Both Android time displays advance between Mac updates, stop when paused and resynchronize after a seek or a track change |
| Disconnect, disable media or quit the player | Media session and controls disappear. Stale buttons cannot control another session |
| Enable pause on calls with Music, then choose Yandex Music | Pause on calls is hidden and calls do not touch the player. Switching back to Music restores the preference |
| macOS 27.3 with no existing permission | Clicking the local button opens System Settings even if no alert appears. Check the + menu for Bridgey |
| macOS 27.3 with access to another app only | Yandex Music remains unavailable until explicitly permitted. Returning to Bridgey refreshes the status |
| Deny Accessibility or close the player window | No automatic launch or permission prompt, no action in another app, Android disables controls and displays guidance |
| Open Music and Spotify, switch the selected player manually on Mac | Only the selected player receives commands. Try Play or Pause while also changing playback locally. Repeated commands must not reverse the requested state |
| Switch between Yandex Music and Spotify | The notification and media card replace each other. No previous metadata or actions carry over. Spotify retains full controls without Accessibility |
| Music artwork | Check both the app and Android media panel. A small cover appears if Music exposes artwork; absent artwork does not break controls. Spotify covers/browser-wide media are not implemented |
| Quit player / deny Automation | Useful instructions appear; no false success and no automatic player launch |
| Enable Pause media during phone calls | Incoming ringing or an active call pauses the selected player, including when a metadata refresh is in progress |
| End call | Call panel clears; media remains paused until explicitly resumed |
| Copy an HTTP(S) URL and use Link on Mac | Android offers Open link / Dismiss; receiving never auto-opens the browser |
| Copy URL on Android, Send copied link to Mac | Mac panel offers Open in browser / Dismiss |
| Android Share with a URL | Send as link offers confirmed browser handoff; ordinary Send still shares clipboard text |
| Send another URL before dismissing the first | It is explicitly declined, not silently substituted |
| Ping both ways | A short presence alert and acknowledgement, independent of Find Device |
| MacBook on battery / connect charger | Android shows Mac percentage/charging. Desktop Macs without a battery show no invented percentage |
| Quick Settings tile | Clipboard is sent through the short foreground capture activity required by Android privacy rules; an unavailable connection opens Bridgey instead |
| Change shortcuts / assign duplicate / restart | Only the assigned action runs; duplicates/conflicts are reported; selections persist |

## Policy, lifecycle and regression

- Disable Links, Media, Clipboard, Ping or Battery on either device. Related
  controls/data must disappear or disable on the other device. No request
  should keep a permanent Sending status. Re-enable and repeat.
- Disable media while a command is pending; disconnect while sending a link.
  Stale replies must not revive old state after reconnect.
- Restart each application, toggle Wi-Fi, lock/unlock Android, background the
  app, and use Turn off Bridgey. Check reconnect and tile state.
- With file-transfer history present, open the Mac menu while connected, then
  disconnect/reconnect the phone several times and reopen the menu between
  transitions. The panel must shrink/grow with its contents, stay directly
  below the menu-bar icon, and never retain a tall empty area above the card.
- Test clipboard and a file in both directions, simultaneous transfers and
  cancellation on both ends. Share several photos: one Android Recents task.
- Test one notification action/reply, dismissal sync and application filtering.
- Test incoming call from the home screen, from another app's heads-up popup,
  and after opening that popup full-screen. Then test outgoing calls, Answer,
  Decline and Hang Up. Confirm no phantom Incoming/Call in progress afterward.
- Test an incoming and ongoing VoIP call (WhatsApp or Signal) with call
  integration on. The Mac card must appear while the phone is otherwise idle,
  and its buttons must act on the VoIP call, never on a cellular call.
- Test call waiting: with a call in progress, receive a second cellular call.
  Answer and Decline from the Mac must act on the waiting call, and pressing
  a stale Answer or Decline after ringing stops must leave the active call
  alone. An old Hang Up must leave a new incoming call untouched.
- During a call, revoke Bridgey's notification access, end or change the
  call, then grant access again. Notifications removed meanwhile must
  disappear from the Mac and the call card must match the phone.
- During a call, turn Android Wi-Fi off and on again. After Bridgey
  reconnects, the Mac call card must return with the current call state.

Pause-on-call depends on forwarded call state: notification forwarding and the
optional Android Phone permissions must be enabled. It does not carry call
audio to Mac, read SMS history, or replace the dialer.

## Device matrix and release gate

| Environment | Status for this candidate |
| --- | --- |
| Kotlin/JVM protocol, policy, URL and manifest tests; Android lint/build | Automated; inspect the candidate commit's Build workflow |
| Swift protocol, policy, URL, media allowlist/artwork and replay tests | Automated on macOS CI with Xcode |
| Maintainer's phone and Mac | rc.2 reported working on 2026-12-06. Individual checks and OS versions were not recorded. |
| OnePlus 11 (OxygenOS) and MacBook (macOS 27) | [Contributor report in #19](https://github.com/singeol/bridgey/issues/19) for rc.2 with #21 and #22. Calls and notifications worked on that build. |
| Samsung S25+ (Android 17) / MacBook (macOS 27.3) | Builds 32/32 paired. Yandex Music responded with a visible window and could ignore presses in the background. On 33/32, Music volume, cover art, seeking and track changes worked. Spotify controls worked. The slider could briefly jump back after a drag. |
| Samsung S25+ / MacBook, 2026-12-28 | Installed Android 34 (8f0c045) over 33 by Wi-Fi with data preserved. With Mac 32, the maintainer confirmed smooth seeking and volume in Spotify and accepted the pair for release after CI. |
| Samsung S23 | Check APK installation and [Play Protect report #54](https://github.com/singeol/bridgey/issues/54) separately. |
| Pixel/AOSP | Pending physical-device call/notification and Quick Settings checks |
| Other OEM (e.g. Xiaomi/HyperOS) | Pending; do not claim multi-OEM certification |

Build 35 keeps the Android app code from 8f0c045 and the Mac app code
from c6a63dd. The version and build metadata changed. The paired test
covered the players above. The full call-waiting, VoIP, reconnect,
notification and additional OEM matrix was not repeated for build 35.
Those checks remain open. No multi-OEM certification is claimed.

Before publishing, require successful Build and Security checks, no
unresolved high-severity findings, signed artifacts, full two-device
acceptance and a record of any unverified OEM or platform limitations. Do not mark the multi-OEM roadmap item
complete without those results.

If something fails, record client versions, OS versions, player, action and
visible error; export diagnostics as a file. Do not paste private clipboard,
notification, call content, signing keys or passwords into a public issue.
