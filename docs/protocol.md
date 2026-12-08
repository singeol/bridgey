# Bridgey Protocol v1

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

`pairing.cancel` ends the current session. While connected, each client sends
an unencrypted `heartbeat.ping` every ten seconds and answers with
`heartbeat.pong` carrying the same `messageId`. Once a peer has sent either
heartbeat message, 30 seconds without any message from it closes the session.
Older peers that never send heartbeats are not timed out.

## Version 1 compatibility contract

Status: proposed for review. It describes what the 0.6 clients already do and
is meant to be frozen at 1.0. It covers the native newline JSON transport
above, not the future WebSocket envelope described later in this document.

The machine-readable list of every message kind is
[`protocol/messages.json`](../protocol/messages.json): direction, gating
feature keys, whether the payload is encrypted, envelope fields, payload fields
with their bounds, replies, and the transport limits. The Android
`ProtocolContractTest` and macOS `ProtocolContractTests` scan each client's
sources for message kinds that are sent or dispatched and fail when a kind is
missing from that file, or when the file lists a kind a client does not use.
They also check that the file's feature keys match `BridgeyFeature` and
`featureEnabledByLegacyPeer`, and that every listed kind is described in this
document.

Both clients decode the shared golden vectors in
[`protocol/test-vectors/protocol-v1.json`](../protocol/test-vectors/protocol-v1.json)
(valid and invalid frames, `features.update`, `battery.update` and
`clipboard.rich` payloads) and must reach the same result for each.
`ProtocolFuzzTest` and `ProtocolFuzzTests` feed random bytes and mutated,
truncated, oversized and deeply nested frames, wrong types, unknown kinds and
replayed IDs to the frame reader and the payload decoders. They run a fixed
number of cases from a fixed seed; set `BRIDGEY_FUZZ_ITERATIONS` and
`BRIDGEY_FUZZ_SEED` for longer or different runs.

What 1.0 freezes:

- Framing: one UTF-8 JSON object per line ended by LF, at most 65,536 bytes per
  frame before decoding and at most 32 levels of nesting (the outer object
  counts as one). One CR right before the LF is ignored. Frames are strict
  RFC 8259 JSON: no comments, single quotes, unquoted names, trailing commas,
  trailing text, or unpaired surrogate escapes. Both clients run the same
  strict check before parsing, so they accept exactly the same frames.
- Envelope: `kind` (1 to 64 bytes) and `sessionId` (at most 128 bytes, empty
  only in a `pairing.cancel` sent before the session ID is known) are required
  strings; the other envelope fields in `protocol/messages.json` are optional,
  and each has one type. `sequence` is an integral JSON number within
  plus or minus 2^53 - 1; `1.0` and `1e2` count as integers. An empty or null
  optional string counts as absent. An oversized or unterminated frame,
  invalid UTF-8, a frame that is not a strict JSON object or is nested too
  deeply, a missing `kind` or `sessionId`, or an envelope field of the wrong
  type closes the session before any message is dispatched.
- Every message kind in `protocol/messages.json`: its direction, envelope
  fields, payload fields, their types and bounds, and its meaning.
- Pairing and encryption as described in this document and in `SECURITY.md`.

Rules:

1. Unknown kinds are ignored. A receiver drops a message whose `kind` it does
   not know and keeps the session. This is what lets a newer client add a
   message without breaking an older peer.
2. Unknown fields are ignored, in the envelope and in payloads. New fields are
   optional. A field never changes its type or meaning; a different meaning
   needs a new field or a new kind.
3. Feature negotiation gates every new message. Each peer sends a complete
   `features.update` map after pairing and whenever local policy changes, and
   every value in that map is a boolean. Receivers ignore keys they do not
   know, whatever their value, and keep the previous state when the payload
   `version` is not 1. The original keys (`clipboard`,
   `files`, `notifications`, `battery`, `find_device`) must be present. Every
   later key is optional, a missing key means `false`, and clients list it in
   `featureEnabledByLegacyPeer` as disabled so a peer that predates it never
   receives its messages. A sender does not send a gated message unless both
   peers report its key as `true`. A receiver that has the feature turned off
   answers with the feature's rejection (`clipboard.rejected`,
   `files.rejected`, `calls.rejected`) when one exists and otherwise ignores
   the message; it may resend `features.update` to repair the sender's state.
