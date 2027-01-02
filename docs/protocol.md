# Bridgey native protocol

## Remote input (`remote_input`) from build 59

Development builds let Android control the Mac pointer, type text, send
named keys and drive presentations. The Mac hosts one visible session at a time.
Remote input is off by default and requires an explicit grant for each phone.
Screen sharing grants no input access. Only authenticated direct LAN
connections may carry these messages. The phone binds the outgoing queue
to a single connection and rechecks permission before sending input.
Stop may still be sent after permission is revoked on that connection.

**Negotiation**

`features.update` gains the boolean key `remote_input`. A host sets it when
the user turned remote control on and granted it to that particular device. A missing per-device
grant means `false`, even when the global switch is on. A controller sets it when its own remote
control setting is on for that device. A controller offers remote control only when both peers
advertise `true`. A missing key means `false`. Peers that cannot inject input (a phone, today)
answer an `input.session.start` with `input.session.stop`, reason `unsupported`.

**Encryption and replay**

Each message uses the authenticated connection's AES-GCM key.
The envelope contains `kind`, `sessionId`, a unique `messageId`, `nonce` and `ciphertext`. The
encrypted UTF-8 JSON payload is at most 2,048 bytes and contains `version: 1`, `kind`,
`inputSessionId` and `sequence`. The encrypted kind must match the outer kind. The controller
generates a fresh UUID for each input session. Sequence numbers are positive integers up to
2^53-1. The controller increases its sequence across **all** input sessions on the same
connection, including restarts. The host retains the highest controller sequence per device
until the transport closes, even after Stop. Host replies start at 1 for each fresh UUID.
Both sides drop repeated and older sequence numbers. Input messages bypass the shared
256-entry message ID cache so pointer traffic cannot evict other features' entries.
Malformed, oversized or stale input is discarded without closing the transport.

### Session messages

| Message | Direction | Plaintext fields (besides `version`, `kind`, `inputSessionId`, `sequence`) |
| --- | --- | --- |
| `input.session.start` | controller to host | `mode`: `touchpad` or `presentation` (initial layout only, both modes allow all input) |
| `input.session.started` | host to controller | `heartbeatSeconds` (2), `idleSeconds` (6), `limits`: `{ "motion": 120, "discrete": 20, "text": 256 }` |
| `input.session.heartbeat` | controller to host | none |
| `input.session.stop` | either | `reason` (below) |

The controller sends `input.session.heartbeat` after 2 seconds without other input while its screen
is open. It gives up if `input.session.started` does not arrive within 5 seconds.
The host ends the session after 6 seconds without a valid input message or heartbeat.
It processes at most one start per second per device. A fresh start from the active phone
replaces its session. Another phone receives `busy`.

| `reason` | Sent by | Meaning |
| --- | --- | --- |
| `user` | controller | the person tapped Stop |
| `left_screen` | controller | the remote control screen closed or the app went to the background |
| `screen_off` | controller | the controller's screen turned off |
| `local_stop` | host | the host stopped control and revoked the phone’s grant |
| `timeout` | host | 6 seconds without input or a heartbeat |
| `disabled` | host | remote control is off on the host, or not granted to this device |
| `permission_required` | host | the operating system has not allowed the host to send pointer and keyboard events (macOS PostEvent) |
| `stop_unavailable` | host | the host could not show the indicator or register its emergency shortcut |
| `busy` | host | another device is controlling the host |
| `invalid` | host | the start was malformed or asked for an unknown mode |
| `unsupported` | host | this peer cannot be controlled |

A host refuses a start by sending `input.session.stop` with the start's `inputSessionId`. When the
transport session closes, both sides end the input session locally (reason `disconnected`, never
sent). Ending a session releases every mouse button the host still holds and hides the laser.

### Input messages (controller to host)

| Message | Fields | Bounds |
| --- | --- | --- |
| `input.pointer` | `dx`, `dy` | integers, -512 to 512 each, not both 0. Relative movement in host points, already scaled for the controller's pointer speed. The controller sums movement per frame (at most 60 a second) and splits a larger move into several messages |
| `input.button` | `button`: `left`, `right` or `middle`; `action`: `down` or `up` | Ignore an unmatched `up`. Release held buttons on session end. |
| `input.scroll` | `dx`, `dy`, `unit`: `pixel` (precise) or `line` | integers, not both 0. Pixel -1,000 to 1,000, line -10 to 10. How far the content moves, positive right and down, so with natural scrolling the content follows the fingers |
| `input.drag` | `phase`: `start`, `move` or `end`; `dx`, `dy` with `move` | `start` presses the left button where the pointer is, `move` follows the pointer bounds, `end` releases |
| `input.text` | `text` | 1 to 256 Unicode scalar values and at most 1,024 UTF-8 bytes, no control characters (Unicode category Cc). Send Return and Tab as keys. Neither client logs or saves the text. |
| `input.key` | `key` and optional `modifiers` | see the allowlist below |
| `input.present` | `action` with `x` and `y` for the laser | see below |

**Key allowlist.** The host accepts `left`, `right`, `up`, `down`, `return`, `escape`, `tab`,
`space`, `backspace`, `page_up`, `page_down`, `home`, `end`, `f5` and `previous_app` (Command-Tab).
The optional `modifiers` array can be empty or contain only `"shift"`. The host rejects Shift
with `previous_app`. Each message produces a press and release.

