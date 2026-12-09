# Frontend status

The Android client's capability and release status is recorded here. The linked
contracts define required behavior. Live code and test fixtures were inspected at
`bcc64eba` (the Phase 1 step 1 commit). Evidence from older builds applies to the
revisions, devices, and scenarios stated in their run records.

## Platform, identity, and content

| Capability | Binding source | Actual behavior | Evidence revision | Outstanding work | Release impact |
|---|---|---|---|---|---|
| Android and Web | [Frontend instructions](../AGENTS.md), [server ADR-0020](../../docs/architecture/decisions/0020-one-android-client-and-no-browser-surface.md) | Android is the sole target. The Web shell, adapters and CI build were removed. The gateway requires an `Authorization` header for the WebSocket handshake. | `8236ca5b` and `bcc64eba` | A browser target would require an explicit decision and compatible server support. | Android release scope only. |
| Sessions and enrolled devices | [Client contract, §A–E and §M](../../docs/client/CLIENT_CONTRACT.md), [OpenAPI](../../backend/openapi.json) | Login and registration return one session token with `expires_in`. Full-scope renewal uses that token in the authorization header and has an empty body. Enrollment registers first, then publishes signed prekeys with the assigned device ID. | `bcc64eba`, [authentication and devices](contracts/AUTH-AND-DEVICES.md#token-handling) | Verify enrollment, renewal and revocation on production-equivalent infrastructure. | Contract and multi-device release gates apply. |
| Protected store ownership and account isolation | [Local data model](architecture/LOCAL-DATA.md#protected-store-ownership-and-lifecycle), [Auth and devices](contracts/AUTH-AND-DEVICES.md#returning-device) | `SecureLocalStorageRuntime` binds the SQLCipher store atomically to canonical `(server_origin, user_id, device_id?)` (`protected_store.ownership.v1`), rejects or retires ambiguous/foreign-server legacy stores before exposing a new session, serializes handle/wipe generations, persists external `pending_wipe_v1` markers across partial teardown/restart, wires `StorageTeardownParticipant` and generation fencing across delivery/sync/alert/config/settings/media/transport owners (`SYNC.md`), and fails closed on startup delivery-owner timeout (`OwnershipSerializedBootstrapHost`). | [Account isolation tests](../test/features/local_storage/infrastructure/account_isolation_test.dart), [composition integration tests](../test/app/dependencies/account_session_isolation_integration_test.dart), [runtime](../lib/features/local_storage/infrastructure/local_storage_runtime.dart) | Verify Keystore wrapping, cross-isolate SQLCipher access, and delivery-owner teardown/arbitration on physical Android hardware (`VERIFY.md`). | Required before release to guarantee cross-account and device-replacement isolation. |
| Discovery and discoverability | [Client contract, §P](../../docs/client/CLIENT_CONTRACT.md#p-finding-a-contact), [OpenAPI](../../backend/openapi.json) | Implemented: exact-submit `POST /api/v1/users/lookup` (`^[a-z0-9_]{3,32}$` validation, uniform `404`, ceiling `429` wait, unverified-claim notice) and Settings `5e` `GET`/`PUT /api/v1/me/discoverability` (`DiscoverabilitySettingsEntry`). Screens read names from local storage only ([ADR-102](architecture/decisions/102-unknown-user-names.md), [ADR-104](architecture/decisions/104-exact-lookup-and-contact-protocol.md)). | `3a88cf6`, [ADR-104](architecture/decisions/104-exact-lookup-and-contact-protocol.md), [Dio contact repository](../lib/features/contacts/infrastructure/dio_contact_repository.dart) | Add §4 QR contact-code exchange (`CP-CONTACT-V1`) and verify against live server in device/E2E tests. | QR contact-code exchange remains for §4 phase. |
| Contacts, verification and profiles | [Contacts and trust, §§3–7](../../docs/client/CLIENT_CONTACTS_AND_TRUST.md) | Client contacts (`contact_entries`), private blocking (`blocked_peers`), §3.6/§5.10 startup migrations, subject-bound `peer_verification_claims` (`(subject_user_id, peer_user_id)`, schema 30) bound to active owner and current master public key across store, projections, export, and Chats banners, `MUTUAL` direct-conversation admission/send gates, `CPCTV001` kinds `1..=6` (with §5.3 non-committing probe `op 22`), §3.5 snapshots (kinds `1, 2, 3, 5, 6`), and §5.11 UI panels/rows/badges are implemented ([ADR-105](architecture/decisions/105-client-contacts-and-blocking.md), [ADR-106](architecture/decisions/106-mutual-verification-and-admission.md), [ADR-107](architecture/decisions/107-profile-publishing.md)). `ProfilePublishing.available` composes `NativeProfileProtectionAdapter` and `PairwiseProfileKeyDistributionAdapter` (schema 29) for signing/opening 1024-byte encrypted profiles, kind-5 admission/rotation/convergence, authenticated display names and avatar styles in UI (strictly gated on verified non-blocked state for peers), and fallback to username/placeholder when unverified or blocked. `SafetyNumberPage` keeps `CP-SAFETY-V1` QR until §4. | [ADR-105](architecture/decisions/105-client-contacts-and-blocking.md), [ADR-106](architecture/decisions/106-mutual-verification-and-admission.md), [ADR-107](architecture/decisions/107-profile-publishing.md), [profile sync fixture](../test/features/synchronization/profile_publish_sync_test.dart) | Implement §4 `CP-CONTACT-V1` contact codes & camera scanner; profile photo uploads remain unbuilt (only display name and 8 avatar styles are published). | §4 contact codes remain open before release. |
| Explicit mutual contact addition | [Contacts and trust, §3.2](../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#32-adding-and-removing), [ADR-108](architecture/decisions/108-explicit-mutual-contact-addition.md) | Selected unsaved, unblocked `MUTUAL` peers can be saved after confirmation. The contact write and own-device sync are atomic and recheck the owner, identity, trust and block state. Unknown usernames are stored as null. Exact-username lookup offers explicit saving and opens chats independently. | [Contact screen tests](../test/widget/contact_pages_test.dart), [transaction and sync tests](../test/features/synchronization/profile_publish_sync_test.dart), [native encrypted round trip](../test/shared/infrastructure/crypto/contact_control_crypto_binding_test.dart) | Verify the profile action and contact sync on Android devices. Implement both §4 contact-code paths and account-wide presence settings. | Contact actions are host-verified. **Contract gaps.** Contact-code paths and the account-wide **My contacts** presence setting remain pending. |
| Direct and group messaging | [Client contract, §§F–H](../../docs/client/CLIENT_CONTRACT.md), [Pairwise transport v1](contracts/PAIRWISE-V1.md) | Direct chats and groups use hybrid PQXDH and Double Ratchet. Groups fan out over pairwise sessions and apply signed control events locally, up to 50 members; `GroupMember` and `group_states` store user ID, role, and membership state only while names and trust resolve from contacts ([ADR-103](architecture/decisions/103-group-member-fields.md)). The historical beta MLS core, KeyPackage flow, per-ABI permit and beta flavor were removed. | `bcc64eba`, [ADR-103](architecture/decisions/103-group-member-fields.md), [message protocol](contracts/MESSAGES.md#groups), [beta archive](archive/beta-mls-core/README.md) | Complete independent review of the transport and signed group-state handling. The review packet and archived beta evidence have their own scope. | Independent review and production gates remain open. |
| Saved Messages, search and diagnostics | [UI screens](ui/SCREENS.md), [Security](../../docs/security/SECURITY.md) | Android provides Saved Messages, local Chats and conversation search, and a user-initiated diagnostic report copied to the clipboard. | `bcc64eba`, [search fixture](../test/features/messaging/chats_search_test.dart), [diagnostic report fixture](../test/features/diagnostics/diagnostics_report_test.dart) | Verify core UI accessibility and inspect the diagnostic export on a device with representative data. | Accessibility and diagnostics release checks apply. |
| Mailbox gaps and history transfer | [Client contract, §§G–H](../../docs/client/CLIENT_CONTRACT.md#h-queue-gap-handling) | A `pruned_through` gap starts peer repair and signed state requests for active groups and voice rooms while the drain continues. A waiting group withholds sends and changes. A waiting room withholds joins and changes. Room requests settle independently of the mailbox checkpoint. A one-to-one gap has no UI. An existing online device supplies encrypted history and `CPCTV001` kinds `1`, `2`, `3`, `5`, and `6` snapshots (§3.5 / §7.6). | `bcc64eba`, [sync engine](architecture/SYNC.md#queue-gap-recovery), [ADR-106](architecture/decisions/106-mutual-verification-and-admission.md), [ADR-107](architecture/decisions/107-profile-publishing.md) | Surface direct gaps and implement the authenticated repair required by §H for each affected session. Extend the history snapshot with privacy settings (kind `7`). Pruned envelopes cannot be recreated by the server. | The direct-gap behavior and remaining kind-7 snapshot section remain contract gaps. |
| Attachments and file privacy | [Contacts and trust, §8](../../docs/client/CLIENT_CONTACTS_AND_TRUST.md#8-what-a-file-carries), [Client contract, §Q](../../docs/client/CLIENT_CONTRACT.md) | Direct and Saved Messages send encrypted files. Camera captures use `photo.jpg` and re-encoded photos strip metadata. Picked photos can retain the original base name, GIF and video Photo picks can retain provider names, and several formats are copied verbatim. | `bcc64eba`, [attachment privacy gaps](contracts/ATTACHMENTS.md#remaining-8-file-name-metadata-and-warning-work) | Finish neutral Photo names, metadata stripping and decode verification for the required formats, and preview warnings W1/W2. Group file sending and shared-media browsing remain unbuilt. | §8 is required before release. |
| Runtime TLS | [Security](../../docs/security/SECURITY.md#trust-boundaries), [ADR-076 D7](architecture/decisions/076-production-signing.md) | REST, attachment and WebSocket clients use `dart:io` with exclusive private-CA trust and reject invalid certificates. The build script checks the live primary SPKI pin and generates Android XML with primary/backup pins. Dart does not enforce leaf SPKI pins at runtime. | `bcc64eba`, [authentication and devices](contracts/AUTH-AND-DEVICES.md#trust-configuration) | Owner decision on Dart runtime pinning versus exclusive private-CA trust. | Keep the runtime TLS gap visible in security and release review. |

## Presence, voice, and delivery

| Capability | Binding source | Actual behavior | Evidence revision | Outstanding work | Release impact |
|---|---|---|---|---|---|
| Presence and typing | [Presence and receipts, §§3–5 and §8](../../docs/client/CLIENT_PRESENCE_AND_RECEIPTS.md) | Encrypted `CPPSV001` frames are volatile. Direct-conversation presence and typing require `MUTUAL` ([ADR-106](architecture/decisions/106-mutual-verification-and-admission.md)); group presence is limited to 32 members and two devices per other member, with a reciprocal, default-on per-phone switch. Last seen is local. | `bcc64eba`, [ADR-106](architecture/decisions/106-mutual-verification-and-admission.md), [presence channel](../lib/features/signals/application/presence_channel.dart), [presence switch](../lib/features/signals/application/presence_share_setting.dart) | Support all groups through 50 members and up to 98 targets at two devices per other member, enforce the account audience on admission and send, end leases on eligibility changes, seal on release, and count the renewal answer window from pacer release. Migrate to the encrypted own-device privacy record, show the year for older last-seen dates, and update disclosure to revision 12. | Required before release. The current behavior has host fixtures and lacks Android peer-run evidence. |
| Presence goodbye | [Presence and receipts, §3.6](../../docs/client/CLIENT_PRESENCE_AND_RECEIPTS.md#36-online-and-the-goodbye), [ADR-101](architecture/decisions/101-presence-goodbye.md) | The client starts a cached `gone` without a network read. The lifecycle supervisor waits up to **1,500 ms** before closing and keeps the socket if the app returned. | `bcc64eba`, [supervisor](../lib/features/synchronization/application/sync_lifecycle_supervisor.dart), [T6 fixture](../test/features/synchronization/sync_lifecycle_supervisor_test.dart) | **Owner decision.** Reconcile the implemented timer with the binding **500 ms** limit and the requirement to seal only what the pacer can release in that window. | Open contract conflict. |
| Read receipts and reactions | [Presence and receipts, §§5–7](../../docs/client/CLIENT_PRESENCE_AND_RECEIPTS.md) | A visibly read direct chat permits peer read receipts. Groups send read receipts under their membership rules and expose the reader list to the sender. Reactions are aggregated locally. | `bcc64eba`, [direct chat](../lib/features/messaging/presentation/direct_chat_page.dart), [group chat](../lib/features/groups/presentation/group_chat_page.dart) | Implement the default-on account-wide direct receipt preference in `CPCTV001` kind 7. Off withholds peer sends and hides peer seen state while own-device read sync continues. Delivered receipts and group reader lists remain as specified. Add the local who-reacted list. | Receipt preference is required before release. Who reacted remains recommended in [client work](../../CLIENT_WORK.md). |
| Voice room roles and call actions | [Client contract, §N](../../docs/client/CLIENT_CONTRACT.md#n-voice), [Voice roles](../../docs/client/CLIENT_VOICE_ROLES.md) | V1 has equal active members, signed room control and relay-only audio. The room holds at most 50 accounts and the call at most 10 joined devices. | `bcc64eba`, [room model](../lib/features/voice/domain/room_model.dart), [v1 signalling](contracts/VOICE-V1.md) | Implement v2 owner/admin/member authority, negotiation and upgrade of existing rooms, and authorized in-call actions. ADR-077's ephemeral room-text budget question remains open. The call-full message says people, although the ceiling counts joined devices. | V2 is required if voice ships. |
| Voice on devices | [Client contract, §N](../../docs/client/CLIENT_CONTRACT.md#n-voice), [Android release gates](runbooks/RELEASE.md#production-release-checklist) | Signed production build 5 passed the seven call steps on a Samsung Galaxy A56 and an API 35 emulator, including two-way relayed UDP audio, mute, background microphone service, leaving and rejoining. Both installs were on the owner's devices and shared the phone's cellular uplink. | `53ff386`, [2026-10-05 voice run](validation/voice-mesh/2026-10-05/README.md) | Evidence remains open for more than two devices, the ten-device ceiling, mid-call removal, five-hour credential/ICE restart and TCP relay. Room text had only a single observation on build 3. | Narrow v1 evidence. Representative voice acceptance and v2 work remain open. |
| Android background delivery | [ADR-049](architecture/decisions/049-background-catch-up.md), [ADR-051](architecture/decisions/051-sustained-delivery.md), [ADR-053](architecture/decisions/053-field-evidence-gate.md) and [ADR-094](architecture/decisions/094-best-effort-delivery.md), [field criteria](runbooks/SUSTAINED-DELIVERY.md) | The deferred floor is a persisted `JobScheduler` job and Android can post sender-neutral alerts from committed unread state. Opt-in sustained delivery uses a separate `specialUse` foreground service. Voice uses the `microphone` service for an active call. The compiled sustained-delivery ledger is empty. Production offers receiving while closed as `bestEffort`. | `bcc64eba`, `6f3b5516`, [manifest](../android/app/src/main/AndroidManifest.xml), [gate fixture](../test/architecture/sustained_delivery_gate_test.dart) | The [three 2026-08-23 probes](validation/sustained-delivery/README.md) at `973e6eb8` cover an A56 and API 30/35 emulators. They record instrumentation and device conditions. Collect admissible physical-device runs for all seven mandatory cells. Review the raw samples and operator observations for the [criteria the harness does not adjudicate](runbooks/SUSTAINED-DELIVERY.md#reproducibility). | Evidence gate closed. ADR-094 permits the opt-in offer with its disclosed battery and notification costs and no delivery-time promise. |

### Voice implementation gaps

- The call observes a removal after the roster commit. Inbound frames are checked against
  the committed roster, and the media connection closes when the call observes the change.
  The [v1 removal rule](contracts/VOICE-V1.md#removal) calls for closing media before the
  commit. The interval before the call observes the change remains a gap.
- The call UI shows this device's mute state. Peer mute and speaking indicators are open,
  and there is no distinct relay-unreachable state for the all-candidate-pairs-failed
  case after 15 seconds. See the [call contract](contracts/VOICE-V1.md#the-call),
  [call engine](../lib/features/voice/application/voice_call_engine.dart) and
  [call screen](../lib/features/voice/presentation/voice_call_page.dart).

### Voice device evidence

The [2026-10-04 run](validation/voice-mesh/2026-10-04/README.md) stopped because voice was
unconfigured on the deployment. The [2026-10-05 run](validation/voice-mesh/2026-10-05/README.md)
repeated a quick leave and rejoin on signed build 5 at `53ff386` and confirmed audio and
the foreground service still worked after backgrounding. The matrix above records the
remaining scenarios. Use the [release signing manual](runbooks/SIGNING.md) for subsequent
signed builds.

## Artifact and release acceptance

| Capability | Binding source | Actual behavior | Evidence revision | Outstanding work | Release impact |
|---|---|---|---|---|---|
| Signed APK and upgrade | [ADR-076](architecture/decisions/076-production-signing.md), [release signing](runbooks/SIGNING.md) | The production script checks signing identity and live primary pin and runs the APK verifier. Build 2 has a signed artifact and first-install record. Voice build 5 used the same signing identity for in-place upgrades. | `f85196de` [build 2 record](validation/production-release/2026-09-14-build-2/README.md), `53ff386` [build 5 record](validation/voice-mesh/2026-10-05/README.md) | Complete representative migration, rollback and connectivity verification for a release candidate. | Artifact checks and owner-device installs cover their recorded build and conditions. |
| Release acceptance and handover | [Deployment and release](runbooks/RELEASE.md), [security review gates](security/CLIENT-THREAT-MODEL.md#security-release-gates) | Production is the named-recipient artifact. `DeploymentDisclosure` is at revision 12. The signed run records document owner testing. | `bcc64eba`, [voice run](validation/voice-mesh/2026-10-05/README.md) | Close required contract, independent review, Android E2E, offline, accessibility, performance and migration gates. Deliver the applicable written bilingual disclosure and [third-party notices](third-party-notices.md) with the artifact and re-deliver changed disclosure as required. | Signed artifact evidence leaves release acceptance open. |

## Release scope and gates

The first production release includes the complete screen inventory in
[UI screens](ui/SCREENS.md#screen-inventory): authentication, encryption onboarding, chat
list, search, contacts, DMs, groups, voice rooms, profiles and safety numbers, Saved
Messages, settings, linked devices, recovery, and all referenced dialogs and states.
Vertical milestones may be delivered incrementally, but an incomplete milestone is not
called the production release, and no release is permitted while a required security,
protocol, accessibility, or migration gate is failing.

### Open pre-release verification gates

- [ ] Android `mlkem_native` passes identical FIPS/PQXDH vectors; no educational or
  pure-Dart ML-KEM is present.
- [ ] Hybrid PQXDH/Double Ratchet composition is independently reviewed.
- [ ] Device-log chain verification, ETag refresh, encrypted head gossip, and fork alarms
  pass malicious-server tests.
- [ ] A call's residual metadata matches [the client threat model](security/CLIENT-THREAT-MODEL.md): the relay
  sees the peer pairs, the packet sizes and the timing; the gateway sees which device
  signals which device; and nothing carries the audio, the room name, the roster or the
  SDP in clear.
- [ ] Validate Android deferred `JobScheduler` polling and the opt-in `specialUse` service
  under Doze, standby and force-stop ([field criteria](runbooks/SUSTAINED-DELIVERY.md)).
  Active voice uses a separate `microphone` service.
- [ ] Private CA/SPKI behavior works in Android staging, and owner decision on Dart
  runtime SPKI pinning versus exclusive private-CA trust is closed.
- [ ] Final product name, logo, and app icon replace the neutral placeholder and pass
  light, dark, small-size, contrast, and Android asset review before release
  ([brand assets](ui/DESIGN-SYSTEM.md#brand-assets-still-expected)).

### Production completion gates

- [ ] Resolve required gaps in this status page or explicitly remove their requirements
  through an approved ADR.
- [ ] Backend contract suite passes against production-equivalent infrastructure.
- [ ] Full multi-device Android E2E matrix passes.
- [ ] Offline/international-disconnection rehearsal passes with zero foreign requests.
- [ ] Accessibility, RTL, performance, migration, battery, and voice gates pass.
- [ ] Independent security review is complete and blocking findings are closed.
- [ ] Reproducible artifacts, SBOM, signatures, hashes, update, and rollback runbooks are
  archived ([deployment and release](runbooks/RELEASE.md#production-release-checklist)).

### The web target

Removed, not deferred. Under [server ADR-0020](../../docs/architecture/decisions/0020-one-android-client-and-no-browser-surface.md),
the server serves no browser surface, so a web build of this client cannot connect: the
`/ws` gateway refuses a handshake carrying no `Authorization` header, and a browser cannot
set one. The application shell, the five conditional-import web variants with their stubs,
the `kIsWeb` branches and the web CI step were removed. Browser encrypted storage
compatibility, WebSocket lifecycle, shared Rust Wasm/worker packaging, browser crypto
vectors, Web E2EE media, browser E2E, CSP/SRI/headers, and self-hosted Web distribution
are therefore out of scope rather than backlog; reopening any of them needs an explicit
ADR and a server that serves a browser.