4. Bounds are part of the contract. A receiver accepts everything within the
   bounds listed for a message, and a sender never exceeds them. Raising a
   bound, changing a payload `version`, or changing required behaviour needs a
   new feature key, so an older peer is never sent something it would reject.
5. Malformed is not unknown. Inside a known kind, a payload that fails
   decryption or validation closes the session, except `quick.request`,
   `quick.result`, and `media.state`, which are dropped. Feature-specific
   rejections, such as an invalid phone number answered with `calls.rejected`,
   keep the session.
6. Replay protection is per session. Encrypted messages with a `messageId` go
   through a window of the most recent 256 accepted IDs, oldest evicted first;
   a repeated ID has no effect. `quick.request` also carries a per-feature sequence that must
   increase. Every session has its own key, so nothing replays across sessions.
7. Retiring a key: stop sending its messages and advertise the key as `false`
   for at least one release, then stop advertising it. Receivers keep ignoring
   its messages, and the key and its kinds are never reused with another
   meaning.
8. A change to framing, authentication, or behaviour required of every peer is
   a new protocol version and needs negotiation before use (see Session
   negotiation below). Until then the protocol is version 1.

To add a message: describe it in this document first, add one entry to
`protocol/messages.json`, add golden vectors for a new payload to
`protocol/test-vectors/`, and gate it with a new feature key unless it only
answers a message that already has one. The contract tests then pass on both
platforms only when both clients use the new kind.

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
version 1 payload contains a boolean map for `clipboard`, `files`,
`notifications`, `battery`, `find_device`, `ping`, `calls`, `links`, `media`,
and (since 0.7) `presentation`. A UI action is
available only when both peers report the corresponding feature as enabled. Clients
predating this message are treated as enabling the original v1 features for
compatibility; the later `calls`, `ping`, `links`, `media`, and `presentation` features are disabled unless a peer
advertises them explicitly.
Clients ignore unknown keys. The folder transfer proposal reserves `folders`.
Clients advertise it only when they implement folder transfers.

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
- `media`: Android → Mac, only `toggle`, `pause`, `next`, `previous`, `seek`
  (integer seconds 0…604800), `volume` (integer 0…100). The Mac must locally
  opt in and select running Music or Spotify. Commands map to fixed player
  AppleScript instructions, never received source code or a remote shell.
  Automation failures and a busy player are reported as rejected. Accepted
  means the player command completed, not that a particular track must exist.
- `media.state`: Mac → Android; `version`, `player`, `title`/`artist` (256
  characters each), boolean `playing`, integer `position`/`duration`
  (0…604800), `volume` (0…100), bounded `detail`. Optional base64 `artwork`
  contains at most 16 KiB JPEG, at most 128×128 pixels. The receiver validates
  both encoded size and decoded dimensions before allocating a bitmap.

### Keynote remote (native 0.7)

Android advertises the optional `presentation` feature when local policy
allows it. macOS advertises it only after the user grants the connected phone
control in the Bridgey panel. That encrypted `features.update` also carries
`presentationGrant`, a fresh UUID string for this grant. A missing feature
or grant disables the Android controls. Each grant ends on local Stop,
policy disable, or disconnect.

Android sends `quick.request` with feature `presentation`, the grant string
in `value`, and one of `start`, `previous`, `next`, or `stop` in `action`.
The existing sequence, request ID, result, and timeout rules apply. macOS
checks the current grant and both feature policies before each dispatch and
allows one command per 250 ms. A positive result means the Mac dispatched
the Apple event to running Keynote. Keynote controls slide builds and playback.
The phone's `stop` ends the slideshow. The Mac's Stop Remote revokes control.

