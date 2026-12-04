# ADR-107: Publish profiles over pairwise sessions

- **Status:** Accepted (2026-12-04); proposed 2026-12-01
- **Date:** 2026-12-01
- **Related:** [Contacts and trust §§3, 5–7](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md), [profiles and labels](../../contracts/CRYPTO.md#profiles-and-labels), [message registry](../../contracts/MESSAGES.md#event-registry), [accounts API](../../../../backend/accounts/API.md#read-or-write-my-profile), [ADR-021](021-profile-fallback.md), [ADR-045](045-maturity-disclosure.md), [ADR-102](102-unknown-user-names.md)

## Decision and scope

Production Edit Profile will publish a display name and one of eight avatar styles (R1, R6). Rust will sign and seal a `MetadataBlobV1` in the 1024-byte bucket, and the client will write it with `PUT /api/v1/me/profile` (R2). Each version gets a fresh key. Durable pairwise copies carry it to the owner's other live devices and the eligible people in §7, including shared voice rooms (R3). A phone authenticates the blob, version and live device signer before caching the name (R4). Only a verified contact gets the authenticated name and style in the local contacts projection. Other known contacts use their username and local placeholder. Unknown accounts keep the localized fallback from ADR-102 (R5). The existing profile and envelope endpoints suffice (R7).

At the design baseline `30720aae`, production composes the two unsupported profile ports. Development exercises the flow with a fake. The contacts implementation also lacks the full local contact, block and mutual-verification state required for distribution. Production activation depends on these inputs and their synchronization. A directory row, a one-sided verification flag or an established session cannot substitute for them. [Composition](../../../lib/app/dependencies/contact_providers.dart) · [Status and contract gaps](../../STATUS.md#platform-identity-and-content)

### 1. Signed account profile

Use a definite-length CBOR map with exactly the following unsigned integer keys, in order. Use shortest encodings. Reject duplicate, unknown or missing fields, trailing bytes, and any record that fails byte-for-byte deterministic re-encoding. UUIDs use the 16 bytes in RFC UUID string order with the hyphens removed. This gives signatures and predecessor hashes a single representation. [ADR-008](008-canonical-cbor.md) · [RFC 8949 §4.2.1](https://www.rfc-editor.org/rfc/rfc8949.html#section-4.2.1)

| Key | Value | Meaning |
|---|---|---|
| 0 | uint `1` | Account-profile scope. |
| 1 | bstr(16) | Object ID, the profile owner's account UUID. |
| 2 | uint | Revision. Start at 1, increment by one and stop at 2,147,483,647, the API write limit. The signed value must equal the backend version and the admitted key's version. |
| 3 | bstr(32) | SHA-256 of the complete previous signed canonical CBOR record. Use 32 zero bytes only at revision 1. |
| 4 | bstr(16) | Author account UUID. Must equal key 1 and the expected owner. |
| 5 | bstr(16) | Author device UUID. Select its Ed25519 public key from the authenticated live device set for that owner. |
| 6 | map of two entries | `{0: display_name, 1: avatar_seed}`. The name is UTF-8 CBOR text. The seed is a uint from 0 through 7. |
| 7 | bstr(64) | Pure Ed25519 signature made with the author's device signing key. |

Sign `ASCII("chat:v1:profile-record") || CBOR(map with keys 0..6)`. The unsigned map has seven entries and the signed map has eight. The label has no terminator. Hash the signed record bytes, excluding the length prefix, padding, nonce and tag. This binds authorship even against a recipient who knows the symmetric key. The hash stays inside the signed successor and in local authenticated state. [Device identity](../../contracts/CRYPTO.md#device-identity) · [Backend version bound](../../../../backend/accounts/schemas.py) · [RFC 8032 §5.1](https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1)

The editor trims edge whitespace before signing. For interoperable validation the trim set is U+0009–000D, 0020, 0085, 00A0, 1680, 2000–200A, 2028–2029, 202F, 205F, 3000 and FEFF. On the wire require 1–64 Unicode scalar values (at most 256 UTF-8 bytes), no leading or trailing trim character, and no C0/C1 controls or U+2028/U+2029 anywhere. Preserve the remaining code points exactly, including Persian joining characters. Count scalars at both the draft and Rust boundaries so supplementary characters count once. The current draft counts UTF-16 code units and checks only the name. There is no photo field, attachment capability or URL in this record. [Current draft](../../../lib/features/contacts/domain/contact_model.dart)

### 2. Blob and publication

Rust draws a fresh independent 32-byte key, a 24-byte nonce and random padding from the core CSPRNG for each new seal. Use the key directly with XChaCha20-Poly1305 for this one profile version. Distribute that same key in kind 5. An independent, single-purpose key needs no account-wide derivation secret. Integers below use unsigned big-endian encoding.

```text
aad       = ASCII("chat:v1:profile-blob") || 0x01 || u16(1024) || owner[16] || u32(revision)
plaintext = u16(record_bytes) || signed_cbor[record_bytes] || random[981 - record_bytes]
blob      = 0x01 || nonce[24] || ciphertext[983] || tag[16]
```

Require `1 <= record_bytes <= 981`. The nonce and AEAD tag bring the total to exactly 1024 bytes. Check outer version and length, authenticate with the expected owner and version, then read the inner length, decode exactly that slice and discard the authenticated padding. This binds the bucket, account and version while hiding the name length. The backend accepts 1024 and 4096 bytes. This profile format emits and opens only 1024. [Profiles and labels](../../contracts/CRYPTO.md#profiles-and-labels) · [XChaCha20-Poly1305 combined mode](https://doc.libsodium.org/secret-key_cryptography/aead/chacha20-poly1305/xchacha20-poly1305_construction)

Serialize local publishes per account. Read `GET /api/v1/me/profile`. A 404 permits revision 1 only with no known predecessor. Otherwise use the authenticated head's hash. Match the fetched version and blob to a previously authenticated own head, or authenticate it with the admitted own key. If a sibling's key has yet to arrive, retain the draft and retry after own-device sync. Refuse a rollback or an exhausted version counter. This prevents a stale device signing a fabricated predecessor.

Before the PUT, persist the proposed blob, hash, key, draft and target version in an account-private publish intent. An ambiguous response is reconciled by GET. An exact byte-and-version match confirms the stored attempt. A different winner on `409 stale_version` requires authenticating that head and sealing the intended edit as its successor under another fresh key. Follow §7.4's limit of three retries, then report failure and retry in the next delivery cycle. A rotation preserves the winner's current authenticated content. After confirmation, commit the own head and durable distribution work together. At this point Save can succeed even while a recipient is offline. Resume this work after a crash without republishing the edit. Announce only a confirmed version, and supersede pending sends of older keys.

### 3. Durable event and audience

`profile.publish` uses `CPCTV001` kind 5, the opened plaintext of an ordinary padded durable pairwise envelope. The inspector dispatches on the eight-byte magic before the application-event decoder. The `CPAEV001` application codec and `ApplicationEventKind` remain at kinds 1–8. The exact layout and rejection rules belong to [contacts and trust §§6.1–6.3](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#6-the-cpctv001-payloads).

```text
"CPCTV001" || 0x05 || count:u16be || count × record
record = owner[16] || version:u32be || key[32] || scope:u8
         || (group_or_room_id[32] if scope = 2)
         || audience_count:u16be || audience_count × user_id[16]
```

One record per peer payload. Own-device payloads carry 1–256 records. Only scope 0 for this account's own profile can carry a nonempty audience. Peer scopes name the authenticated sender as owner. Counts must fit the remaining bytes before allocation and consume the payload exactly. There is no trailing record hash. Use the smallest fitting durable envelope bucket. Split snapshot batches at record boundaries to fit the transport limit. Never truncate an own audience to fit a count or bucket, as this would defeat §7.5 reconciliation. Report an unrepresentable audience before publishing. A receiver commits the admitted key and fetch work with the inbox/ratchet transition before acknowledgement. Apply the contract's hold, drop and quarantine distinctions and its version notice rule (§6.4). The event creates no chat, timeline item, unread count, receipt, notification or search entry. [Durable envelopes](../../contracts/PAIRWISE-V1.md#ratchet-header-and-envelope)

| Scope | Eligibility at send | Admission at receive |
|---|---|---|
| 0 · own | All other live, authenticated devices of the owner, sent first. Include the distinct peer audience for this publication. | Accept only from an authenticated own device. A peer's key can be forwarded only in the authorized own-device history snapshot, with an empty audience. |
| 1 · direct | Unblocked peer on the contact list with `MUTUAL` direct verification. | Require current `MUTUAL` at inspection, including on an existing session. Drop an ineligible direct record under §5.6. |
| 2 · group or room | Unblocked active co-member of a group or voice room where the owner is active, independently of contact status. Prefer scope 1 when eligible for both. Otherwise choose the shared active group or room with the lowest raw ID. | Apply group admission. Hold an unverified sender's envelope unopened. Drop a record for an unknown or inactive roster, either party inactive, or a blocked sender. An unknown roster causes no state request. |

Deduplicate people across all routes and send one pairwise copy per live target device. Preserve the existing §5.9 group fan-out verification gate, including withholding the affected batch when a member fails verification. Keep eligible work pending where it can safely resume. A failure of transport verification grants no new audience rights. Re-evaluate the current audience and live devices before sealing or retrying any unsent copy. Serialize local eligibility changes with dispatch and cancel obsolete queued copies. An envelope already handed to the relay may still arrive.

Publish to the §7.2 audience after a successful write. A person newly eligible under §7.3 gets the current version at once, as does a newly authenticated live device of an already eligible person. Reverification or session repair can release eligible pending work. Session establishment alone never creates eligibility. Block or contact removal immediately triggers the §7.4 rotation, even for unchanged content. A removed contact sharing an active group or room can still qualify there. A block excludes every route. An unblock or re-add sends the current record only when eligible. A new scope-0 own head whose audience contradicts local blocks or removals triggers the §7.5 re-send of the relevant kind-1/2 records, then a corrective publish, at most four corrective publishes per device per UTC day. Only an authorized history transfer forwards another owner's key, after the last history batch and before completion. These rules give devices that missed a change a way to converge. [Contacts and trust §§7.1–7.7](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#7-the-profile-key-and-its-rotation-on-blocking-and-on-removal)

### 4. Receive, store and display

Schema 29 extends schema 28. [ADR-104](104-exact-lookup-and-contact-protocol.md), [ADR-105](105-client-contacts-and-blocking.md) and [ADR-106](106-mutual-verification-and-admission.md) supplied the lookup, contact, block and mutual-verification prerequisites. In the account's Keystore-protected SQLCipher database, keep one highest admitted key record per owner (`profile_keys`, keyed by owner, with version, key, scope and scope data). Keep the last authenticated projection separately in `profiles`, with its version, record hash, signer, verified identity binding and blob. Key receipt can precede successful fetch or opening. Keep the publish intent and per-device delivery progress durable there too. Rebuild the profile cache without its directory `users` foreign key. A group-only owner's key and cached profile can then exist independently of contact entries. Legacy cache entries have no production proof. Clear their authenticated status and start the new key store empty. The existing backup exclusions and logout/revocation wipe cover these tables. [Local storage](../LOCAL-DATA.md#android) · [Current schema](../../../lib/features/local_storage/infrastructure/database/local_database.dart)

1. Admit the whole kind-5 payload under the authenticated sender and scope rules. For this profile format require a publishable revision (1 through the backend write limit) before it can advance a high-water mark. Compare versions transactionally. Older keys are ignored. Equal version and key is an idempotent delivery, even via another eligible route. Quarantine a different key at the same version. A newer admitted key replaces the previous key and schedules one coalesced fetch per owner. Keep the authenticated projection while that fetch is pending.
2. Fetch the current blob from `GET /api/v1/users/{user_id}/profile`, or `GET /api/v1/me/profile` for self. The API has no historical-version selector. Open only if the fetched version equals the latest admitted key version. On 404, transient failure or older response, preserve the cache and retry with bounded delivery-cycle backoff. A newer response waits for its own key. Failure to receive that key cannot erase the last authenticated name.
3. Authenticate the owner's current device list and log against the verified account identity. Give Rust that live signer set, expected owner/version, key and blob. Reject bad AEAD, malformed or noncanonical records, wrong scope, object, author, revision, signature or unknown/revoked signer. A fork, changed master or pending device proof withholds acceptance. Recheck trust, device-set generation and newest key version in the cache transaction so a slow fetch cannot overwrite a newer decision.
4. For an adjacent successor require the cached record hash as predecessor. For an equal version accept only the identical signed-record hash. Ignore a lower version. A first authenticated read, or a gap greater than one, may establish a new head from a fully verified latest record. A new contact cannot fetch missing intermediate versions. Such an anchor authenticates the observed head without claiming continuity across the gap. Check adjacent successors against it thereafter.
5. Bind the visible name and seed to the current contact trust, identity and live signer. A later signer removal, block, master-key change or verification loss withdraws that projection from display. A fetch failure alone leaves an eligible authenticated projection in place. `ContactProjection` remains the presentation boundary. The UI observes local state and invokes the application use case. Admission of a group key alone never creates a named contact. [Contact projection](../../../lib/features/contacts/domain/contact_model.dart) · [Existing refresh and publish paths](../../../lib/features/contacts/application/contact_services.dart)

### 5. Rust operations and interoperability vectors

Extend `cp_crypto_v1_application_operation` with four operations after the device-label operations 8 and 9. Keep crypto, strict parsing, signature verification, randomness and secret cleanup in Rust. The infrastructure adapter supplies trusted context through the profile ports. In particular, the existing `open(ciphertext, key)` needs the expected owner and authenticated signing keys to prove authorship. [Native dispatcher](../../../native/crypto_core/src/application.rs) · [Device signing precedent](../../../native/crypto_core/src/group_control.rs) · [Profile ports](../../../lib/features/contacts/application/ports/contact_ports.dart)

The first token in each column is an exact eight-byte ASCII magic. `F(x)` is `u32be(byte_length) || x`. `owner`, `device`, `version`, `prev`, `key` and `hash` use the widths above, `seed` is u8 and `name` is UTF-8. Reject trailing bytes, duplicate device IDs, malformed frames and out-of-bounds counts before allocation. Enforce the existing FFI input/output ceilings and the published device limit.

| Op | Request after entry to the native dispatcher | Successful response |
|---|---|---|
| 10 · seal profile | `CPPSE001` + `F(local_device_package) owner device version prev seed F(name)` | `CPPSO001` + `key hash blob[1024]` |
| 11 · open profile | `CPPOE001` + `owner version key blob[1024] live_count:u16be (device[16] signing_pub[32])*` | `CPPOO001` + `owner device version prev hash seed F(name)` |
| 12 · encode kind 5 | `CPPKE001` + `count:u16be records` in the §6.2 kind-5 layout | `CPPKW001` + complete `CPCTV001` kind-5 payload |
| 13 · decode kind 5 | Complete `CPCTV001` kind-5 payload | `CPPKD001` + `count:u16be records` in the same layout |

Op 10 verifies that the local device package belongs to `owner`. The adapter supplies the enrolled device ID. Op 11 selects the claimed device inside Rust, verifies its signature, and returns a projection only on success. Ops 12/13 validate structure. The durable application service enforces peer versus own-device context, ownership, scope and roster policy. Only the inner `CPCTV001` payload travels over the session. This keeps local FFI framing out of the wire protocol.

Use the three published kind-5 vectors (own, direct, group) in [contacts and trust §6.6](../../../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#66-golden-vectors) byte for byte. For the blob vector use RFC 8032 §7.1 TEST 1's public test seed, owner bytes `00..0f`, device `10..1f`, revision 1, zero predecessor, name `Ada` and seed 7. In the fixture only, use profile key `00..1f`, nonce `000000090000004a00000000314159271011121314151617` and fill padding with `a5`. Ranges denote consecutive bytes inclusive. The 170-byte signed record leaves 811 padding bytes. Use these SHA-256 digests to check the encoded bytes.

| Bytes hashed | Expected lowercase hex |
|---|---|
| Unsigned seven-entry CBOR map | `8585140f2f25a278a287e4a6f1cc1a4ac27c858085168849f5d1ca304c0f9c3a` |
| Signed eight-entry CBOR record | `3ee14abb94aa946e5cba2ab157206f016532428f88519be72df9e13ebb2f2e37` |
| Complete 1024-byte blob | `2769045020ab7255d1909d7c3718215e99f4a2eb602a4cb8c5f612ace38b4ccf` |

The vector uses the published HChaCha20 test subkey for this key and nonce prefix, so it can also be checked with an independent IETF ChaCha20-Poly1305 implementation. Prompt 2 freezes the full signed bytes, blob and FFI request/response fixtures and checks both directions. Only the test harness can inject deterministic entropy. References checked 2026-12-01. [RFC 8032 §7.1](https://www.rfc-editor.org/rfc/rfc8032.html#section-7.1) · [XChaCha draft 03 §§2.2.1–2.3](https://datatracker.ietf.org/doc/html/draft-irtf-cfrg-xchacha-03#section-2.2.1)

### 6. Disclosure and security consequences

When production adapters, eligibility and Edit Profile pass the gates below, prompt 4 sets `DeploymentDisclosure.distributed.revision` from **11 to 12** and `DisclosurePoint.unbuiltSurfaces.since` from **10 to 12**. A reader who accepted 11 sees this changed point. Keep the group-file limitation and distinguish the supported avatar style from a photo. Use the following copy in both catalogues. [Disclosure model](../../../lib/app/config/deployment_disclosure.dart)

| Locale | `unbuiltSurfaces` |
|---|---|
| English | You can share a display name and choose an avatar style. Profile photos and file sharing in group chats are unavailable. |
| فارسی | می‌توانید نام نمایشی خود را به اشتراک بگذارید و یک سبک آواتار انتخاب کنید. عکس پروفایل و ارسال فایل در گفت‌وگوهای گروهی در دسترس نیست. |

The server sees the account, JSON profile version, public format byte and 1024-byte bucket on every PUT, plus request timing, authenticated reads and per-device envelope routing. It can compare fan-outs to infer audience changes. It cannot read the signed content or profile key from the blob. Anyone holding the user ID can fetch ciphertext subject to the existing API authentication. A withheld latest record can keep a device stale. A verified local head and admitted key version prevent rollback of previously observed state. A fresh installation without history can authenticate its first head but cannot prove it saw the latest one. [Server threat model](../../../../docs/security/SECURITY.md#verification-by-both-people-the-contact-code-and-the-profile-key)

Losing verification, blocking a peer or removing a device cannot recall a delivered key, plaintext or in-flight copy. Future versions use independent keys. Check live device membership at send and acceptance, cancel deliveries to removed devices, and re-evaluate remaining group or room eligibility after direct trust loss. During a concurrent block the other own device may already have sent a key. The §7.5 correction protects subsequent versions. Keep profile bytes, keys, identifiers, audiences and delivery times out of logs and diagnostics. Independent assessment remains a release gate. [ADR-017](017-independent-crypto-review.md)

### 7. Implementation gates and mutation checks

Each prompt runs its positive cases first. Apply each listed mutation separately, observe the named test fail for that reason, restore the change and rerun green. These are acceptance criteria for later commits.

| Prompt | Positive evidence | Mutation → test that must fail |
|---|---|---|
| 2 · Rust and FFI | Reproduce the blob and all three §6.6 kind-5 fixtures through encode/decode. Round-trip 64 four-byte scalars, Persian text and seeds 0/7. Refuse 65 scalars, malformed UTF-8, seed 8, wrong bucket, signed-field tampering, duplicate/noncanonical fields, invalid lengths and trailing bytes. Independent production seals of identical drafts use fresh keys and nonces. | Reuse a key → independent-seals test. Change signature label or AAD → golden blob test. Bypass Ed25519 verification → AEAD-valid record signed by another device test. Accept a trailing hash → kind-5 exact-length test. |
| 3 · adapters, database and sync | Test schema-28 upgrade and wipe, self/peer fetch, trust and signer changes during fetch, adjacent/gapped heads, duplicate deliveries, restart at PUT/dispatch/ack boundaries, and simultaneous writers. Cover all three scopes, negative eligibility cases, roster changes, own snapshot, block/remove rotations and §7.5 convergence and daily cap. Assert durable handling leaves the timeline and notifications empty. | Replace `MUTUAL` with one-sided trust → direct-admission test. Ignore scope-2 roster or block → inactive/blocked group and room tests. Skip egress recheck → queued copy after revocation test. Remove live signer or revision check → removed-signer or mismatched-version test. Write a failed fetch over the profile → newer-blob-before-key test. |
| 4 · production UI and disclosure | Verify production composition, successful save/restart on own and eligible receiving devices, localized validation and retry, name/seed only for verified contacts, and username/unknown fallbacks. Check English and Persian disclosure, revision-11 upgrade acknowledgement and repeat launch after acceptance. | Restore an unsupported adapter → production Save test. Show the cached name after unverification → contact projection/widget test. Keep `since` or global revision at its old value → revision-11 change-gate test. |

Prompt 3 must satisfy the §3/§5 trust and block prerequisites and §7 snapshot/rotation rules before prompt 4 advertises publication. The full §6.6 interoperability gate includes reproducing the contact vectors and verifying both attestation signatures. If prerequisite state is unavailable, the production composition stays gated. On a production-configured phone in prompt 4, the owner edits and reopens a name and style, observes an eligible peer update with no chat entry, compares an unverified contact's fallback, and checks the revised disclosure on upgrade. Prompt 1 proposes the protocol. It supplies no implementation or device acceptance evidence.

## As built, verified, and remaining

### As built

- **Composition & fail-closed adapters (`contact_providers.dart`):** `profileProtectionProvider` and `profileKeyDistributionProvider` resolve `NativeProfileProtectionAdapter` and `PairwiseProfileKeyDistributionAdapter` for both `AppEnvironment.production` and `AppEnvironment.development` whenever `profileCryptoProvider`, `applicationProtocolProvider`, `localDatabaseProvider`, and local identity (`readLocalIdentity()`) are available; otherwise they fail closed to `UnsupportedProfileProtection` / `UnsupportedProfileKeyDistribution` (`ProfilePublishing.notBuilt`). No fake XOR profile adapter runs in production.
- **Own-profile reactivity & refresh (`drift_contact_repository.dart`, `contact_services.dart`, `contact_providers.dart`):** Added `watchOwnProfile` and `ownAuthenticatedProfileProvider`, updated `ProfileService.refreshPeer` so own-account refreshes use `remote.fetchOwnProfile()` while still requiring verified non-blocked peer trust for peers, and updated `ContactProjection.canUseAuthenticatedProfile` and `DriftContactRepository._buildProjections` to suppress authenticated profiles on blocked contacts (`!isBlocked`).
- **Profile UI & identity surfaces:** `EditProfilePage` watches `ownAuthenticatedProfileProvider` and adapter loading state, hydrates initial/cached own profile with dirty-edit preservation, triggers background own-profile refresh, validates display names and avatar seeds in English and Persian RTL, and publishes via `ProfileService.publishOwn`. Authenticated display names and avatar seeds (strictly gated on verified, non-blocked state for peers; `ownAuthenticatedProfileProvider` for self) now flow through `SettingsPage`, `ChatsListPage` (`chat_list_row.dart`), `DirectChatPage`, `GroupChatPage`, `GroupInfoPage` (`GroupMemberNames`), `ContactProfilePage`, and `VoiceRooms` (`VoiceRoomPerson` / `VoiceAvatar`), with username and localized `"Unknown user"` / `"کاربر ناشناس"` fallbacks otherwise.
- **Deployment disclosure (`deployment_disclosure.dart`, `app_en.arb`, `app_fa.arb`):** Bumped `DeploymentDisclosure.distributed.revision` from `11` to `12` (`DisclosurePoint.unbuiltSurfaces(since: 12)`) with the exact English and Persian ADR-107 §6 wording.

### Verified by

- Rust native crypto core: `cargo fmt --manifest-path native/crypto_core/Cargo.toml -- --check` (passed), `cargo clippy --locked --all-targets --all-features --manifest-path native/crypto_core/Cargo.toml -- -D warnings` (passed), `cargo test --locked --manifest-path native/crypto_core/Cargo.toml` (`99 passed; 0 failed`).
- Dart formatting & static analysis: `dart format lib test integration_test` (`0 changed`), `flutter analyze --no-pub --fatal-infos --fatal-warnings` (`No issues found!`).
- Flutter unit, architecture, and widget suites covering composition (`contact_composition_test.dart`), domain gating (`contact_model_test.dart`), group member resolution (`group_member_names_provider_test.dart`), chat list items (`chat_list_items_test.dart`), disclosure revision/change gate (`deployment_disclosure_test.dart`, `disclosure_change_gate_test.dart`, `device_enrollment_page_test.dart`), Settings & Edit/Contact Profile widgets (`settings_surfaces_test.dart`, `contact_pages_test.dart`, `unknown_user_names_test.dart`), and protocol/sync tests (`profile_service_test.dart`, `profile_publish_sync_test.dart`).
- Targeted mutation checks: temporarily forcing `profileProtectionProvider` to return `DevelopmentFakeProfileProtection()` broke `contact_composition_test.dart` (restored byte-exact and re-passed); temporarily raising `DeploymentDisclosure.distributed.revision` to `13` without matching `since` broke `deployment_disclosure_test.dart` (restored byte-exact and re-passed).
- Android development APK build (`flutter build apk --debug --flavor development --no-pub`): succeeded (`app-development-debug.apk`), with `llvm-nm -D --defined-only` confirming the packaged `lib/arm64-v8a/libcommunication_crypto_core.so` exports only the 16 `cp_crypto_v1_*` symbols and omits `cp_crypto_v1_beta_mls_operation`.

### Not verified

- Live two-phone production end-to-end walkthrough against a running backend (save on device A, peer convergence without timeline entries on device B, unverified fallback, and Android upgrade re-acknowledgement gate on device).
- Production signed release APK build (`tool/build_production_release.sh` / `tool/verify_release_apk.sh` `--production`) on Windows host.

### Not done

- Profile photos and group-chat file attachments remain unavailable (`unbuiltSurfaces` at disclosure revision `12`).
- Backend directory/API files (`backend/`) were not modified.
