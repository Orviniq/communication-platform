# Synchronization engine

## Goals

The sync engine turns at-least-once REST/WebSocket delivery into exactly-once logical
application, preserves offline sends, and converges devices without treating volatile
signals as durable truth.

## Connection state machine

```text
booting -> unreachable
   |
   v
anonymous -> register_scope -> registering_device -> full_session
                                              |
                                              v
                    refreshing <-> connecting_socket
                                              |
                                              v
                      draining <-> online <-> reconnecting
                                              |
                                              v
                                   revoked / signed_out
```

States and transitions are explicit domain values. UI text is derived from them. No
boolean combination such as `isLoading && !hasToken` defines authentication behavior.

## Startup sequence

*Corrected 2026-10-07 (server ADR-0020):* step 5 said a future Web client sent a first
`auth` frame within a backend deadline. The server removed that frame and its deadline:
the `/ws` gateway has one handshake path, the `Authorization` header, and ADR-069 records
the socket surface this client retired with them.

1. Load provisioned trust configuration and open protected local storage.
2. Validate local schema and key handles.
3. Call anonymous health only against the configured server.
4. Load/renew the device-bound session through a single-flight token coordinator.
5. Open WebSocket with the session token in the upgrade's `Authorization` header.
6. Drain `GET /api/v1/me/envelopes`; before processing a page, compare its
   `pruned_through` with the durable highest contiguous acked sequence.
7. If `last_acked_seq < pruned_through`, enqueue state recovery for active groups
   and voice rooms. Keep draining available envelopes during recovery.
8. Process persisted outbox work, cross-signing/device-log verification, and
   classical/PQ prekey maintenance.
