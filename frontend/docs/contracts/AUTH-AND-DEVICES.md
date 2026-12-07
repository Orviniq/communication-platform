# Authentication and devices

## Trust configuration

The application ships with one provisioned server origin and a private-CA trust anchor.
Users cannot bypass trust failures or enter arbitrary servers. Development configuration is
separate, visibly branded, and cannot be built as a production artifact accidentally.

- **Runtime transport trust (`dart:io`):** At runtime, all REST, attachment, and
  WebSocket traffic runs on `dart:io`, anchored exclusively to the provisioned private CA
  (`SecurityContext(withTrustedRoots: false)..setTrustedCertificatesBytes(certificateAuthority)`
  in `TransportSecurity.provisioned`). Both `DioRestClient` / `DioAttachmentTransport` (via
  `IOHttpClientAdapter`) and `PlatformSocketConnector` (via
  `IOWebSocketChannel.connect(customClient: ...)`) share this `HttpClient` factory with
  `badCertificateCallback` returning `false`. Dart does **not** perform runtime leaf SPKI
  pin verification (`app_configuration.dart` checks pin syntax at startup only).
- **Build-time pin checks and Android XML:** `tool/build_production_release.sh` checks the
  primary SPKI pin against the live host before building, and
  `tool/render_production_trust.sh` embeds the private CA and primary/backup SPKI pins into
  Android's `network_security_config.xml`, which governs Android's Java HTTP stacks and
  WebView (defence in depth) rather than `dart:io`.
- **Owner decision (ADR-076 D7):** Whether runtime SPKI pinning must also be enforced in
  Dart (or whether exclusive private-CA anchoring in `dart:io` suffices) remains an open
  owner decision.

## Bootstrap routing