**Presentation actions.** The Mac maps `next` and `previous` to Page Down and Page Up.
For `start`, the frontmost app determines the shortcut. Keynote uses Option-Command-P,
PowerPoint and supported browsers use Command-Return, and other apps use Control-Command-F
for full screen. Check the foreground app before using these shortcuts. The Mac maps
`end` to Escape and `black` to B.

The laser uses a click-through overlay on the display containing the pointer when
`laser_on` arrives. Both `laser_on` and `laser_move` carry integer `x` and `y` coordinates
from 0 to 10,000 relative to that display, with the origin at the top left.
The pointer stays in place. The Mac hides the overlay on `laser_off` or session end.

**Rate limits.** Each token bucket holds one second of traffic.

| Bucket | Messages per second | Events |
| --- | --- | --- |
| Motion | 120 | Pointer, scrolling, drag motion and laser motion |
| Discrete | 20 | Buttons, keys, text, drag start and end, other slide actions |
| Control | 10 | Heartbeats |

Stop always works. A release of a held button or drag and turning off the active laser
remain possible after a burst. The controller discards queued input on session end.
If its bounded queue fills, it ends the session and queues a stop.

### Host obligations

- Ask the operating system for input injection rights only after the user turns remote control on,
  explaining why, and refuse sessions with `permission_required` while the right is missing.
- Show a visible indicator for the whole session, naming the controlling device, with a Stop control
  that does not need the controller, plus a local keyboard shortcut that the wire cannot send
  (Control-Option-Escape on macOS). Refuse the session if either is unavailable. Stopping
  locally on the Mac revokes the per-phone grant. The user must allow the phone again.
- Log sessions and refused starts locally. Include device, times, end reason and message counts.
  Exclude text, key names and positions.
- Clamp the pointer to the union of the displays, so it cannot leave every screen.

### Risk controls

| Risk | Controls |
| --- | --- |
| Lost phone | Per-device grant, visible indicator, local revocation and Forget device |
| Replayed commands | Authenticated payload with matching kind, session UUID and increasing sequence |
| Unintended shortcuts | Fixed key and slide actions, Shift as the only selectable modifier, separate text path |
| Exposure of typed text | Session log excludes text, key names and coordinates. Android keeps the draft in memory only. |
| Stuck button or laser | Release on stop, disconnect, permission loss or timeout |
| Unattended control | The phone stops when its remote screen closes. The Mac enforces a six-second idle timeout. |

With pointer and text access, a controller can interact with any app on the Mac. Grant access
only to trusted phones. Key allowlists and rate limits cannot guarantee that a user can react
before an action takes effect.

## Adaptive LAN screen video from build 61

An authenticated `screen_hevc_v1` flag advertises decoding support. The sender
also needs a local encoder and the original `screen_v1` capability at the peer.
Choose Speed (960 px maximum long edge, 1.8 Mbit/s target ceiling) or Quality
(1600 px, 5 Mbit/s) before offering. Both target 30 frames/s. The encoded
dimensions remain fixed until the stream ends. Static scenes can produce
fewer frames. The original JPEG path remains available to older viewers.

Use a separate `screen.hevc.offer` and matching `screen.hevc.accept` for the
same fresh stream UUID. Keep the consent flow, local stop controls and LAN
restriction below. No automatic recapture is allowed. A codec error ends
the stream with `screen.hevc.failed` and selects JPEG for the next explicit
offer on this connection. The viewer acknowledges decoded pictures.
The FPS counter counts pictures handed to the viewer each second.

Each HEVC Main access unit uses Annex B start codes and carries VPS, SPS and
PPS on every random access point. No B frames. Split up to 512 KiB into
ordered `screen.frame` blocks with the same zero-based picture sequence.
Each block starts with a zero-based part index and part count (one byte each),
then width and height (unsigned 16-bit big-endian each). Both must be even
and between 2 and 1600 inclusive. Non-final blocks fill 60 KiB including
the six-byte header. Reject gaps, inconsistent geometry and oversized units.

At most four pictures may await acknowledgement. On saturation, discard
dependent pictures until the next requested key frame. Reduce target bitrate
by 25% on saturation or an ACK delay of 140 ms or more, at most once per
500 ms and no lower than 20% of the preset ceiling. After 30 successive
ACKs within 85 ms, recover by 10% of the ceiling at most once per second.
A missing ACK ends sharing after ten seconds.

## LAN sharing from build 58

An authenticated screen_v1 feature flag enables the Share screen button
for a trusted LAN peer. No Bluetooth or relay message list includes screen
commands. The sender chooses to share and authorizes local capture.
Android viewers accept an invitation. From build 64 a trusted Mac
automatically acknowledges a phone offer and shows the viewer only after
a decoded frame. Older Mac receivers still ask the user to accept. Screen offers cannot
request capture of the other endpoint. Match the current connection and
a fresh stream UUID in transferId. Only one direction may be active.

