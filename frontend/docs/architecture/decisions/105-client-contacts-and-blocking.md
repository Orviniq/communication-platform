# ADR-105 — Client contacts, private blocking, and own-device sync

- **Status:** Accepted (2026-12-03)
- **Related** [ADR-104](104-exact-lookup-and-contact-protocol.md), [Contacts and trust §3](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#3-the-contact-list), [CPCTV001 §6](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#6-the-cpctv001-payloads)
- **Proposed amendment:** [ADR-108](108-explicit-mutual-contact-addition.md) adds an explicit entry-write path for a selected mutual peer under §3.2.

## Decision

Store the account’s contact list in `contact_entries` and block state in
`blocked_peers`. The two registers are independent. Each uses the greatest
`(revision, author_device_id)`, comparing unsigned 32-bit revisions before raw
device UUID bytes. Removed contacts and unblock writes remain as register values so
earlier writes cannot reappear. `co_member_names` holds local labels derived from
shared active group or room membership.

The authenticated §3.6 startup migration seeds revision-one entries from direct
conversations and verified trust, copies eligible co-member labels, and clears the
legacy `users` directory. Rows needed by existing FK children survive as scrubbed
anchors. The migration transaction includes the durable own-device preparation rows
and `contacts.directory_migrated.v1` marker. A failed stage rolls back the conversion.
See [local data](../LOCAL-DATA.md).

Kinds 1 and 2 from [the native codec and its vectors](104-exact-lookup-and-contact-protocol.md)
travel as ordinary encrypted durable envelopes to other live devices on the same
account. The inspector refuses peer-authored control and batches naming the receiving
account. Accepted registers commit with the ratchet and replay marker. History
transfer sends both registers in batches of up to 256 to the target device before
completion, even when the source has no local chat history. See [sync](../SYNC.md).

Blocking keeps direct content, receipts, alerts, typing, and presence out of the
conversation. Verified direct traffic still advances the pairwise session before
acknowledgement. An unverified first envelope stays unopened and its sender stays out
of the alerts list while blocked. Signed shared-group control continues through its
existing verification and commit path. Contact removal preserves verification and
history. Profile publication and key rotation are deferred to Phase 4. See
[blocking](../../contracts/MESSAGES.md#blocking) and [screens](../../ui/SCREENS.md#contact-profile--safety-number-verification).
