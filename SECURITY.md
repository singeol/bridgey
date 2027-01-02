# Security policy and model

## Supported versions

Bridgey 0.11.0 is the latest release. Use the matching Android and Mac apps.
The protocol is still undergoing validation. Avoid sensitive production workflows.

## Reporting a vulnerability

Until a private project security address is published, use GitHub's private
security advisory feature rather than a public issue. Include affected commit,
reproduction steps, impact, and any suggested mitigation. Do not include real
clipboard or notification content.

## Session establishment in 0.11.0

[Protocol v3](docs/protocol.md) requires ephemeral P-256 and ML-KEM-768
on every route. Long-term device signatures
still use P-256. Protect the endpoint and check the first pairing code.
The hybrid construction has not received independent review. This remains an open security milestone.

Build 61 offers [one-session LAN compatibility](docs/protocol.md#temporary-07-migration-from-build-61)
with saved 0.7 peers for up to 30 days after its first launch. This requires
explicit approval on the updated device and uses the original encrypted
session without post-quantum protection. For hybrid protection, update both
devices before reconnecting. The first verified hybrid session retires the
option for that peer. Failed connections never trigger a protocol change.

## Screen sharing and remote control

Build 58 adds view-only sharing. Every session requires consent and ends
when the connection closes. When sharing a display, visible notifications
from other apps can appear in the stream. In build 62, select a single
Mac window to limit capture. Opening the Android invitation still requires
an explicit tap to start viewing. From build 64, a trusted Mac opens
a phone share automatically when the first frame arrives. Make sure the
Mac is in a private place before starting the share.

Build 59 adds a separate, default-off permission for a trusted phone to
control the Mac over LAN. Both features are unavailable over Bluetooth
and Relay. A screen-sharing session alone grants no input privileges.

### Control from Mac since build 64

On Android 14 or later, the phone user can separately approve direct
taps and swipes from the paired Mac for one full-screen LAN projection.
Android Accessibility must be enabled locally. The service uses gesture
dispatch and the foreground package name during control to suppress
input in Bridgey and known system surfaces. It cannot retrieve the
window tree. It does not record or transmit app names through the input
protocol. Shared pixels can still contain private information.

Treat the Mac operator as able to act in any visible app. The package
filter cannot identify every sensitive dialog or vendor-specific screen.
Do not enter passwords, handle payments or open sensitive content while
control is active. Stop sharing on the phone or lock it to end control.
The system accessibility switch can remain enabled, but a new session
requires fresh approval. Revoke the service in Android Accessibility
settings when no longer needed.

Remote control can affect the focused app and other windows. Grant access
only to a phone you trust. Stop on the Mac or press Control-Option-Escape
to revoke that phone's grant. The Mac keeps a local record of sessions and
refused starts, including device, times, reason and counts. It excludes
typed text, key names and pointer positions. The log retains up to 500
entries and prunes entries older than 30 days when loaded or updated.
See [device checks](docs/testing-remote-input.md).

## Historical testing build 48

Both clients must support the new handshake. Discovery hides the configured
device name and replaces the clear installation identifier with a rotating
alias and recognition hint. This limits passive disclosure. It does not conceal
IP addresses, hostnames, Bluetooth metadata or timing. Known peers can still
recognize the hint. A relay operator can observe connection metadata. Review
[the wire format](docs/protocol.md) and check the first pairing code on both
screens. This experimental build has not been independently audited.

## Threat model

The LAN is hostile. Attackers may advertise arbitrary mDNS records, observe and
modify traffic, replay frames, race connections, and exhaust resources. A
previously paired device may later be compromised. The operating system and its
secure key store are trusted; denial of radio/network service and a fully
compromised local OS are outside the model.

Security goals are mutual peer authentication, confidentiality and integrity in
transit, visible first-pairing consent, replay-resistant side effects, least
plugin privilege, and complete revocation of local trust.

## Current transport and planned hardening

The native 0.5/0.6 clients use bounded newline-delimited JSON over TCP and
application-layer AES-GCM for feature payloads. They do **not** currently use
TLS or WebSockets. Ephemeral P-256 ECDH/HKDF establishes a session key; HMAC
confirmation and signed transcripts bind the stored long-term peer identity.
Routing headers and some acknowledgement/heartbeat messages are not encrypted.
Replay caches are bounded and session-local. This is not a claim of independent
cryptographic audit or a complete active-network-attacker defense.

The following items describe the target security design; in particular TLS,
persistent replay handling, authenticated key rotation, and comprehensive
resource/rate limits are not all implemented. See the current-wire section of
`docs/protocol.md` and automated coverage in `docs/security-testing.md`.

## Target design

- Generate a long-term P-256 signing/authentication key per installation using
  Android Keystore or macOS Keychain/Secure Enclave where available. Private
  keys are non-exportable when the platform supports it.
- Pair with ephemeral P-256 ECDH, HKDF-SHA-256, transcript binding, and a
  six-digit code confirmed on both screens. Use platform cryptographic APIs and
  constant-time comparisons; never implement primitives locally.
- After pairing, use TLS 1.3 where available and pin the peer's long-term public
  key (SPKI SHA-256), rather than trusting mDNS names or the public Web PKI.
- Authenticate the full pairing transcript before persisting trust. TLS session
  resumption must remain bound to the same pinned identity.
- Generate unpredictable message IDs. Keep a bounded replay cache per peer and
  make state-changing handlers idempotent. Reject expired pairing messages and
  impossible protocol transitions.
- Apply frame, string, queue, transfer-size, rate, and connection limits before
  expensive decoding or allocation. Stream file bytes and verify their declared
  SHA-256 before completion.
- Treat clipboard, filenames, and notification data as sensitive. Production
  logs contain only redacted IDs and state transitions; no payload bodies,
  derived keys, verification codes, tokens, or full fingerprints.

The verification code protects first pairing from an active MITM only when the
user actually compares both displays. The UI must not offer a one-sided or
automatic confirmation path.

## Revocation and rotation

"Forget device" deletes its pinned key, permissions, replay state, resumable
sessions, and pending transfers, then closes the connection. Re-pairing is
required afterward. A compromised paired peer can access only capabilities the
user granted until it is revoked.

Key rotation is an authenticated protocol operation signed by both the old and
new keys and explicitly surfaced to the user. If the old key is unavailable,
rotation is not allowed: forget and pair again. Local identity reset invalidates
all pairings.

## Privacy defaults

There is no telemetry, advertising identifier, required account or remote
analytics. LAN features communicate directly between paired devices. The
connectivity preview adds an optional [self-hosted relay](relay/README.md).
The default configuration never contacts a relay. Users must pair locally
first, provision a host on Mac and approve it on Android. A configured
server can observe connection metadata and cause denial of service. The
server access token is independent of the pair’s frame encryption key.
Removal is local to each device. Clear settings on both and rotate the code
after a suspected exposure. See the [preview protocol](docs/protocol.md#connectivity-preview).

Sensitive OS access requires explicit permission. Global and per-device switches gate
feature execution; permission-light features default on. Mac media control
defaults off and requires a locally selected player. Music and Spotify use
Automation. On macOS 27.3 and later the permission request and checks target
Yandex Music specifically. Earlier systems grant system-wide Accessibility
access. Only a local button can prompt. Bridgey targets the running app by bundle ID and
process ID, limits the search to a named player region and operates only
the Previous, Play/Pause and Next buttons. It never sends keystrokes to
Yandex Music. The paired phone cannot choose an app, supply UI selectors or
trigger the permission prompt. The Yandex Music notification contains only
the player name and controls.
Android publishes Music and Spotify metadata to the system media session
while connected with media enabled. It may appear on the lock screen. Bridgey
does not weaken platform background/privacy controls to obtain clipboard or
notification data.

Remote call requests are accepted only from an authenticated paired session,
are encrypted and replay-protected, and are subject to per-peer feature policy,
strict phone-number validation, and rate limiting. Android requires local
confirmation by default. The higher-risk direct-call path is a separate local
opt-in and never handles a platform-recognized emergency number directly.
