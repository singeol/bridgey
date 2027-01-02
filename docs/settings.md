# Permissions and settings

[User guide for 0.11.0](https://bridgey.ai/docs/) · [Privacy](https://bridgey.ai/privacy/)

Update both devices to 0.11.0. In Settings, choose which features each
trusted device can use. See the [connection guide](https://bridgey.ai/docs/#preview).

## Permissions and privacy

- Android notifications let the foreground connection, transfer progress,
  received files, and Find Device controls remain visible.
- Android notification access is optional and is used to forward a
  notification's application name, title, text and supported actions to the paired Mac.
- Camera access is optional for QR scanning. Nearby devices permission
  enables Bluetooth on Android 12 and later.
- Call status and controls use phone state and answer-call permissions.
  Direct dialing is a separate choice. Without it, review the number in
  the Android dialer before starting the call.
- Relay starts with Ping, battery and clipboard. To use the other features
  through a relay, approve them on Android for the selected Mac and server.
  Individual feature permissions still apply. You can withdraw consent
  from the paired Mac's settings on Android.
- Optional Mac playback control uses Automation for Music and
  Spotify. The experimental Yandex Music controls require Accessibility.
  On macOS 27.3 and later, you can limit that permission to Yandex Music.
- macOS local-network access is required for Bonjour discovery and direct
  encrypted connections to Android devices.
- macOS notifications are optional and are requested only when the user enables
  Android notification display on the Mac.
- File access is scoped to the files selected by the user and the Bridgey
  receive directory (`Downloads/Bridgey`).

Bridgey does not request location, contacts, SMS, call-log, microphone,
Input Monitoring, or Full Disk Access.
Permission denial disables only the corresponding optional integration.

## Screen sharing and remote control

Use a direct LAN connection. Screen capture requires approval in Android
(MediaProjection) or macOS (Screen Recording). A screen may show private
notifications. The stream is silent. [View the step-by-step guide](https://bridgey.ai/docs/#sharing).

- Viewing grants no input access. To control a Mac, enable remote control
  on both devices, grant access to this phone under **Paired devices** on
  the Mac and check **Pointer and keyboard**. Full Mac control can act in
  other apps. If the status does not refresh, quit Bridgey and reopen it.
  Stop on Mac or press **Control-Option-Escape** to revoke this phone’s access.
- The Mac settings let you clear the remote control log. The log records
  devices, times, reasons and event counts. It excludes text, key names
  and coordinates. It retains up to 500 records and removes records older
  than 30 days when loaded or updated.
- On Android 14+, enable **Control from Mac** for a full-screen share only
  if you trust the person using the Mac. Android Accessibility applies taps
  and swipes and checks the foreground app locally. Some system screens
  block gestures. Stop sharing or lock the phone to end control. A new
  session requires fresh approval. Revoke the service in Accessibility.

## Settings

Open **Settings** on Android or the gear menu on macOS.

- Choose an app language. On Android, search notification sources in their own settings screen.
- Change the name shown to trusted devices.
- Enable Clipboard, File transfer, Notification forwarding, Battery status,
  Find Device, Web links, Media controls and Calls from Mac globally.
- Override those features for each trusted device or forget its trust record.
- Choose the macOS folder used for received files.
- Start the macOS app automatically at login.

To call from macOS, copy a phone number and press **Call** in Bridgey or
`Control-Option-P`. In applications that expose macOS Services, select a phone
number and choose **Services → Call with Bridgey**. Android uses confirmation
mode by default. Tap the call-request notification to review the number in the
system dialer. Enable call status and controls on Android to answer, decline or end calls
from the Mac. To start a call without confirming on the phone, enable
**Direct dialing from Mac** separately. Bridgey requests the corresponding
permissions when you opt in. It does not request contacts or call history, and emergency numbers are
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