Messages use screen.offer, screen.accept, screen.frame, screen.ack and
screen.stop. Frames use the binary block format below with a screen.frame
header and JPEG payload (at most 60 KiB). Sampling targets a maximum of
800 pixels on the long side and four frames per second. Decode only JPEGs
of at most 1024 pixels per side. One frame can await acknowledgement,
with a ten-second timeout. Drop stale tokens, frames and acknowledgements.
A stop on either side or a new connection discards consent and the preview.

Android uses a non-exported mediaProjection foreground service and the
system capture picker. Stop from the notification or Bridgey. From build
62, a Mac offer opens a confirmation dialog in Bridgey on Android. If
Bridgey is in the background and notifications are allowed, tapping the
invitation opens the app. It never accepts a stream. The notice expires
when the invitation ends.

On Mac, choose a display or an individual window before sending an offer.
The choice stays local. After acceptance Bridgey rechecks the display ID
or the window ID and owner process before creating a ScreenCaptureKit
filter. An unavailable source ends the offer. A display can include
notifications from other apps. The filter excludes Bridgey. A window
stream never falls back to display capture. There is no audio track,
screen recording file or implicit remote input grant.

Mac 63 adds a local picker with in-memory thumbnails on macOS 14 and
later. The floating bar remains until hidden or stopped. The bar and the
menu both let the Mac user switch sources within the accepted session.
While choosing, capture pauses and the viewer retains the last frame.
Cancel resumes the previous source if it is still available. Switching
requires a new local selection. Both paths revalidate the source and
discard callbacks from older captures. The stream ID, frame sequence
and output dimensions stay fixed for Android 61–62 compatibility, with
a new keyframe for each H.265 source.

### Android viewer pause in build 65

Mac advertises `screen_viewer_pause_v1` on direct LAN. During an accepted
Mac-to-Android stream the phone sends `screen.viewer.pause` when its
viewer loses the surface or leaves the foreground. The Mac stops the
capture stream, clears pending frame deadlines and keeps the selected source
and Stop control. The phone sends `screen.viewer.resume` when ready to
display again. Both messages carry the current transfer ID and the same
pause number in `sequence`, starting at 1 and increasing for each pause.

Mac replies with `screen.viewer.resumed` and that number before sending
new frames. Android drains any older pictures ahead of this reply without
rendering them. Picture numbering continues across pauses. Mac rechecks
the approved source and starts H.265 with a new keyframe. An open source
picker defers capture until selection or cancellation. Stop, a missing
source or disconnection ends the session. No new offer, capture permission
or phone control grant can be created by these messages.

Older Mac senders can continue transmitting in the background. Android
65 acknowledges and discards hidden pictures to keep the stream alive,
then waits for an independent picture before decoding H.265 again.

### Optional phone gestures in build 64

Mac advertises `screen_auto_view_v1` and `screen_touch_v1` over the authenticated
direct LAN channel. Android requires an affirmative choice on the phone
for each outgoing full-display session, the system capture prompt and
a connected accessibility service. Window-only sharing uses the ordinary
view-only path. No message can turn phone control on.

An eligible Android sender issues a fresh UUID ticket approximately
once per second in the touch field of screen.touch.ready. On pause,
screen.touch.paused invalidates outstanding tickets. A Mac click or
drag produces one screen.touch message for the current transferId, with
an increasing sequence and six comma-separated fields in touch. They
are the ticket, start x and y, end x and y (0–10000 relative to the
image, top left origin) and duration (50–450 ms). Only the most recent
two tickets under two seconds old are valid. Gestures outside the image,
out of order or too frequent are discarded. The service rechecks the
projection, screen lock and current foreground restrictions before
dispatch. There is no queue for later playback. Ending the stream clears
all tickets and the grant.

Before release, verify OS consent denial, stopping via system controls,
display changes, connection loss, permission revocation and cleanup on
both physical devices. The loopback test uses synthetic frame bytes.

## Binary file blocks from build 57

An authenticated features.update advertises binary_chunks_v1. Without that
flag, retain the previous encrypted JSON chunks. With it, seal a byte 0x01,
a compact JSON files.chunk header of at most 512 bytes, LF and 1 to 61440
raw bytes as one directional AES-GCM record. Bluetooth retains its 4096-byte
limit and per-block acknowledgement. The header includes session, message,
transfer and sequence identifiers. Reject payloads with nested ciphertext.
The existing offer, length, sequence, final SHA-256 and completion checks
are unchanged. Relay still requires the extended grant.

## Hybrid handshake in development builds from 56

DNS-SD advertises version 3. Discovery markers and saved identity pins keep
their v2 format. QR, Bluetooth, Relay, new pairings, incoming connections
and automatic reconnects require v3. A failed hybrid attempt never retries
with another suite.

### Temporary 0.7 migration from build 61

On first launch, take a one-time snapshot of existing peer IDs and public
key fingerprints. Only a v2 LAN announcement matching one of these saved
peers may appear as a 0.7 candidate. The advertisement cannot authenticate
a peer. The updated device must initiate after explicit approval for each
session. Use the original build 55 handshake, verify the expected ID,
pinned identity, tag, confirmation proof and signature before allowing
features. This path has no ML-KEM contribution. Disable binary chunks,
screen sharing and remote input. Do not accept v2 offers on the new client.