9. Visible or active features drive [volatile signals](#volatile-signals) over the
   established socket.

Socket events may arrive during drain. Inbox uniqueness and event IDs make ordering safe.

## Cycle order

[DurableSyncEngine](../../lib/features/synchronization/application/durable_sync_engine.dart)
runs owed send preparations and the outbox first. It then expires or releases held
envelopes, processes the persisted inbox, runs post-inbox work and acknowledges disposed
envelopes. During the authoritative drain it repeats the inbox, post-inbox and
acknowledgement steps for each page. If the cycle is healthy, it runs preparations and
outbox a second time. After stale-device refresh it records a successful sync, marks the
connection `online` and offers prekey maintenance its turn (ADR-095).

Preparations go immediately before each outbox pass because a message the user has already
sent is not in the outbox yet. Its event is committed and on their screen, and what it is
waiting for is the fan-out that seals it ([ADR-061](decisions/061-durable-send.md)); running that here means
one cycle carries a send from the composer to the wire. The second pass exists for the same
reason the second outbox pass does — the inbound half commits sends of its own, and a
delivered receipt is an application event like any other.

The outbox goes before the inbox because nothing a queued outbox row needs comes from the
inbox: its per-recipient ciphertext is sealed and durable before the row exists, so the only
thing the order decides is who waits for whom. It goes a second time because the inbound half queues
rows of its own — delivery receipts, group Commits, eviction fan-out — and skips that
second pass when the first already found the transport unwilling. [ADR-060](decisions/060-delivery-latency.md)
records why: with the inbound half first and every stage returning its first failure, one
envelope a device could not open stopped a message the user had already sent from ever
leaving the process.

**Device-log gossip is owed to a peer, not to a message, and it runs behind the message.** A
send preparation that succeeds records the peer as owing an advertisement — one in-memory set
insertion, nothing awaited — and returns; the debt is paid in post-inbox work. That position
is chosen twice over. It is after the first outbox pass, which is the rule above: the cycle
sends the user's message before it does anything on anybody else's behalf, and gossip used to
sit in front of that as a whole second fan-out with its own device lookups and ratchet steps.
It is also after the inbox has committed, which is what can advance a device-log head, so
gossip advertises the heads this cycle just learned. The rows it queues are sealed by the
second preparation pass and leave on the second outbox pass, in the same cycle.

A gossip round that fails is not the send's failure and cannot retire or re-arm a preparation
whose ciphertext is already durable — structurally, because the preparation returns `void` to
the ledger and has no result to observe. The next send to that peer owes it again. Two sends
to one peer inside a cycle produce one round, and a second cycle within a minute produces
none: a device-log head moves when a device is enrolled, revoked or rotates a prekey, so
re-advertising sooner tells the peer nothing.

Gossip is a *scheduled unit of work the cycle accounts for* rather than a detached future,
because a delivery cycle can be a headless catch-up that disposes its container and closes its
database the moment `synchronize()` returns ([ADR-049](decisions/049-background-catch-up.md),
[ADR-050](decisions/050-delivery-ownership.md)). Everything gossip does begins and ends inside the cycle. See
[ADR-065](decisions/065-peer-read-cost.md).

A cycle is asked for by an event — a socket hint, a growing durable outbox, a deferred
platform wake-up — or by a *time*: the supervisor arms a wake-up on the projection's
`nextRetryAt`, which is the earliest due time across the inbox, the outbox, owed
preparations and the reconnect schedule. A deadline already due when the conflated
projection arrives gets one wake. The supervisor remembers the time covered by that wake.
While the minimum stays unchanged it looks past that time for the next distinct deadline.
Replacing or clearing the deadline invalidates the previous timer.

"Growing durable outbox" means the projection's `outbox_depth`, which counts **outbound
operations that have not reached the wire, once each** — owed preparations included, since
a send that has not been sealed yet has no outbox rows to be counted by. Counting
operations rather than target rows is what keeps the trigger honest: a send that later seals
three envelopes has not become three new sends, and reacting to that as growth would ask for
a cycle that arrives to find the work already done, having paid an authoritative drain to
discover it. Reconnect backoff is applied only when a cycle failed for a
transport-shaped reason, so a cycle that failed locally never puts the next send behind a
random wait.

A per-envelope failure is recorded against that envelope and the cycle continues. The one
condition that ends a run is a failure of the *store* — a transaction that will not commit
— because a run that cannot write cannot make progress. A failure that says the session
rather than one envelope is unhealthy is carried to the end of the run and returned there,
so the supervisor still backs off on a dead transport while the local half of the cycle
still completes.

## Incoming durable envelopes

For each envelope:

1. Reject impossible bucket/size metadata before decoding.
2. Insert the envelope ID with `received` state; duplicates reuse the existing row.
3. Ask the crypto core to authenticate/decrypt using bounded work.
4. Validate protocol schema, sender binding, replay state, authorization, and
   dependencies.
5. In one transaction apply the event and mark the envelope `applied`.
6. Queue any delivered receipt; local message history is already durable in Drift and is
   never uploaded to a history API.
7. Acknowledge by REST after the transaction commits. Record the acknowledgement locally
   after the server responds. Retry an ambiguous response idempotently.

Step 5 costs the event, not the conversation. Applying re-folds only the messages the event is
a fact about — one for a create, an edit, a delete, a reaction or a pin, and one per named id
for a receipt — so receiving into a long conversation costs what it costs into a short one. A
full projection rebuild still exists and is still the definition of a correct projection; it is
reached when a fact the projection already holds is *retired*, which is an event-id conflict, a
sender-counter rollback or an unsupported-event collision, and it is the same transaction and
the same dispositions either way ([ADR-063](decisions/063-event-projection.md)).

An envelope that will not open is retired rather than retried forever. Causes are split in
two: a transient one — offline, rate limited, out of storage, momentarily out of entropy —
retries and spends no budget, because it says nothing about the bytes in hand. A settled
one — the native core refused these bytes, policy rejected them, the protocol is one this
build does not implement — spends one of `SyncEngineLimits.maximumInspectionAttempts`
(eight), and the last one quarantines the envelope and then acknowledges it. Quarantining
alone would leave the server serving the same bytes forever; the acknowledgement is what
makes it stop. `inbox_envelopes.inspection_failures` holds that budget, deliberately
separate from `attempt_count`, which counts every begun attempt and drives backoff and so
rises while a device is merely offline.

**Held envelopes from an unverified sender** ([ADR-093](decisions/093-held-first-message.md), amended by [ADR-106](decisions/106-mutual-verification-and-admission.md)). The refusal to open a
message from a peer this account has not verified stays (`CLIENT_CONTRACT.md` §C); the loss
does not. When the probe of an initial envelope names a sender whose refresh succeeds in the
trust state `unverified` (`resolveInboundSender`), and the sender block matches one of that
peer's devices as the accepting path checks it, the inspector first executes the §5.3
**non-committing read** (`OP_INSPECT_UNVERIFIED_INITIAL_NOTICE`, pairwise operation `22`):
it runs initial acceptance in memory with zero session, device-state, one-time prekey, or
replay-marker commits solely to check for a fixed 140-byte `CPCTV001` kind `3` verification
notice naming the claimed sender as signer and this account as subject (skipping blocked
peers). Any valid notice is stored in `peer_verification_claims` (`from_snapshot = false`);
every other payload is discarded unread, and the inspector answers a hold instead of a
failure. A regular envelope with no session here is held behind exactly one held initial
of its session. A held envelope spends no inspection budget: the store keeps its exact
ciphertext in its row, it is acknowledged in the next batch, and the acknowledgement marks it
`held` (5) rather than acknowledged, so it stays and the rows after it are still deleted. A
changed master key, a fork, an invalid or unsigned device and an unreadable identity are
failures of the refresh itself and keep today's path. A sender has at most 64 held envelopes
and the phone 128; past a limit, and 7 days after a hold, the oldest initial goes to
quarantine (reason 6, or 5 for an expiry) with every follow-up of its session.

**Unavailable evidence.** A direct admission decision requires a current owner and
readable identity, trust, block, fork and confirmation evidence. A temporary failure
during sender resolution or verification leaves the envelope due for retry under
the existing backoff and retention rules. It spends no rejection budget, advances
no pairwise state and authorizes no acknowledgement. This also covers direct edits,
receipts, unsupported events and verification notices. A completed negative check
still follows ADR-106.

**Inspection order.** Before claiming a regular pairwise envelope, the store looks for
an earlier pending regular on the same session, or an earlier pending initial if there
is no established session. Either can carry the verification notice. The follower
keeps its original bytes and sequence in the bounded inbox. It spends no attempt,
creates no held-sender entry and owes no acknowledgement yet. The predecessor's
deadline wakes the queue across restarts. Other sessions remain eligible.

The public session ID only orders candidates. Once the predecessor leaves inspection,
the inspector authenticates the next candidate normally. A resolved unverified initial
uses the existing held path, including its single acknowledgement, limits and expiry.
A refused initial confers no identity or exception on its followers. An unknown
regular without an eligible predecessor still takes the ordinary rejection path.

**Dropped vs. quarantined direct events outside `MUTUAL`** ([ADR-106](decisions/106-mutual-verification-and-admission.md)). When a direct-conversation
application event arrives from a sender whose conversation is not `MUTUAL` (on an already
accepted session or after an accepted initial), `PairwiseOpaqueEnvelopeInspector` returns a
**dropped** outcome rather than `policyBlocked`: `DriftSyncStore` commits the pairwise session
transition and replay marker without inserting message, receipt, notification, or unsupported
rows, and `DurableSyncEngine` acknowledges the envelope immediately without spending
`inspection_failures` budget. Cryptographic verification failures, malformed `CPCTV001`
payloads, or wrong-sender control kinds are still quarantined with a security reason.

A verification releases. `confirmOutOfBand` tells a `PeerVerificationObserver`, best effort,
which returns the sender's acknowledged held envelopes to `received`, due one second ahead.
At the start of each cycle's inbox half the engine expires what is too old and then sweeps:
every held sender whose stored trust record is verified is released too, which covers a
process that died before the observer, a hold recorded after the verification, and a row
whose acknowledgement landed after it. Inspection hands rows out lowest sequence first, so a
sender's envelopes open in mailbox order and each initial before its follow-ups. A released
envelope's commit marks it acknowledged without a second acknowledgement; a peer that is no
longer verified at the inspection is held again with its first hold time. The run report
carries `heldEnvelopes`; the projection's `inbox_depth` and Diagnostics' `pending_inbound`
count no held row, and `held_inbound` counts them. Nothing names a sender, a session or a
time.

What the recipient and the sender see is the presentation's, not the engine's
([ADR-093](decisions/093-held-first-message.md) D18, D19, amended by [ADR-106](decisions/106-mutual-verification-and-admission.md)). `watchHeldSenders` streams each claimed sender with its count
of rows in state 2, 3 or 5 and its latest hold time, and `peerVerificationClaimsProvider` streams
live unauthenticated claims (`from_snapshot = false`); Chats merges them into one banner row
per unblocked peer, and the row goes when held envelopes empty and any unauthenticated claim
is authenticated, expires, or is cleared. Released rows are not counted. `ChatUndeliveredHint`
(`ADR-093` D19) is withdrawn because direct messages now send only when `MUTUAL`
([Chats List](../ui/SCREENS.md#chats-list-home--chats-tab),
[DM Chat Screen](../ui/SCREENS.md#dm-chat-screen)).

Envelopes are still handed out oldest-due-first. Two guards keep that from being a
head-of-line block: an inspection retry carries a floor of one second, because the retry
policy draws uniformly from zero and a zero backoff on the lowest-sequence row is a pass
that inspects one envelope a thousand times; and a pass that is handed an envelope it has
already deferred ends, leaving the drain, the acknowledgements and the outbox to run.

Authentication failure, unknown session, a refused group control event, and unsupported
version are different quarantine reasons. Recoverable dependency gaps trigger bounded
repair; forged or malformed input never triggers an unbounded network loop.

## Queue-gap recovery

The backend retains undelivered envelopes for `ENVELOPE_TTL_DAYS`, seven days by
default. `GET /api/v1/config` publishes the deployment's `envelope_ttl_days`. Use
that value in disclosures once read and omit the number before then (ADR-071).
`pruned_through` is the highest sequence pruned from this device mailbox. If the
durable highest contiguous acked sequence is lower, at least one envelope is
permanently missing. It may have carried a ratchet message or a group control event
([client contract, §H](../../../docs/client/CLIENT_CONTRACT.md#h-queue-gap-handling)).
[DriftSyncStore.persistDrainPage](../../lib/features/synchronization/infrastructure/drift_sync_store.dart)
records the gap and queues group and room requests in the same transaction as the
drain page. In the group path, the client proceeds as follows.

1. opens a state request for every group this device follows as an active member.
2. keeps inspecting and acknowledging everything that did arrive. Nothing is parked. A
   group control event that builds on state this device does not hold opens a request to
   its sender instead, sent at most three times, and an event from a group or a member
   this device has not seen waits for that answer within its inspection budget;
3. reads each group with an open request as waiting for its state, and refuses group
   changes and group sends until a member answers, because the roster may be stale;
4. for each such group, picks a member in a fixed order — the owner, then admins, then
   members, each in user-id order — starts the authenticated repair of this device's
   pairwise sessions with that member's devices, and sends that member a request naming
   the revision and state hash this device holds. An unanswered request is sent again
   after six hours, to the next member in line;
5. accepts an answer only when every entry verifies under the signing key the signer's
   authenticated device list holds for the device the entry names, the entries chain from
   the state named as their base, and every signer was allowed its change by the roster
   the change was built on. An answer with nothing after the held state confirms it. An
   answer that contradicts the chain this device holds moves the group to fork
   quarantine, and retires the request too, because no other answer could undo the fork;
   and
6. closes the gap when the last group request opened for the gap is retired, or at once
   if there are no such requests. In that transaction the acknowledged baseline advances
   through `pruned_through` and any contiguous acknowledged rows above it. Ordinary
   acknowledged rows through the new baseline leave the inbox. Acknowledged held rows
   retain their ciphertext.

A group member answers only a device whose account is an active member, only from a state it
holds unquarantined as an active member itself, and only to the device that asked. The
client never asks a member to remove this device and add it back: that was how a gap was
repaired when a group was an MLS epoch, and a group is a set of pairwise sessions now.
Device-to-device history transfer moves content, not ratchet or control state, and is not
a substitute for this flow.

**Voice rooms.** [DriftRoomRepository](../../lib/features/voice/infrastructure/drift_room_repository.dart)
queues a separate request for each active room. [RoomStateRecoveryService](../../lib/features/voice/application/room_state_recovery_service.dart)
requests authenticated pairwise repair with a room member and queues a request for
the signed room state. The room reads as `RoomLifecycle.stateRecoveryRequired`
while its request is open, so calls, invites and renames wait. Room requests settle
independently of the mailbox checkpoint.

**User-visible state and direct-chat gap.** A waiting group shows `groupQueueGapState`
and a waiting voice room shows its own recovery notice. The client surfaces
no direct-chat recovery state and `SyncProjection.isSecurityBlocked` has no
UI consumer. Mailbox-gap handling schedules authenticated repair through group and
room requests. It lacks a direct-chat path to repair every affected pairwise session.
Both differences from §H are tracked in [Frontend status](../STATUS.md#platform-identity-and-content).
[ADR-052](decisions/052-accurate-capability-claims.md) records the disclosure requirement.

## Owed send preparations

An initial verification notice becomes owed work in the same transaction as
out-of-band confirmation. The delivery projection includes eligible initial
notices and their preparation deadlines, including obligations from older
builds that have no deadline and can run at startup. A transient preparation
failure records the next attempt using the shared retry policy and honors
`Retry-After`. Other cycle triggers leave the obligation waiting until it is
due. See [ADR-106](decisions/106-mutual-verification-and-admission.md) for
verification and fan-out rules.

A direct local echo waits for that peer's initial notice to reach the outbox.
The sealing transaction rechecks the obligation because confirmation can race a
device lookup or claim. A newer primary or ratchet revision that wins during
guarded preparation rolls back the stale work. The next attempt loads current state.
Once sealed, only the stored ciphertext is eligible for transport.

A send arrives at the engine as a row in `pending_send_preparations`: its event is
committed and projected, and its per-recipient ciphertext is owed. The engine decides when
that work runs and what a failure costs; it owns none of what the work does, which is
resolving every recipient's verified live devices from one `POST /api/v1/peers`
([ADR-080](decisions/080-batched-peers.md)), claiming prekeys where a session must be started, and running
the ratchet once per recipient device.

- The oldest due row is handed out; nothing is marked in flight, because nothing is. A
  preparation either commits — in the same transaction that deletes the row — or it does
  not, and a process that dies mid-attempt comes back to a row that is exactly owed.
- A transport-shaped failure leaves the row owed with a due time from the shared retry
  policy and ends the stage: the next preparation would fail the same way, and the rows are
  durable.
- A settled failure — a validation or security result, a peer this build cannot encrypt to,
  a device set that changed under the claim — retires that one row to a terminal state and
  the stage continues. The row is kept rather than deleted, because it is the only durable
  record that a message the user can see has no route to the wire, and the timeline reads it
  to offer a retry.
- A retry re-arms the terminal row in place. It never writes a second message.
- The per-run budget is lower than the outbox's: a preparation is two authenticated round
  trips plus N ratchet steps, against a batch send's one request.

An unavailable direct check postpones the owed preparation or the due encrypted
recipients. The operation ID, sealed bytes and earlier acceptances survive the retry.
The engine can process other due work. Profile grants retain their routes until the
audience can be evaluated. A confirmed policy refusal remains terminal.

## Outbox

Outbox operations use these states:

```text
queued -> preparing -> ready -> sending -> accepted
                  \                 \
                   -> blocked        -> retry_wait -> sending
                                          \
                                           -> permanently_failed
```

- `preparing` refreshes identity, device list, and device-log head; refuses unsigned,
  unverified, forked, or classical-only peers; then creates/repairs hybrid sessions and
  encrypts independently for each recipient.
- The operation snapshots eligible devices, sorts targets by UUID bytes, and creates one
  durable target row containing the exact encrypted blob for every recipient. Pending
  targets are sent in deterministic batches of at most 256, matching the backend limit.
- Selection checks dependencies before sorting operation IDs, including when resuming
  interrupted sends. A regular target waits for relay acceptance of its own device
  and session's initial. Direct events wait for pending verification notices to the
  peer. A later regular resend that needs an already sealed initial cannot block that
  initial. The notice batch waits together when a target needs session establishment.
- A full mailbox backs off from the time of the response with a one-second minimum.
  A terminal starter fails dependent ciphertext. Blocking cancels outstanding direct
  work even during backoff. A failed initial verification obligation leaves a local
  failure marker until another notice reaches the relay. The timeline reflects failed
  sends and requires explicit retry. Relay acceptance never grants trust on receipt.
- An HTTP 202 marks every target in that request except returned `stale_devices` accepted;
  returned stale targets are terminal and their sessions are invalidated. The accepted
  count must equal `request targets - stale_devices`, otherwise the response is treated
  as a protocol error.
- A logical send becomes `accepted` only after every target is accepted, stale, or
  explicitly removed by a refreshed eligibility decision. Earlier successful batches
  are never resent merely because a later batch fails.
- A transport timeout after upload is ambiguous; retrying is safe because recipients
  deduplicate logical event IDs. The retry reuses the persisted ciphertext for the same
  target; it never advances that target's ratchet twice.
- **Delete chat in a DM.** The durable handoff is the transaction in
  `beginNextOutboxBatch` that records `last_attempt_at` before transport.
  `attempt_count` alone includes policy deferrals. Delete chat removes pending
  preparations and marks never-submitted user operations removed, including
  deferred work. A worker must still own the preparation at sealing. A removed
  initial retires only its matching session so the next send can start afresh.
  Cancellation never rolls back a sending chain. In-flight and uncertain sends
  keep their original reconciliation path, and accepted work stays accepted.
  Receipt obligations survive local removal. See [local history](LOCAL-DATA.md#schema-33)
  and [attachment jobs](../contracts/ATTACHMENTS.md).
- Authentication failure enters the single-flight renewal; it does not renew
  independently in every request.
- 429 honors `Retry-After` when present and otherwise applies capped exponential backoff
  with full jitter.
- Validation/crypto errors are permanent until user action or a protocol repair changes
  their cause.

## Backoff and liveness

Realtime reconnect uses exponential backoff with full jitter, resets only after a stable
connection, and pauses when the OS reports no network. The client never pings a foreign
host. App-level liveness uses conservative WebSocket ping/traffic behavior compatible
with the backend/proxy configuration and a REST health probe only when necessary.

## Token lifecycle

One device-bound session token (server ADR-0023, ADR-068). Renewal uses the full-scope
token in the `Authorization` header with an empty body and leaves the previous
token valid until normal expiry or revocation.
*Corrected 2026-10-07 (ADR-083):* this section described a rotating refresh token, a repair
for losing its race, and ADR-050's ownership gate as what kept two coordinators from racing
it. None of the three is true of this server. *Corrected 2026-10-07 (ADR-085):* renewal began
two and a half minutes before expiry, and a device that made no request in them was signed out
by its next one.

- Expiry is the issuing answer's `expires_in`, counted on this device's clock with a
  clock-skew allowance, and `expires_in` itself is kept beside it as the token's lifetime, in
  memory and in the session row. The client never reads the token's claims.
- Renewal begins at half the token's lifetime (ADR-085): day fifteen of a thirty-day token,
  which leaves fifteen days in which any request renews it. `POST /api/v1/auth/renew`
  presents the token held and answers another, retiring none, so a renewal is safe to repeat,
  but it refuses a token past its `exp` as `invalid_token`, so a token nobody renews ends the
  session. A token restored from a row written before the lifetime was stored is given
  `SESSION_TOKEN_DAYS` as this build states it, 30.
- From the half to the final two and a half minutes, the first caller that finds the token
  due starts one renewal, and every caller is answered the token in hand; nobody waits for
  the renewal. One that fails without ending the session is tried again a minute later. In
  the final window, and after a `401`, the caller waits for the renewal and is answered what
  it answers.
- One renewal is in flight per coordinator: before the final window no caller starts a second
  while it runs, and in the window every caller joins it. That single flight is a
  **contention control** and nothing more (ADR-083): it turns the callers that find the token
  due into one renewal, one write of the session row and one new token on the `accounts`
  scope. Nothing depends on it for correctness. Two owners in this process each hold a
  coordinator; they may renew at once, both keep working tokens, and the shared row holds
  whichever write landed last.
- A register token is never renewed. Its ten minutes are spent on `POST /me/devices`, and the
  session ends after them.
- A renewal the server refuses as `invalid_token` or `token_revoked` ends the session.
  Nothing but a logout, a device revocation or a deactivated account ends a token before
  its own expiry, so either is a session that is over, never a lost race to repair. A
  renewal that cannot reach the server keeps the session it could not renew.
- Close 4003 or REST `token_revoked` immediately wipes the local device session.
- Close 4008 is a client protocol defect/security event and uses a circuit breaker.
- Closes 4001 and 4403 are retired (ADR-069): authentication is decided before the accept,
  so a refusal arrives as a failed upgrade rather than a close code.

## Device maintenance

- Own/peer device ETags cover device sets and log heads and prevent unnecessary transfers.
- A changed peer list is accepted only after exact device cross-signature verification
  and device-log extension. A valid addition under the verified master creates sessions;
  a master-key change, invalid signature, or log fork blocks sensitive operations.
- One-time prekeys are replenished when the server count falls below 50, up to a target
  of 150, staying below the backend cap of 200.
- ML-KEM one-time prekeys are replenished below 25 up to a target of 75, staying below
  the backend cap of 100.
- Signed classical/PQ prekeys rotate every seven days with an eight-day delayed-message
  overlap. Rotation atomically supplies a new `cross_sig` and increments
  `bundle_version`, then appends the prepared device-log record before maintenance is
  considered complete. A peer observing the narrow intermediate state waits for an
  extending log record; it does not convert an otherwise exact monotonic rotation into
  permanent fork evidence.
- A held envelope keeps the signed prekeys it may need ([ADR-093](decisions/093-held-first-message.md) D17). With H
  the earliest UTC day a held-marked row was first held, maintenance prunes with the earlier
  of today and H, so no retired pair whose last day is H or later is erased; the check that
  the current pair is not from the future stays against today. Because the core's rotation
  prunes with today, a due rotation waits while H is no later than the last rotation day
  plus one, or while today is past that day plus eight and H is not; replenishment runs
  while it waits.
- Maintenance runs as the last step of a healthy delivery cycle ([ADR-095](decisions/095-prekey-maintenance.md)), in
  whichever owner drives the engine: the foreground session, the deferred catch-up or the
  sustained run. It runs after the phase is online, never in a cycle that carried a failure or
  whose owner was asked to stand down, and its failure changes nothing about the cycle. The first
  turn of a process runs, then one 6 hours after a run that worked or 5 minutes after one that
  failed; a turn during a run joins it. A first message that meets a plan left pending by a
  failed run is retried later without spending its budget, not quarantined.
- No MLS KeyPackage is generated, replenished, or kept as a last resort: the server
  serves no MLS, and a group is a set of pairwise sessions
  ([`CLIENT_CONTRACT.md`](../../../docs/client/CLIENT_CONTRACT.md) §F).
- Every own device-set/identity change appends a self-signing-key-signed hash-chain record.
  Verified peer log heads are piggybacked in ordinary encrypted events for equivocation
  detection.
- A send's fan-out verifies all its recipients with one `POST /api/v1/peers`, at most 64 to a
  call, which answers `unchanged` for each peer whose stored tag still holds
  ([ADR-080](decisions/080-batched-peers.md)). Nothing remembers a peer's answers between resolutions
  ([ADR-082](decisions/082-fresh-peer-resolution.md)): the single-peer paths read the per-user identity, device and
  device-log routes every time, the identity and the device list conditionally on the tag
  stored beside them. See [AUTH-AND-DEVICES.md](../contracts/AUTH-AND-DEVICES.md).
- `stale_devices` responses immediately invalidate matching outbox targets and trigger one
  conditional refresh of that peer. Newly discovered eligible replacement devices receive independently
  encrypted target rows with the same logical event ID; already accepted targets do not.

## Device-to-device history transfer

The server has no history endpoint. After a new device is cross-signing-authorized, an
existing online device snapshots locally held history into bounded transfer events,
encrypts each to the new device through ordinary hybrid pairwise envelopes, and records
transfer progress by event ID. The receiver authenticates, stores, and deduplicates each
event before acknowledging it. Transfer is resumable, may be partial when the source
device has partial history, and excludes ratchet private state. After history batches the source stages the §3.5 `CPCTV001` snapshot and queues it to the
transfer target before the terminal control: contact entries (kind `1`), block registers (kind
`2`), verification attestations and claims (kind `3`, stored with `from_snapshot = true` so no
banner alert shows), profile keys (kind `5`, own key with audience followed by peer keys chunked at the 256-record ceiling), and carried-over confirmations (kind `6`). With no local history, it queues
the same snapshot before the history-unavailable control. Snapshot batches include removed and
unblocked registers with their original revisions. The receiver applies the same LWW,
verification, and key-admission rules as for live changes. Privacy settings (kind `7`)
remain an outstanding snapshot section. See [client contract §G](../../../docs/client/CLIENT_CONTRACT.md#g-history-sync--changed-the-server-no-longer-stores-history).

The durable inspector checks `CPCTV001` before the application decoder. Only this
account's devices can send kinds `1`, `2`, `6`, and `7` (or scope-0 kind `5`), and any
record naming the current account as a kind `1`/`2`/`6` subject causes the payload to be
refused. Drift applies the accepted records in the transaction that commits the pairwise
transition, replay marker, and inbox state. The volatile router accepts presence and voice
magic only.

No online existing device means no history transfer. The UI states that limitation and
does not imply that the recovery secret or server can reconstruct content.

## Volatile signals

Typing, presence, and ephemeral room signals do not enter the durable inbox. They have
strict expiry, bounded maps, and are cleared on disconnect. UI never converts absence of
a signal into durable message or membership state.

The gateway holds no presence and only relays opaque signals. The client shows
online, last seen and typing from encrypted `CPPSV001` watches and responses,
subject to local verification and the per-phone switch. See
[receipts and typing](../contracts/MESSAGES.md#receipts-and-typing) and the
[presence contract gaps](../STATUS.md#presence-voice-and-delivery).

## Android lifecycle

ADR-046 makes delivery layered, and every layer drives this same engine.

- **Foreground.** Android holds the WebSocket while the application lifecycle permits.
  Socket frames are wake-up hints; the authoritative REST drain is what moves messages.
- **Background floor.** A persisted periodic `JobScheduler` job performs one best-effort
  drain behind the `AndroidPollingScheduler` port (ADR-049, which replaces ADR-046's
  `WorkManager` mechanism: `JobInfo` is in the framework at `minSdk` 24 and
  `setPersisted(true)` survives a reboot with no receiver of this application's own). It
  is not instant, not exact-periodic, and not reliable after force-stop; its floor is the
  platform's 15 minutes, Doze defers it to maintenance windows that thin out, the *rare*
  and *restricted* standby buckets give it no network at all, and Android 13+ moves an
  application into *restricted* after eight days without user interaction. The job is
  armed once for the life of a signed-in session rather than on each background
  transition, because registering a periodic job restarts its window.
- **Sustained delivery, opt-in and offered as best effort in production**
  (ADR-051; withheld by ADR-053 until ADR-094 offered it on no field evidence, the device
  matrix in [SUSTAINED-DELIVERY.md](../runbooks/SUSTAINED-DELIVERY.md) still
  not having been run).
  A `specialUse`
  foreground service keeps the process out of the cached state so a socket survives — a
  frozen app's TCP sockets are terminated by the system — and gives the process the one app
  state Android documents as having unrestricted background network. It hosts its own
  isolate, composed from the same `ApplicationRuntime` and driving this same engine, because
  `FlutterActivity` destroys its engine when the user swipes the application out of Recents,
  which is exactly the case this layer exists for. The supervisor's rule that a backgrounded
  session gives up its socket is expressed as a `BackgroundConnectionPolicy` port that
  answers *no* for every composition until somebody turns this capability on, and *yes* only
  while the whole arrangement — the durable choice, notifications, the battery-optimization
  exemption and a running service — is genuinely in place. A held connection carries a
  four-minute keepalive, because a connection a carrier's NAT dropped is never heard from
  again and would otherwise sit open and believed-good behind a notice saying the application
  is kept open. Messaging still never starts a `dataSync` or `remoteMessaging` service.
- **Exactly one delivery owner at a time**, arbitrated in the process rather than in the
  database (ADR-049, replacing ADR-046's durable lease; placement corrected by ADR-050).
  Concurrent owners would hand the same envelope to the ratchet twice, because
  `beginNextEnvelopeInspection` deliberately re-offers rows left `inspecting` by a crash.
  They used to race a *rotating* refresh token as well, and the loser was signed out; since
  server ADR-0023 nothing retires a token, so two owners renewing at once both keep working
  ones (ADR-083).
  The job service runs in the default process and the Flutter engine documents one Dart VM
  per process, so every owner is on one main looper: a wake-up goes to the isolate that
  already exists, and a headless engine starts only when none does. Since ADR-051 there are
  **three** owners rather than two — the activity's isolate, the sustained service's, and a
  deferred catch-up's — ranked in that order, with the lower two asked to stand down through
  the same latched handshake and `awaitExclusiveOwnership` waiting for both.
- **The foreground asks for ownership at the entry point, not at the delivery session.**
  ADR-049 placed that question in `MessageDeliverySession.compose`, which is reached only
  after `AuthenticationController.restore()` — and that restore was then a rotation of the
  shared refresh token, so the gate sat downstream of the damage it existed to prevent.
  `bootstrap()` now asks before `ApplicationRuntime` is built, which covers restoration,
  delivery, alerts and anything added later with one gate. The session-level check remains
  as a second, normally instant one.
- Each headless run restores through its own authentication controller once.
  The sustained worker first reads the protected opt-in. The deferred worker can
  run with that choice off. Account providers require a full, set-up session for
  the same user, device and storage generation. A restored offline session can
  reconnect in the service. A deferred offline run leaves the job armed.
- Foreground attachment requests stand-down. A displaced owner stops before new
  work, sends, acknowledgements and alerts. Guarded writes check ownership inside
  the transaction and roll back together on revocation. An interrupted inspection
  remains eligible for the next owner. The foreground waits for release before
  restoring and fails closed on timeout. If the activity leaves first, completion
  of the displaced run gives an eligible, still-running service one chance to resume.
- A scheduled tick calls `runCatchUp` on `communication_platform/background_delivery`
  on the active engine. A sustained run uses `communication_platform/sustained_delivery`
  for its lifecycle. A cold deferred engine installs both channels so it can reconcile
  the stored choice after a restart without prompting. Its lifecycle stays on the
  background channel. A delayed reply cannot complete a subsequent job.
- **A deferred wake-up is acknowledged, not fired and forgotten.** The platform lets the
  process be frozen again once the job is finished, so an unacknowledged tick is a drain
  the system stops part-way. `BestEffortDeliveryTick.complete()` is called unconditionally,
  including when the cycle failed.
- **Notifications are a projection of committed state.** Implemented 2026-08-21 under
  ADR-048, which amends this line: the trigger is a durable-state signal rather than
  post-inbox-commit work, because that hook fires only when the engine runs and so can
  announce but never *withdraw* — and reading elsewhere, a sender withdrawing content,
  opening the conversation and muting it are all changes to committed state no post-drain
  hook observes. Drift dispatches table updates only after `COMMIT`, so the signal is
  strictly post-commit. Deduplication is a durable boolean marker, recovery is by query
  rather than replay, and no transport event can produce an alert.
- A separate `microphone` foreground service supports the active voice call. The
  [status matrix](../STATUS.md#presence-voice-and-delivery) records evidence and limits
  for both foreground services.

## Composition and ownership

`ApplicationRuntime` composes the store and networking foundation.
`MessageDeliveryController` owns the signed-in activity's delivery session.
Android's [BackgroundDelivery arbiter](../../android/app/src/main/kotlin/com/example/communication_platform/BackgroundDelivery.kt)
prioritizes the activity, then the opt-in sustained service, then the deferred
job. The lower-priority run yields at work boundaries, and `OwnershipSerializedBootstrapHost`
holds protected storage and delivery composition behind delivery-owner acquisition
so startup fails closed with explicit retry on ownership timeout instead of opening
storage while a background worker still holds an older generation. This is in-process
coordination. Drift persists the inbox, outbox, held rows and checkpoints across
process death. Recovery resumes from those writes, with idempotent retries for
acknowledgements and reuse of recorded ciphertext for sends.

ADR-046's Layer 0 was implemented on 2026-08-21 (ADR-047). Before that the supervisor, the
socket gateway and the realtime adapter were constructed only in tests and
`durableSyncEngineProvider` was read by nothing, so the artifact neither drained its
mailbox nor transmitted its outbox. What runs now:

- **One networking foundation.** `AuthenticationAssembly` owns a single
  `NetworkingFoundation` — one `DioRestClient`, one `TokenCoordinator`, one provisioned
  trust context — and builds the delivery socket from it. There is no second client and
  no second coordinator, so a renewal, a logout and a revocation decide the session
  together. A second coordinator would no longer end the session: nothing retires a token
  (ADR-083).
- **The application root owns delivery, not a screen.** `MessageDeliveryController` is a
  Riverpod notifier that the root holds through `listenManual`, because subscriptions
  created in `build` are paused when their widget leaves the view and a paused controller
  would stop starting and stopping sessions. It runs exactly one
  `MessageDeliverySession` at a time, serializing transitions onto one queue and
  re-checking the wanted scope after every await.
- **A session exists only for a device-bound full session.** It starts on `fullScope` or
  `offlineFullScope` and stops when logout *begins* rather than when it completes,
  because `TokenCoordinator.logout` wipes protected storage and closes the database
  before it emits the termination.
- **Sending first commits the local event and its owed preparation.** The delivery
  cycle seals and persists per-recipient ciphertext before sending. The supervisor
  watches the durable projection and requests a cycle when the outbox depth *increases*. That is what makes a queued message leave
  the device with no further stimulus, what drains rows queued before a restart, and what
  keeps a row waiting out its backoff from spinning the engine — only a new durable
  target grows the depth, while every engine run re-emits the projection. A signed group
  or room change counts too, from the moment it commits until the post-inbox dispatch
  routes it into the pairwise outbox: that dispatch runs only inside a cycle, so without
  it a change made on this device waited for an unrelated wake-up. Corrected on
  2026-10-05, after a room created on one device reached the other six minutes later.
- **Platform edges are one port.** Connectivity, application lifecycle, wall-clock delay
  and the deferred scheduler resolve and release together as `DeliveryPlatformPorts`. An
  unreported platform lifecycle state at launch is read as foreground, because Flutter
  leaves `lifecycleState` null until the first platform message and reading it as
  background would make a session started at launch stand itself down. Every foreground
  transition re-reads connectivity, because Android 8.0 and above does not deliver
  connectivity changes to a backgrounded app.
- **Layers 1 and 2 are both built.** The Android build composes
  `PlatformDeferredDeliveryScheduler` behind `AndroidBestEffortPollingPort`, so a
  backgrounded application performs an *eventual* catch-up. Every other target composes
  `UnscheduledBestEffortPolling`, which schedules nothing and says so. Above that floor,
  ADR-051's opt-in sustained delivery is present and, since ADR-094,
  **offered as best effort** in the production artifact: the Settings screen shows the
  switch with its cost, nothing is requested and no service is started until the user
  turns it on, and the development build resolves it as measurement-only so that the
  matrix can be run. It stops itself whenever the platform withdraws what it needs. The enrollment disclosure states the
  difference between the two tiers at revision 4.
- **A sustained run is the same engine with one thing different.** It reports the
  application lifecycle as *backgrounded*, which is true, and its connection policy as *may
  hold*, which is true because the foreground service that started it is what keeps this
  process out of the cached state. It arms and cancels nothing: the periodic job belongs to
  whoever owns the signed-in session, and its ticks are delivered to the sustained isolate
  while it exists, so the floor keeps working underneath as a recovery path for a socket that
  has died silently.
- **A headless catch-up composes from the same root.** `ApplicationRuntime` builds the
  provisioned trust context, the single `TokenCoordinator` and the environment-gated
  crypto core for both entry points, so the background path cannot quietly establish a
  weaker posture than the foreground one. It opens no socket — a cached process is frozen
  and its TCP sockets are terminated — and runs one `synchronize()` followed by one alert
  reconciliation. Its container takes exactly one override the activity's does not: the
  signal that tells it it is no longer the delivery owner.
- **One SQLCipher connection, shared, not two.** `drift_flutter`'s `shareAcrossIsolates`
  resolves through `IsolateNameServer`, which the Flutter engine owns per Dart VM and
  therefore per process, so a headless isolate connects to the *same* database server
  isolate rather than opening a second connection to the same file. Drift serializes
  transactions across every connected client, so a transaction is already mutually
  exclusive between owners. That is a precise limit: it makes writes atomic, and it does
  nothing for a logical operation that spans transactions with network I/O in between —
  claim envelope, decrypt, commit. That is the operation ADR-050 excludes. Read token,
  rotate, write token was the other, until nothing rotated (ADR-068, ADR-083).
- **Layer 3 is built and is not part of the delivery session.** ADR-048 composes
  `MessageAlertController` at the application root, beside `MessageDeliveryController` and
  deliberately not inside it: a delivery session that fails to compose still leaves
  messages in the database that arrived before it and have never been announced. It
  observes committed rows, not the engine, so it needs nothing from the transport and
  announces nothing when the process is not alive.

## Observability

Metrics are local counters with coarse, non-identifying categories: connection attempts,
queue depth, retry cause, processing latency bucket, and migration status. A user may
explicitly export a redacted diagnostic report. Automatic external telemetry is
forbidden.
