# ADR-103: A group member holds a user id, a role and a membership state, and no name

- **Status:** Accepted (2026-12-01)
- **Date:** 2026-12-01 (implemented on `frontend-group-member-fields`)
- **Related:** [ADR-075](075-pairwise-groups.md), [ADR-077](077-voice-mesh.md), [ADR-090](090-group-timeline.md), [ADR-091](091-group-receipts.md), [ADR-096](096-group-moderation.md), [ADR-102](102-unknown-user-names.md), [LOCAL-DATA.md](../LOCAL-DATA.md), [MESSAGES.md](../../contracts/MESSAGES.md), [SCREENS.md](../../ui/SCREENS.md), [STATUS.md](../../STATUS.md)

## Decision (Position)

Removed the dead `displayName` and `verified` fields from `GroupMember` and stopped writing them into the stored `group_states` projection so group member identity, role, and membership state are separated from contact naming and trust resolution:

1. **D1 — The member ([group_model.dart](../../../lib/features/groups/domain/group_model.dart)):** `GroupMember` holds `userId`, `role`, and `membership` only. It holds no `displayName` and no `verified` flag.
2. **D2 — The stored projection ([drift_group_repository.dart](../../../lib/features/groups/infrastructure/drift_group_repository.dart)):** `_encodeState` stops writing `name` and `verified` for each member in `group_states.control_projection_ciphertext`. `_decodeMember` accepts both a row carrying those keys and a row without them, ignoring any `name` and `verified` keys while leaving the rest of the row unchanged.
3. **D3 — Compatibility cost:** A client build older than this one refuses a group state written by this build because its `_decodeMember` requires `name` (`String`) and `verified` (`bool`). Accept this cost and write no placeholder key for it.
4. **D4 — Create ([group_use_cases.dart](../../../lib/features/groups/application/group_use_cases.dart), [create_group_page.dart](../../../lib/features/groups/presentation/create_group_page.dart)):** `CreateGroup` stops taking `ownerDisplayName`, and `CreateGroupPage` stops reading the account username (and removes its `ownerDisplayName` parameter). The username remains in `AuthenticationViewState`, because `groupMemberNamesProvider` uses it for this account.
5. **D5 — The picker ([group_callbacks.dart](../../../lib/features/groups/presentation/group_callbacks.dart), [create_group_page.dart](../../../lib/features/groups/presentation/create_group_page.dart), [add_group_members_page.dart](../../../lib/features/groups/presentation/add_group_members_page.dart)):** `GroupPickerContact` keeps `name` and `verified`, which feed the picker rows from contacts. Only the `GroupMember` instances built by the pages lose those two fields.
6. **D6 — Untouched:** Change no signed control event, no sync payload (`CPGSV001`), no Rust code, no table, and no column. `group_states.state_version` is a write counter, not a format version, and is unchanged.

## Rationale

- The Phase 4 group names work and [ADR-102](102-unknown-user-names.md) moved all group member name and verification resolution to `groupMemberNamesProvider` ([group_member_name_providers.dart](../../../lib/app/dependencies/group_member_name_providers.dart)) over the local contacts store, leaving `GroupMember.displayName` and `GroupMember.verified` unread by any screen.
- **Precedent:** `RoomMember` of a voice room ([room_model.dart](../../../lib/features/voice/domain/room_model.dart)) already holds `userId` (and `membership`) only, keeping no display name and no verification state of its own because screens read those from contacts.
- Keeping `_decodeMember` tolerant of existing `name` and `verified` keys lets databases created by earlier builds open without a schema migration, while writing no placeholder keys avoids carrying dead fields forward.

## As built

- **Domain and application:** Removed `displayName` and `verified` from `GroupMember` ([group_model.dart](../../../lib/features/groups/domain/group_model.dart)) and removed `ownerDisplayName` from `CreateGroup` ([group_use_cases.dart](../../../lib/features/groups/application/group_use_cases.dart)).
- **Infrastructure:** Removed `name` and `verified` from `_encodeState` and `_decodeMember` in [drift_group_repository.dart](../../../lib/features/groups/infrastructure/drift_group_repository.dart), and removed `displayName: ''` from `decodeGroupControlProjection` in [native_group_control_crypto.dart](../../../lib/features/groups/infrastructure/native_group_control_crypto.dart).
- **Presentation:** Removed `ownerDisplayName` and member `displayName`/`verified` passing in [create_group_page.dart](../../../lib/features/groups/presentation/create_group_page.dart) and [add_group_members_page.dart](../../../lib/features/groups/presentation/add_group_members_page.dart) while keeping `GroupPickerContact.name` and `GroupPickerContact.verified`.
- **Tests:** Updated 18 group unit, repository, crypto, inbox, and widget test files and added explicit coverage in [drift_group_repository_test.dart](../../../test/features/groups/infrastructure/drift_group_repository_test.dart) asserting that newly written projections omit `name` and `verified` and that both legacy and new rows decode identically.

## Verified by

- Host unit and widget suites (`flutter test`), static analysis (`flutter analyze --fatal-infos --fatal-warnings`), codegen consistency (`tool/generate.sh`), and the debug development APK build.
- Stored projection format test in [drift_group_repository_test.dart](../../../test/features/groups/infrastructure/drift_group_repository_test.dart) and the 18 updated group test files.

## Not verified

- No run on a phone or emulator.

## Not done

- No downgrade or placeholder-key compatibility for client builds older than this one reading `group_states` rows written after this change (accepted under D3).

## Costs

- A build older than this one refuses a group state that this one wrote, because its `_decodeMember` requires `name` and `verified` keys on every member object.

## Reversal Trigger

Reopen only if a group ever needs to store per-group member labels or trust metadata separately from the local contacts store.