Remove eligibility on forget or on the first successful hybrid connection
to that peer over any route. The window for starting a legacy session ends
after 30 days from first launch. Builds 56–60 did not record per-peer protocol
history. The snapshot therefore cannot distinguish already upgraded pairs
until they connect to build 61. Retire this code after the migration period
by removing v2 discovery, the explicit prompt and the initiator together.
Keep the tests that require v3 to reject classical shares.

### Hybrid request and response

Use a new P-256 key pair on each side for every connection. The offerer
also creates a one-use ML-KEM-768 key pair. The existing JSON publicKey
field carries the literal prefix `v3-p256-mlkem768:` followed by canonical
padded Base64 of the concatenation below. Each EC point is an uncompressed
65-byte X9.63 point.

| Message | First bytes | Remaining bytes |
| --- | --- | --- |
| pairing.offer | Offerer's EC point | ML-KEM encapsulation key (1184 bytes) |
| pairing.answer | Answerer's EC point | ML-KEM ciphertext (1088 bytes) |

HKDF-SHA-256 input is the 32-byte P-256 shared secret followed by the
32-byte ML-KEM shared secret. Salt is SHA-256 of the UTF-8 fields
`bridgey-pairing-v3`, session UUID, offer publicKey and answer publicKey,
in that order, separated by a single NUL with no trailing NUL. The info
string is `bridgey-session-v3`. The first 32 output bytes supply the session
key. Interpret the remaining four as unsigned big-endian, reduce modulo
1,000,000 and left-pad with zeros for the comparison code.

The signed transcript uses the v2 field order below with the domain
`bridgey-auth-v3` and both complete publicKey strings. Preserve the existing
directional v2 channel labels, identity tags, confirmation proofs and trust
checks. For relay connections, the stored profile key protects both initial
messages inside TLS. Switch to the fresh directional keys for **all**
subsequent frames, just as on direct connections. A failed authentication
closes the connection. No content should be accepted before confirmation.