Music artwork comes from player automation, not filesystem browsing; it is
optional and may be unavailable. Spotify artwork is not downloaded. Metadata
refreshes after commands/settings changes and on the ten-second heartbeat.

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

Sending several files does not add messages. The sender keeps a local queue and
offers one file at a time; the next `files.offer` follows only after the
previous transfer completes, fails, or is cancelled. Each queued file has its
own transfer ID, so cancelling or retrying one file does not affect the others.
Waiting files never reach the receiver, which therefore applies its limits and
feature policy to every file separately.

Receivers resolve name conflicts deterministically and never overwrite an
existing file. macOS uses Finder-style numbering (`photo.jpg`, `photo 2.jpg`,
`photo 3.jpg`) and also treats a name as taken while its `.bridgey-part` file
exists. Android lets `MediaStore` choose a unique name in `Download/Bridgey`,
which appends a number such as `photo (1).jpg`.

Version 1 does not resume a partial file stream. If a connection is interrupted,
the receiver deletes its pending partial file and both clients mark the transfer
as interrupted. A user-initiated retry creates a new transfer identifier,
recomputes the digest, and sends the file again from byte zero.

The Android v1 receiver writes through `MediaStore` to `Download/Bridgey` with
`IS_PENDING` set until verification, so partial files are hidden and deleted on
failure without requiring broad storage access.
Either peer can send `files.cancel` with the transfer ID. The sender stops
reading and sending chunks, while the receiver closes and deletes its partial
file. Cancellation is idempotent, is answered with `files.cancel.ack`, and
leaves the authenticated session usable.
For Mac-to-Android transfers, Android sends cumulative `files.chunk.ack`
messages and macOS keeps at most 64 chunks (1.5 MiB) unacknowledged. This bounds
memory and cancellation latency without limiting throughput to one network
round trip per chunk.
An offer repeats its transfer ID in the outer session message so a receiver
whose local file policy is disabled can return `files.rejected` without
decrypting or accepting the offer. It then resends `features.update` to repair
stale UI state on the sender.

### Folders (`folders`)

A folder transfer sends a directory tree as one unit and reuses the file
stream above for its contents. It is offered only while both peers report
`files` and `folders`. The messages are direction-neutral; the current clients
send folders from macOS to Android.

Folder payloads are AES-GCM encrypted, carry `version: 1` and a lowercase UUID
`folderId`, and are accepted only in the connected session after the replay
check. Plaintext is limited to 32 KiB. `folders.offer`, `folders.rejected`,
`folders.cancel` and `folders.cancel.ack` repeat the folder ID in the outer
`transferId`. As with files, a receiver whose local policy disables files or
folders answers an outer-only `folders.rejected` without decrypting the offer
and resends `features.update`; `folders.cancel` and its acknowledgement are
outer-only like `files.cancel`.

1. The sender sends `folders.offer` `{version, folderId, name, fileCount,
   folderCount, totalSize, pageCount}`, then `pageCount` (1 to 64)
   `folders.manifest` pages `{version, folderId, page, entries}` in order
   without waiting. A page holds at most 256 entries, each `{type: "dir",
   path}` or `{type: "file", path, size}`. An entry's index is its position
   across all pages. Senders list a directory before its contents.
2. The receiver validates the complete manifest before writing anything:
   `name` and every path component are 1 to 255 UTF-8 bytes, are not `.` or
   `..`, and contain no `/`, NUL or other control character (U+0000 to U+001F,
   U+007F); paths are relative, joined with `/`, at most 32 components and
   1,024 UTF-8 bytes; every entry's parent is the folder itself or a `dir`
   entry listed earlier; no path repeats; there are 1 to 10,000 files and at
   most 2,000 folders, each file is at most 10 GB, at most 1 TiB in total, and
   the counts and total match the offer. Only one incoming folder is active per
   session.
