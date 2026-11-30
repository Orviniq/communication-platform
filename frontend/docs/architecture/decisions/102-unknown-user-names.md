# ADR-102: Every screen names a person from this phone's contacts, and an unknown person is a word

- **Status:** Accepted (2026-11-30); supersedes in part [ADR-093](093-held-first-message.md) D18 and D19 and supersedes the directory read of `groupMemberNamesProvider` (`17d1311`)
- **Date:** 2026-11-30 (implemented on `frontend-unknown-user-names`)
- **Supersedes in part:**
  - [ADR-093](093-held-first-message.md) D18 and D19 (replaces the `chatShortIdentity` fallback on held-sender rows and undelivered hints with `userUnknown` and deletes `chatShortIdentity`).
  - The `DirectoryService.refresh()` (`GET /api/v1/users`) read added to `groupMemberNamesProvider` in `17d1311` (Phase 4 group names work; [ADR-096](096-group-moderation.md) did not name that directory read).
- **Related:** [ADR-021](021-profile-fallback.md), [ADR-090](090-group-timeline.md), [ADR-091](091-group-receipts.md), [ADR-093](093-held-first-message.md), [ADR-096](096-group-moderation.md), [server ADR-0028](../../../../docs/architecture/decisions/0028-an-exact-username-lookup-replaces-the-directory.md), [CLIENT_CONTRACT.md](../../../../docs/client/CLIENT_CONTRACT.md#p-finding-a-contact) (cited historically as `backend/CLIENT_CONTRACT.md` §P before server [ADR-0030](../../../../docs/architecture/decisions/0030-the-security-model-and-the-client-contract-move-under-docs.md)), [SCREENS.md](../../ui/SCREENS.md), [STATUS.md](../../STATUS.md)

## Decision (Position)

Removed every short user-id fallback and the directory read from naming paths so every screen names a person solely from this phone's local contacts store and renders a localized word when the store has no row for that account:

1. **D1 — A word (`userUnknown`):** Outside groups, an account this phone cannot name is `"Unknown user"` in English and `"کاربر ناشناس"` in Persian (`AppLocalizations.userUnknown`). Groups keep `"Unknown member"` (`AppLocalizations.groupUnknownMember`).
2. **D2 — No id:** No screen shows a user id or a short form of one as a person's name. `chatShortIdentity` is deleted from `chat_components.dart`.
3. **D3 — One source:** Names come from the local contacts store (`users` table) only. No screen calls `DirectoryService.refresh()` (`GET /api/v1/users`), which the server removed in [server ADR-0028](../../../../docs/architecture/decisions/0028-an-exact-username-lookup-replaces-the-directory.md), and no screen looks a name up on the network ([CLIENT_CONTRACT.md](../../../../docs/client/CLIENT_CONTRACT.md#p-finding-a-contact) §P). `groupMemberNamesProvider` reads `contactLocalProvider` only.
4. **D4 — Held row and hint ([ADR-093](093-held-first-message.md) D18, D19):** For a user in the contacts store, a held-sender row and a direct-chat undelivered hint stay `@username`, not the display name. For a user not in the store, the row and the hint show `userUnknown` without `"@"`.
5. **D5 — One mapping:** The forward target picker names a chat using the same mapping as the Chats list (`chatListItems`).
6. **D6 — Avatars:** Two unknown users look distinct. Outside voice screens (where `VoiceAvatar` already seeds its colour from the user id via `voiceAvatarSeed`), an unknown user's avatar is seeded from the user id with `groupAvatarSeed`. A named contact keeps its existing avatar.
7. **D7 — No flash:** A screen does not show `"Unknown user"` while the contacts store has not answered yet; it waits for the first answer from the store (as Chats search and `GroupChatPage` do). A failed contacts read counts as an empty store.

## Rationale

- Review of the Phase 4 group names work found screens across Chats, Chats search, held-sender rows, the forward picker, direct chat headers and hints, and voice rooms still falling back to `chatShortIdentity(userId)` (or showing raw/truncated ids), and `groupMemberNamesProvider` calling `DirectoryService.refresh()` (`GET /api/v1/users`).
- [server ADR-0028](../../../../docs/architecture/decisions/0028-an-exact-username-lookup-replaces-the-directory.md) removed `GET /api/v1/users`, and [CLIENT_CONTRACT.md](../../../../docs/client/CLIENT_CONTRACT.md#p-finding-a-contact) §P forbids directory refreshes or unrequested name lookups: a user absent from this phone's local `users` table has no name on this phone until explicit exact-username lookup or contact-code exchange is built.
- Waiting for the store's first emission prevents a transient `"Unknown user"` flash on screen open, and treating a failed store read as empty keeps conversations, held-sender rows, and voice rooms usable instead of wedging on a read error.

## As built

- **Localization:** Added `userUnknown` (`"Unknown user"` / `"کاربر ناشناس"`) in `app_en.arb` and `app_fa.arb`.
- **Groups:** Removed the `DirectoryService` read from `groupMemberNamesProvider` ([group_member_name_providers.dart](../../../lib/app/dependencies/group_member_name_providers.dart)) so group names read `contactLocalProvider` alone.
- **Chats, forward picker, and direct chats:** Updated [chats_list_page.dart](../../../lib/features/messaging/presentation/chats_list_page.dart), [chat_list_row.dart](../../../lib/features/messaging/presentation/chat_list_row.dart), [chat_view_models.dart](../../../lib/features/messaging/presentation/chat_view_models.dart), [chat_view_model_mapper.dart](../../../lib/features/messaging/presentation/chat_view_model_mapper.dart), [chat_forward.dart](../../../lib/features/messaging/presentation/chat_forward.dart), [chat_conversation_view.dart](../../../lib/features/messaging/presentation/chat_conversation_view.dart), [direct_chat_page.dart](../../../lib/features/messaging/presentation/direct_chat_page.dart), and [group_chat_page.dart](../../../lib/features/groups/presentation/group_chat_page.dart) to wait for the contacts read, treat errors as an empty store, display `userUnknown`, and seed unknown-user avatars with `groupAvatarSeed`.
- **Voice screens:** Added required `unknownName` to `VoiceRoomPeople` and `VoiceRoomPeople.fromContacts` ([voice_room_view_models.dart](../../../lib/features/voice/presentation/voice_room_view_models.dart)), passed `AppLocalizations.of(context).userUnknown` from [create_voice_room_page.dart](../../../lib/features/voice/presentation/create_voice_room_page.dart), [voice_call_page.dart](../../../lib/features/voice/presentation/voice_call_page.dart), [voice_room_info_page.dart](../../../lib/features/voice/presentation/voice_room_info_page.dart), and [voice_room_invite_page.dart](../../../lib/features/voice/presentation/voice_room_invite_page.dart), waited for the first contacts answer with `voiceLoadingPage` on the info, call, and invite pages, treated contacts errors as empty, and preserved `contactsLoading` on step 2 of `CreateVoiceRoomPage` and `VoiceAvatar`'s `voiceAvatarSeed`.
- **Removal:** Deleted `chatShortIdentity` from [chat_components.dart](../../../lib/features/messaging/presentation/chat_components.dart) and updated stale short-id comments and ARB descriptions.

## Verified by

- Host unit and widget suites: [group_member_names_provider_test.dart](../../../test/features/groups/application/group_member_names_provider_test.dart), [chat_list_items_test.dart](../../../test/features/messaging/chat_list_items_test.dart), [chat_view_model_mapper_test.dart](../../../test/features/messaging/chat_view_model_mapper_test.dart), [unknown_user_names_test.dart](../../../test/widget/unknown_user_names_test.dart), [chats_held_senders_test.dart](../../../test/widget/chats_held_senders_test.dart), [chat_undelivered_hint_test.dart](../../../test/widget/chat_undelivered_hint_test.dart), [chats_search_page_test.dart](../../../test/widget/chats_search_page_test.dart), [full_screen_pages_test.dart](../../../test/widget/full_screen_pages_test.dart), [group_message_actions_test.dart](../../../test/widget/group_message_actions_test.dart), [voice_room_people_test.dart](../../../test/features/voice/voice_room_people_test.dart), [voice_call_page_test.dart](../../../test/widget/voice_call_page_test.dart), and [voice_room_pages_test.dart](../../../test/widget/voice_room_pages_test.dart).
- Targeted mutation checks M1 (`VoiceRoomPeople.nameOf` returning `userId`) and M2 (voice pages rendering before contacts answer on info, call, and invite pages), all caught by the new tests.

## Not verified

- No run on a phone or emulator.

## Not done

- The client for `POST /api/v1/users/lookup` (and `GET`/`PUT /api/v1/me/discoverability`) is not built yet. Without it, the local contacts store gets no new rows for peer accounts, and every user outside the store shows `userUnknown` (or `"Unknown member"` in groups).
- `Contacts/New` still retains the pre-existing `DirectoryService` / `GET /api/v1/users` call tracked in [STATUS.md](../../STATUS.md#platform-identity-and-content).

## Costs

- Users who are not in the local `users` table (including peers in rooms or groups added before `POST /api/v1/users/lookup` and `CP-CONTACT-V1` contact sync exist) all share the same `"Unknown user"` / `"Unknown member"` label, distinguished visually only by their user-id-seeded avatar colour and screen-specific ordering.

## Reversal Trigger

Reopen when implementing the exact-username lookup (`POST /api/v1/users/lookup`), contact-code exchange (`CP-CONTACT-V1`), and client-managed contact list synchronization ([STATUS.md](../../STATUS.md#platform-identity-and-content)).
