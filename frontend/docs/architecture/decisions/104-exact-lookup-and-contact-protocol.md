# ADR-104: Exact-username lookup, discoverability setting, and CPCTV001 codec foundation

- **Status:** Accepted (2026-12-02)
- **Date:** 2026-12-02 (implemented on `frontend-lookup-and-cpctv1`)
- **Reopens:** [ADR-102](102-unknown-user-names.md) ("Not done" lookup item)
- **Related:** [ADR-021](021-profile-fallback.md), [ADR-045](045-maturity-disclosure.md), [ADR-052](052-accurate-capability-claims.md), [ADR-093](093-held-first-message.md), [ADR-102](102-unknown-user-names.md), [server ADR-0028](../../../../docs/architecture/decisions/0028-an-exact-username-lookup-replaces-the-directory.md), [server ADR-0029](../../../../docs/architecture/decisions/0029-a-contact-code-and-verification-by-both-people.md), [CLIENT_CONTRACT.md](../../../../docs/client/CLIENT_CONTRACT.md#p-finding-a-contact), [CLIENT_CONTACTS_AND_TRUST.md](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md), [CRYPTO.md](../../contracts/CRYPTO.md), [PAIRWISE-V1.md](../../contracts/PAIRWISE-V1.md), [SCREENS.md](../../ui/SCREENS.md), [STATUS.md](../../STATUS.md)

## Decision (Position)

Retired every client call and dependency on `GET /api/v1/users`, implemented `POST /api/v1/users/lookup` and `GET`/`PUT /api/v1/me/discoverability` in the contacts and settings layers, and established the `CPCTV001` Rust codec foundation:

1. **D1 — Retire `GET /api/v1/users` and wholesale directory replacement:** Removed `DirectoryResponseDto`, `DirectoryRemotePort.fetchActivatedUsers`, `DirectoryService.refresh`, `ContactLocalPort.replaceDirectory`, and the automatic refresh / pull-to-refresh behavior on `ContactsNewPage`. Replaced wholesale `users` replacement in [drift_contact_repository.dart](../../../lib/features/contacts/infrastructure/drift_contact_repository.dart) with single-user `upsertContactUser(DirectoryUser)` so looking up one account never overwrites or deactivates existing stored rows while keeping the existing `users` table schema intact for Phase 2's `contact_entries` migration.
2. **D2 — Exact-username lookup (`POST /api/v1/users/lookup`):** Added `UserLookupRemotePort.lookupUsername`, `UserLookupResponseDto` (exact 2 keys `user_id` and `username`), and `DirectoryService.lookupByUsername`.
   - Input is trimmed, lowercased, and validated locally against `^[a-z0-9_]{3,32}$` (`ContactUsernamePolicy`) before making a network call so invalid names do not spend the `50/day` account lookup quota.
   - The username is always sent in the JSON request body `{"username": "<normalized>"}`, never in the path or query string.
   - `404 not_found` maps missing, unactivated, deactivated, and hidden accounts identically to `"No account can be found by that name."` (EN) / `"هیچ حسابی با این نام پیدا نشد."` (FA).
   - `429 throttled` rounds `Retry-After` seconds up (`ceil`) into honest wait wording.
   - `503 unavailable` and transport failures surface an explicit retryable error without pretending no account exists.
   - Lookups run only on explicit user submission in [contacts_new_page.dart](../../../lib/features/contacts/presentation/contacts_new_page.dart), never on screen open or typing. The UI explicitly states that a lookup match is an unverified server claim until the user verifies the contact's safety number out of band.
3. **D3 — Account discoverability toggle (`GET`/`PUT /api/v1/me/discoverability`):** Added `AccountDiscoverabilityRemotePort`, `DiscoverabilityResponseDto` (strict single-key `{"discoverable": bool}`), `AccountDiscoverabilityService`, `DiscoverabilityController`, and `DiscoverabilitySettingsEntry` ([discoverability_settings_entry.dart](../../../lib/features/contacts/presentation/discoverability_settings_entry.dart)) under Settings item `5e` directly below `OnlineStatusSettingsEntry`.
   - Before `GET` completes, the row renders a loading indicator without faking a `true` or `false` switch state.
   - When `GET` fails, the row shows an unavailable message with an explicit `Retry` button.
   - `PUT` failures roll the toggle back to the last confirmed server value and show a snackbar.
   - Bilingual copy accurately states that turning discoverability off hides the account from exact-username lookup while contacts and shared group/voice-room members who already hold its `user_id` can still reach it and registration still treats the username as taken, without promising unbuilt §4 QR contact codes.
4. **D4 — `CPCTV001` Rust codec foundation (`3a88cf6`):** Added `native/crypto_core/src/contact_control.rs` (`CPCTV001`, kinds `1..=7` for contact add/remove, block/unblock, mutual verification, and direct read receipts), `application` operations `14..=15` (`validate_contact_control`, `decode_contact_control`), `pairwise` operation `22` (`inspect_initial_envelope_notice` sharing sender authentication and first-message key derivation while preserving both one-time prekeys), golden vector `vectors/contact-control-v1.json`, and `ContactControlCryptoPort` / `contact_control_model.dart`.
5. **D5 — Deferred phases:** Client-side `contact_entries` / `blocked_peers` tables, §3.6 directory migration, and `CPCTV001` sync follow in Phase 2; §5 mutual verification (`MUTUAL` direct-content gate) follows in Phase 3; §4 QR contact codes (`CP-CONTACT-V1`) and §8 attachment metadata stripping follow in their own phases.

## Rationale

- [server ADR-0028](../../../../docs/architecture/decisions/0028-an-exact-username-lookup-replaces-the-directory.md) removed `GET /api/v1/users`, leaving `ContactsNewPage` failing against live servers and `replaceDirectory` incompatible with a client-held contact list built from individual lookups.
- Building `CPCTV001` validation, inspection, and vector fixtures in the shared Rust core alongside the REST lookup/discoverability cutover keeps wire serialization inside the reviewed native boundary before Phase 2 wires local contact sync and Phase 3 wires `MUTUAL` gating.
- Rendering an explicit loading state rather than defaulting the Settings discoverability switch to `true` before `GET /api/v1/me/discoverability` settles prevents showing stale or inverted account-wide state when changed from another device.

## As built

- **Domain and application:** Added `ContactUsernamePolicy` in [contact_model.dart](../../../lib/features/contacts/domain/contact_model.dart); replaced `DirectoryRemotePort` and `replaceDirectory` with `UserLookupRemotePort`, `AccountDiscoverabilityRemotePort`, and `upsertContactUser` in [contact_ports.dart](../../../lib/features/contacts/application/ports/contact_ports.dart); replaced `DirectoryService.refresh` with `lookupByUsername` and added `AccountDiscoverabilityService` in [contact_services.dart](../../../lib/features/contacts/application/contact_services.dart).
- **Infrastructure and DI:** Replaced `DirectoryResponseDto` with `UserLookupResponseDto` and `DiscoverabilityResponseDto` in [contact_api_dtos.dart](../../../lib/features/contacts/infrastructure/contact_api_dtos.dart); implemented `lookupUsername`, `fetchDiscoverability`, and `updateDiscoverability` in [dio_contact_repository.dart](../../../lib/features/contacts/infrastructure/dio_contact_repository.dart); replaced `replaceDirectory` with `upsertContactUser` in [drift_contact_repository.dart](../../../lib/features/contacts/infrastructure/drift_contact_repository.dart); wired `DiscoverabilityController` and `discoverabilityControllerProvider` in [contact_providers.dart](../../../lib/app/dependencies/contact_providers.dart).
- **Presentation and localization:** Updated [contacts_new_page.dart](../../../lib/features/contacts/presentation/contacts_new_page.dart), added [discoverability_settings_entry.dart](../../../lib/features/contacts/presentation/discoverability_settings_entry.dart), mounted it in [settings_page.dart](../../../lib/features/settings/presentation/settings_page.dart), and updated EN/FA ARB strings in [app_en.arb](../../../lib/l10n/app_en.arb) and [app_fa.arb](../../../lib/l10n/app_fa.arb).
- **Rust core and bindings:** Implemented `CPCTV001` codec and initial-envelope notice inspection in `native/crypto_core` and `lib/shared/infrastructure/crypto/` (`3a88cf6`).

## Verified by

- Host unit and widget suites: `contact_api_dtos_test.dart`, `dio_contact_repository_test.dart`, `drift_contact_repository_test.dart`, `contact_model_test.dart`, `group_member_names_provider_test.dart`, `contact_control_crypto_binding_test.dart`, `contact_pages_test.dart`, `settings_surfaces_test.dart`, `flutter analyze --fatal-infos --fatal-warnings`, `tool/generate.sh`, and `flutter build apk --debug --flavor development`.
- Targeted mutation checks on `DioContactRepository.lookupUsername` (`404` mapping and query-parameter placement) and `DiscoverabilitySettingsEntry` (`PUT` payload key and pre-read switch state).

## Not verified

- No run against a live backend server or on an Android phone or emulator.

## Not done

- Separate `contact_entries` / `blocked_peers` tables, §3.6 migration, `CPCTV001` sync, `MUTUAL` direct-content gating (§5), QR contact codes (§4), and §8 attachment metadata stripping remain for their respective phases.

## Costs

- While `users` continues holding pre-Phase-2 lookup rows alongside legacy directory rows, `ContactsNewPage` shows lookup-added peers locally without yet separating contact entries from group-member identity anchors.

## Reversal Trigger

Reopen when Phase 2 introduces `contact_entries`, `blocked_peers`, §3.6 migration, and `CPCTV001` sync, or if the backend lookup/discoverability contract changes.