3. Within 15 seconds of the last page the receiver answers `folders.accept`
   `{version, folderId, name}` with the local folder name, or an encrypted
   `folders.rejected` `{version, folderId, code}` with `policy`, `unsupported`,
   `busy`, `invalid_manifest`, `limit_exceeded`, `insufficient_space` or
   `io_error`. A rejection leaves the session open; pages for a folder that is
   not being collected are ignored.
4. Each file entry is then sent as a normal file transfer, one at a time in
   manifest order. The encrypted `files.offer` adds `folderId` and `entry`. The
   receiver accepts it only while that folder is active, when `entry` is a
   `file` entry after the previous one, `name` equals the entry's last path
   component and `size` equals its manifest size. A sender may skip a file it
   cannot read. Paths are never taken from `files.offer` itself.
5. The sender ends with `folders.complete` `{version, folderId, sentFiles}`.
   The receiver answers `folders.result` `{version, folderId, savedFiles}` and
   forgets the folder.

Either peer may send `folders.cancel`; the sender also cancels the file in
progress with `files.cancel`. Files already saved stay and the partial file is
deleted. A disconnect ends the folder transfer. Version 1 does not resume: a
retry sends the whole folder again as a new folder.

Conflict handling is deterministic and never overwrites or merges. A received
folder is always saved as a new folder in the receive directory; when its name
is taken, the receiver uses the first free numbered name (`Photos (1)`).
Inside the new folder each name is made safe for local storage (NFC, `"`, `*`,
`:`, `<`, `>`, `?`, `\`, `|` and control characters become `_`, leading spaces
and trailing spaces and dots are removed, at most 200 UTF-8 bytes with the
extension kept). When two siblings then match ignoring case, the later one in
manifest order gets the first free number (`photo (1).jpg`, `Album (1)`).

Android saves received folders through `MediaStore` under
`Download/Bridgey/<folder>/` with `IS_PENDING` set on each file until it is
verified, so no storage permission is needed. MediaStore stores files only, so
empty folders are not created on Android. The macOS sender skips hidden items,
symbolic links, special files and partial `.bridgey-part` files, and anything
outside the limits above, and does not send a folder without files.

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
reply of at most 4,096 characters. Android executes only tokens retained for the
still-active source notification; arbitrary `PendingIntent` data never crosses
the transport.

Per-application forwarding filters are enforced on Android before payload
construction and are intentionally local settings rather than protocol state.
The optional macOS notification history is also local-only, off by default,
bounded to 200 items and seven days, and never synchronized to a peer.

In the current JSON transport, the notification payload is AES-GCM encrypted
and contains `packageName`, `applicationName`, `notificationId`, `title`, `text`,
and the Android post time in Unix milliseconds. Android excludes Bridgey's own
foreground notification, ongoing items, group summaries, secret notifications,
and empty content before encryption. A `CATEGORY_CALL` notification may include
`callType` with one of `incoming`, `ongoing`, `screening`, or `unknown`; calls
are the only ongoing notifications forwarded. Call controls reuse the same
scoped notification action tokens and therefore exist only when the Android
phone application supplies the corresponding `PendingIntent`.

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
`CALL_PHONE`; the same local call-integration opt-in requests
`READ_PHONE_STATE` and `ANSWER_PHONE_CALLS` to identify call state and execute
Answer, Decline, and Hang Up commands sent through authenticated notification
action tokens. Bridgey uses the platform telecom service and never starts a
number the platform identifies as an emergency number. It does not request
contacts or call-log access. Local feature policy is checked again immediately
before any side effect. Number content is not logged.

## Compatibility

The native transport follows the Version 1 compatibility contract above. For
the future envelope, adding optional fields or message types is backward
compatible. Changing field meaning, authentication, or required behavior requires a new capability or
major version. JSON is a codec behind the envelope model; a future protobuf
codec must preserve IDs, types, correlation, and negotiated semantics.
