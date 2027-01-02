# Security policy and model

## Supported versions

Use the latest [release](https://github.com/singeol/bridgey/releases/latest) on both devices. See the [security notes for 0.11.0](https://github.com/singeol/bridgey/blob/v0.11.0/SECURITY.md) for the released clients. Security fixes are applied to the latest main branch. Avoid sensitive production workflows.

## Reporting a vulnerability

Until a private project security address is published, use GitHub's private
security advisory feature rather than a public issue. Include affected commit,
reproduction steps, impact, and any suggested mitigation. Do not include real
clipboard or notification content.

## Session establishment in 0.11.0

[Protocol v3](https://github.com/singeol/bridgey/blob/v0.11.0/docs/protocol.md) requires ephemeral P-256 and ML-KEM-768
on every route. Long-term device signatures
still use P-256. Protect the endpoint and check the first pairing code.
The hybrid construction has not received independent review. This remains an open security milestone.

Build 61 offers [one-session LAN compatibility](https://github.com/singeol/bridgey/blob/v0.11.0/docs/protocol.md#temporary-07-migration-from-build-61)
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
See [device checks](https://github.com/singeol/bridgey/blob/v0.11.0/docs/testing-remote-input.md).

## Threat model

The LAN is hostile. Attackers may advertise arbitrary mDNS records, observe and
modify traffic, replay frames, race connections, and exhaust resources. A
previously paired device may later be compromised. The operating system and its
secure key store are trusted; denial of radio/network service and a fully
compromised local OS are outside the model.

Security goals are mutual peer authentication, confidentiality and integrity in
transit, visible first-pairing consent, replay-resistant side effects, least
plugin privilege, and complete revocation of local trust.

## Earlier clients and planned hardening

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

Bridgey has no telemetry, advertising identifier, required account or remote
analytics. LAN features communicate directly between paired devices. A
self-hosted relay is optional and can observe connection metadata. Sharing
and remote control require a direct local connection. Sensitive
OS access requires explicit permission. Global and per-device switches gate
feature execution; permission-light features default on. Mac media control
defaults off and requires a locally selected player and Automation consent. Bridgey
does not weaken platform background/privacy controls to obtain clipboard or
notification data.

The earlier Keynote experiment on the development branch defaults off on macOS. Enabling it in Settings makes a
local, per-connection grant available for the connected phone. Only the Mac
user can request Automation consent. Each command must carry the active grant
and pass the session sequence check and rate limit. The Mac dispatches one
of four fixed slideshow events to running Keynote. Local Stop, disconnect,
and disabling the feature revoke the grant. Session start and stop appear in
the bounded local diagnostics with no grant, document name, or slide content.

Remote call requests are accepted only from an authenticated paired session,
are encrypted and replay-protected, and are subject to per-peer feature policy,
strict phone-number validation, and rate limiting. Android requires local
confirmation by default. The higher-risk direct-call path is a separate local
opt-in and never handles a platform-recognized emergency number directly.
