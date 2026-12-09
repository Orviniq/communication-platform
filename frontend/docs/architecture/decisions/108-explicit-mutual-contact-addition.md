# ADR-108 — Explicitly add a selected mutual peer to contacts

- **Status:** Accepted (2026-12-09)
- **Decision reference:** The repository owner explicitly approved the
  [exact proposal revision](https://github.com/Orviniq/communication-platform/pull/116/commits/59ccb25ff2edf513ef750418d3901f0e03629ccb)
  in the work session for PR #116.
- **Date:** 2026-12-09
- **Amends:** [Contacts and trust §3.2](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#32-adding-and-removing), the three-path entry rule under [server ADR-0029](../../../../docs/architecture/decisions/0029-a-contact-code-and-verification-by-both-people.md) and the entry policy of [ADR-105](105-client-contacts-and-blocking.md)
- **Related:** [Server ADR-0028](../../../../docs/architecture/decisions/0028-an-exact-username-lookup-replaces-the-directory.md), [ADR-102](102-unknown-user-names.md), [ADR-106](106-mutual-verification-and-admission.md), [ADR-107](107-profile-publishing.md)

## Context

Someone can compare safety numbers with a peer and reach `MUTUAL` before saving them.
The existing profile action sends that person back to exact-username lookup if the app
does not hold a matching result. The user may have no username to enter, and the peer
may have opted out of discoverability. The client already holds the selected identity
and can evaluate its trust locally.

Shared membership grants access in the context of a particular group or room. It does not
establish two-way verification or express a choice to keep someone after that membership
ends. A self-asserted notice is only a claim until this account has verified the peer's
master key out of band and the claim is authenticated. Use the derived state in
[contacts and trust §5.5](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#55-the-conversation-state);
keeping a notice or having contact with the account is insufficient.

## Decision

Add one path to §3.2 for a selected unsaved peer. Show **Add to contacts** for a locally
derived `MUTUAL` peer who is unblocked and ask the user to confirm the selected peer and
the sharing consequences. Recheck the active owner account, the same selected non-self
peer, current local `MUTUAL` state and block record at the write. A missing or failed
check aborts the write. The write uses the peer's stable `userId` and a nullable reliable
local username bound to that ID. Display names, placeholders, roster labels and raw IDs
cannot supply a username.

| Local state for the selected account | Direct add |
|---|---|
| `MUTUAL`, unblocked, other account | Available with explicit confirmation and a fresh check at the write |
| Mutually verified but blocked | Unavailable |
| One-sided verification, with or without a notice | Unavailable |
| Shared group or room membership alone | Unavailable |
| Self | Unavailable |

An existing chat, a held message, or a notice alone confers no eligibility. A safety-number
comparison verifies without saving. The one-time §3.6 legacy conversion keeps its existing
scope. New entries come from explicit user actions. There is no roster import or reverse
lookup.

When the direct action is unavailable, **Find by username** opens the empty exact lookup
form. The user enters the name and may explicitly save the returned match without
verifying it. Opening a chat saves nothing. The existing discovery limits and uniform
miss behavior apply. Keep both pending §4 paths. A live scan adds and verifies. Reading
from an image adds without verifying.

## Sharing consequences

An eligible saved peer can receive the current published profile and later updates under
[contacts and trust §7](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#7-the-profile-key-and-its-rotation-on-blocking-and-on-removal).
A shared active group or room can already grant that profile to an unblocked co-member.
When both paths apply, the peer already qualifies for the same profile. Saving keeps the
direct grant available after shared membership ends while the peer remains saved,
unblocked and `MUTUAL`. Saving sends no contact-added notice and does not change the
peer's contact list.

Under [presence and receipts §4](../../../../docs/client/CLIENT_PRESENCE_AND_RECEIPTS.md#4-who-can-see-my-status),
**My contacts** includes saved unblocked `MUTUAL` peers. **Everyone I share a chat with**
already includes unblocked `MUTUAL` direct peers and eligible verified group co-members.
**Nobody** excludes everyone. Visibility requires each peer to be in the other's audience.
Each account controls its own selection, so a save alone does not disclose status or
establish reciprocal consent. The account-wide audience choices and encrypted privacy
record are pending. The implemented setting is a reciprocal per-phone on/off switch.

The contact write syncs only to the owner's other devices through the existing encrypted
kind-1 record. Trust and blocking remain independent, and direct messaging still requires
`MUTUAL`. The change uses the existing routes, discovery limits and wire formats.

## Implementation status

See [Frontend status](../../STATUS.md#platform-identity-and-content) for the outstanding
client work.