[ML-KEM](https://csrc.nist.gov/pubs/fips/203/final) adds protection for
recorded sessions against future decryption. Device authentication still uses
P-256 signatures and first pairing requires the user's comparison. This is
a Bridgey protocol with no independent review or FIPS validation claimed.
The shared hybrid-v3 fixture tests the combiner with the crypto-v1 EC fixture,
a synthetic 00..1f KEM secret and ASCII placeholders `offer` and `answer`.
The loopback suite uses actual fresh contributions in both directions.

## Historical build 48 (0.7.0-alpha.11)

Upgrade both clients together. Old sessions fail closed. Previously saved
identity pins remain on each device. Discovery publishes a fresh UUID alias
and a short neutral label every 15 minutes. The TXT hint `pairfp` is Base64
SHA-256 of the NUL-separated strings `bridgey-nearby-v2`, alias, installation ID
and public identity key. A saved peer can recognize the hint. There is no trust
decision based solely on discovery. Anyone with the same pairing information
can also recognize it. Network addresses, host names and timing can still
identify a device.

The initial offer and answer carry ephemeral keys and a session identifier.
The existing session key derives two directional HMAC-SHA256 keys using
`bridgey-v2\0offerer` and `bridgey-v2\0answerer`. Subsequent direct LAN and
Bluetooth lines contain Base64 of a 12-byte nonce followed by Base64 of
the AES-GCM ciphertext and tag. Limits are 96 KiB on the wire and 64 KiB for
decoded JSON. Relay uses its existing end-to-end envelope inside TLS.

An encrypted `pairing.intro` carries a per-session identity tag and, if used,
the invitation reference. Confirmation binds the real identity to that tag.
The signed `bridgey-auth-v2` transcript covers the session, ordered tags and
ephemeral keys. Display names are exchanged after authentication. On first
pairing compare the code on both devices before approving.

## Historical v1 and future design


Status: mixed implementation reference and future design draft. The native
clients currently use newline-delimited JSON over TCP, **not TLS/WebSockets**.
The proposed WebSocket envelope and `core.hello` negotiation below are future
design, not the wire format shipped in 0.5/0.6. JSON is UTF-8 encoded.

## Current native transport (0.5/0.6)

`PairingMessage` / Android `Message` use `kind`, `sessionId`, optional
`messageId`, and message-specific fields. Encrypted payloads use base64 `nonce`
and `ciphertext` (AES-GCM ciphertext followed by its authentication tag).
Native frames have a 65,536-byte limit. The session ID salts HKDF-SHA-256 for
ephemeral P-256 ECDH; the shared info is `bridgey-pairing-v1`. The displayed code
is derived from the first four key bytes modulo 1,000,000. Confirmation HMACs
bind identity keys; P-256 signatures bind session ID, ordered device IDs and
ephemeral keys. Trusted reconnects verify the stored peer signing identity.

Payload encryption is application-layer protection, not TLS. Routing headers
and some acknowledgements remain outside the encrypted payload; traffic
metadata is visible. Replay caches are bounded and session-local, not persistent.
The future transport design must not be advertised as an implemented guarantee.

## Connectivity preview

These additions are experimental in the 0.7 preview. For build 48, use
the discovery and encrypted transport described at the top of this document.

- A manual tap on a new LAN peer selects its rotating alias and `pairfp` for
  one attempt on port 42458. Discovery is unauthenticated. The encrypted
  `pairing.intro` sets `manualPairing: true` so
  the receiver requires explicit approval after the user compares both
  codes. This flag can only request a prompt. The selecting device waits
  for a verified confirmation matching the selected alias and hint
  before sending its own. Both peers check the normal proofs, signatures
  and any stored identity. The selection expires after 90 seconds at the
  code prompt. Retries and other transports never inherit this selection.
- Mac QR codes contain `https://bridgey.ai/pair/#1:<lowercase-uuid>:<ipv4>[,<ipv4>…]`.
  The fragment stays out of the web request. Only the built-in scanner also
  reads the old `bridgey:pair:1:<lowercase-uuid>:<ipv4>[,<ipv4>…]` format. A scanner
  accepts one to four distinct private IPv4 literals on fixed TCP port 42458.
  Use `qr:<uuid>` as `messageId` in both encrypted `pairing.intro` messages.
  The Mac checks its current interface addresses and consumes a matching
  invitation once within 90 seconds. Complete the normal pairing flow.
- The Mac [publishes an encrypted L2CAP channel](https://developer.apple.com/documentation/corebluetooth/cbperipheralmanager/publishl2capchannel%28withencryption%3A%29)
  and advertises a 128-bit service UUID `5a742910-3afe-4831-a8af-9a9dc401xxxx`.
  The last four hex digits encode its dynamic LE PSM. Android scans for
  20 seconds at most. It checks connectable advertisements in the
  [scan callback](https://developer.android.com/reference/android/bluetooth/le/ScanCallback)
  for this prefix and a PSM in 0x0080–0x00ff before it
  [opens a secure L2CAP socket](https://developer.android.com/reference/android/bluetooth/BluetoothDevice#createL2capChannel%28int%29).
  Treat discovery as an unauthenticated hint. Run the existing native pairing
  flow over the two streams. Each Bluetooth session starts with every remote
  feature disabled until the authenticated `features.update` arrives. Build
  51 advertises Ping, battery, clipboard, media controls and files. Build 52
  also permits the four Find Device messages, link offers and results through
  `quick.request` and `quick.result`, notification posts, removals, dismissals
  and actions, plus call requests and their three possible responses. Both
  devices must enable each feature. A settings change can refresh an active
  call card when notification access is restored. Never replay a call request.
  Relay setup and approval messages remain restricted to LAN.
- A connected Mac sends `relay.offer` over the authenticated direct link.
  The encrypted payload contains the setup code and an independent 32-byte
  key in base64, separated by a colon. Android confirms the host with the
  user and sends `relay.result` with encrypted `relay1:<request-uuid>:yes` or
  `relay1:<request-uuid>:no`. If this same Mac already has a relay on the phone,
  Android can reply with the negative result `relay1:<request-uuid>:configured`.
  It keeps the existing profile and its permissions. A different Mac receives
  only `no`. The Mac checks the session and request ID. Only an exact `yes`
  for the pending request authorizes saving the profile.
  Mac stores the configuration in Keychain. Android wraps its settings with
  a key in Android Keystore.
- Both clients connect to the configured host on TLS port 443 with system
  certificate verification. Send `BRIDGEY1 M <access>` for Mac or `BRIDGEY1 A <access>`
  for Android followed by LF. The server pairs opposite roles sharing its
  64-character lowercase hex token and replies `OK` plus LF. The server
  sees the token and endpoint metadata. It has no application message queue.
- Mac initiates the usual signed reconnect. Wrap every native frame, including
  pairing messages and acknowledgements, with AES-256-GCM using the pair key
  and a fresh random 12-byte nonce. Send base64 of nonce, ciphertext and
  16-byte tag, followed by LF. Apply the 96 KiB relay wire limit and the
  65,536-byte native limit. Require the configured peer ID and pinned signing
  identity. The basic route permits pairing, heartbeat, feature state, ping,
  battery and clipboard messages.
- Build 54 adds a boolean `relay_extended` to the encrypted v1 feature
  map on relay sessions. Both endpoints start with the basic set. Android
  sends true only for the locally approved pair and relay profile. Mac
  acknowledges with true and its allowed features. Android sends its full
  feature map after that acknowledgement. The flag never replaces per-feature
  checks. Missing or false flags leave the route in basic mode.
- Extended relay permits the same nine features and message kinds as
  Bluetooth, with LAN file framing. Relay setup remains LAN-only. The Android
  grant is saved inside the encrypted profile and never accepted from an
  invitation. Changing it closes any current relay session. A new profile
  and all profiles saved before build 54 start in basic mode.

## Discovery

Browse and publish DNS-SD service type `_bridgey._tcp.local.`. TXT values are
UTF-8 and advisory:

| Key | Meaning | Limit |
| --- | --- | --- |
| `id` | Stable random UUID, used only as a hint before authentication | 36 bytes |
| `name` | User-visible device name | 64 bytes |
| `version` | Highest supported envelope major version | 8 bytes |
| `platform` | `android`, `macos`, or a future identifier | 16 bytes |

The SRV port identifies the TLS WebSocket listener. TXT, hostnames, addresses,
and ports are attacker-controlled until the peer authenticates. Implementations
must deduplicate discoveries by service instance and refresh endpoints on every
network change.

## Framing and envelope

After the TLS WebSocket opens, each text frame contains exactly one JSON object:

```json
{
  "version": 1,
  "id": "018f5228-76c7-7b37-a42c-3cfe6f78219a",
  "type": "clipboard.update",
  "timestamp": 1786550000000,
  "replyTo": null,
  "expectsReply": false,
  "payload": {}
}
```

`id` is unique per sender (UUIDv7 recommended). `timestamp` is Unix epoch
milliseconds and is used for diagnostics/expiry, not message ordering. `replyTo`
correlates a response or acknowledgement. Receivers keep a bounded, persistent
window of recently accepted IDs per peer; a repeated ID is acknowledged if
needed but its side effect is not executed again.

Limits before negotiation for the planned capability envelope are 256 KiB per
JSON frame, depth 32, string length 128 KiB, and 1,024 keys. The current native
newline transport intentionally applies a stricter 65,536-byte frame limit
before UTF-8/JSON decoding. A malformed, oversized, or unterminated frame closes
the session before plugin dispatch. File chunks remain bounded independently.

## Session negotiation

The first authenticated application message is `core.hello`:

```json
{
  "deviceId": "550e8400-e29b-41d4-a716-446655440000",
  "deviceName": "Semyon's MacBook Pro",
  "platform": "macos",
  "protocolVersions": [1],
  "capabilities": ["battery.send.v1", "clipboard.v1", "files.v1", "notifications.receive.v1"]
}
```

The selected version is the highest intersection. Capability negotiation is the
set intersection; absence means disabled. Device ID must match the identity
bound to the pinned key. No common version closes the connection with
`unsupported_version`.

Core types are `core.hello`, `core.ack`, `core.error`, `core.ping`, and
`core.pong`. An acknowledgement payload contains `status` (`accepted`,
`completed`, or `rejected`). Errors contain a stable `code`, safe `message`, and
optional details. Error text must not disclose secrets.

The current native clients also exchange an authenticated, encrypted
`features.update` message after pairing and whenever local policy changes. Its
version 1 payload contains a complete boolean map for `clipboard`, `files`,
`notifications`, `battery`, `find_device`, `ping`, `calls`, `links`, and `media`. A UI action is
available only when both peers report the corresponding feature as enabled. Clients
predating this message are treated as enabling the original v1 features for
compatibility; the later `calls`, `ping`, `links`, and `media` features are disabled unless a peer
advertises them explicitly.

From build 53, Android includes an optional `call_status` boolean in the same
map. It requires local permission for live call controls, phone state and
answer grants, and both `calls` and `notifications` for the pair. Android
also checks the Mac grants before posting calls or executing their actions.
Mac 53 treats a missing flag as false. Withdrawal clears the panel and live
actions. This flag does not authorize direct dialing.

## Pairing flow

Pairing runs only after a user selects a discovered peer:

1. Both peers create ephemeral P-256 ECDH key pairs and exchange
   `pairing.offer`/`pairing.answer` containing nonces and public keys.
2. Each validates all fields and derives the same secret with platform crypto.
3. HKDF-SHA-256 derives independent verification and session keys, binding the
   ordered public keys, nonces, device IDs, and protocol version into `info`.
4. A six-digit code derived from the verification key is displayed on both
   devices. It is never sent over the network.
5. Each user explicitly confirms; peers exchange authenticated
   `pairing.confirm` records containing their long-term public keys.
6. Trust is stored only after both confirmations verify. Any timeout, mismatch,
   rejection, or disconnect erases ephemeral state.

Pairing offers expire after two minutes and cannot be silently retried. The
short code is a human MITM check, not a password. Detailed primitive and storage
requirements are in `SECURITY.md`.

## Plugin messages

### Quick actions (native 0.6)

`quick.request`, `quick.result` and `media.state` are AES-GCM-encrypted payloads
accepted only in the current connected session. Requests/results are limited
to 8 KiB plaintext; media state to 32 KiB. The normal 65,536-byte frame bound
still applies. Unknown versions, malformed values and stale sessions are ignored.

Requests contain `version: 1`, UUID `requestId`, `feature`, `action`, string
`value`, and positive integer `sequence` (at most 2^53−1). Receivers retain a
per-feature sequence high-water mark for the entire session, independent of
the outer message ID/replay cache; old encrypted requests cannot re-execute by
changing that ID. Sender sequences increase and requests are not auto-retried.
An authenticated result echoes the inner requestId and feature with boolean
`accepted`. Pending operations time out after eight seconds and are cleared
on disconnect or feature disable. Timeout means “not confirmed”, not an assertion
that an operation definitely never reached the other peer.

- `links` / `offer`: 4,096 UTF-8 bytes maximum, HTTP(S) only, nonempty host,
  no user credentials, whitespace/control characters or backslashes, valid
  optional port. One pending received link per device; a second is declined.
  Acceptance means queued for explicit local Open/Dismiss, **not** opened.
- `media`: Android → Mac, only `toggle`, `play`, `pause`, `next`, `previous`, `seek`
  (integer seconds 0…604800), `volume` (integer 0…100). The Mac must locally
  opt in and select a running app. Music and Spotify use fixed AppleScript
  commands. Starting with build 32 the Mac sends `explicitPlayback: true`
  in `media.state` for these players. Android uses `play` only with that
  flag and otherwise retains `toggle` for legacy peers. A media request
  may include `expectedPlayer`, the displayed player title. The Mac rejects
  any supplied value that differs from its current selection. The phone
  cannot change that selection.
  Yandex Music uses the local desktop player region via macOS
  Accessibility. It accepts only the three button actions `previous`,
  `toggle` and `next`. In particular, a standalone `pause` is rejected
  because the desktop button label can be stale. The Mac also skips
  automatic pause on calls for this player.
  Missing permission, unavailable controls and busy players reject commands.
  For Yandex Music, a positive acknowledgement means that macOS accepted
  the button press. It does not confirm that playback changed. The Mac
  never brings the player forward or repeats an unconfirmed press.
- `media.state`: Mac → Android; `version`, `player`, `title`/`artist` (256
  characters each), boolean `playing`, integer `position`/`duration`
  (0…604800), `volume` (0…100), bounded `detail`. Optional base64 `artwork`
  contains at most 16 KiB JPEG, at most 128×128 pixels. The receiver validates
  both encoded size and decoded dimensions before allocating a bitmap.
  For `player` = `Yandex Music`, `controls` contains the available subset of
  `toggle`, `previous` and `next`. The required metadata fields carry empty
  strings, zeroes and false for wire compatibility. Android ignores them,
  including any older Mac values, artwork, `volumeStep` and slider controls.
  It uses a notification with a combined Play/Pause button and no media
  session for this player. Music and Spotify retain their full controls
  when the array is absent.

Music artwork comes from player automation, not filesystem browsing; it is
optional and may be unavailable. Spotify artwork is not downloaded. Metadata
refreshes after commands/settings changes and on the ten-second heartbeat.
For Music and Spotify, Android uses elapsed realtime to advance both the card and media session
between samples. Repeated unchanged samples for the same playing track
preserve the time anchor. A changed position, pause or new track resets it.

### Battery (`battery.send.v1`)

Either battery-powered peer sends `battery.update` after a secure session is
established and when its battery state changes. Android uses system battery
broadcasts; macOS checks its public IOKit power-source state on connection and
while the heartbeat is active:

```json
{
  "level": 79,
  "isCharging": true
}
```

`level` is an integer from 0 through 100. Receivers reject out-of-range or
malformed values. Battery updates contain no device identifier because the
authenticated session already binds them to the paired sender.

### Clipboard (`clipboard.v1`)

`clipboard.update` remains the compatible plain-text form: its decrypted payload
is UTF-8 text. `clipboard.rich` carries versioned UTF-8 JSON:

```json
{
  "version": 1,
  "text": "example",
  "html": "<p><strong>example</strong></p>"
}
```

The combined text and HTML content is limited to 32 KiB before encryption. The
text field is mandatory and is always written as a fallback; supported clients
also write the HTML representation. Receivers reject malformed, unsupported,
empty, or oversized payloads. Each encrypted update has a unique message ID and
the current transport replies with `clipboard.ack` after the write. If local
policy disabled clipboard handling while a peer still had stale capability
state, it replies with `clipboard.rejected` and immediately resends the
encrypted `features.update`; senders time out rather than displaying an
unbounded sending state.

### Files (`files.v1`)

`files.offer` carries transfer ID, display filename, MIME type, unsigned byte
size, and SHA-256. `files.accept` selects a binary stream; `files.progress` is
advisory; `files.cancel` is idempotent; `files.complete` confirms the final hash.
Paths from a sender are never accepted. Implementations stream through bounded
buffers, enforce negotiated size limits, and delete or clearly mark partials.

The current JSON transport streams encrypted 24 KiB chunks rather than a raw
binary substream. An encrypted `files.offer` contains `transferId`, `name`,
`mimeType`, `size`, and the base64-encoded SHA-256. After `files.accept`, each
`files.chunk` carries the transfer ID, a monotonically increasing sequence
number, and an independently AES-GCM-encrypted chunk. An encrypted
`files.complete` repeats the transfer ID and hash; the receiver replies with
`files.complete.ack` only after byte count and hash verification and the atomic
rename of the partial file. The macOS v1 receiver saves collision-safe names in
a user-selected directory (default `~/Downloads/Bridgey`) and removes partial
files when a transfer is interrupted.

Version 1 does not resume a partial file stream. If a connection is interrupted,
the receiver deletes its pending partial file and both clients mark the transfer
as interrupted. A user-initiated retry creates a new transfer identifier,
recomputes the digest, and sends the file again from byte zero.

The Android v1 receiver writes through `MediaStore` to `Download/Bridgey` with
`IS_PENDING` set until verification, so partial files are hidden and deleted on
failure without requiring broad storage access.
Either peer can send `files.cancel` with the transfer ID. The sender stops
reading and sending chunks, while the receiver closes and deletes its partial
file. Cancellation is idempotent and leaves the authenticated session usable.
For Mac-to-Android transfers, Android sends cumulative `files.chunk.ack`
messages and macOS keeps at most 64 chunks (1.5 MiB) unacknowledged. This bounds
memory and cancellation latency without limiting throughput to one network
round trip per chunk on LAN.

For Bluetooth, both peers must advertise enabled `files` in the authenticated
`features.update`. Older Bluetooth peers advertise it as disabled. Each sender
waits for `files.chunk.ack` for the current transfer and sequence before reading
the next chunk. The receiver acknowledges after writing up to 4 KiB. A sender
that times out after 20 seconds waiting for a receipt cancels the transfer.
The final byte count, SHA-256, cancellation and save rules are the same as
on LAN. Extended relay uses LAN file flow control with encrypted 24 KiB
chunks. The basic relay rejects all file messages. A network change never
silently resumes an interrupted transfer on mobile data.

An offer repeats its transfer ID in the outer session message so a receiver
whose local file policy is disabled can return `files.rejected` without
decrypting or accepting the offer. It then resends `features.update` to repair
stale UI state on the sender.

### Notifications (`notifications.send.v1`, `notifications.dismiss.v1`)

`notifications.post` carries package, application name, opaque notification ID,
title, text, timestamp, and an optional size-bounded base64 PNG icon. Content is
sensitive and must not be logged. `source=bridgey` messages are never forwarded.
`notifications.dismiss` carries the opaque notification ID back to Android when
the user dismisses its mirrored macOS notification. `notifications.remove`
carries the same ID to macOS when the original notification disappears on
Android. Both reference payloads are encrypted, replay-protected, limited to a
512-character opaque ID, and valid only for the authenticated device session.
Clients that do not recognize these messages ignore them. Future
`notification-actions.v1` messages reference the same opaque ID and a separately
scoped, 64-character action token. A `notifications.post` may contain up to four
actions with a 64-character title and `allowsReply` flag. macOS returns
`notifications.action` with the notification ID, action token, and an optional
reply of at most 4,096 characters. Each update replaces the action tokens for
that notification. Android rejects earlier tokens even when an action reuses
the same position. Android keeps the underlying `PendingIntent` on the phone.

Per-application forwarding filters are enforced on Android before payload
construction and are intentionally local settings rather than protocol state.
The optional macOS notification history is also local-only, off by default,
bounded to 200 items and seven days, and never synchronized to a peer.

In the current JSON transport, the notification payload is AES-GCM encrypted
and contains `packageName`, `applicationName`, `notificationId`, `title`, `text`,
and the Android post time in Unix milliseconds. Android excludes Bridgey's own
foreground notification, ongoing items, group summaries, secret notifications,
and empty content before encryption. The only ongoing items allowed are
authorized live calls. Android tags `CATEGORY_CALL` and CallStyle notifications
with a `callType` of `incoming`, `ongoing`, `screening`, or `unknown`. Mac
keeps these out of notification history. Missed calls follow ordinary filters.
Call controls use scoped action tokens for Telecom or app-provided actions.

### Find device (`find-device.v1`)

Either connected peer can send an encrypted `find.start` payload containing an
opaque `alertId`. The receiver plays a repeating local alert until either user
stops it. An encrypted `find.stop` with the same logical alert scope stops the
local sound. The receiver answers with encrypted `find.started` or
`find.stopped`, and only that acknowledgement changes the sender's displayed
state. All messages use unique message IDs and are accepted only inside an
authenticated paired session.

Android presents a separate ongoing find-device notification with a Stop
action while its alert is active. Stopping from that action, from either app,
or disconnecting stops the local alert; find-device state is never persisted
across sessions.

### Ping (`ping.v1`)

`ping.request` is a lightweight, one-shot presence alert and is intentionally
separate from Find Device. It carries an encrypted `{ "version": 1 }` payload,
uses a unique replay-protected message ID, and causes the receiving device to
play one short system sound. Android also shows a short local toast. The
receiver returns `ping.ack` with the request message ID, so the sender reports
delivery or a bounded five-second timeout instead of leaving an indefinite
status. Ping never starts a repeating sound and has no state to restore after a
disconnect.

### Calls from Mac (`calls.v1`)

macOS sends `calls.request` only when both peers advertise the `calls` feature.
Its AES-GCM encrypted JSON payload contains a single `number` string. The
receiver accepts only 3–15 decimal digits with an optional leading `+`; spaces,
parentheses, dots, and hyphens may be present for display formatting and are
removed before use. Letters, extensions, USSD strings, and other dial commands
are rejected. Each request has a unique replay-protected message ID and Android
accepts at most one request every three seconds.

Android answers with the same message ID using `calls.started`,
`calls.confirmation_required`, or `calls.rejected`. Confirmation mode is the
default and posts a local notification whose explicit action opens the system
dialer with `ACTION_DIAL`. Direct mode is a separate local opt-in that requires
`CALL_PHONE`. The independent call status and controls option requests
`READ_PHONE_STATE` and `ANSWER_PHONE_CALLS` to identify call state and execute
Answer, Decline, and Hang Up commands sent through authenticated notification
action tokens. The phone checks live call state again at execution time.
Answer and Decline require ringing. Hang Up requires an ongoing call.
VoIP notifications keep their own app actions. Bridgey uses the platform
telecom service and never starts a
number the platform identifies as an emergency number. It does not request
contacts or call-log access. Local feature policy is checked again immediately
before any side effect. Number content is not logged.

## Compatibility

Adding optional fields or message types is backward compatible. Changing field
meaning, authentication, or required behavior requires a new capability or
major version. JSON is a codec behind the envelope model; a future protobuf
codec must preserve IDs, types, correlation, and negotiated semantics.
