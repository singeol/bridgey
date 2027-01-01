# Bridgey 0.7.0 — More ways to connect

**Update both Android and Mac to 0.7.0 (build 55).** The two devices now
use a new discovery and pairing protocol. Install over your current apps
to keep saved pairs. An older 0.6 client cannot connect to 0.7.

## Connect without typing an IP address

- On the same network, pick the nearby device, compare the six digits
  and confirm on the other device. Nearby devices see a temporary label
  before authentication.
- If discovery fails, choose **Show QR code** on Mac. Scan it with
  Bridgey or a compatible phone camera. A new pair requires confirmation
  on both screens. QR still needs a working local connection.
- Without shared Wi-Fi, choose **Bluetooth** on Mac, then on Android 12
  or later. You can transfer files and use the enabled features of your pair.
- On different networks, use an optional [self-hosted relay](https://github.com/singeol/bridgey/blob/v0.7.0/relay/README.md)
  for a previously paired phone and Mac. No Bridgey account is required.

## Choose what crosses the internet

Relay starts with Ping, battery status and clipboard. In Android settings,
open the paired Mac and approve **More features over relay** to allow file
transfers, links, media controls, Find Device, notifications, replies and
calls. Both devices must allow each feature. Mobile data charges may apply.
The relay can see connection metadata and traffic volume.

Bridgey prefers a direct connection when Wi-Fi returns. A transfer in
progress can finish over Relay before switching back. An interrupted
Wi-Fi transfer requires a manual retry before sending again.

## Other changes

- Check for updates manually in Settings on either device.
- Share live call status and controls only when enabled on Android.
  Direct dialing has a separate switch and needs a fresh opt-in.
  Call audio stays on the phone.
- The Mac explains how to replace an existing relay profile on the phone.
  It also checks for a direct connection after a relay transfer finishes
  or is cancelled.

## Installation and testing

Install **Bridgey-Android.apk** on Android 8 or later. Quit Bridgey on
your Apple silicon Mac running macOS 13 or later and replace the app
using **Bridgey-macOS.dmg** or **Bridgey-macOS.zip**. The APK uses the
existing signing certificate. The Mac build is ad hoc signed and has
not been notarized by Apple.

The two-device checks used a Samsung Galaxy S25+ and a Mac on build 54.
They included Bluetooth, QR, calls, notifications and file transfers
across networks. Build 55 adds the two relay fixes above. Revocation
during an unfinished relay transfer and recovery on networks where only
the Mac can initiate a direct connection still need device verification.

Built with the assistance of [OpenAI Codex](https://openai.com/codex/).
