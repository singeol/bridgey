# More ways to connect Android and Mac

**Bridgey 0.7.0 · Android and Mac 55.** See the [device checks](testing-0.7.md)
and the [next milestones](../README.md#planned-releases). First comes
post-quantum key exchange, followed by faster file transfers and public
benchmarks on GitHub and bridgey.ai. Screen sharing comes next, then
touchpad and keyboard controls. Keep 0.6 available for fixes.
Update both devices to 0.7.0 before trying QR, Bluetooth or a self-hosted relay.

## What users should see

| Situation | First action | How data travels |
| --- | --- | --- |
| Both devices are on the same local network | Pick the nearby device as in 0.6 | Direct local connection |
| Devices are nearby with no shared network or internet | Choose **Bluetooth** on Mac, then in Bridgey on Android 12+ | Direct Bluetooth connection |
| Local discovery fails on Wi-Fi or a hotspot | Scan the Mac’s QR code in Bridgey on Android | Direct local connection |
| A previously paired phone is on mobile data and the Mac is on another network | Allow **Relay** for this pair on both devices | Encrypted connection through a relay |

Show the active route on both devices. A QR code starts pairing. It does
not carry subsequent traffic or let devices bypass Wi-Fi client isolation.
If a network blocks direct connections, explain the problem and offer only
the alternatives available to that pair.

## Direct connection without typing an address

Select a new nearby device on either screen. Compare the six digits on both
screens and confirm on the other device. Cancel if the codes differ. A
selection expires after 90 seconds of waiting for confirmation. After an interrupted LAN session, the
phone can initiate a connection to the same trusted Mac if the Mac's attempt
has not succeeded. The Mac checks for the phone's current address before retrying.

If discovery fails, use **Show QR code** on Mac. Scan with the system camera,
tap the link, then approve the connection in Bridgey. If a browser opens,
tap **Open Bridgey**. The built-in **Scan QR code** action also works offline
with a matching Mac build. If camera access is unavailable,
try discovery again on the same Wi-Fi or phone hotspot.

On the Mac, **Show QR code** and **Bluetooth** stay available during a
reconnect. Choosing either stops the pending attempt and pauses automatic
connections. Cancel Bluetooth or close the code to resume discovery.
While a code is visible, the Mac only accepts an offer for that code.
An automatic retry from the phone leaves the displayed code available
for the rest of its original 90 seconds.

Opening the menu or losing the phone from the nearby list triggers a silent
check on direct LAN sessions with heartbeat support. After two seconds
without a reply, the Mac shows **Checking connection…** and offers the same
two buttons. A reply restores the connected view. After six more seconds
of silence the Mac ends the session. File transfers, Bluetooth, relay and
older peers keep their usual heartbeat timing.

The Mac shows a single-use invitation for 90 seconds. Android scans it
locally, tries the advertised private addresses and checks the invitation
ID in the response. Compare the six-digit codes and confirm on both
screens for a new pair. QR never grants trust. See the [wire format](protocol.md#connectivity-preview).

Check a phone hotspot, multicast disabled, client isolation, permission
denial, a network change and a saved screenshot of an expired or consumed
code. Keep the QR panel open until the phone connects.

## Optional self-hosted relay

An administrator runs [the relay](../relay/README.md) on a dedicated DNS
name with Docker Compose and TCP 443. No public Bridgey relay is configured.
A Mac and phone must first pair directly. Paste the setup code once on Mac
under **Settings → Paired devices → [phone] → Use my own relay**. Use
**Paste** in the setup form, then **Send to phone**. Approve the host on
Android. Each endpoint can remove its configuration independently.

- Try local discovery first and wait for a direct connection before dialing
  the configured server. Each installation is for one pair. Both endpoints
  must be online. Only Ping, battery status and clipboard are enabled by default.
- In 0.7.0, open the paired Mac in Android settings and turn on
  **More features over relay**. Check the server name and approve once.
  A compatible Mac can then use files, links, media controls, Find Device,
  notifications and replies, and calls over the internet. Android still
  enforces the app filters and separate switches for live call status and
  direct dialing. Call audio stays on the phone. Mobile data charges may apply.
- Changing this switch disconnects the relay and stops any active relay
  transfer. A direct connection stays up. Replacing the profile requires
  fresh approval. With an older peer the route stays in basic mode.
- Android checks for the same trusted Mac even
  if discovery found it before the relay connected. The Mac can also
  check the reverse path. A failed TCP check keeps the relay session
  open. Android retries while the same address remains visible, starting
  after eight seconds and backing off to once per minute.
- Once a check succeeds, Bridgey closes the relay session and connects
  directly. Both devices verify the saved identity again. A switch may
  briefly interrupt the connection. No active file transfer is moved.
- Test different networks, a relay outage, denied consent on one device
  and revocation during a session. Verify that local use still works with
  the relay unreachable and that a forgotten device cannot reconnect.
- Update public privacy disclosures and store permission declarations before
  shipping to stores. Validate the first certificate issuance and renewal
  on a real public host before recommending it for everyday use.

## Bluetooth without Wi-Fi

Choose **Bluetooth** on the Mac, then **Bluetooth** in Bridgey on Android
12 or newer. Keep the two devices close and accept the platform prompts.
Confirm the codes for a new pairing. The phone tries the first advertising
Bridgey Mac it finds. If the names or codes differ, cancel on both devices.

The Mac advertises for up to 90 seconds. Keep the phone screen on while
Android scans for up to 20 seconds after permission is granted. Bridgey
checks service UUIDs on the phone and discards unrelated advertisements.
If the Mac is missing, start Bluetooth again on the Mac before retrying on
the phone. If the Mac was found but the connection failed, check both
devices for a pairing prompt. Both sides use a secure BLE L2CAP channel
and the native pairing handshake. Both devices exchange their feature settings
for this pair. With build 51, the available features are battery, clipboard,
Ping, media and files. With 0.7.0 on both devices you can also use the following.

- Use **Ring** to locate the other device. Stop the sound on either device.
- Send a web link in either direction. The recipient chooses whether to open it.
- Allow notification access on Android and notifications on Mac to see alerts.
  Android's app filters apply. Replies and actions depend on the source app.
- Initiate calls from Mac. Android asks for confirmation unless you enable
  **Direct dialing from Mac**. After upgrading from 52, enable it again if
  needed. The previous setting carries over to **Call status and controls**
  only. Live calls require that switch, calls and notifications for the pair,
  and notification forwarding for the calling app. Mac 53 hides live calls
  from older phones that cannot signal consent. Audio stays on the phone.

For files, both devices must run build 51 or later and allow
**File transfer**. Use **File** on either device. The recipient saves to the
same folder as on Wi-Fi. Prefer Wi-Fi for large files. If Wi-Fi returns
during a transfer, Bridgey waits for it to finish or be cancelled before
trying the local network. If Bluetooth disconnects, reconnect and choose
**Retry** on the sender to start again from the beginning.
No automatic Bluetooth scan runs in the background.

When the trusted Mac reappears on Wi-Fi, Android checks the local listener
before ending Bluetooth. The Mac accepts a short TCP check without reading
messages or creating a second session. If Bluetooth remains active four
seconds after the Mac rediscovers the same phone, the Mac can check the
reverse direction. If both checks fail, Bluetooth stays connected.
A successful check starts a fresh connection that requires the same trusted
identity. Actions from the old session are never replayed. Selecting Bluetooth
while an existing LAN entry is visible does not immediately switch back to it.

### Device checks still needed

Disconnect the Mac from Wi-Fi and Ethernet. On the Samsung, turn on
airplane mode, keep Wi-Fi off and enable Bluetooth. Test whether a
[Bluetooth Low Energy](https://developer.android.com/develop/connectivity/bluetooth/ble/ble-overview)
connection to the Mac can sustain small messages while the phone is locked.
Measure reconnection time, battery use and delivery latency before choosing
a transport for larger payloads.

- Deny nearby-device permissions. Verify that local networking still works.
- Prove first pairing and authenticated reconnection without an IP route.
- Start with Ping, battery status, short clipboard text and media commands.
  Show which actions need a faster connection before starting a transfer.
- Test Bluetooth off and on, range loss, locked Android, Mac sleep and
  wake. Confirm that one button press still produces one action.

## Checks before resuming the feature roadmap

1. Keep one authenticated session per pair. Prefer direct local networking
   for full functionality. Show a route change and any loss of features.
2. Switch from Wi-Fi to Bluetooth, then back. Repeat with an opted-in
   relay across networks. Do not replay actions or silently move a file
   transfer to mobile data. Explain interruptions and offer a retry.
3. Keep device permissions across reconnects and revoke session-only
   grants on disconnect. **Turn off Bridgey** stops all routes.
4. Pair a new build with a 0.6 peer on the LAN. Verify that existing
   pairings still work and unsupported options are hidden or explained.
5. Check the connection status and recovery actions in all seven app
   languages. Record device models, OS versions and observed results.
