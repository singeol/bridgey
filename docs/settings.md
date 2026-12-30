# Permissions and settings

[User guide for 0.6.0](https://bridgey.ai/docs/) · [Privacy](https://bridgey.ai/privacy/)

The permissions below describe the stable 0.6 release. Preview builds may
request additional access, such as the camera for QR pairing.

## Permissions and privacy

- Android notifications let the foreground connection, transfer progress,
  received files, and Find Device controls remain visible.
- Android notification access is optional and is used to forward a
  notification's application name, title, text and supported actions to the paired Mac.
- Android Phone access is optional and requested only when the user enables
  call status and controls. `CALL_PHONE` starts validated calls,
  `READ_PHONE_STATE` distinguishes ringing from active calls, and
  `ANSWER_PHONE_CALLS` enables Answer, Decline, and Hang Up. Bridgey does not
  request contacts or call-log access. Without this opt-in, a request from Mac
  opens the system dialer through an Android notification for confirmation.
- In 0.6.0, optional Mac playback control uses Automation for Music and
  Spotify. The experimental Yandex Music controls require Accessibility.
  On macOS 27.3 and later, you can limit that permission to Yandex Music.
- macOS local-network access is required for Bonjour discovery and direct
  encrypted connections to Android devices.
- macOS notifications are optional and are requested only when the user enables
  Android notification display on the Mac.
- File access is scoped to the files selected by the user and the Bridgey
  receive directory (`Downloads/Bridgey`).

Bridgey does not request location, contacts, SMS, call-log, camera, microphone,
screen recording, Input Monitoring, or Full Disk Access.
Permission denial disables only the corresponding optional integration.

## Settings

Open **Settings** on Android or the gear menu on macOS.

- Change the name advertised to nearby Bridgey devices.
- Enable Clipboard, File transfer, Notification forwarding, Battery status,
  Find Device, Web links, Media controls and Calls from Mac globally.
- Override those features for each trusted device or forget its trust record.
- Choose the macOS folder used for received files.
- Start the macOS app automatically at login.

To call from macOS, copy a phone number and press **Call** in Bridgey or
`Control-Option-P`. In applications that expose macOS Services, select a phone
number and choose **Services → Call with Bridgey**. Android uses confirmation
mode by default. Tap the call-request notification to review the number in the
system dialer. An explicit Android Settings switch enables call status and
controls. It asks for `CALL_PHONE`, `READ_PHONE_STATE`, and
`ANSWER_PHONE_CALLS` so Bridgey can start a validated call, distinguish
ringing from an active call, and answer, decline, or hang up from the paired
Mac. It does not request contacts or call history, and emergency numbers are
never dialled directly by Bridgey.

Bridgey can also handle `tel:` links from browsers. In macOS Settings, press
**Use Bridgey for phone links** once. This explicit action makes Bridgey the
default phone-link handler. Browsers still show their external-application
confirmation before opening Bridgey and sending the validated number.

Incoming and active calls appear in a compact floating macOS call panel with
explicit controls. It stays available across Spaces without activating Bridgey
or taking focus from the current app. Hiding it leaves the same controls in the
Bridgey menu-bar panel.

Connected devices exchange their effective feature state over the encrypted
session. A feature is available only when both devices enable it, so controls
and battery status update immediately on the other device. A file transfer
already accepted is allowed to finish, while disabling Find Device stops a
currently playing alert. Android received files remain in `Download/Bridgey`.
This uses scoped `MediaStore` access and avoids requesting broad storage
permission.

In the multi-file development build on `main`, you can pick or drop several files at once on either device. They are sent one
after another as a visible queue in the transfer list. Each waiting file shows
**Queued** and can be cancelled on its own, and cancelling all transfers also
empties the queue. Folders are not sent. Bridgey keeps both copies when file names match. macOS adds a number (`photo 2.jpg`) and Android lets the system add one
(`photo (1).jpg`). Files that arrive on the Mac in quick succession are
selected together in one Finder window.

Recent file transfers remain visible until cleared. An outgoing transfer that
fails or is interrupted can be retried after the devices reconnect. Retrying
creates a new transfer and starts from byte zero so that integrity verification
remains simple and deterministic. Each client keeps at most 20 completed or
interrupted entries in memory.

Settings can export a structured diagnostics JSON file. It contains bounded
event metadata, application/platform versions, feature states, connection
state, and transfer counts. It never includes clipboard text, notification
content, file names, network addresses, or device/session/transfer identifiers.