*Corrected 2026-10-07 (server ADR-0020):* step 4 said a Web client, being
online-session-first, stayed at the connection gate. There is no Web client: the server
serves no browser surface, and the client's web target was removed on 2026-09-08
([The web target](../STATUS.md#the-web-target)).

1. Load trust configuration and protected storage. Any interrupted wipe recorded in the external `pending_wipe_v1` journal or erasure journal completes (or blocks access if retry fails) before inspecting stored identity or session state; ambiguous or foreign-server legacy stores are wiped before login proceeds.
2. If configuration is absent or invalid, show the blocking not-provisioned state.
3. Check `/api/v1/health` on the configured server only.
4. If unreachable with no usable identity, remain on the connection screen with Retry.
   With a verified owner's usable identity, open cached content in offline mode.
5. If a valid device session matches the store's canonical `(server_origin, user_id, device_id)` owner, renew if expired/due and enter the app while preserving local history.
6. Otherwise show Login; a remembered username from `authentication.login_hint.v1` is non-secret, scoped to the current verified owner, and may be prefilled.

## Registration

- Normalize username to lowercase for presentation consistent with the backend.
- Enforce the documented character/length rules locally for feedback; the server remains
  authoritative.
- Never probe username existence separately.
- After `POST /api/v1/auth/register`, show Pending Activation.
- "Check again" returns to Login with the username prefilled and requires the password
  again; there is no activation polling endpoint and the pending screen does not retain
  credentials.
- Password UI states clearly that the password authenticates the account and cannot
  recover cryptographic identity or message history.

## Login and first device

Login without a known live device ID returns register scope. Before registration, the
client generates the device Ed25519/X25519 identity and classical and ML-KEM-768
prekeys. It generates no MLS KeyPackage: a group is a set of pairwise sessions with no
group key material to upload
([`CLIENT_CONTRACT.md`](../../../docs/client/CLIENT_CONTRACT.md) §F). It calls
`POST /api/v1/me/devices` without `cross_sig` or `bundle_version`, and without
`keypackages`: `RegisterDeviceIn` has no such field and refuses an extra one. The `201`
response supplies the assigned `device_id` and one full-scope session token with its
`expires_in`.

For the first device, the client publishes the account identity, signs the canonical
bundle containing the assigned ID, sends `cross_sig` plus `bundle_version: 1` through
the prekey endpoint, uploads the recovery-protected key backup, and appends the first
device-log record. A later device registers unsigned, retrieves and unwraps the backup
with its new full-scope token, then cross-signs itself and appends the device-log change.
Until the cross-signature follow-up succeeds, the device remains in a resumable
"finishing secure setup" state and sensitive messaging stays withheld. The client never
sends a placeholder signature.

A failure before server registration keeps uncommitted keys in a resumable pending
state. The client persists the registration intent and generated public-key fingerprint
before sending the request. If the registration outcome is ambiguous, it does not erase
that state or blindly create devices until the account cap is exhausted; recovery must
reconcile unsigned devices by the same key fingerprint after a full-scope session is
obtained, revoke an orphan explicitly, and append the corresponding device-log changes.

## Returning device

Login supplies the stored device ID only when `readLoginHint()` matches the store's verified owner. A full-scope response resumes the session if it matches the store's bound `(server_origin, user_id, device_id)`. If the server treats the device as unknown/revoked and returns register scope, if a full-scope login assigns a different `device_id`, if a different user signs in without logging out first, or if the client shifts to a different `server_origin`, `CoordinatedAuthenticationSession.acceptLogin` triggers a serialized local wipe (`selfRevocation`, `ownerChange`, or `serverMismatch`) before binding the new owner; local message history and prior device private state are destroyed permanently and never reused or relabeled.

## Token handling

There is one token. Login (`POST /api/v1/auth/login`) and device registration
(`POST /api/v1/me/devices`) each answer a session token (`token` and `expires_in`), and
`POST /api/v1/auth/renew` answers another of the same kind when called with a full-scope
session token in the `Authorization` header and no body.
The server issues no second credential to hold, so there is no pair to keep in step, no
rotation, and no route named `refresh` — server-side ADR-0023 retired all three, and
[ADR-068](../architecture/decisions/068-session-token.md) records what that costs this client.
*Corrected 2026-10-07 (ADR-083):* this section said a decision that could end a session
read the durable row instead of the cached token, because that row is shared with every
other delivery owner in the process (ADR-050). That read, `SessionTokenStore.readDurable`,
had no caller after ADR-068 deleted the rotation repair, and ADR-083 deleted it.
*Corrected 2026-10-07 (server ADR-0020):* it also said the Web stored token material under
the origin's non-extractable wrapping key. There is no Web client: the server serves no
browser surface, and the client's web target was removed on 2026-09-08
([The web target](../STATUS.md#the-web-target)).

- Android stores the session token encrypted under a Keystore-wrapped storage key. It is
  the credential itself, not a placeholder: nothing retires it, and a token outlives a
  cold start, so a restore returns a token that is ready to use.
- The token is cached in memory per isolate to spare an ordinary request a SQLCipher read.
  A read answers from that copy, else from the session row and keeps what the row held.
  The coordinator takes the token from that read for every decision, one that could *end*
  a session included. The row is shared with every other delivery owner in the process and
  each caches its own copy, so a renewal by one leaves another's copy as it was, and that
  token still works: nothing retires a token (ADR-083).
- Dio authentication, proactive renewal, retry, logout, and WebSocket reconnect share one
  token coordinator.
- A session token is renewed from half its lifetime, behind the request that finds it due,
  because `POST /api/v1/auth/renew` refuses a token past its `exp`. The lifetime is the
  issuing answer's `expires_in`, stored beside the token (ADR-085; [Token lifecycle](../architecture/SYNC.md#token-lifecycle)).
- A renewal carries its token in the `Authorization` header and sends no body. It writes
  nothing and moves no generation, so it is safe to repeat: a renewal whose answer was
  lost costs a retry rather than the session, and two that race simply produce two working
  tokens.
- A renewal that cannot be read is the server's fault, not a refused token, and the live
  session survives it. Only a logout, a device revocation, a deactivated account, or an
  account erasure ends a token before its own expiry.
- Tokens and decoded claims never enter logs or crash reports.
- Logout posts the current session token when possible, then wipes locally even if the
  network request fails. It advances the device's token generation, so every outstanding
  token of that device dies at once.

## Account erasure

`DELETE /api/v1/me` is the one irreversible route the API offers, and the only
authenticated one that asks for a password. The client sends the typed password in the
body and retains it nowhere: not stored, not cached, not logged.

Each explicit submission presents the current session token once. The transport never
renews, replays, or handles revocation on behalf of this route. The use case reads the
published error code and the retry header.

- `204` confirms server erasure as soon as the response arrives. The client blocks protected
  access, drops credentials, and runs the cryptographic wipe.
- `401 invalid_credentials` leaves the session active and counts toward the password warning.
  The server owns the actual count.
- `401 token_revoked` ends the session and runs the revocation wipe. Server erasure is
  unknown on a first response. The client can infer erasure on an explicit retry when the
  same live session lost the response to an earlier dispatched erasure request. It keeps
  this provenance in memory across dialog reopens and clears it on definitive refusal,
  completion, or session change.
- `429 throttled` leaves the session active and uses `Retry-After` for the wait.

Five wrong passwords on a username inside fifteen minutes lock it for fifteen on this
route and on `POST /api/v1/auth/login` alike, so a user locked here cannot sign in on any
device until it lifts. The screen says that and explains that other people's copies of
messages survive erasure.

The sign-in screen shows the server outcome and offers a local retry if cleanup fails.
The Android installation keeps a status-only cleanup journal outside the encrypted store.
Bootstrap can reach the cleanup action offline. Restoration and new sign-ins wait for
cleanup, so an older obligation cannot wipe a newly signed-in account. Erasure teardown
and cleanup retry send zero requests to `POST /api/v1/auth/logout`.

## Linked devices

The Linked Devices screen uses `GET /api/v1/me/devices` with ETag caching. Labels are decrypted
locally. Removing a device requires confirmation and calls DELETE. Removing this device
transitions directly to revoked cleanup.

Peer device lists also use ETags covering both the live set and device-log head, and the
identity read uses one covering the four public key fields and the version. Before
use, every device bundle is verified against the peer's out-of-band-confirmed master key,
fetched from `/api/v1/users/{user_id}/identity`, and the paged
`/api/v1/users/{user_id}/devicelog` must extend the last verified head. A legitimately
cross-signed addition does not invalidate master-key verification. Invalid/unsigned
devices are withheld; master-key change or log fork blocks sensitive operations.
Unknown/foreign/revoked IDs are treated identically in UI to avoid exposing server
existence distinctions. (Currently `ClientAuthenticationService.confirmOutOfBand` records
one-sided peer verification and `SafetyNumberPage` displays `CP-SAFETY-V1`; under
[`CLIENT_CONTACTS_AND_TRUST.md`](../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md) §4–§5,
`CP-CONTACT-V1` and mutual verification (`MUTUAL`) are required for direct conversations.)

A device that has not cross-signed itself is listed as `cross_sig: null` beside
`bundle_version: 0`, the version the server stores until the follow-up `PUT` names one. That
pair, and only that pair, is an unsigned device, on the peer routes and on this account's own
list alike: it is read with no version. A signature below version 1, no signature past version
0, and a version that is negative, null, missing or not an integer are malformed answers. On the
peer routes, the list holding an unsigned device is refused as `invalidDevice` rather than the
answer as malformed ([ADR-081](../architecture/decisions/081-unsigned-device-state.md)). This account's own list is read for enrollment,
including the reconcile of an ambiguous registration, which looks for exactly such a device, and
for Linked Devices and the own device log ([ADR-084](../architecture/decisions/084-pending-device-log.md)).

### This account's live set and the log

Linked Devices and every own device-set change require the live set the server lists for this
account to be the set its head log record covers. A record carries only the hash of that set,
so the client asks the core whether a candidate built from the list is the set the signed head
covers. The list is:

- **authenticated** when the head covers it exactly;
- **pending** when the head covers it with changes to at most two devices undone: a device
  dropped, because no record covers it yet (it registered or cross-signed after the head, or a
  signed removal names it and its `DELETE` has not landed), or a signed device put back
  unsigned, because an earlier append covered it before it cross-signed. A pending list is
  refused with `policyBlocked`, stores nothing and leaves the global posture as it is: the
  refresh keeps the rows it has, and a removal does not start;
- **a fork** otherwise, which latches `deviceLogFork` with `liveSetMismatch`. That covers a
  logged device gone with no record, a changed identity key or registration id, a changed
  signature or version on a device the head covers signed, and a third device in flight.

A list whose head number differs from the chain the client has just verified is a conflict to
read again, not a fork. A prekey rotation, which uploads a new signature and version before its
append, still latches if another device checks inside that gap ([ADR-084](../architecture/decisions/084-pending-device-log.md)).

### Verifying a fan-out in one call

A send verifies its recipients — every peer it is for, and this account for its own other
devices — with one `POST /api/v1/peers`, and as many more as its 64-peer ceiling makes it
([ADR-080](../architecture/decisions/080-batched-peers.md)). The answer is the bytes the per-user identity and device-list reads
serve, so each peer's answer goes through the checks above unchanged; what the route removes is
round trips, never a check. The device log is still read page by page, and only for a peer whose
head moved.

- **`unchanged` is a shape, decided by its presence.** It answers a tag the request carried and
  carries no body: the stored identity, device list and head stand, exactly as a `304` from the
  device-list read does, and are verified again. Its value is always `true`; any other value,
  a body beside it, or a tag other than the one sent is a malformed answer.
- **Answers are matched to requests by `user_id`.** A user that does not exist, is not activated
  or was deactivated is left out, and the route does not say which. A peer left out, or one with
  no published identity, is what the per-user identity read answers `404` for, and is blocked as
  that `404` is: `identityUnavailable`.
- **The three tags stay apart.** The identity read's `ETag` is stored as `identityEtag` and sent
  only to that route. It covers the identity alone, so it is written beside whichever identity
  is stored, and the batched answer carries it inside its identity, beside its own tag. The
  device list's is stored as the record's `etag` and sent only to that route; the batched
  read's is stored as `peerStateEtag` and sent only to it. Each of those two vouches for the
  stored state it was read with, so a read by one route keeps the other route's tag only when
  it left the stored identity, device list and head exactly as they were. A refused record
  sends none of the three.

The per-user routes are not deprecated and still serve every single-peer path: a safety number,
a `stale_devices` refresh, the prekey claim's re-resolution, the sender of an inbound envelope,
session repair, and voice.

### No peer cache

Nothing remembers what the server said about a peer between two resolutions
([ADR-082](../architecture/decisions/082-fresh-peer-resolution.md)). Every resolution asks the server, so a send is verified against the
state its recipients hold when it is made, and a safety number or a `stale_devices` refresh
reads exactly what a fan-out reads. The authentication service is composed against the network
repository itself, with nothing between them that could answer from memory.

What a repeat read saves is the body, never the request:

- **The identity read is conditional.** It sends the tag stored beside the identity as
  `If-None-Match`. A `304` stands for that stored identity, which is verified again exactly as
  a `200` would be, and a `304` to a read that carried no tag is refused. An identity that was
  never published is `404 not_found` whatever the header holds, because there is no tag for a
  row that does not exist, and it blocks the record as `identityUnavailable`.
- **The device list is conditional** on its own `ETag`. A `304` stands for the stored list and
  head, which are verified again.
- **The batched read answers `unchanged`** for each peer whose tag still holds.
- **The device log is read page by page,** and only for a peer whose head moved.
- **A prekey claim is a request every time.** It consumes one-time prekeys, so it is never
  replayed and never shared between callers.

Until ADR-082, a thirty-second cache answered repeated per-user reads from memory
([ADR-065](../architecture/decisions/065-peer-read-cost.md)). It existed because a fan-out cost three reads for each recipient.
ADR-080 made a fan-out one call, and what the cache still saved, the second re-read of a peer on
the claim path, did not pay for a send sealed to state nobody had checked again.

## Prekey and key-package policy

Concrete low/target watermarks are configuration constants below the classical cap of
200 and ML-KEM cap of 100. The crypto core generates material; a maintenance use case
uploads it only for the current device. Signed classical/PQ prekeys rotate on schedule
and after suspicion of compromise, atomically with a fresh device `cross_sig` and
incremented `bundle_version`. Failed signature or cross-signature verification blocks
session setup. No KeyPackage is generated or uploaded: the server serves no MLS.

A routine prekey rotation does not reset the contact's confirmed master key only when
the user/device ID, `ik_pub`, and registration ID are unchanged, the new classical/PQ
prekey signatures and device `cross_sig` all verify, `bundle_version` increments by
exactly one, and the device log extends to the new canonical live-set hash. A peer that
observes the prekey PUT before its separately appended log record treats the state as a
temporary security block and retries; it does not persist a fork alarm. Any other
cross-signature change remains a blocking safety-number change requiring explicit
out-of-band resolution.

## Recovery

Recovery requires the server key-backup blob and user-held recovery secret. The client
performs Argon2id and authenticated decryption locally. A wrong secret produces a generic
local failure. The `CPKBV001` blob restores the account UUID and the three cross-signing
private keys (`master`, `self_signing`, `user_signing`) only (`encrypt_backup` in
`native/crypto_core/src/enrollment.rs`); it carries no peer attestations, no contact
list, and no history key or server history. There is no server check/reset and the UI
never suggests one.

Message history arrives only from an existing online, cross-signing-authorized device
over ordinary per-device envelopes. Without one, the new device starts with no history.
Pairwise sessions start fresh, and a group reaches the device when one of its members sends
it the group's current control state; nobody removes and re-adds it. The UI separates
`identity recovered`, `waiting for existing device`, `history transferring`, `groups arrive
from their members`, and `ready`.

## Error mapping

Transport and backend error codes map to typed application failures. Required UX cases
include invalid credentials, inactive account, username taken, rate limited, scope
forbidden, device cap, revoked token/device, stale version, unreachable server, trust
failure, `identity_required`, unsigned/invalid device, master-key change, device-log
fork, missing PQ material, mailbox gap, malformed server response, and unsupported
protocol.

Backend error detail is safe for diagnostics only after redaction; UI uses reviewed
localized messages rather than displaying arbitrary server strings.

## API references

- [Accounts API](../../../backend/accounts/API.md)
- [Devices API](../../../backend/devices/API.md)
- [Vault API](../../../backend/vault/API.md)
