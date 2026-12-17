# Local data model

## Principle

Drift is the durable source of truth. REST, WebSocket, user commands, crypto results, and
background work may modify durable UI-visible state only through repositories that execute
Drift transactions. Riverpod observes database queries and exposes immutable projections.
The current database schema is [31](#schema-31). See [sync ownership](SYNC.md#composition-and-ownership)
for the activity and headless isolates that use this store.

## Storage classes

### Android

Use SQLite encryption with a random database key. Wrap that key with an Android Keystore
AES key, preferring hardware-backed storage when available. Exclude the database,
wrapping material, attachments, and key files from Android backup. Plaintext may exist
inside the unlocked encrypted database and process memory, never in ordinary files — with
one exception, a decrypted attachment, which another application can open only as a file. It
lives in the private cache directory the logout and revocation wipe deletes, inside the
bounds of [Attachment rows and decrypted files](#attachment-rows-and-decrypted-files)
([ADR-089](decisions/089-direct-attachments.md) D8).

### Storage requirements if a browser target is approved

Android is the sole target under [server ADR-0020](../../../docs/architecture/decisions/0020-one-android-client-and-no-browser-surface.md). If a browser target is approved,
persist device state and content only as encrypted records. Store a non-extractable
WebCrypto wrapping key in IndexedDB when supported and wrap the local storage key. Drift
Wasm may store ciphertext/index metadata, but decrypted message bodies and the search
index remain memory-only and are cleared on logout/page teardown as far as the browser
allows. Same-origin malicious code remains an acknowledged limit.

## Logical tables

Names are conceptual; migrations may refine physical layout without changing ownership.

| Table | Purpose |
|---|---|
| `account_session` | Current user/device IDs, scope, token metadata, server profile |
| `enrollment_intents` | Resumable first/later-device phase, generated opaque device/identity state, assigned device ID, backup, and exact pending device-log append |
| `secure_secrets` | Wrapped cross-signing/device/PQ/storage key handles; never raw loggable bytes |
| `account_identity` | Verified master/self/user-signing public state, backup version, recovery status |
| `users` | Unlabelled foreign-key anchors for profiles, devices and device-log records. The legacy directory columns are cleared at session migration |
| `contact_entries` | User-owned contact register, keyed by peer user id. Stores a revision, author device UUID, saved or removed state and optional username. Removed entries carry no username |
| `blocked_peers` | Independent blocking register, keyed by peer user id. Stores a revision, author device UUID and blocked flag |
| `co_member_names` | Legacy username cache, keyed by peer user id, for unsaved peers who still share an active group or voice room |
| `peer_verification_claims` | Latest signed verification notice (`CPCTV001` kind `3`) received from or forwarded for a peer, keyed by `(subject_user_id, peer_user_id)` ([schema 30](#schema-30)) and validated against the active account identity and master public key |
| `carried_over_confirmations` | Pre-upgrade mutual verification anchors (`CPCTV001` kind `6`) linking verified peer and own master keys, keyed by peer user id |
| `peer_notice_states` | Per-peer UTC daily quota day and advisory `CPCTV001` kind `4` protocol version, keyed by peer user id |
| `profile_keys` | Highest admitted 32-byte key and version per owner. The own key also tracks routes already queued for that version so a new contact or roster member can receive it after restart |
| `own_profile_states` | Confirmed own revision, signed-record hash, display name and avatar, daily convergence count and pending rotation target |
| `profiles` | Encrypted/decrypted profile cache, version, verification state |
| `devices` | Own and peer public bundles, ETags, labels, revocation state |
| `device_log` | Verified signed hash-chain records, last head/hash, fork state, gossip state |
| `pairwise_sessions` | Opaque crypto-core Double Ratchet state per device pair |
| `prekeys` | Local private prekey handles and upload/use state |
| `group_states` | One group this device follows: its encrypted projection (name, description, policies, and every member with a role and membership state — no member display name or verified flag, which resolve from local contact, co-member name and profile data; legacy rows carrying `name` and `verified` still decode, [ADR-103](decisions/103-group-member-fields.md)), the accepted control revision and state hash, and its lifecycle — active, removed, left, fork-quarantined, or control-quarantined. A group is client state; the server holds no roster ([ADR-075](decisions/075-pairwise-groups.md)) |
| `group_control_events` | The accepted control transcript, one row per signed event in chain order: revision, previous and resulting state hash, signer user and device, operation kind, and the exact canonical bytes and signature, kept so that a member who needs the transcript can check every signature itself |
| `group_outbound_objects` | Exact group payloads owed to other devices — a signed control event, a state request, a transcript, or the answer to a request — committed with the change that produced them and marked routed once they are in the pairwise outbox |
| `group_state_requests` | Groups whose control state this device still has to ask a member for, after a mailbox gap or an event that builds on state it does not hold: the reason, the member asked, the attempts, and when |
| `conversations` | DM/group/saved identity and list projection |
| `messages` | Current logical message projection, plus the columns the projector preserves rather than rebuilds: `deleted_for_me`, `pinned`, `starred`, `unread`, `alerted` (the durable one-shot marker that stops an arrival being announced twice, ADR-048), `delivered_receipt_sent` ([ADR-060](decisions/060-delivery-latency.md)), and `status` ([ADR-061](decisions/061-durable-send.md)) |
| `message_events` | Immutable create/edit/delete/reaction/control facts |
| `application_event_targets` | Which logical messages each stored event is a fact about: one row per (message, event) pair, one for a create or a mutation and one per named id for a receipt. Derived state and only an index — the authoritative fact is the event, and every read joins back to it, so a stale row matches nothing. It is what lets an apply re-fold the messages an event touches instead of the conversation it is in ([ADR-063](decisions/063-event-projection.md)) |
| `attachments` | One row per capability: the message, the encrypted descriptor, and what this device holds of the file — "not downloaded", "ready" with the cache id of its decrypted file and an expiry, or "expired". See [Attachment rows and decrypted files](#attachment-rows-and-decrypted-files) ([ADR-089](decisions/089-direct-attachments.md)) |
| `inbox_envelopes` | Backend envelope ID/seq, processing and ack state. A first message from a sender this account has not verified, and each follow-up of its session, stays here unopened in state 5, `held`, after its acknowledgement: `held_sender_user_id` (the claimed sender, lower case), `held_session_id` (16 bytes), `held_initial` and `held_at` mark it. A row carrying the sender is *held-marked*; held or released, it leaves the held set by an opened commit, a failed re-inspection, an eviction past 64 for one sender or 128 for the phone, or an expiry 7 days after `held_at` ([ADR-093](decisions/093-held-first-message.md) D11 to D15) |
| `outbox_operations` | Durable logical sends, deterministic <=256-target batches, and per-recipient attempts/ciphertext. Authoritative for a message's transport state |
| `pending_send_preparations` | Sends whose event is committed and whose per-recipient ciphertext is still owed: audience, attempt count and due time, keyed by the same operation id as the payload in `pairwise_local_applications`. A row exists while the fan-out is owed and is deleted in the transaction that writes the outbox rows; a terminally failed one is kept, because it is the only durable record that a visible message has no route to the wire ([ADR-061](decisions/061-durable-send.md)) |
| `receipts` | Per-message/device/user delivered/read projection. `read_at_ms` (schema 24) is the read time of a read row: the `ordering_ms` of the earliest `receipt.read` from that device that names the message, skipping an `ordering_ms` of 0, which is a clock the projector could not place. It is null on a delivered row, on a read row whose every read had such a clock, and on a row from before schema 24. Both projection paths write it; a reaction, an edit, a delete or a pin does not rewrite it ([ADR-091](decisions/091-group-receipts.md) D8 and D9). The reader list of a message is one entry per user with a read row, at the earliest time over that user's devices, never earlier than the message's own `ordering_ms` |
| `room_states` | One voice room this device holds: its encrypted projection (the name, and every member with a membership state), the accepted control revision and state hash, its lifecycle, and when this device last checked the room's member devices for a missing pairwise session. A room is client state exactly as a group is; the server holds no room ([ADR-077](decisions/077-voice-mesh.md)). Room version, role assignments, and per-device announced room protocol versions are planned under `CLIENT_VOICE_ROLES.md` |
| `room_control_events` | A room's accepted control transcript, one row per signed event in chain order, with the exact canonical bytes and signature, kept so that this device can hand the transcript to a member it adds |
| `room_outbound_objects` | Exact room payloads owed to other devices — a signed control event, a state request, a transcript, an answer, or a request that starts a missing session — committed with the change or the check that produced them and marked routed once they are in the pairwise outbox |
| `room_state_requests` | Rooms whose control state this device still has to ask a member for, after a mailbox gap or something that named state it does not hold. A room with a row joins no call, invites nobody and renames nothing |
| `history_transfers` | Device-to-device content transfer manifests, event progress, source completeness |
| `sync_checkpoint` | Highest contiguous acked seq, `pruned_through`, ETags, retry state, protocol version |
| `local_preferences` | Theme and language (`appearance.theme.v1`, `appearance.language.v1`), mute, pin, star, preview policy, the accepted disclosure revision, whether the notification permission prompt has ever been shown, and "Show my online status" (`presence.share.v1`, `on` or `off`; a missing or unreadable row reads as on, [ADR-098](decisions/098-presence-and-typing.md) D9; planned to migrate to `CPCTV001` kind 7 under `CLIENT_PRESENCE_AND_RECEIPTS.md` §5.4). Client-only display values live here rather than in a plain file so that the logout wipe, which destroys the database key, destroys them too |
| `presence_devices` | One row per peer device, keyed by `peer_device_id` ([schema 26](#schema-26), [ADR-098](decisions/098-presence-and-typing.md) D6 and D8): the probe ledger that bounds the watches sent to a device that may be away (`probes_since_heard`, `tokens` from 0 to 4 as of `tokens_at_ms`, `last_probe_ms`) and `last_seen_ms`, this phone's own clock at the latest presence frame it accepted from the device. A row is written on a probe, on the first committed frame or durable envelope after a probe, and when an online state ends or at most once a minute while it lasts; a renewal, an answer or a typing frame writes nothing. Turning "Show my online status" off clears every `last_seen_ms`, and a `gone` with reason 2 clears its sender's. Never synced, and no row is ever sent anywhere |
| `quarantine` | Bounded metadata about rejected input; never plaintext or raw secrets |

## Indexes

The schema declared no indexes at all until version 17, so every lookup by a column that was
not the leading component of a primary key was a full table scan — under SQLCipher, where each
page read is a decrypt. Each is chosen from `EXPLAIN QUERY PLAN` against a seeded database and
asserted against the planner in
`test/features/local_storage/infrastructure/local_database_index_plan_test.dart`, because an
index the planner never chooses is write cost with no read benefit ([ADR-062](decisions/062-timeline-window.md)) —
and because on a join the planner also chooses the *order*, which changes the cost by a factor
of the conversation's length while changing neither the statement count nor the rows returned
([ADR-063](decisions/063-event-projection.md)).

| Index | Columns | What it answers |
|---|---|---|
| `messages_conversation_ordering` | `messages (conversation_id, deleted_for_me, ordering_ms, ordering_event_id, message_id)` | Every read of one conversation. Column order follows the timeline's own ordering key, so the same index answers the `WHERE`, satisfies the `ORDER BY` in both directions without a temporary B-tree, and covers the keyset cursor probe |
| `messages_pinned_by_conversation` | `messages (conversation_id, message_id) WHERE pinned` | The conversation's pins, and every conversation's pins in one query. Partial, so it holds a handful of entries; SQLite will only choose it for a query whose `WHERE` contains the bare term `pinned`, so both callers spell it unbound and neither sorts in SQL |
| `attachments_by_message` | `attachments (message_id)` | A page's attachments — and, on the write path, the `ON DELETE CASCADE` foreign-key check SQLite runs on **every** write to a `messages` row. Without it that check is a full scan of `attachments` per parent row |
| `application_events_conversation_apply_state` | `application_events (conversation_id, apply_state)` | The candidate events of one conversation, for a **projection rebuild**. Since [ADR-063](decisions/063-event-projection.md) that is the recovery path — an event-id conflict, a sender-counter rollback, an unsupported-event collision, a fork or a repair — and not the event path, which reads `application_event_targets` instead. It stays indexed because a fork is exactly when a device can least afford to read its whole log |
| `application_events_sender_counter` | `application_events (sender_device_id, sender_counter)` | The sender-counter uniqueness check every applied event runs. It has no conversation to narrow it: a replayed counter is a fact about a device |
| `outbox_operations_by_event` | `outbox_operations (event_id)` | A message's transport state |
| `inbox_envelopes_held_by_sender` | `inbox_envelopes (held_sender_user_id, sequence) WHERE held_sender_user_id IS NOT NULL` | The held senders and their counts and latest hold times (the Chats row, `watchHeldSenders`), a sender's oldest row, a release in mailbox order, and — read whole and unordered, at most 128 entries — the phone's oldest row, the expiry and the earliest hold time. Unordered on purpose: ordered by `sequence`, the planner walks the inbox's own sequence index instead ([ADR-093](decisions/093-held-first-message.md) D11) |
| `inbox_envelopes_held_by_session` | `inbox_envelopes (held_session_id) WHERE held_session_id IS NOT NULL` | Which held initial a follow-up belongs to, and the follow-ups that leave with their initial ([ADR-093](decisions/093-held-first-message.md) D13, D14) |
| `messages_unread_by_conversation` | `messages (conversation_id, unread) WHERE unread` | `conversations.unread_count`, which both projection paths recompute from the message rows so that the incremental one cannot disagree with a rebuild. Partial, so it holds only unread rows; `unread` is a column as well as the predicate, which is what makes it covering — without it SQLite keeps the query's own `unread` term as a filter and visits every row to evaluate it. Like the pinned index it is only chosen for a query whose `WHERE` spells the bare term ([ADR-063](decisions/063-event-projection.md)) |

`message_reactions` and `receipts` are keyed by `(message_id, ...)`, so their implicit primary-key
index already serves a lookup by message and no index is added for them.
`application_event_targets` is keyed by `(message_id, event_id)` for the same reason: its
implicit index answers the only question asked of it, and no foreign key is declared, because
`event_id` would then be an unindexed child key and SQLite would scan the table on every write
to `application_events`.
`unsupported_application_events` runs the same sender-counter check and is empty on a client at
the current protocol version, so it is deliberately left unindexed.

## The conversation window

`ConversationRepositoryPort.watchMessages` returns a **bounded page**, not the conversation.

- The window is a range over `(ordering_ms, ordering_event_id, message_id)`: the newest *n*
  for the first read, and an open-ended range anchored at the oldest loaded message for every
  read after it. Anchoring at the bottom is what lets a message arriving at the top join the
  window without displacing the message at the other end of it.
- Paging backwards resolves the next lower bound by key (`olderMessageCursor`), which reads
  that page and nothing before it. `OFFSET` is not used: it re-scans what it skips.
- One emission is a fixed six statements whatever the conversation's length — the page,
  whether anything older exists, the page's reactions, receipts and attachments as three
  set-based reads, and the conversation's pins. `test/features/messaging/local_read_cost_test.dart`
  asserts these as equalities across two conversation lengths.
- The pins on the page are **complete for the conversation**, not page-scoped, because the
  surface that lists them also counts them.
- A jump to a message outside the window (`messageCursor`, then `reveal`) opens the window far
  enough back to contain it, with a page of context below it.

## Attachment rows and decrypted files

*Since [ADR-089](decisions/089-direct-attachments.md) (prompt 2 of its phase, 2026-10-10). Schema 23 is unchanged.*

**The row.** An `attachments` row is keyed by the capability and names its message. Of the
values 0 to 8 the CHECK of `transfer_state` allows, the client writes three (D9):

| State | Means | `bounded_cache_handle_ciphertext` | `cache_expires_at` |
|---|---|---|---|
| `queued` (0) | not downloaded | null | null |
| `ready` (6) | a decrypted file is on this device | the cache id, as UTF-8 | its last open plus 7 days |
| `expired` (7) | the server no longer holds the attachment | null | null |

Every other state of a transfer — encrypting, uploading, sending, downloading, a failure —
lives in memory (`AttachmentUploads` / `AttachmentDownloads`) and dies with the process.
Until `AttachmentUploads._attempt` completes its upload (`AttachmentTransferService.createAndUpload`)
and calls `AttachmentMessagePort.send` (`SendConversationEvents.sendAttachments` ->
`PairwiseApplicationFanoutAdapter.commitLocalEcho` ->
`DriftPairwiseTransportStore.commitLocalEcho`), nothing is committed to Drift. That call
executes the **first durable message commit** in a single transaction (writing
`pairwise_local_applications`, `pending_send_preparations`, and
`DriftApplicationEventProjector` rows in `conversations`, `message_events`,
`stored_application_events`, `messages`, and `attachments` in state `queued`). Only after
that durable commit answers does `AttachmentUploads._adopt` read the `attachments` row and
call `AttachmentFileCache.adoptOutgoing`, moving the `outgoing/` copy into `plain/` and
marking the row `ready`.
`AttachmentLocalStatePort` (`DriftAttachmentLocalState`) is the one writer, and it throws an `ArgumentError` for any other
state, and for a cache id or an expiry that does not go with the state, before it writes. A row
that claims more than it holds — `ready` with no expiry or a cache id of the wrong form, or a
state another build wrote — reads as `queued`. The cache id is a random 32-character
lowercase hexadecimal string; it says nothing about the capability or the file.

**The projection (D10).** The projector writes a message's rows by capability. A row that
exists for the same capability and the same message keeps its state, its cache id and its
expiry, and is rewritten only when its descriptor changed, so a reaction, a pin, a receipt or
an edit re-folds the message without forgetting a downloaded file. Any other row starts as
`queued`. A message deleted for everyone or for me keeps no row, and a row whose capability
left the message is deleted; `deleted_for_me` lives on the message row, so a later re-fold
inserts nothing again. `deleteForMe`, `clearHistory` and `deleteConversationForMe`
delete the rows themselves. A message with an attachment and no caption gives the display
name of its first attachment (the first row written for it) as the Chats list preview.

The primary key holds **one row per capability**. A capability that two messages carry — the
same attachment forwarded on this device, or a descriptor a peer sends again — has one row,
and the message written last takes it, starting again as `queued`.

**A rebuild.** A conversation rebuild folds every message again through the same rules and
keeps the rows of the messages it keeps. Any path that deletes a `messages` row — the
projector removing a message whose create no longer stands, or a rebuild dropping a stale
row — deletes its attachment rows through `ON DELETE CASCADE`, and with them the cache ids.
The decrypted files are then named by nothing, and the next sweep deletes them.

**The files (D8).** Every file lives under one root, `secure_attachment_cache` in the
application's cache directory, which `ProtectedStorageChannel.erasePersistentArtifacts`
deletes recursively at logout and at revocation. The platform names it through the channel's
`privateCacheDirectory`; when it names none, or a path that is not an absolute path ending in
`secure_attachment_cache`, there is no root and attachments are not available. Nothing falls
back to another directory.

| Path | Holds |
|---|---|
| `plain/<cache id>/<safe name>` | one decrypted, verified file, named by one `ready` row |
| `outgoing/<id>/<safe name>` | one copy the picker made, until it is sent |
| `<cache id>.tmp` | a temporary file of encryption or download |

`AttachmentFileCache` owns `plain/`. It adopts an outgoing copy, or a decrypted temporary
file, by moving it under a new cache id and marking the row `ready` in the same serial step,
so no sweep meets a file before its row names it; a failure to mark the row deletes the file.
Opening a file moves its expiry to the open plus 7 days.

**The bounds.** An entry expires 7 days after its last open. `plain/` holds at most 256 MiB,
and above that the entry with the earliest expiry — the least recently opened — is evicted
first. An evicted, expired or missing entry returns its row to `queued`.

**The sweeps.** A sweep deletes every `plain/` entry no row names, returns to `queued` each
row whose file is missing or expired and deletes its directory, deletes every `outgoing/`
entry no live upload job holds, and holds the bound. When the rows cannot be read it deletes
nothing. A sweep runs:

- before the first transfer of the process, and every later transfer waits for that sweep;
- after the user deletes a message for me or for everyone, and after the user clears a
  conversation, from the messaging use cases through `AttachmentSweepPort`.

The first sweep of the process, whichever of these runs it, alone also deletes the files at
the top level: the transport keeps the record of a partial download in memory only, so when a
process starts no temporary file is anybody's. The application composes one
`AttachmentFileCache` for the process, and every sweep, adoption and eviction runs in its one
queue.

A message a peer deletes for everyone loses its rows at once; its file goes at the next sweep.

## Identity and uniqueness

- `event_id` and logical `message_id` are globally unique random IDs.
- Backend envelope IDs are unique inbox keys.
- Applying the same event more than once is a no-op.
- Outbox uniqueness includes logical operation and recipient device, so a refreshed
  device list can add work without duplicating accepted recipients.
- Each target persists the exact encrypted blob until terminal acceptance/staleness so an
  ambiguous retry cannot advance the Double Ratchet a second time.
- Database constraints enforce uniqueness; application pre-checks alone are insufficient.

## Transaction boundaries

### Send

**Two transactions, and the request between them is what makes that safe.** The first —
the local echo — writes the logical event, the opaque payload, a `pending_send_preparations`
row, and the message projection. It touches no network, so the message is on the timeline
at the speed of a local write. The second, run by the delivery cycle after it has resolved
the recipient set and sealed one envelope per device, writes the outbox rows and deletes
the preparation row *in the same transaction*. A process killed anywhere between them comes
back to a send that is either owed or queued, never both and never neither
([ADR-061](decisions/061-durable-send.md)).

Encryption and network execution still occur outside any database transaction, and the
result is still committed in a second one; what changed is which side of the first
transaction the user's message is on.

A message's transport state is derived from `outbox_operations` when it has rows there and
from `pending_send_preparations` before it does. It is written to `messages.status` at
projection time and updated narrowly on every attempt transition, and a projection rebuild
carries the existing value through rather than re-deriving it — the same rule `alerted`,
`starred` and `delivered_receipt_sent` already follow.

A group message reads as sent only when none of its copies is still owed, so a partly
accepted fan-out reads as sending. How far it has got is read from the same rows: the
copies the server has accepted, out of the copies owed to devices still in the set, where a
`stale` or `removed` row leaves the count and a full device's waiting row stays in it. The
count is taken only for messages whose status is still queued, sending, or partially
accepted, so it costs what is in flight rather than what is in the history.

### Receive

One transaction records the envelope, applies a verified event, updates projections,
creates receipts, advances the contiguous sequence checkpoint when allowed, and marks
the envelope ready to acknowledge. The ack is
sent only after commit. A crash before ack causes a safe duplicate.

Applying a verified event re-folds **only the messages that event is a fact about** — one for a
create, an edit, a delete, a reaction or a pin, and one per named id for a receipt — reading
each message's own facts out of `application_event_targets` and writing back through the same
projection function a rebuild uses. The full rebuild remains the definition of a correct
projection and remains the path for an event-id conflict, a sender-counter rollback, an
unsupported-event collision, and any fork or repair; where the two disagree the incremental one
is wrong ([ADR-063](decisions/063-event-projection.md)). Both are inside the same write transaction as the event
insert they belong to, so a process killed mid-apply rolls back to a state from which
re-presenting the event converges.

### Device enrollment

Before the registration POST, one encrypted-database transaction persists the flow,
phase, public-key fingerprint, and complete Rust-owned device key package. The POST is
never automatically replayed after an in-flight process death or transport response
loss. Its assigned device ID, the **one full-scope session token** (`token`, `expiresAt`,
and `lifetime`, written to `account_session` via `SessionTokenStore.replaceWithAtomicMutation`
in `DriftEnrollmentJournalStore.persistRegistrationResult`), and the `registeredUnsigned`
journal phase commit in one transaction; an in-flight row observed after restart is
converted to the explicit ambiguous-outcome reconciliation phase.

Every later phase is persisted before its network side effect can be retried. In
particular, the exact device-log record and predicted sequence are durable before
append. Completion atomically moves the opaque device and cross-signing identity
packages to `secure_secrets`, writes the verified local public projections, deletes the
enrollment row and new-account marker, and only then releases the route-level messaging
withhold. The entered recovery secret is never a column. The first-device display
secret exists only inside the encrypted, resumable identity package until explicit
confirmation, after which display material is sanitized and overwritten.

### Group state

A control event, the group projection it leads to, the conversation projection, and the
exact payloads it owes other devices commit in one transaction, with a compare-and-swap on
the held control revision and state hash. A received event commits in the same transaction
as the pairwise receive that carried it, so its envelope is acknowledged only once the
change is durable. A transcript a member sent is stored row by row, and every row is checked
against the one before it when it is read back, so a broken chain is never handed to
anybody. A fork moves the group to quarantine; an event its signer was not allowed to make
is recorded in `quarantine` and dropped. An open row in `group_state_requests` makes an
active group read as waiting for its state, which withholds sending and group changes until
a member answers.

### Voice room state

A room is held exactly as a group is, with the same compare-and-swap, the same
single-transaction receive and the same transcript checks, in its own four tables. It
writes no conversation row, because a room has no timeline, and a call writes no row at
all. An open row in `room_state_requests` makes an active room read as waiting for its
state, which withholds joining a call, inviting, renaming and leaving until a member answers; a
room's gap row does not hold the checkpoint's gap open. A change that gives this device a
room or adds a member empties `room_states.sessions_checked_at`, which makes the room's
check for missing pairwise sessions due ([Starting the sessions a call needs](../contracts/VOICE-V1.md#starting-the-sessions-a-call-needs)). Rejected room events are recorded in `quarantine`
under reason codes 48 to 51.

## Migrations

[LocalDatabase](../../lib/features/local_storage/infrastructure/database/local_database.dart)
runs upgrades with `MigrationStrategy.onUpgrade` inside a Drift transaction. Its
`beforeOpen` enables foreign keys and checks an existing database with `PRAGMA quick_check`.
The [migration fixture](../../test/features/local_storage/infrastructure/local_database_migration_test.dart)
covers upgrades and the matching fresh schema.

- Every schema change has forward and rollback/restore tests using representative
  encrypted databases.
- Migrations are transactional where SQLite permits.
- Crypto-format changes are separate from SQL schema changes.
- A failed migration leaves the previous database recoverable and blocks normal startup
  with a non-destructive error.
- Release builds never auto-delete a database to "fix" migration failure.
- Schema version 11 adds nullable deterministic-projection, signed-payload, and signer-
  proof columns to `group_control_events` while preserving older rows. An older row may
  remain readable as local history, but absent cryptographic evidence cannot construct a
  verified v3 Welcome transcript and therefore fails closed. Disposable v2 beta groups
  must be recreated/rejoined; no opaque MLS state is silently rewritten.
- Schema version 14 adds `inbox_envelopes.inspection_failures` and carries a one-shot,
  idempotent repair for the devices that ran the delivery engine before
  [ADR-060](decisions/060-delivery-latency.md): non-terminal inbox and outbox rows are reset to a zero attempt
  count with no due time, a conversation that has messages is un-tombstoned, and a
  conversation whose row is missing entirely is rebuilt minimally from `MAX(ordering_ms)`.
  It touches no message content, no envelope ciphertext and no projection ciphertext, and
  is safe to run twice.
- Schema version 15 adds `messages.delivered_receipt_sent`, a durable one-shot marker in the
  style of `messages.alerted`. Whether a delivered receipt was owed used to be re-derived on
  every projection rebuild from properties of the message that never change, so every rebuild
  re-queued one for every message the conversation had received — and a receipt is an event
  at the far end, so two devices sustained the loop indefinitely ([ADR-060](decisions/060-delivery-latency.md)).
  The upgrade marks every existing message as already acknowledged and empties the pending
  queue, so it does not itself send one more round.

- Schema version 16 adds `pending_send_preparations`, the durable request for a fan-out a
  committed message is still owed ([ADR-061](decisions/061-durable-send.md)). Nothing is back-filled and
  nothing is repaired: every message already on a device either has its outbox rows or has
  reached a terminal state, so there is no send this table would have been holding.

- Schema version 17 creates the first six indexes above and does nothing else
  ([ADR-062](decisions/062-timeline-window.md)). It is additive: no table is created, dropped, re-keyed or
  rewritten, and no row moves. Each declaration carries `IF NOT EXISTS`, so the same statement
  serves `createAll` on a fresh install and the upgrade step on an existing one. It is **not
  free on a populated database**: `CREATE INDEX` reads its whole table once, so this is two
  passes over `messages`, two over `application_events` and one each over `attachments` and
  `outbox_operations`, under SQLCipher where every page read is a decrypt. It is paid once, at
  the first open after the update, alongside the `PRAGMA quick_check` already run at every
  open, and the database file grows by roughly 18%.

- Schema version 18 adds `application_event_targets` and
  `messages_unread_by_conversation`, and **back-fills the first from the events already
  stored** ([ADR-063](decisions/063-event-projection.md)). The back-fill is not an optimisation: an empty target
  table would not be a slower projection but a wrong one, because an edit landing on a message
  whose create has no row there would fold the edit alone and find no message to edit. The four
  single-target kinds are one set-based statement; creates and receipts carry their message ids
  inside the projected body, so those are read in keyset pages over the primary key, decoded
  and written back in batches — one pass over `application_events`, of the same order as the
  `CREATE INDEX` statements schema 17 already paid, with a JSON decode on top, and never the
  bodies of a whole event log in memory at once. SQLite's JSON functions are not used: whether
  the SQLCipher build has them is not something to discover during a migration on a phone. Every insert is `INSERT OR IGNORE`, so an
  interrupted upgrade that is retried cannot collide with itself, and a body that cannot be
  decoded is skipped rather than failing the upgrade. No column is added, no table is dropped
  or re-keyed, and no existing row is rewritten. A projection rebuild also rewrites the index
  rows for every fact it folds, so the recovery path repairs an interrupted back-fill.

- Schema version 20 drops `mls_key_package_maintenance_states`. The server deleted MLS and
  its KeyPackage routes, so nothing uploads a KeyPackage and the table's upload bookkeeping
  has no writer and no reader. Only a closed-beta database ever held a row; on every other
  the table was created empty and stayed empty. The step issues `DROP TABLE IF EXISTS`, so a
  database that never had the table upgrades as well, and schema 9 no longer creates it on
  the way.

- Schema version 21 drops `mls_groups.opaque_crypto_state_handle`. The column held each
  group's sealed MLS state, which only the closed-beta core could open, and its one reader
  went with the MLS port. Production never wrote a group row; the closed-beta build and the
  development preview did, and no build can use that state now. The step reads
  `PRAGMA table_info` before it drops, so a database that never had the column upgrades as
  well. The rest of the group row stays.

- Schema version 22 replaces the group tables rather than reshaping them. `mls_groups`,
  `memberships` and every group table are dropped, children first, and `group_states`,
  `group_control_events`, `group_outbound_objects` and `group_state_requests` are created
  empty. Every dropped row was written by the closed-beta or development-preview MLS stack
  under a control encoding and signatures no build can verify any more, and a group whose
  transcript cannot be verified cannot be carried forward; production never wrote a group
  row. `memberships` goes because its user foreign key cannot hold a member who is not a
  contact, and the member set lives in the group's own projection now. The conversations
  those groups owned are tombstoned, keeping their history on disk, and envelopes held back
  for an MLS re-admission return to ordinary inspection.

- Schema version 23 deletes `voice_rooms` and creates `room_states`,
  `room_control_events`, `room_outbound_objects` and `room_state_requests` empty
  ([ADR-077](decisions/077-voice-mesh.md) D6). `voice_rooms` described a server room — a capability, a name
  the server stored, a live count it counted — and nothing ever wrote or read it. The drop
  runs with `secure_delete` on, so the table's pages are zeroed rather than left on the free
  list with their contents, and the connection's own setting is restored after it. A
  database this build made and something stamped back loses its room tables to the same drop
  and gets them back empty.

- Schema version 24 adds the nullable `receipts.read_at_ms`, the read time of a read row
  ([ADR-091](decisions/091-group-receipts.md) D9). Nothing is back-filled: a row written before the step keeps no
  time until a later receipt or a rebuild rewrites the receipts of its message. The step reads
  `PRAGMA table_info` before it adds the column, as the schema-12 step does, so a database whose
  recorded version is behind its real shape upgrades as well. No other table or column changes.

- Schema version 25 holds a first message from a sender this account has not verified
  ([ADR-093](decisions/093-held-first-message.md) D11). It first repeats the schema-22 step, returning every
  `inbox_envelopes` row in state 5 to 0, so no row reaches the new meaning of 5, `held`, from
  the old one, `blockedByQueueGap`, which nothing has written since. It then adds the four
  nullable columns `held_sender_user_id`, `held_session_id` (16 bytes by a column check),
  `held_initial` and `held_at`, each only when `PRAGMA table_info` does not list it, and
  creates `inbox_envelopes_held_by_sender` and `inbox_envelopes_held_by_session` with
  `IF NOT EXISTS`. Nothing is back-filled, and no other table or column changes. The CHECK
  constraint on `processing_state` already allowed 5, so the table is not rebuilt.

### Schema 26

Schema 26 creates `presence_devices` for the peer-device probe ledger and local last-seen
time ([ADR-098](decisions/098-presence-and-typing.md) D8). `LocalDatabase` calls
`migrator.createTable(presenceDevices)` when `from < 26`. The table starts empty on a
genuine upgrade. `CREATE TABLE IF NOT EXISTS` preserves rows if an existing schema 26
database was stamped back. The migration fixture exercises both cases.

### Schema 27

The Drift upgrade creates `contact_entries`, `blocked_peers` and `co_member_names` using
`CREATE TABLE IF NOT EXISTS`. It preserves legacy data for the separate
[session migration](../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#36-migrating-the-cached-directory).
The register tables accept revisions 1 through 4,294,967,295 and order writes by
revision, then by the raw bytes of the canonical lowercase author UUID. Each of
the three tables has its own peer-ID primary key and is independent of `users`.

The session migration creates revision-one entries for direct peers and verified
peers, keeps names for eligible co-members, and clears the old directory. Parent
rows with foreign-key children remain as unlabelled anchors. The repository
returns the new kind-1 records so authenticated startup can stage bounded own-device
sends in the same transaction as the marker `contacts.directory_migrated.v1` (value
version 1). The delivery cycle resumes owed sends from the existing pairwise preparation
queue. Group and room changes and contact removals prune names that are no longer
needed by a saved contact or shared active membership.


### Schema 28

The Drift upgrade creates `peer_verification_claims`, `carried_over_confirmations`, and
`peer_notice_states` using `CREATE TABLE IF NOT EXISTS`, preserving rows if an existing
schema 28 database was stamped back to schema 27.

`peer_verification_claims` stores the signed `CPCTV001` kind `3` record (`rawNoticeBytes`),
claimed `subjectMasterPublic`, Ed25519 signature, `replyRequested`, `receivedAtMs`, and
`fromSnapshot` (which suppresses incoming alerts for claims forwarded from an own device's
snapshot). Unauthenticated claims expire after 30 days and are capped at 64 rows, evicting
the oldest `receivedAtMs` first.

`carried_over_confirmations` records pre-upgrade mutual trust anchors computed once by
`MutualTrustMigrationService` (or imported via `CPCTV001` kind `6`) when a verified peer
already has at least one committed direct message event authored by that peer.

`peer_notice_states` tracks the UTC day (`lastDailyNoticeUtcDay`) of the last notice sent
toward a peer for daily rate limiting and the peer's advisory `protocolNoticeVersion`
received via `CPCTV001` kind `4`.

## Protected store ownership and lifecycle

`SecureLocalStorageRuntime` binds the protected SQLCipher store to a canonical owner record persisted atomically inside `local_preferences` under `protected_store.ownership.v1` (`version: 1`, `{user_id, device_id?, server_origin?}`). Ownership is derived from verified authentication grants, the account identity and versioned device state packages, or consistent pre-existing durable rows — never from mutable usernames, `authentication.login_hint.v1`, contact rows, or newly written session tokens.

### Inventory and preference scope

- **Device-wide preferences** (`appearance.theme.v1`, `appearance.language.v1`, `disclosure.acknowledged_revision.v1`, `notifications.permission_requested.v1`): tolerated in an otherwise empty pre-auth database and preserved across clean first-time binding.
- **Account-scoped protected state**: `account_session` (token cache), `account_identity` (public cross-signing projection), `secure_secrets` (`account-cross-signing-state-v1`, `current-device-key-state-v1`, PQ/prekey handles), `enrollment_intent`, `devices` / `device_log` / `device_log_mutations`, `pairwise_*` ratchets/counters/prekeys, `outbox_operations` / `pending_send_preparations`, `conversations` / `messages` / `attachments` (plus `secure_attachment_cache`), and account-scoped `local_preferences` entries (`authentication.login_hint.v1`, `authentication.new_account.v1`, `own.devices.etag.v1.<user_id>`).

### Legacy store inspection and quarantine

On open, bootstrap (`ProtectedStorageBootstrapAdapter`), or login (`CoordinatedAuthenticationSession.acceptLogin`):

1. An empty database (including one holding only device-wide preferences) remains unbound until a session or `runOwnedWrite` transaction commits `protected_store.ownership.v1`.
2. An unbound populated database is adopted **only** when non-conflicting preexisting durable evidence proves a single `(user_id, device_id?)` owner consistent with the cryptographic packages, enrollment intents, own-device records, or a lone pre-enrollment `account_session`/`enrollment_intent`. A matching `authentication.login_hint.v1` alone never proves ownership, and foreign rows are never silently relabeled.
3. Ambiguous ownership (conflicting owners across tables or unowned user data) or a `server_origin` mismatch fails closed: the runtime immediately revokes any active generation and performs a full cryptographic wipe before exposing the store cleanly or accepting a new account.

For bound and unbound stores, inspection binds the device secret row version to its
package magic. Version 1 uses the enrollment projection. Version 2 uses the
[read-only native owner inspection](../contracts/CRYPTO.md#version-1-enrollment-bindings).
Both require a nonzero owner ID that matches the other account evidence. If native
validation cannot finish, bootstrap and session preparation close the handle and
report unavailable. A subsequent attempt can inspect the same store and history.

### Serialization, generation revocation, and crash-safe teardown

- **Serialized runtime and generation checks**: `open`, `close`, `wipe`, `prepareForSession`, `inspectAndOpenForBootstrap`, and `runOwnedWrite` run sequentially under one runtime serializer. Any close, wipe, or session switch advances `_generation` and emits `StorageGenerationRevoked` before opening or publishing a handle, so an in-flight `open` paused on Keystore unlock or SQLite initialization/migration cannot publish a stale handle or recreate a wiped owner. Wrapping-key loss (`wrappingKeyLoss`) and SQLite integrity failures inside `open` / `prepareForSession` wipe without re-entering the runtime lock.
- **Ordered teardown and `pending_wipe_v1`**: Before destroying the Keystore key or erasing files, `wipe()` writes `pending_wipe_v1` in `noBackupFilesDir` (`StorageWipeJournal` / `AtomicFile`), runs registered `StorageTeardownParticipant`s (`onBeforeStorageTeardown`) and clears volatile plaintext, closes the SQLite handle, calls `destroyWrappingKey()`, removes the SQLite database plus `-wal`, `-shm`, `-journal`, and `secure_attachment_cache` (`erasePersistentArtifacts`), and clears `pending_wipe_v1` only once artifact deletion succeeds. If the process crashes or deletion fails partway through, `open()` stays blocked across restarts until `completePendingWipe()` finishes teardown.

- **Unexpected wipe diagnostics**: After writing `pending_wipe_v1` and before teardown,
  Android records the last unexpected wipe as one code in `unexpected_wipe_v1`, an
  `AtomicFile` in `noBackupFilesDir`. The code survives cleanup, restart, and sign-in
  to a fresh store. Logout, self-revocation, remote revocation, and owner change clear
  it, including when those wipes resume. Diagnostic I/O failures do not block teardown.
  The format-4 diagnostic report displays the code under `[storage]` as
  `unexpected_storage_wipe`. It displays `none` for a missing record and `unknown`
  if the record cannot be read or validated. The record holds only the code.

## Retention and deletion

- Acked raw envelopes are removed after their logical event and local projection are safe.
- Retained pairwise metadata is pruned on a sixteen-day cutoff, **except** the opaque
  payload of a send whose preparation is still owed. Discarding those bytes would leave a
  message on screen that nothing can ever seal.
- Ratchet skipped keys obey the bounds in [Pairwise transport version 1](../contracts/PAIRWISE-V1.md).
- Decrypted attachment files live in one bounded cache: 7 days after the last open, 256 MiB,
  least recently opened first ([Attachment rows and decrypted files](#attachment-rows-and-decrypted-files)).
  No thumbnail is made.
- Delete-for-me creates a tombstone and deletes the message's attachment rows in one
  transaction, and the sweep that follows deletes the decrypted file.
- Logout/revocation closes handles, deletes the database key, then removes database and
  cache files. Key destruction is the primary cryptographic erasure boundary.
- **Local-only history loss and recovery limits**: Any local wipe — including logout, device revocation, owner change without logout, device replacement, server mismatch, ambiguous legacy store retirement, or wrapping-key loss — permanently destroys local message history, pairwise ratchet sessions, unuploaded attachment keys, and device-only state, and erases device-wide preferences (`appearance.theme.v1`, `appearance.language.v1`, `disclosure.acknowledged_revision.v1`, `notifications.permission_requested.v1` per [ADR-057](decisions/057-measured-settings.md)). Expiry and offline-restore transitions that retain the store preserve those device-wide preferences. Re-authentication recovers identity keys only from the server `CPKBV001` backup (user recovery secret required); message history can arrive only from an existing online cross-signed device.

## Search

The encrypted database **is** the index. `messages` holds the decrypted message
projection inside SQLCipher, under the Keystore-wrapped key, and a search is a filter
over rows that are already there. Since [ADR-062](decisions/062-timeline-window.md) a conversation's stream
carries a window, so an in-conversation search covers that conversation's **loaded** local
history: the filter still reads every row it is given, and what it is given grows as the user
pages backwards. A result outside the window is still reachable, because a jump to a message
loads it first. No separate
index structure is built: it would hold a second copy of every message body, enlarge what
a wipe has to reach, and buy nothing at this scale ([ADR-057](decisions/057-measured-settings.md)). If a browser target is approved, it must index decrypted session content in memory. Search input and results
never leave the device. Each surface states its own scope.

### Schema 29

The migration creates `profile_keys` and `own_profile_states` in the account database, and rebuilds `profiles` without a foreign key to `users` so authenticated co-member profiles can live independently of saved contact rows while clearing legacy unauthenticated rows. Both new tables start empty on upgrade, and existing logout/revocation wipes cover them. Reopening a database stamped back to version 28 preserves existing keys, the own head and rotation progress.

### Schema 30

Schema 30 binds `peer_verification_claims` to `(subject_user_id, peer_user_id)` with canonical lowercase UUID, key/signature/notice length (`32`/`64`/`140`), and `subject_user_id <> peer_user_id` check constraints. On upgrade from older schemas, the migration inspects `protected_store.ownership.v1`, `account_session`, and `account-cross-signing-state-v1` together with each stored `raw_notice_bytes` payload: rows whose canonical `CPCTV001` kind-3 bytes, `signer_user_id`, `subject_user_id`, `subject_master_public`, `signature`, and `reply_requested` flag match a non-conflicting active owner and current master public key are preserved under normalized lowercase UUIDs; invalid, stale-key, foreign-subject, or ambiguous-owner rows are discarded and recorded in `quarantine` (reason code `31`, empty `opaque_digest`) instead of backfilling an unknown subject from the current session. Runtime reads, reactive streams, projection joins, history exports, and Chats verification banners enforce the same active owner, local master key, and storage generation.

### Schema 31

A null `devices.public_bundle` means the contact cache has no recipient for that
device. An authenticated contact refresh replaces this projection and retains
own-list fields and the local prekey rotation day and version. The version in
the public bundle belongs to the contact snapshot. Enrollment records the
current device immediately. The Linked Devices screen shows its row after the
authenticated listing supplies a creation date. The first listing refresh
after upgrade ignores a version-1 ETag because older contact writes could
erase rows that the tag covered. It stores a version-2 ETag with the full
listing in one transaction.

### Schema 32

Three partial indexes support [ordered delivery](SYNC.md#outbox).
`inbox_pending_session` orders pending envelopes by the public pairwise session
ID and mailbox sequence. `outbox_session_start` finds unaccepted initial copies by
recipient device and session ID. `outbox_verification_notice` finds notices by
recipient device and attempt state. Creation and upgrades build them transactionally
over existing rows. No ciphertext, retry time or held metadata is rewritten.

The account store records terminal failure of an initial verification obligation
under `contact.failed_initial_notice.v1.<peer>` in `local_preferences`. This flag
can only stop a send. Acceptance of a later verification notice to that peer clears
it in the outbox transaction. It carries no identity or verification evidence.

### Schema 33

Each direct chat has two local counters, initially zero. Clear history and Delete
chat increment `history_version` in the same transaction as removal. Delayed draft
writes must still match it. Only Delete chat increments `delete_version`, which
guards the commit of outgoing work. These values stay on this device. The
ordering index groups rows by local visibility within a conversation so the
page and cursor queries can skip the entire hidden history in one seek.

Earlier versions hid all existing rows when deleting a chat but left the chat
hidden even after a new message. The upgrade restores a hidden DM only if it
contains a message still live for this user and everyone. It drops stale drafts
on hidden DMs and recomputes affected summaries from visible rows, preserving
read and alert markers. It never resubmits events, issues receipts or replays the
outbox. This repair excludes groups and Saved Messages. See the
[DM deletion rules](../contracts/MESSAGES.md#edits-reactions-pins-and-deletion).
