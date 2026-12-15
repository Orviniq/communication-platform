import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/device_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/device_control_model.dart';
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/client_authentication_service.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_sync.dart';
import 'package:communication_platform/features/contacts/infrastructure/pairwise_profile_key_distribution_adapter.dart';
import 'package:communication_platform/features/devices/application/ports/linked_device_ports.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/groups/application/group_inbound_coordinator.dart';
import 'package:communication_platform/features/groups/application/group_use_cases.dart';
import 'package:communication_platform/features/groups/application/ports/group_ports.dart';
import 'package:communication_platform/features/groups/domain/group_model.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide BlockedPeers, CarriedOverConfirmations, ContactEntries;
import 'package:communication_platform/features/messaging/application/ports/conversation_ports.dart';
import 'package:communication_platform/features/messaging/infrastructure/pairwise_send_preparation_adapter.dart';
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_orchestration_ports.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart'
    show DurablePairwiseOperation;
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/pairwise/infrastructure/native_pairwise_outbound_preparation.dart';
import 'package:communication_platform/features/synchronization/application/durable_sync_engine.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/history_transfer_model.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_envelope_adapters.dart';
import 'package:communication_platform/features/synchronization/infrastructure/history_transfer_coordinator.dart';
import 'package:communication_platform/features/synchronization/infrastructure/pairwise_opaque_envelope_inspector.dart';
import 'package:communication_platform/features/synchronization/infrastructure/profile_post_inbox_work.dart';
import 'package:communication_platform/features/voice/application/ports/room_ports.dart';
import 'package:communication_platform/features/voice/application/room_inbound_coordinator.dart';
import 'package:communication_platform/features/voice/application/room_use_cases.dart';
import 'package:communication_platform/features/voice/domain/room_model.dart';
import 'package:communication_platform/features/voice/infrastructure/drift_room_repository.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/contact_control_harness.dart';
import '../../support/held_inbound_harness.dart' show CountingRatchet;
import '../../support/local_send_harness.dart';
import '../../support/volatile_pairwise_harness.dart';

String _testUuid(int value) =>
    '00000000-0000-4000-8000-${value.toString().padLeft(12, '0')}';

Uint8List _fill(int byte, int length) =>
    Uint8List.fromList(List<int>.filled(length, byte));

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i += 1) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<AuthenticatedProfile?> _readStoredProfile(
  LocalDatabase db,
  String userId,
) async {
  final row = await (db.select(
    db.profiles,
  )..where((r) => r.userId.equals(userId.toLowerCase()))).getSingleOrNull();
  if (row == null || row.verificationState != 1) return null;
  final json = jsonDecode(utf8.decode(row.profileCiphertext));
  if (json is! Map<String, Object?>) return null;
  final displayName = json['display_name'];
  final avatarSeed = json['avatar_seed'];
  final version = json['version'];
  final authorDeviceId = json['author_device_id'];
  if (displayName is! String ||
      avatarSeed is! int ||
      version is! int ||
      authorDeviceId is! String) {
    return null;
  }
  return AuthenticatedProfile(
    displayName: displayName,
    avatarSeed: avatarSeed,
    version: version,
    authorDeviceId: authorDeviceId,
  );
}

Future<void> _seedIdentityAndDeviceState(
  LocalDatabase db, {
  required String userId,
  required String deviceId,
  required String username,
  required Uint8List signingPublic,
}) async {
  await db
      .into(db.accountSessions)
      .insertOnConflictUpdate(
        AccountSessionsCompanion.insert(
          singletonId: const Value(1),
          userIdCiphertext: Uint8List.fromList(utf8.encode(userId)),
          deviceIdCiphertext: Value(Uint8List.fromList(utf8.encode(deviceId))),
          scope: 1,
          tokenMetadataCiphertext: Uint8List(0),
          serverProfileCiphertext: Uint8List.fromList(utf8.encode(username)),
        ),
      );
  final pkg = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(protocolUuidBytes(userId))
    ..add(_fill(0x11, 32))
    ..add(_fill(0x22, 32))
    ..add(signingPublic)
    ..add(_fill(0x44, 64))
    ..add([0, 0])
    ..add([0, 0, 0, 0])
    ..add(_fill(0x55, 96));
  await db
      .into(db.secureSecrets)
      .insertOnConflictUpdate(
        SecureSecretsCompanion.insert(
          secretId: 'account-cross-signing-state-v1',
          kind: 1,
          formatVersion: 1,
          wrappedCiphertextOrOpaqueHandle: pkg.toBytes(),
        ),
      );
  await db
      .into(db.secureSecrets)
      .insertOnConflictUpdate(
        SecureSecretsCompanion.insert(
          secretId: 'current-device-key-state-v1',
          kind: 0,
          formatVersion: 1,
          wrappedCiphertextOrOpaqueHandle: Uint8List.fromList([
            ...List<int>.filled(8, 1),
            1,
          ]),
          stateRevision: const Value(1),
        ),
      );
}

Future<void> _seedSession(
  LocalDatabase db, {
  required String localDeviceId,
  required String remoteUserId,
  required String remoteDeviceId,
  required Uint8List sessionId,
}) => db
    .into(db.pairwiseSessions)
    .insertOnConflictUpdate(
      PairwiseSessionsCompanion.insert(
        localDeviceId: localDeviceId,
        remoteUserId: Value(remoteUserId),
        remoteDeviceId: remoteDeviceId,
        sessionId: Value(sessionId),
        opaqueCryptoStateHandle: FakeRatchetCrypto.sessionState(
          remoteDeviceId: remoteDeviceId,
        ),
        stateVersion: 1,
        disposition: const Value(0),
      ),
    );

Future<void> _seedGroup(
  LocalDatabase db, {
  required String groupId,
  required String ownUserId,
  required Iterable<String> activeMembers,
  int lifecycle = 0,
}) => db
    .into(db.groupStates)
    .insertOnConflictUpdate(
      GroupStatesCompanion.insert(
        groupId: groupId,
        stateVersion: 1,
        controlProjectionCiphertext: utf8.encode(
          jsonEncode({
            'group_id': groupId,
            'metadata': {'name': 'Group', 'description': ''},
            'invite': 0,
            'history': 1,
            'revision': 1,
            'hash': '00' * 32,
            'lifecycle': lifecycle,
            'members': [
              for (final member in activeMembers)
                {
                  'user_id': member,
                  'role': member == ownUserId ? 0 : 2,
                  'membership': 0,
                },
            ],
          }),
        ),
        controlRevision: 1,
        controlStateHash: Uint8List(32),
        lifecycle: lifecycle,
      ),
    );

Future<void> _seedRoom(
  LocalDatabase db, {
  required String roomId,
  required String ownUserId,
  required Iterable<String> activeMembers,
  int lifecycle = 0,
}) => db
    .into(db.roomStates)
    .insertOnConflictUpdate(
      RoomStatesCompanion.insert(
        roomId: roomId,
        stateVersion: 1,
        controlProjectionCiphertext: utf8.encode(
          jsonEncode({
            'room_id': roomId,
            'name': 'Room',
            'revision': 1,
            'hash': '00' * 32,
            'lifecycle': lifecycle,
            'members': [
              for (final member in activeMembers)
                {
                  'user_id': member,
                  'role': member == ownUserId ? 0 : 2,
                  'membership': 0,
                },
            ],
          }),
        ),
        controlRevision: 1,
        controlStateHash: Uint8List(32),
        lifecycle: lifecycle,
      ),
    );

Future<void> _expectZeroTimelineAndNotifications(LocalDatabase db) async {
  expect(await db.select(db.messages).get(), isEmpty);
  expect(await db.select(db.messageEvents).get(), isEmpty);
  expect(await db.select(db.conversations).get(), isEmpty);
  expect(await db.select(db.storedApplicationEvents).get(), isEmpty);
  expect(await db.select(db.unsupportedApplicationEvents).get(), isEmpty);
}

void main() {
  const alice = localUserId;
  const aliceDev1 = localDeviceId;
  final aliceDev2 = _testUuid(12);
  const bob = peerUserId;
  const bobDev = peerDeviceId;
  final carol = _testUuid(3);
  final carolDev = _testUuid(33);
  final dave = _testUuid(4);
  final daveDev = _testUuid(44);
  final groupHex = 'ab' * 32;
  final roomHex = 'cd' * 32;
  final unknownGroupHex = 'ef' * 32;

  group('inbound CPCTV001 kind 5 admission and quarantine', () {
    late _MutableClock clock;
    late LocalDatabase db;
    late DriftPairwiseTransportStore store;
    late DriftSyncStore syncStore;
    late DriftContactRepository contacts;
    late _WireProfileCrypto profileCrypto;
    late _FakeSyncRemote syncRemote;
    late _ConfigurableSenders senders;
    late _FakeProfileRemote profileRemote;
    late _ConfigurableAuth auth;
    late PairwiseProfileKeyDistributionAdapter keyDistribution;
    late ProfileService profileService;
    late DurableSyncEngine engine;

    setUp(() async {
      clock = _MutableClock(DateTime.utc(2026, 7, 29, 10));
      db = LocalDatabase(NativeDatabase.memory());
      await _seedIdentityAndDeviceState(
        db,
        userId: alice,
        deviceId: aliceDev1,
        username: 'alice',
        signingPublic: _fill(0x33, 32),
      );
      profileCrypto = _WireProfileCrypto();
      final contactCrypto = RecordingContactCrypto();
      final protocol = _TestAppProtocol();
      store = DriftPairwiseTransportStore(
        db,
        contactControlCrypto: contactCrypto,
        applicationProtocol: protocol,
        clock: clock,
      );
      contacts = DriftContactRepository(
        db,
        crypto: _TestIdentityCrypto(),
        clock: clock.now,
      );
      keyDistribution = PairwiseProfileKeyDistributionAdapter(
        transport: store,
        contacts: contacts,
        crypto: profileCrypto,
        protocol: protocol,
        ownUserId: alice,
        deviceId: aliceDev1,
      );
      syncStore = DriftSyncStore(
        db,
        contactControlCrypto: contactCrypto,
        applicationProtocol: protocol,
        mayDeliverProfileKey: keyDistribution.mayDeliver,
        clock: clock,
      );
      syncRemote = _FakeSyncRemote();
      profileRemote = _FakeProfileRemote();
      auth = _ConfigurableAuth(
        ownUserId: alice,
        contacts: contacts,
        devicesByUser: {
          alice: [_device(aliceDev1, 0x33), _device(aliceDev2, 0x34)],
          bob: [_device(bobDev, 0x42)],
          carol: [_device(carolDev, 0x43)],
          dave: [_device(daveDev, 0x44)],
          _testUuid(5): [_device(_testUuid(55), 0x45)],
        },
      );
      senders = _ConfigurableSenders(auth);
      final ratchet = CountingRatchet(FakeRatchetCrypto());
      final protection = _WireProfileProtection(profileCrypto);
      profileService = ProfileService(
        remote: profileRemote,
        local: contacts,
        authentication: auth,
        protection: protection,
        keyDistribution: keyDistribution,
      );
      final inspector = PairwiseOpaqueEnvelopeInspector(
        localDeviceId: aliceDev1,
        store: store,
        liveDevices: senders,
        crypto: ratchet,
        applicationProtocol: protocol,
        deviceControlCrypto: _FakeDeviceControls(),
        contactControlCrypto: contactCrypto,
        profileCrypto: profileCrypto,
        isBlocked: (id) async =>
            (await contacts.readBlockedPeer(id))?.blocked ?? false,
        contacts: contacts,
        conversationResolver: const _NoopResolver(),
        currentUserId: alice,
        clock: clock,
        groupInbound: GroupInboundCoordinator(
          repository: const _UnusedGroups(),
          crypto: const _UnusedGroups(),
          liveDevices: const _UnusedGroups(),
          clock: clock,
          localUserId: alice,
        ),
        roomInbound: RoomInboundCoordinator(
          repository: const _UnusedRooms(),
          crypto: const _UnusedRooms(),
          liveDevices: const _UnusedRooms(),
          clock: clock,
          localUserId: alice,
        ),
        heldSessions: syncStore,
      );
      final liveResolver = _FanoutResolver(auth);
      final fanout = PairwiseFanoutCoordinator(
        store: store,
        liveDevices: liveResolver,
        claims: _TestSelectiveClaims(liveResolver),
        crypto: NativePairwiseOutboundPreparation(FakeRatchetCrypto()),
        clock: clock,
      );
      engine = DurableSyncEngine(
        store: syncStore,
        remote: syncRemote,
        inspector: inspector,
        staleDeviceRefresh: const _NoopStaleRefresh(),
        clock: clock,
        jitter: const _ZeroJitter(),
        heldSenderTrust: ContactHeldSenderTrust(contacts),
        sendPreparation: PairwiseSendPreparationAdapter(
          fanout,
          prepareProfileKey: keyDistribution.prepare,
        ),
        postInboxCommitWork: ProfilePostInboxWork(
          store: syncStore,
          profileService: profileService,
          rotationState: keyDistribution,
          clock: clock,
        ),
      );
    });

    tearDown(() => db.close());

    Future<void> deliverRegular({
      required int seq,
      required Uint8List sessionId,
      required int messageNumber,
      required Uint8List inner,
    }) async {
      syncRemote.pages.add(
        DrainPage(
          envelopes: [
            SyncEnvelope(
              id: _testUuid(1000 + seq),
              sequence: seq,
              exactCiphertext: FakeRatchetCrypto.regularEnvelope(
                sessionId: sessionId,
                messageNumber: messageNumber,
                recipientDeviceId: aliceDev1,
                inner: inner,
              ),
            ),
          ],
          hasMore: false,
          prunedThrough: 0,
        ),
      );
      final report = await engine.synchronize();
      expect(report, isA<Success<SyncRunReport>>());
    }

    test(
      'scope 0 own key admits monotonic upgrades, ignores older, is idempotent on equal key, and quarantines conflicting same-version key and non-own senders',
      () async {
        final ownSession = _fill(0xa1, 16);
        final bobSession = _fill(0xb1, 16);
        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: alice,
          remoteDeviceId: aliceDev2,
          sessionId: ownSession,
        );
        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: bob,
          remoteDeviceId: bobDev,
          sessionId: bobSession,
        );

        final key1 = _fill(0x11, 32);
        final key2 = _fill(0x22, 32);
        final key2Conflict = _fill(0x23, 32);

        // Admit v2 from own device.
        final v2Bytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(alice),
                        version: 2,
                        key: key2,
                        scope: ProfileKeyScope.own,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 1,
          sessionId: ownSession,
          messageNumber: 0,
          inner: v2Bytes,
        );
        var stored = await store.readProfileKeyRecord(alice);
        expect(stored!.profileVersion, 2);
        expect(_sameBytes(stored.keyBytes, key2), isTrue);
        expect(await db.select(db.quarantineRecords).get(), isEmpty);

        // Older v1 ignored cleanly.
        final v1Bytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(alice),
                        version: 1,
                        key: key1,
                        scope: ProfileKeyScope.own,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 2,
          sessionId: ownSession,
          messageNumber: 1,
          inner: v1Bytes,
        );
        stored = await store.readProfileKeyRecord(alice);
        expect(stored!.profileVersion, 2);
        expect(_sameBytes(stored.keyBytes, key2), isTrue);
        expect(await db.select(db.quarantineRecords).get(), isEmpty);

        // Equal v2 with identical key is idempotent no-op.
        await deliverRegular(
          seq: 3,
          sessionId: ownSession,
          messageNumber: 2,
          inner: v2Bytes,
        );
        expect(await db.select(db.quarantineRecords).get(), isEmpty);

        // Equal v2 with conflicting key quarantines and rolls back session step.
        final conflictBytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(alice),
                        version: 2,
                        key: key2Conflict,
                        scope: ProfileKeyScope.own,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 4,
          sessionId: ownSession,
          messageNumber: 3,
          inner: conflictBytes,
        );
        expect(await db.select(db.quarantineRecords).get(), hasLength(1));
        expect(
          _sameBytes((await store.readProfileKeyRecord(alice))!.keyBytes, key2),
          isTrue,
        );

        // Scope 0 sent by peer (Bob) is refused and quarantined.
        await deliverRegular(
          seq: 5,
          sessionId: bobSession,
          messageNumber: 0,
          inner: v2Bytes,
        );
        expect(await db.select(db.quarantineRecords).get(), hasLength(2));
        await _expectZeroTimelineAndNotifications(db);
      },
    );

    test(
      'scope 0 peer key is refused outside active snapshot and after completion, and admitted inside snapshot',
      () async {
        final ownSession = _fill(0xa2, 16);
        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: alice,
          remoteDeviceId: aliceDev2,
          sessionId: ownSession,
        );
        final bobKey = _fill(0x5a, 32);
        final snapBytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(bob),
                        version: 3,
                        key: bobKey,
                        scope: ProfileKeyScope.own,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;

        // 1. Outside snapshot -> quarantined.
        await deliverRegular(
          seq: 1,
          sessionId: ownSession,
          messageNumber: 0,
          inner: snapBytes,
        );
        expect(await store.readProfileKeyRecord(bob), isNull);
        expect(await db.select(db.quarantineRecords).get(), hasLength(1));

        // 2. Active inbound snapshot from aliceDev2, but non-empty audience -> quarantined.
        final transferId = '000000000000000000000000000000ef';
        await db
            .into(db.historyTransfers)
            .insert(
              HistoryTransfersCompanion.insert(
                transferId: transferId,
                manifestCiphertext: Uint8List.fromList(
                  utf8.encode('opaque-transfer-v1'),
                ),
                sourceDeviceId: Value(aliceDev2),
                targetDeviceId: Value(aliceDev1),
                direction: const Value(0),
                state: const Value(2),
                sourceCompleteness: 0,
              ),
            );
        final badAudienceBytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(bob),
                        version: 3,
                        key: bobKey,
                        scope: ProfileKeyScope.own,
                        audience: [protocolUuidBytes(carol)],
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 2,
          sessionId: ownSession,
          messageNumber: 1,
          inner: badAudienceBytes,
        );
        expect(await db.select(db.quarantineRecords).get(), hasLength(2));

        // 3. Valid snapshot record during active transfer -> admitted & refreshed.
        await auth.verifyUser(bob, _fill(0x42, 32));
        profileRemote.putFakePeerBlob(
          userId: bob,
          version: 3,
          deviceId: bobDev,
          draft: const ProfileDraft(displayName: 'Bob Snap', avatarSeed: 2),
          key: bobKey,
        );
        await deliverRegular(
          seq: 3,
          sessionId: ownSession,
          messageNumber: 2,
          inner: snapBytes,
        );
        expect((await store.readProfileKeyRecord(bob))!.profileVersion, 3);
        final bobProfile = await _readStoredProfile(db, bob);
        expect(bobProfile?.displayName, 'Bob Snap');
        expect(bobProfile?.version, 3);

        // 4. Transfer completes -> later snapshot peer key is refused & quarantined.
        await db
            .update(db.historyTransfers)
            .write(
              HistoryTransfersCompanion(
                manifestCiphertext: Value(
                  Uint8List.fromList(
                    utf8.encode('opaque-transfer-terminal-v1'),
                  ),
                ),
                state: const Value(7),
              ),
            );
        final carolBytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(carol),
                        version: 1,
                        key: _fill(0x5b, 32),
                        scope: ProfileKeyScope.own,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 4,
          sessionId: ownSession,
          messageNumber: 3,
          inner: carolBytes,
        );
        expect(await store.readProfileKeyRecord(carol), isNull);
        expect(await db.select(db.quarantineRecords).get(), hasLength(3));
        await _expectZeroTimelineAndNotifications(db);
      },
    );

    test(
      'scope 1 direct admits only MUTUAL, drops cleanly when awaitingPeer/blocked, and preserves ADR-093 hold on unverified initial',
      () async {
        final bobKey = _fill(0x71, 32);
        final scope1Bytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(bob),
                        version: 1,
                        key: bobKey,
                        scope: ProfileKeyScope.direct,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        profileRemote.putFakePeerBlob(
          userId: bob,
          version: 1,
          deviceId: bobDev,
          draft: const ProfileDraft(displayName: 'Bob Direct', avatarSeed: 4),
          key: bobKey,
        );

        // Unverified initial envelope is held rather than failing/breaking session.
        final initialSid = _fill(0xb5, 16);
        syncRemote.pages.add(
          DrainPage(
            envelopes: [
              SyncEnvelope(
                id: _testUuid(3001),
                sequence: 1,
                exactCiphertext: FakeRatchetCrypto.initialEnvelope(
                  sessionId: initialSid,
                  senderUserId: bob,
                  senderDeviceId: bobDev,
                  senderIdentityPublic: _fill(0x42, 64),
                  recipientDeviceId: aliceDev1,
                  inner: scope1Bytes,
                ),
              ),
            ],
            hasMore: false,
            prunedThrough: 0,
          ),
        );
        final heldReport =
            (await engine.synchronize() as Success<SyncRunReport>).value;
        expect(heldReport.heldEnvelopes, 1);
        expect(await store.readProfileKeyRecord(bob), isNull);

        // Verify Bob one-sided ONLY (awaitingPeer, NOT MUTUAL). Release + inspect drops cleanly.
        await auth.verifyUser(bob, _fill(0x42, 32));
        senders.verifiedUsers.add(bob);
        await engine.synchronize();
        // Initial session WAS established cleanly (not broken), envelope acked, key NOT admitted, 0 quarantine!
        expect(await store.readProfileKeyRecord(bob), isNull);
        expect(await db.select(db.quarantineRecords).get(), isEmpty);
        final sessionRow = await db.select(db.pairwiseSessions).getSingle();
        expect(_sameBytes(sessionRow.sessionId!, initialSid), isTrue);

        // Now complete MUTUAL (peer verification claim for own master key).
        final bobSig = _fill(0x99, 64);
        await contacts.storeVerificationClaimInsideTransaction(
          PeerVerificationClaim(
            subjectUserId: alice,
            peerUserId: bob,
            signerUserId: bob,
            subjectMasterPublic: _fill(0x11, 32),
            signature: bobSig,
            rawNoticeBytes: encodeKind3VerificationNoticeBytes(
              MasterVerificationNoticeRecord(
                signerUserId: protocolUuidBytes(bob),
                subjectUserId: protocolUuidBytes(alice),
                subjectMasterPublic: _fill(0x11, 32),
                signature: bobSig,
                replyRequested: false,
              ),
            ),
            replyRequested: false,
            receivedAtMs: clock.now().millisecondsSinceEpoch,
            fromSnapshot: false,
          ),
        );
        expect(
          await contacts.readDirectConversationTrustState(bob),
          DirectConversationTrustState.mutual,
        );

        // Regular message #1 on same preserved session admits key and refreshes profile!
        await deliverRegular(
          seq: 2,
          sessionId: initialSid,
          messageNumber: 1,
          inner: scope1Bytes,
        );
        expect((await store.readProfileKeyRecord(bob))!.profileVersion, 1);
        final refreshed = await _readStoredProfile(db, bob);
        expect(refreshed?.displayName, 'Bob Direct');
        expect(refreshed?.avatarSeed, 4);

        // Blocked peer discards v2 silently even when MUTUAL.
        await contacts.setLocalBlock(
          userId: bob,
          blocked: true,
          ownUserId: alice,
          localDeviceId: aliceDev1,
        );
        final v2Bytes =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(bob),
                        version: 2,
                        key: _fill(0x72, 32),
                        scope: ProfileKeyScope.direct,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 3,
          sessionId: initialSid,
          messageNumber: 2,
          inner: v2Bytes,
        );
        expect((await store.readProfileKeyRecord(bob))!.profileVersion, 1);
        expect(await db.select(db.quarantineRecords).get(), isEmpty);

        // Own-sent scope 1 quarantines cleanly.
        final ownSid = _fill(0xa5, 16);
        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: alice,
          remoteDeviceId: aliceDev2,
          sessionId: ownSid,
        );
        await deliverRegular(
          seq: 4,
          sessionId: ownSid,
          messageNumber: 0,
          inner: scope1Bytes,
        );
        expect(await db.select(db.quarantineRecords).get(), hasLength(1));
        await _expectZeroTimelineAndNotifications(db);
      },
    );

    test(
      'scope 2 admits active group and room co-members without MUTUAL, preserves ADR-093 hold on unverified initial, and drops unknown/blocked/inactive silently with zero state requests',
      () async {
        final carolSid = _fill(0xc6, 16);
        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: carol,
          remoteDeviceId: carolDev,
          sessionId: carolSid,
        );
        await auth.verifyUser(carol, _fill(0x43, 32));
        senders.verifiedUsers.add(carol);

        final groupBytes = Uint8List.fromList([
          for (var i = 0; i < 64; i += 2)
            int.parse(groupHex.substring(i, i + 2), radix: 16),
        ]);
        final roomBytes = Uint8List.fromList([
          for (var i = 0; i < 64; i += 2)
            int.parse(roomHex.substring(i, i + 2), radix: 16),
        ]);
        final unknownGroupBytes = Uint8List.fromList([
          for (var i = 0; i < 64; i += 2)
            int.parse(unknownGroupHex.substring(i, i + 2), radix: 16),
        ]);

        // Unverified initial scope-2 envelope from Bob is held (ADR-093) rather than breaking session.
        final bobInitialSid = _fill(0xb6, 16);
        final bobKey = _fill(0x82, 32);
        profileRemote.putFakePeerBlob(
          userId: bob,
          version: 1,
          deviceId: bobDev,
          draft: const ProfileDraft(displayName: 'Bob Group', avatarSeed: 6),
          key: bobKey,
        );
        final bobGroupPayload =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(bob),
                        version: 1,
                        key: bobKey,
                        scope: ProfileKeyScope.groupOrRoom,
                        groupOrRoomId: groupBytes,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        syncRemote.pages.add(
          DrainPage(
            envelopes: [
              SyncEnvelope(
                id: _testUuid(4001),
                sequence: 1,
                exactCiphertext: FakeRatchetCrypto.initialEnvelope(
                  sessionId: bobInitialSid,
                  senderUserId: bob,
                  senderDeviceId: bobDev,
                  senderIdentityPublic: _fill(0x42, 64),
                  recipientDeviceId: aliceDev1,
                  inner: bobGroupPayload,
                ),
              ),
            ],
            hasMore: false,
            prunedThrough: 0,
          ),
        );
        final held =
            (await engine.synchronize() as Success<SyncRunReport>).value;
        expect(held.heldEnvelopes, 1);

        // Verify Bob one-sided & add active group -> held envelope releases and admits without MUTUAL!
        await auth.verifyUser(bob, _fill(0x42, 32));
        senders.verifiedUsers.add(bob);
        await _seedGroup(
          db,
          groupId: groupHex,
          ownUserId: alice,
          activeMembers: [alice, bob],
        );
        await engine.synchronize();
        expect((await store.readProfileKeyRecord(bob))!.profileVersion, 1);
        expect((await _readStoredProfile(db, bob))?.displayName, 'Bob Group');
        expect(await db.select(db.groupStateRequests).get(), isEmpty);

        // Unknown group -> silent drop, ZERO group_state_requests / room_state_requests!
        final bobUnknown =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(bob),
                        version: 2,
                        key: _fill(0x81, 32),
                        scope: ProfileKeyScope.groupOrRoom,
                        groupOrRoomId: unknownGroupBytes,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 2,
          sessionId: bobInitialSid,
          messageNumber: 1,
          inner: bobUnknown,
        );
        expect((await store.readProfileKeyRecord(bob))!.profileVersion, 1);
        expect(await db.select(db.groupStateRequests).get(), isEmpty);
        expect(await db.select(db.roomStateRequests).get(), isEmpty);
        expect(await db.select(db.quarantineRecords).get(), isEmpty);

        // Active room with Carol -> admits Carol key & refreshes profile!
        await _seedRoom(
          db,
          roomId: roomHex,
          ownUserId: alice,
          activeMembers: [alice, carol],
        );
        final carolKey = _fill(0x83, 32);
        profileRemote.putFakePeerBlob(
          userId: carol,
          version: 1,
          deviceId: carolDev,
          draft: const ProfileDraft(displayName: 'Carol Room', avatarSeed: 1),
          key: carolKey,
        );
        final carolRoomPayload =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(carol),
                        version: 1,
                        key: carolKey,
                        scope: ProfileKeyScope.groupOrRoom,
                        groupOrRoomId: roomBytes,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 3,
          sessionId: carolSid,
          messageNumber: 0,
          inner: carolRoomPayload,
        );
        expect((await store.readProfileKeyRecord(carol))!.profileVersion, 1);
        expect(
          (await _readStoredProfile(db, carol))?.displayName,
          'Carol Room',
        );

        // Blocked Carol in active room drops v2 silently with zero requests!
        await contacts.setLocalBlock(
          userId: carol,
          blocked: true,
          ownUserId: alice,
          localDeviceId: aliceDev1,
        );
        final carolV2Payload =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(carol),
                        version: 2,
                        key: _fill(0x84, 32),
                        scope: ProfileKeyScope.groupOrRoom,
                        groupOrRoomId: roomBytes,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 4,
          sessionId: carolSid,
          messageNumber: 1,
          inner: carolV2Payload,
        );
        expect((await store.readProfileKeyRecord(carol))!.profileVersion, 1);
        expect(await db.select(db.groupStateRequests).get(), isEmpty);
        expect(await db.select(db.roomStateRequests).get(), isEmpty);

        // Left group lifecycle drops v2 silently without state requests!
        await _seedGroup(
          db,
          groupId: groupHex,
          ownUserId: alice,
          activeMembers: [alice, bob],
          lifecycle: GroupLifecycle.left.index,
        );
        final bobV2Payload =
            (await profileCrypto.encodeProfileKeyBatch([
                      ProfileKeyRecord(
                        ownerId: protocolUuidBytes(bob),
                        version: 2,
                        key: _fill(0x85, 32),
                        scope: ProfileKeyScope.groupOrRoom,
                        groupOrRoomId: groupBytes,
                      ),
                    ])
                    as Success<Uint8List>)
                .value;
        await deliverRegular(
          seq: 5,
          sessionId: bobInitialSid,
          messageNumber: 2,
          inner: bobV2Payload,
        );
        expect((await store.readProfileKeyRecord(bob))!.profileVersion, 1);
        expect(await db.select(db.groupStateRequests).get(), isEmpty);
        await _expectZeroTimelineAndNotifications(db);
      },
    );
  });

  group(
    '§7.4 rotation, offline recovery, grants, §7.5 convergence, and §3.5 snapshot',
    () {
      late _MutableClock clock;
      late LocalDatabase db;
      late DriftPairwiseTransportStore store;
      late DriftSyncStore syncStore;
      late DriftContactRepository contacts;
      late _WireProfileCrypto profileCrypto;
      late RecordingContactCrypto contactCrypto;
      late _TestAppProtocol protocol;
      late _FakeSyncRemote syncRemote;
      late _FakeProfileRemote profileRemote;
      late _ConfigurableAuth auth;
      late PairwiseProfileKeyDistributionAdapter keyDistribution;
      late ProfileService profileService;
      late ContactManagementService contactManagement;
      late _TestIdentityCrypto verifier;
      late DurableSyncEngine engine;

      setUp(() async {
        clock = _MutableClock(DateTime.utc(2026, 7, 30, 12));
        db = LocalDatabase(NativeDatabase.memory());
        await _seedIdentityAndDeviceState(
          db,
          userId: alice,
          deviceId: aliceDev1,
          username: 'alice',
          signingPublic: _fill(0x33, 32),
        );
        profileCrypto = _WireProfileCrypto();
        contactCrypto = RecordingContactCrypto();
        protocol = _TestAppProtocol();
        store = DriftPairwiseTransportStore(
          db,
          contactControlCrypto: contactCrypto,
          applicationProtocol: protocol,
          clock: clock,
        );
        verifier = _TestIdentityCrypto();
        contacts = DriftContactRepository(
          db,
          crypto: verifier,
          clock: clock.now,
        );
        keyDistribution = PairwiseProfileKeyDistributionAdapter(
          transport: store,
          contacts: contacts,
          crypto: profileCrypto,
          protocol: protocol,
          ownUserId: alice,
          deviceId: aliceDev1,
        );
        syncStore = DriftSyncStore(
          db,
          contactControlCrypto: contactCrypto,
          applicationProtocol: protocol,
          mayDeliverProfileKey: keyDistribution.mayDeliver,
          clock: clock,
        );
        syncRemote = _FakeSyncRemote();
        profileRemote = _FakeProfileRemote();
        auth = _ConfigurableAuth(
          ownUserId: alice,
          contacts: contacts,
          devicesByUser: {
            alice: [_device(aliceDev1, 0x33), _device(aliceDev2, 0x34)],
            bob: [_device(bobDev, 0x42)],
            carol: [_device(carolDev, 0x43)],
            dave: [_device(daveDev, 0x44)],
            _testUuid(5): [_device(_testUuid(55), 0x45)],
          },
        );
        profileService = ProfileService(
          remote: profileRemote,
          local: contacts,
          authentication: auth,
          protection: _WireProfileProtection(profileCrypto),
          keyDistribution: keyDistribution,
        );
        contactManagement = ContactManagementService(
          local: contacts,
          sync: DriftContactSync(
            database: db,
            transport: store,
            crypto: contactCrypto,
            protocol: protocol,
            userId: alice,
            deviceId: aliceDev1,
          ),
          userId: alice,
          deviceId: aliceDev1,
          onAudienceRevoked: profileService.rotateOwn,
          onPeerEligible: keyDistribution.grantCurrentKeyToPeerIfEligible,
          isSessionActive: () => true,
        );
        final liveResolver = _FanoutResolver(auth);
        final fanout = PairwiseFanoutCoordinator(
          store: store,
          liveDevices: liveResolver,
          claims: _TestSelectiveClaims(liveResolver),
          crypto: NativePairwiseOutboundPreparation(FakeRatchetCrypto()),
          clock: clock,
        );
        engine = DurableSyncEngine(
          store: syncStore,
          remote: syncRemote,
          inspector: PairwiseOpaqueEnvelopeInspector(
            localDeviceId: aliceDev1,
            store: store,
            liveDevices: _ConfigurableSenders(auth),
            crypto: CountingRatchet(FakeRatchetCrypto()),
            applicationProtocol: protocol,
            deviceControlCrypto: _FakeDeviceControls(),
            contactControlCrypto: contactCrypto,
            profileCrypto: profileCrypto,
            isBlocked: (id) async =>
                (await contacts.readBlockedPeer(id))?.blocked ?? false,
            contacts: contacts,
            conversationResolver: const _NoopResolver(),
            currentUserId: alice,
            clock: clock,
            groupInbound: GroupInboundCoordinator(
              repository: const _UnusedGroups(),
              crypto: const _UnusedGroups(),
              liveDevices: const _UnusedGroups(),
              clock: clock,
              localUserId: alice,
            ),
            roomInbound: RoomInboundCoordinator(
              repository: const _UnusedRooms(),
              crypto: const _UnusedRooms(),
              liveDevices: const _UnusedRooms(),
              clock: clock,
              localUserId: alice,
            ),
            heldSessions: syncStore,
          ),
          staleDeviceRefresh: const _NoopStaleRefresh(),
          clock: clock,
          jitter: const _ZeroJitter(),
          heldSenderTrust: ContactHeldSenderTrust(contacts),
          sendPreparation: PairwiseSendPreparationAdapter(
            fanout,
            prepareProfileKey: keyDistribution.prepare,
          ),
          postInboxCommitWork: ProfilePostInboxWork(
            store: syncStore,
            profileService: profileService,
            rotationState: keyDistribution,
            clock: clock,
          ),
        );

        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: alice,
          remoteDeviceId: aliceDev2,
          sessionId: _fill(0xa9, 16),
        );
        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: bob,
          remoteDeviceId: bobDev,
          sessionId: _fill(0xb9, 16),
        );
        await _seedSession(
          db,
          localDeviceId: aliceDev1,
          remoteUserId: carol,
          remoteDeviceId: carolDev,
          sessionId: _fill(0xc9, 16),
        );
      });

      tearDown(() => db.close());

      Future<void> makeMutual(
        String peerId,
        int devByte, {
        bool save = true,
      }) async {
        await auth.verifyUser(peerId, _fill(devByte, 32));
        if (save) {
          await contacts.saveLocalContact(
            userId: peerId,
            username: 'peer_$devByte',
            ownUserId: alice,
            localDeviceId: aliceDev1,
          );
        }
        final peerSig = _fill(0x88, 64);
        await contacts.storeVerificationClaimInsideTransaction(
          PeerVerificationClaim(
            subjectUserId: alice,
            peerUserId: peerId,
            signerUserId: peerId,
            subjectMasterPublic: _fill(0x11, 32),
            signature: peerSig,
            rawNoticeBytes: encodeKind3VerificationNoticeBytes(
              MasterVerificationNoticeRecord(
                signerUserId: protocolUuidBytes(peerId),
                subjectUserId: protocolUuidBytes(alice),
                subjectMasterPublic: _fill(0x11, 32),
                signature: peerSig,
                replyRequested: false,
              ),
            ),
            replyRequested: false,
            receivedAtMs: clock.now().millisecondsSinceEpoch,
            fromSnapshot: false,
          ),
        );
      }

      for (final change in [
        'block',
        'trust revocation',
        'key change',
        'owner switch',
      ]) {
        test(
          'confirmed mutual add refuses a $change during confirmation',
          () async {
            await makeMutual(bob, 0x42, save: false);
            final showing = Completer<void>();
            final pressed = Completer<bool>();
            final pending = contactManagement.addMutualContact(
              userId: bob,
              confirm: () {
                showing.complete();
                return pressed.future;
              },
            );
            await showing.future;

            switch (change) {
              case 'block':
                expect(
                  await contacts.setLocalBlock(
                    userId: bob,
                    blocked: true,
                    ownUserId: alice,
                    localDeviceId: aliceDev1,
                  ),
                  isA<Success<BlockedPeerRecord>>(),
                );
              case 'trust revocation':
                await contacts.deleteVerificationClaim(bob);
              case 'key change':
                await makeMutual(bob, 0x61, save: false);
                expect(
                  await contacts.readDirectConversationTrustState(bob),
                  DirectConversationTrustState.mutual,
                );
              case 'owner switch':
                await _seedIdentityAndDeviceState(
                  db,
                  userId: carol,
                  deviceId: carolDev,
                  username: 'carol',
                  signingPublic: _fill(0x43, 32),
                );
            }

            pressed.complete(true);
            expect(await pending, isA<FailureResult<void>>());
            expect(await contacts.readContactEntry(bob), isNull);
            expect(await db.select(db.pendingSendPreparations).get(), isEmpty);
            if (change == 'block') {
              expect((await contacts.readBlockedPeer(bob))?.blocked, isTrue);
            }
          },
        );
      }

      test(
        'direct grants remain owed during a temporary trust failure',
        () async {
          await makeMutual(bob, 0x42);
          expect(
            await profileService.publishOwn(
              const ProfileDraft(displayName: 'Alice', avatarSeed: 1),
            ),
            isA<Success<AuthenticatedProfile>>(),
          );
          final owed = (await db.select(db.pendingSendPreparations).get())
              .singleWhere((row) => row.peerUserId == bob);
          verifier.unavailable = true;
          expect(
            await keyDistribution.reconcileGrants(),
            isA<FailureResult<void>>(),
          );
          await engine.synchronize();
          final pending = (await db.select(db.pendingSendPreparations).get())
              .singleWhere((row) => row.operationId == owed.operationId);
          expect(pending.state, owed.state);
          expect(pending.nextAttemptAt!.isAfter(clock.now()), isTrue);
          expect(
            syncRemote.sentBatches
                .expand((batch) => batch.targets)
                .where((t) => t.recipientDeviceId == bobDev),
            isEmpty,
          );
          verifier.unavailable = false;
          clock.advance(pending.nextAttemptAt!.difference(clock.now()));
          await engine.synchronize();
          expect(
            syncRemote.sentBatches.where(
              (batch) => batch.operationId == owed.operationId,
            ),
            hasLength(1),
          );
        },
      );

      test(
        'mutual add syncs a nameless entry only to own devices and queues one grant',
        () async {
          await makeMutual(bob, 0x42, save: false);
          expect(
            await profileService.publishOwn(
              const ProfileDraft(displayName: 'Alice', avatarSeed: 1),
            ),
            isA<Success<AuthenticatedProfile>>(),
          );
          await engine.synchronize();
          syncRemote.sentBatches.clear();

          Future<Result<void>> add() => contactManagement.addMutualContact(
            userId: bob,
            confirm: () async => true,
          );

          final saves = await Future.wait([add(), add()]);
          expect(saves, everyElement(isA<Success<void>>()));
          final saved = await db.select(db.contactEntries).getSingle();
          expect(saved.revision, 1);

          final pending = await db.select(db.pendingSendPreparations).get();
          final grant = pending.singleWhere(
            (row) => row.operationId.startsWith('profile-key:'),
          );
          expect(grant.peerUserId, bob);
          final contact = pending.singleWhere(
            (row) => row.operationId.startsWith('contact-control:'),
          );
          expect(contact.peerUserId, alice);
          final prepared =
              await store.readPreparedOperation(contact.operationId)
                  as Success<DurablePairwiseOperation?>;
          final decoded =
              await contactCrypto.decodeContactControl(
                    prepared.value!.openedLocalPayload,
                  )
                  as Success<ContactControlPayload>;
          final syncedEntry = (decoded.value as ContactEntries).records.single;
          final otherDevice = LocalDatabase(NativeDatabase.memory());
          addTearDown(otherDevice.close);
          await DriftContactRepository(
            otherDevice,
          ).applyContactEntryRecordsInsideTransaction([
            syncedEntry,
          ], ownUserId: alice);
          expect(
            (await otherDevice.select(otherDevice.contactEntries).getSingle())
                .username,
            isNull,
            reason: 'The receiving device must persist a null username.',
          );
          expect(saved.username, isNull);
          expect(syncedEntry.username, isEmpty);

          await engine.synchronize();
          expect(
            syncRemote.sentBatches
                .expand((batch) => batch.targets)
                .map((target) => target.recipientDeviceId),
            unorderedEquals([aliceDev2, bobDev]),
          );

          expect(
            await contactManagement.removeContact(userId: bob),
            isA<Success<void>>(),
          );
          expect((await contacts.readContactEntry(bob))?.present, isFalse);
          expect(await add(), isA<Success<void>>());
          final readded = await db.select(db.contactEntries).getSingle();
          expect(readded.revision, 3);
          expect(readded.username, isNull);
        },
      );

      test(
        'setBlocked(true) and removeContact rotate profile preserving content/hash, distribute own first, handle 404 and 3x 409',
        () async {
          // 1. No profile yet (404) -> stops cleanly on block.
          expect(
            await contactManagement.setBlocked(userId: bob, blocked: true),
            isA<Success<void>>(),
          );
          expect(await db.select(db.ownProfileStates).get(), isEmpty);
          await contactManagement.setBlocked(userId: bob, blocked: false);

          // 2. Publish initial profile v1 with mutual Bob and Carol.
          await makeMutual(bob, 0x42);
          await makeMutual(carol, 0x43);
          final initial = await profileService.publishOwn(
            const ProfileDraft(displayName: 'Alice Display', avatarSeed: 3),
          );
          expect(initial, isA<Success<AuthenticatedProfile>>());
          final v1Key = (await store.readProfileKeyRecord(alice))!.keyBytes;
          await db.delete(db.pendingSendPreparations).go();

          // Block Bob -> rotates v1 -> v2 excluding Bob, preserves displayName & seed.
          expect(
            await contactManagement.setBlocked(userId: bob, blocked: true),
            isA<Success<void>>(),
          );
          final v2State = await db.select(db.ownProfileStates).getSingle();
          expect(v2State.profileVersion, 2);
          expect(v2State.displayName, 'Alice Display');
          expect(v2State.avatarSeed, 3);
          expect(v2State.pendingRotation, isFalse);
          final v2Key = (await store.readProfileKeyRecord(alice))!.keyBytes;
          expect(_sameBytes(v2Key, v1Key), isFalse);
          expect(profileRemote.ownHead!.version, 2);

          final queued =
              await (db.select(db.pendingSendPreparations)..orderBy([
                    (row) => OrderingTerm.asc(row.createdAt),
                    (row) => OrderingTerm.asc(row.operationId),
                  ]))
                  .get();
          expect(
            queued.map((r) => r.peerUserId).toList(),
            equals([alice, alice, carol]),
          );
          expect(queued[0].operationId, startsWith('contact-control:'));
          expect(queued[1].operationId, startsWith('profile-key:0:'));
          expect(queued[2].operationId, startsWith('profile-key:1:'));

          // Remove Carol -> rotates v2 -> v6 across 3 consecutive 409 conflicts.
          await db.delete(db.pendingSendPreparations).go();
          profileRemote.onStaleConflict = (conflictVersion) async {
            final winnerKey = _fill(0xc0 + conflictVersion, 32);
            profileRemote.putFakeOwnBlob(
              version: conflictVersion,
              deviceId: aliceDev2,
              draft: const ProfileDraft(
                displayName: 'Alice Display',
                avatarSeed: 3,
              ),
              key: winnerKey,
            );
            await db
                .into(db.profileKeys)
                .insertOnConflictUpdate(
                  ProfileKeysCompanion.insert(
                    ownerUserId: alice,
                    profileVersion: conflictVersion,
                    keyBytes: winnerKey,
                  ),
                );
          };
          profileRemote.staleConflictsBeforeSuccess = 3;
          expect(
            await contactManagement.removeContact(userId: carol),
            isA<Success<void>>(),
          );
          expect(profileRemote.ownHead!.version, 6);
          final v6State = await db.select(db.ownProfileStates).getSingle();
          expect(v6State.profileVersion, 6);
          expect(v6State.displayName, 'Alice Display');
          expect(v6State.pendingRotation, isFalse);

          // 4 consecutive 409 conflicts fails rotateOwn and sets durable pendingRotation!
          profileRemote.staleConflictsBeforeSuccess = 4;
          final failedRotate = await profileService.rotateOwn();
          expect(failedRotate, isA<FailureResult<AuthenticatedProfile?>>());
          final stuckState = await db.select(db.ownProfileStates).getSingle();
          expect(stuckState.pendingRotation, isTrue);
        },
      );

      test(
        'offline setBlocked(true) marks pendingRotation and next healthy sync completes rotation, while unblock, addContact, confirmOutOfBand, and group/room grant without bump',
        () async {
          await makeMutual(bob, 0x42);
          await makeMutual(carol, 0x43);
          await profileService.publishOwn(
            const ProfileDraft(displayName: 'Alice Offline', avatarSeed: 5),
          );
          await engine.synchronize();
          syncRemote.sentBatches.clear();

          // Simulate offline failure on GET -> block stays local and sets pendingRotation!
          profileRemote.transientFailure = const TransportFailure(
            TransportFailureKind.offline,
          );
          expect(
            await contactManagement.setBlocked(userId: bob, blocked: true),
            isA<Success<void>>(),
          );
          expect(
            (await db.select(db.ownProfileStates).getSingle()).pendingRotation,
            isTrue,
          );
          expect(
            (await db.select(db.ownProfileStates).getSingle()).profileVersion,
            1,
          );

          // Network returns -> next healthy sync cycle rotates v1 -> v2 and delivers it!
          profileRemote.transientFailure = null;
          await engine.synchronize();
          final stateAfterRecovery = await db
              .select(db.ownProfileStates)
              .getSingle();
          expect(stateAfterRecovery.profileVersion, 2);
          expect(stateAfterRecovery.pendingRotation, isFalse);
          expect(profileRemote.ownHead!.version, 2);
          expect(
            syncRemote.sentBatches
                .expand((b) => b.targets)
                .map((t) => t.recipientUserId),
            containsAll([alice, carol]),
          );
          expect(
            syncRemote.sentBatches
                .expand((b) => b.targets)
                .where((t) => t.recipientUserId == bob),
            isEmpty,
          );

          // Unblock Bob -> does NOT bump version 2, grants v2 via scope 1!
          syncRemote.sentBatches.clear();
          expect(
            await contactManagement.setBlocked(userId: bob, blocked: false),
            isA<Success<void>>(),
          );
          expect(
            (await db.select(db.ownProfileStates).getSingle()).profileVersion,
            2,
          );
          final bobGrants =
              await (db.select(db.pendingSendPreparations)..where(
                    (r) =>
                        r.peerUserId.equals(bob) &
                        r.operationId.like('profile-key:%'),
                  ))
                  .get();
          expect(bobGrants, hasLength(1));

          // Remove and re-add Carol while MUTUAL -> re-add does not bump version, grants current key!
          await engine.synchronize();
          await contactManagement.removeContact(userId: carol); // bumps to v3
          await engine.synchronize();
          await makeMutual(carol, 0x43);
          await contacts.removeLocalContact(
            userId: carol,
            ownUserId: alice,
            localDeviceId: aliceDev1,
          );
          await db.delete(db.pendingSendPreparations).go();
          await keyDistribution.reconcileGrants();
          await contactManagement.addContact(
            userId: carol,
            username: 'carol_new',
          );
          expect(
            (await db.select(db.ownProfileStates).getSingle()).profileVersion,
            3,
          );
          final carolReGrant =
              await (db.select(db.pendingSendPreparations)..where(
                    (r) =>
                        r.peerUserId.equals(carol) &
                        r.operationId.like('profile-key:%'),
                  ))
                  .get();
          expect(carolReGrant, hasLength(1));

          // MUTUAL completion via ClientAuthenticationService.confirmOutOfBand grants key without bump!
          await engine.synchronize();
          await _seedSession(
            db,
            localDeviceId: aliceDev1,
            remoteUserId: dave,
            remoteDeviceId: daveDev,
            sessionId: _fill(0xd9, 16),
          );
          await contacts.saveLocalContact(
            userId: dave,
            username: 'dave_contact',
            ownUserId: alice,
            localDeviceId: aliceDev1,
          );
          final daveSig = _fill(0x88, 64);
          await contacts.storeVerificationClaimInsideTransaction(
            PeerVerificationClaim(
              subjectUserId: alice,
              peerUserId: dave,
              signerUserId: dave,
              subjectMasterPublic: _fill(0x11, 32),
              signature: daveSig,
              rawNoticeBytes: encodeKind3VerificationNoticeBytes(
                MasterVerificationNoticeRecord(
                  signerUserId: protocolUuidBytes(dave),
                  subjectUserId: protocolUuidBytes(alice),
                  subjectMasterPublic: _fill(0x11, 32),
                  signature: daveSig,
                  replyRequested: true,
                ),
              ),
              replyRequested: true,
              receivedAtMs: clock.now().millisecondsSinceEpoch,
              fromSnapshot: false,
            ),
          );
          final authService = ClientAuthenticationService(
            remote: _FakeConfirmRemote(dave, _fill(0x11, 32), _fill(0x44, 32)),
            local: contacts,
            crypto: _TestIdentityCrypto(),
            onMutualCompleted: (peerId) =>
                keyDistribution.grantCurrentKeyToPeerIfEligible(peerId),
            clock: clock,
          );
          final verifiedDave = await authService.confirmOutOfBand(
            userId: dave,
            exactMasterPublic: _fill(0x11, 32),
          );
          expect(verifiedDave, isA<Success<ContactTrustRecord>>());
          expect(
            (await db.select(db.ownProfileStates).getSingle()).profileVersion,
            3,
          );
          final daveDirectGrants =
              await (db.select(db.pendingSendPreparations)..where(
                    (r) =>
                        r.peerUserId.equals(dave) &
                        r.operationId.like('profile-key:1:%'),
                  ))
                  .get();
          expect(daveDirectGrants, hasLength(1));

          // CreateGroup / CreateRoom grant current key via scope 2 for non-contact member without version bump!
          final eve = _testUuid(5);
          await auth.verifyUser(eve, _fill(0x45, 32));
          final createGroup = CreateGroup(
            repository: DriftGroupRepository(db),
            crypto: _FakeGroupCrypto(),
            identity: _SequentialGroupIds(),
            clock: clock,
            onMembersAdded: (ids) async {
              for (final id in ids) {
                await keyDistribution.grantCurrentKeyToPeerIfEligible(id);
              }
            },
          );
          final groupResult = await createGroup(
            currentUserId: alice,
            currentDeviceId: aliceDev1,
            metadata: GroupMetadata(name: 'Team', description: ''),
            selectedMembers: [GroupMember(userId: eve, role: GroupRole.member)],
          );
          expect(groupResult, isA<Success<GroupState>>());
          expect(
            (await db.select(db.ownProfileStates).getSingle()).profileVersion,
            3,
          );
          final eveGrants =
              await (db.select(db.pendingSendPreparations)..where(
                    (r) =>
                        r.peerUserId.equals(eve) &
                        r.operationId.like('profile-key:2:%'),
                  ))
                  .get();
          expect(eveGrants, hasLength(1));

          final createRoom = CreateRoom(
            repository: DriftRoomRepository(db),
            crypto: _FakeRoomCrypto(),
            identity: _SequentialRoomIds(),
            clock: clock,
            onMembersAdded: (ids) async {
              for (final id in ids) {
                await keyDistribution.grantCurrentKeyToPeerIfEligible(id);
              }
            },
          );
          expect(
            await createRoom(
              currentUserId: alice,
              currentDeviceId: aliceDev1,
              name: 'Standup',
              memberUserIds: [eve],
            ),
            isA<Success<RoomState>>(),
          );
        },
      );

      test(
        '§7.5 convergence queues kind-1/kind-2 back first, enforces 4/UTC-day cap, ignores removed co-members, and resets on next UTC day',
        () async {
          await makeMutual(bob, 0x42);
          await makeMutual(carol, 0x43);
          await makeMutual(dave, 0x44);
          await _seedSession(
            db,
            localDeviceId: aliceDev1,
            remoteUserId: dave,
            remoteDeviceId: daveDev,
            sessionId: _fill(0xd9, 16),
          );
          // Dave shares an active group with Alice, so removing Dave contact is NOT a contradiction!
          await _seedGroup(
            db,
            groupId: groupHex,
            ownUserId: alice,
            activeMembers: [alice, dave],
          );

          await profileService.publishOwn(
            const ProfileDraft(displayName: 'Alice Two', avatarSeed: 1),
          );
          await engine.synchronize();
          await contacts.setLocalBlock(
            userId: bob,
            blocked: true,
            ownUserId: alice,
            localDeviceId: aliceDev1,
          );
          await contacts.removeLocalContact(
            userId: dave,
            ownUserId: alice,
            localDeviceId: aliceDev1,
          );

          var msgSeq = 0;
          Future<void> deliverSiblingKey(
            int version,
            List<String> peers,
          ) async {
            final siblingKey = _fill(0x90 + version, 32);
            profileRemote.putFakeOwnBlob(
              version: version,
              deviceId: aliceDev2,
              draft: const ProfileDraft(
                displayName: 'Alice Two',
                avatarSeed: 1,
              ),
              key: siblingKey,
            );
            final payload =
                (await profileCrypto.encodeProfileKeyBatch([
                          ProfileKeyRecord(
                            ownerId: protocolUuidBytes(alice),
                            version: version,
                            key: siblingKey,
                            scope: ProfileKeyScope.own,
                            audience: peers.map(protocolUuidBytes).toList(),
                          ),
                        ])
                        as Success<Uint8List>)
                    .value;
            msgSeq += 1;
            syncRemote.pages.add(
              DrainPage(
                envelopes: [
                  SyncEnvelope(
                    id: _testUuid(5000 + msgSeq),
                    sequence: msgSeq,
                    exactCiphertext: FakeRatchetCrypto.regularEnvelope(
                      sessionId: _fill(0xa9, 16),
                      messageNumber: msgSeq - 1,
                      recipientDeviceId: aliceDev1,
                      inner: payload,
                    ),
                  ),
                ],
                hasMore: false,
                prunedThrough: 0,
              ),
            );
            syncRemote.sentBatches.clear();
            contactCrypto.encoded.clear();
            await engine.synchronize();
          }

          // Contradiction 1..4 on UTC day 0 -> each queues kind 2 first, rotates, increments counter to 1..4.
          for (var round = 1; round <= 4; round += 1) {
            final siblingVersion = round * 2;
            await deliverSiblingKey(siblingVersion, [bob, carol, dave]);
            final state = await db.select(db.ownProfileStates).getSingle();
            expect(state.convergenceCount, round);
            expect(state.profileVersion, siblingVersion + 1);
            expect(state.pendingRotation, isFalse);
            expect(profileRemote.ownHead!.version, siblingVersion + 1);
            expect(
              contactCrypto.encoded.values.whereType<BlockedPeers>(),
              isNotEmpty,
            );
            expect(
              syncRemote.sentBatches
                  .expand((b) => b.targets)
                  .where((t) => t.recipientUserId == bob),
              isEmpty,
            );
          }

          // Removed Dave sharing active group ONLY (with unblocked Bob): 0 contradictions -> stays version 9, count 4!
          await contacts.setLocalBlock(
            userId: bob,
            blocked: false,
            ownUserId: alice,
            localDeviceId: aliceDev1,
          );
          await deliverSiblingKey(10, [carol, dave]);
          expect(
            (await db.select(db.ownProfileStates).getSingle()).profileVersion,
            9,
          );
          expect((await store.readProfileKeyRecord(alice))!.profileVersion, 10);
          expect(
            (await db.select(db.ownProfileStates).getSingle()).convergenceCount,
            4,
          );

          // 5th contradiction on SAME UTC day (removed Carol without shared group) ->
          // kind-1 removal IS queued back to own devices, counter stays 4, NO automatic rotation!
          await contacts.removeLocalContact(
            userId: carol,
            ownUserId: alice,
            localDeviceId: aliceDev1,
          );
          await deliverSiblingKey(11, [carol]);
          final cappedState = await db.select(db.ownProfileStates).getSingle();
          expect(cappedState.convergenceCount, 4);
          expect(cappedState.pendingRotation, isFalse);
          expect(profileRemote.ownHead!.version, 11);
          expect(
            contactCrypto.encoded.values.whereType<ContactEntries>(),
            isNotEmpty,
          );

          // Next UTC day -> counter resets to 1 and rotation runs automatically to v13!
          clock.advance(const Duration(days: 1));
          await deliverSiblingKey(12, [carol]);
          final nextDayState = await db.select(db.ownProfileStates).getSingle();
          expect(nextDayState.convergenceCount, 1);
          expect(nextDayState.profileVersion, 13);
          expect(profileRemote.ownHead!.version, 13);
        },
      );

      test(
        '§3.5 snapshot exports own key with audience + peer keys (>256 chunked), admits on target, and retries peer refresh with cache retention',
        () async {
          await makeMutual(bob, 0x42);
          await profileService.publishOwn(
            const ProfileDraft(displayName: 'Source Alice', avatarSeed: 2),
          );
          for (var i = 0; i < 257; i += 1) {
            final peer = _testUuid(200 + i);
            await db
                .into(db.profileKeys)
                .insert(
                  ProfileKeysCompanion.insert(
                    ownerUserId: peer,
                    profileVersion: i + 1,
                    keyBytes: _fill((i + 1) & 0xff, 32),
                  ),
                );
          }

          final transferId = '000000000000000000000000000000ff';
          await db
              .into(db.historyTransfers)
              .insert(
                HistoryTransfersCompanion.insert(
                  transferId: transferId,
                  manifestCiphertext: Uint8List(0),
                  sourceDeviceId: Value(aliceDev1),
                  targetDeviceId: Value(aliceDev2),
                  direction: const Value(1),
                  state: Value(HistoryTransferState.waitingForSource.index),
                  sourceCompleteness: 0,
                ),
              );
          final liveResolver = _FanoutResolver(auth);
          final controls = _FakeDeviceControls();
          final coordinator = HistoryTransferCoordinator(
            database: db,
            applicationProtocol: protocol,
            controlCrypto: controls,
            contactCrypto: contactCrypto,
            identityCrypto: _TestIdentityCrypto(),
            profileCrypto: profileCrypto,
            fanout: PairwiseFanoutCoordinator(
              store: store,
              liveDevices: liveResolver,
              claims: _TestSelectiveClaims(liveResolver),
              crypto: NativePairwiseOutboundPreparation(FakeRatchetCrypto()),
              clock: clock,
            ),
            local: const _NormalDeviceLocal(),
            currentUserId: alice,
            currentDeviceId: aliceDev1,
          );
          final res = await coordinator.sendNextBatch(
            transferId: transferId,
            targetDeviceId: aliceDev2,
            batchIndex: 0,
          );
          expect((res as Success<bool>).value, isTrue);

          final appRows =
              await (db.select(db.pairwiseLocalApplications)..orderBy([
                    (row) => OrderingTerm.asc(row.committedAt),
                    (row) => OrderingTerm.asc(row.operationId),
                  ]))
                  .get();
          final snapOps = appRows
              .where((r) => r.operationId.startsWith('history-snapshot:'))
              .toList();
          final kind5Payloads = <List<ProfileKeyRecord>>[];
          for (final row in snapOps) {
            if (ProfileProtocolV1.matches(row.openedOpaquePayload)) {
              kind5Payloads.add(
                (await profileCrypto.decodeProfileKeyBatch(
                          row.openedOpaquePayload,
                        )
                        as Success<List<ProfileKeyRecord>>)
                    .value,
              );
            }
          }
          expect(kind5Payloads.map((b) => b.length), [256, 2]);
          expect(
            kind5Payloads.first.first.audience.map(protocolUuidString).toList(),
            [bob],
          );
          expect(kind5Payloads.first[1].audience, isEmpty);
          final historyRows = appRows
              .where((r) => r.operationId.startsWith('history-'))
              .toList();
          expect(
            historyRows.last.operationId,
            startsWith('history-unavailable:'),
          );

          // Bounded post-inbox peer refresh retry & cache retention:
          final v1BobKey = _fill(0x41, 32);
          final v2BobKey = _fill(0x42, 32);
          await contacts.writeProfile(
            bob,
            ProfileCiphertext(blob: _fill(1, 1024), version: 1),
            const AuthenticatedProfile(
              displayName: 'Bob V1 Cached',
              avatarSeed: 1,
              version: 1,
              authorDeviceId: bobDev,
            ),
          );
          profileRemote.putFakePeerBlob(
            userId: bob,
            version: 1,
            deviceId: bobDev,
            draft: const ProfileDraft(
              displayName: 'Bob V1 Cached',
              avatarSeed: 1,
            ),
            key: v1BobKey,
          );
          final v2Payload =
              (await profileCrypto.encodeProfileKeyBatch([
                        ProfileKeyRecord(
                          ownerId: protocolUuidBytes(bob),
                          version: 2,
                          key: v2BobKey,
                          scope: ProfileKeyScope.direct,
                        ),
                      ])
                      as Success<Uint8List>)
                  .value;
          syncRemote.pages.add(
            DrainPage(
              envelopes: [
                SyncEnvelope(
                  id: _testUuid(6001),
                  sequence: 1,
                  exactCiphertext: FakeRatchetCrypto.regularEnvelope(
                    sessionId: _fill(0xb9, 16),
                    messageNumber: 0,
                    recipientDeviceId: aliceDev1,
                    inner: v2Payload,
                  ),
                ),
              ],
              hasMore: false,
              prunedThrough: 0,
            ),
          );
          await engine.synchronize();
          expect(
            (await _readStoredProfile(db, bob))?.displayName,
            'Bob V1 Cached',
          );
          expect(
            await syncStore.readDuePendingProfileRefreshes(
              nowMs: clock.now().millisecondsSinceEpoch,
            ),
            hasLength(1),
          );

          profileRemote.putFakePeerBlob(
            userId: bob,
            version: 2,
            deviceId: bobDev,
            draft: const ProfileDraft(
              displayName: 'Bob V2 Fresh',
              avatarSeed: 7,
            ),
            key: v2BobKey,
          );
          clock.advance(const Duration(seconds: 5));
          await engine.synchronize();
          expect(
            (await _readStoredProfile(db, bob))?.displayName,
            'Bob V2 Fresh',
          );
          expect((await _readStoredProfile(db, bob))?.version, 2);
          expect(
            await syncStore.readDuePendingProfileRefreshes(
              nowMs: clock.now().millisecondsSinceEpoch,
            ),
            isEmpty,
          );
        },
      );
    },
  );
}

PeerPublicDevice _device(String deviceId, int keyByte) => PeerPublicDevice(
  deviceId: deviceId,
  identityPublic: _fill(keyByte, 64),
  registrationId: 7,
  bundleVersion: 1,
  crossSignature: _fill(0x55, 64),
);

/// Wire-faithful CPCTV001 kind-5 and 1024-byte profile blob fake for fast sync tests.
final class _WireProfileCrypto implements ProfileCryptoPort {
  static const _magic = [0x43, 0x50, 0x43, 0x54, 0x56, 0x30, 0x30, 0x31];
  int _counter = 1;

  @override
  Future<Result<SealedAccountProfile>> sealProfile({
    required Uint8List localDevicePackage,
    required Uint8List ownerId,
    required Uint8List deviceId,
    required int version,
    required Uint8List previousHash,
    required String displayName,
    required int avatarSeed,
  }) async {
    final c = _counter++;
    final key = Uint8List.fromList([
      for (var i = 0; i < 32; i++) (c * 31 + i + version) & 0xff,
    ]);
    final recordHash = Uint8List.fromList([
      for (var i = 0; i < 32; i++) (c * 17 + i ^ version) & 0xff,
    ]);
    final blob = encodeBlob(
      ownerId: protocolUuidString(ownerId),
      deviceId: protocolUuidString(deviceId),
      version: version,
      previousHash: previousHash,
      recordHash: recordHash,
      key: key,
      draft: ProfileDraft(displayName: displayName, avatarSeed: avatarSeed),
    );
    return Result.success(
      SealedAccountProfile(key: key, recordHash: recordHash, blob: blob),
    );
  }

  static Uint8List encodeBlob({
    required String ownerId,
    required String deviceId,
    required int version,
    required Uint8List previousHash,
    required Uint8List recordHash,
    required Uint8List key,
    required ProfileDraft draft,
  }) {
    final jsonBytes = utf8.encode(
      jsonEncode({
        'owner_id': ownerId,
        'device_id': deviceId,
        'version': version,
        'previous_hash': base64Encode(previousHash),
        'record_hash': base64Encode(recordHash),
        'key_tag': base64Encode(key),
        'display_name': draft.trimmedName,
        'avatar_seed': draft.avatarSeed,
      }),
    );
    final blob = Uint8List(1024);
    ByteData.sublistView(blob).setUint16(0, jsonBytes.length);
    blob.setRange(2, 2 + jsonBytes.length, jsonBytes);
    return blob;
  }

  @override
  Future<Result<VerifiedAccountProfile>> openProfile({
    required Uint8List ownerId,
    required int version,
    required Uint8List key,
    required Uint8List blob,
    required List<ProfileSigner> liveSigners,
    required int maxDevicesPerUser,
  }) async {
    try {
      if (blob.length != 1024 || key.length != 32) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      final length = ByteData.sublistView(blob).getUint16(0);
      final map =
          jsonDecode(utf8.decode(blob.sublist(2, 2 + length)))
              as Map<String, dynamic>;
      final blobOwner = map['owner_id'] as String;
      final blobDevice = map['device_id'] as String;
      final blobVersion = map['version'] as int;
      final expectedKey = base64Decode(map['key_tag'] as String);
      if (blobOwner != protocolUuidString(ownerId) ||
          blobVersion != version ||
          !_sameBytes(expectedKey, key) ||
          !liveSigners.any(
            (s) => protocolUuidString(s.deviceId) == blobDevice,
          )) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
      return Result.success(
        VerifiedAccountProfile(
          ownerId: protocolUuidBytes(blobOwner),
          deviceId: protocolUuidBytes(blobDevice),
          version: blobVersion,
          previousHash: Uint8List.fromList(
            base64Decode(map['previous_hash'] as String),
          ),
          recordHash: Uint8List.fromList(
            base64Decode(map['record_hash'] as String),
          ),
          displayName: map['display_name'] as String,
          avatarSeed: map['avatar_seed'] as int,
        ),
      );
    } on Object {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
  }

  @override
  Future<Result<Uint8List>> encodeProfilePublish(
    List<ProfileKeyRecord> records,
  ) async {
    if (records.isEmpty || records.length > ProfileProtocolV1.maxRecords) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final out = BytesBuilder(copy: false)
      ..add(_magic)
      ..addByte(ProfileProtocolV1.kindProfilePublish)
      ..addByte(1)
      ..add([(records.length >> 8) & 0xff, records.length & 0xff]);
    for (final r in records) {
      if (r.version <= 0 || r.key.length != 32 || r.ownerId.length != 16) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      if (r.scope != ProfileKeyScope.own &&
          (records.length != 1 || r.audience.isNotEmpty)) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      if (r.scope == ProfileKeyScope.groupOrRoom &&
          (r.groupOrRoomId == null || r.groupOrRoomId!.length != 32)) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      out.add(r.ownerId);
      out.add([
        (r.version >> 24) & 0xff,
        (r.version >> 16) & 0xff,
        (r.version >> 8) & 0xff,
        r.version & 0xff,
      ]);
      out.add(r.key);
      out.addByte(r.scope.code);
      if (r.scope == ProfileKeyScope.groupOrRoom) {
        out.add(r.groupOrRoomId!);
      }
      out.add([(r.audience.length >> 8) & 0xff, r.audience.length & 0xff]);
      for (final a in r.audience) {
        out.add(a);
      }
    }
    return Result.success(out.toBytes());
  }

  @override
  Future<Result<List<ProfileKeyRecord>>> decodeProfilePublish(
    Uint8List payload,
  ) async {
    if (!ProfileProtocolV1.matches(payload) ||
        payload.length < 12 ||
        payload[9] != 1) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final data = ByteData.sublistView(payload);
    final count = data.getUint16(10);
    if (count < 1 || count > ProfileProtocolV1.maxRecords) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    var offset = 12;
    final out = <ProfileKeyRecord>[];
    for (var i = 0; i < count; i += 1) {
      if (offset + 55 > payload.length) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      final owner = payload.sublist(offset, offset + 16);
      offset += 16;
      final version = data.getUint32(offset);
      offset += 4;
      final key = payload.sublist(offset, offset + 32);
      offset += 32;
      final scopeCode = payload[offset++];
      if (scopeCode > 2 || version <= 0) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      final scope = ProfileKeyScope.values[scopeCode];
      Uint8List? groupOrRoom;
      if (scope == ProfileKeyScope.groupOrRoom) {
        if (count != 1 || offset + 32 > payload.length) {
          return const Result.failure(
            ValidationFailure(ValidationFailureKind.invalidInput),
          );
        }
        groupOrRoom = payload.sublist(offset, offset + 32);
        offset += 32;
      }
      if (offset + 2 > payload.length) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      final audienceCount = data.getUint16(offset);
      offset += 2;
      if (scope != ProfileKeyScope.own && (audienceCount != 0 || count != 1)) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      if (offset + audienceCount * 16 > payload.length) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      final audience = [
        for (var a = 0; a < audienceCount; a += 1)
          payload.sublist(offset + a * 16, offset + (a + 1) * 16),
      ];
      offset += audienceCount * 16;
      out.add(
        ProfileKeyRecord(
          ownerId: owner,
          version: version,
          key: key,
          scope: scope,
          groupOrRoomId: groupOrRoom,
          audience: audience,
        ),
      );
    }
    if (offset != payload.length) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    return Result.success(out);
  }
}

final class _WireProfileProtection implements ProfileProtectionPort {
  _WireProfileProtection(this.crypto);
  final _WireProfileCrypto crypto;
  int _lastVersion = 0;
  Uint8List _lastHash = Uint8List(32);

  @override
  bool get isProductionReady => true;

  @override
  Future<Result<(ProfileCiphertext, ProfileKeyMaterial, Uint8List)>> seal({
    required ProfileDraft profile,
    required String authorUserId,
    required String authorDeviceId,
    required int revision,
    Uint8List? previousHash,
  }) async {
    final sealed = await crypto.sealProfile(
      localDevicePackage: Uint8List(9),
      ownerId: protocolUuidBytes(authorUserId),
      deviceId: protocolUuidBytes(authorDeviceId),
      version: revision,
      previousHash: previousHash ?? (revision == 1 ? Uint8List(32) : _lastHash),
      displayName: profile.trimmedName,
      avatarSeed: profile.avatarSeed,
    );
    return sealed.fold(
      onFailure: Result.failure,
      onSuccess: (s) {
        if (revision >= _lastVersion) {
          _lastVersion = revision;
          _lastHash = s.recordHash;
        }
        return Result.success((
          ProfileCiphertext(blob: s.blob, version: revision),
          ProfileKeyMaterial(s.key),
          s.recordHash,
        ));
      },
    );
  }

  @override
  Future<Result<OpenedProfile>> open({
    required ProfileCiphertext ciphertext,
    required String ownerUserId,
    required List<ProfileSigner> liveSigners,
    required ProfileKeyMaterial key,
  }) async {
    final opened = await crypto.openProfile(
      ownerId: protocolUuidBytes(ownerUserId),
      version: ciphertext.version,
      key: key.bytes,
      blob: ciphertext.blob,
      liveSigners: liveSigners,
      maxDevicesPerUser: 10,
    );
    return opened.fold(
      onFailure: Result.failure,
      onSuccess: (v) => Result.success(
        OpenedProfile(
          draft: ProfileDraft(
            displayName: v.displayName,
            avatarSeed: v.avatarSeed,
          ),
          authorUserId: protocolUuidString(v.ownerId),
          authorDeviceId: protocolUuidString(v.deviceId),
          revision: v.version,
          recordHash: Uint8List.fromList(v.recordHash),
        ),
      ),
    );
  }
}

final class _FakeProfileRemote implements ProfileRemotePort {
  ProfileCiphertext? ownHead;
  final Map<String, ProfileCiphertext> peerProfiles = {};
  int staleConflictsBeforeSuccess = 0;
  Future<void> Function(int conflictVersion)? onStaleConflict;
  Failure? transientFailure;

  void putFakePeerBlob({
    required String userId,
    required int version,
    required String deviceId,
    required ProfileDraft draft,
    required Uint8List key,
  }) {
    peerProfiles[userId] = ProfileCiphertext(
      version: version,
      blob: _WireProfileCrypto.encodeBlob(
        ownerId: userId,
        deviceId: deviceId,
        version: version,
        previousHash: Uint8List(32),
        recordHash: _fill(version & 0xff, 32),
        key: key,
        draft: draft,
      ),
    );
  }

  void putFakeOwnBlob({
    required int version,
    required String deviceId,
    required ProfileDraft draft,
    required Uint8List key,
  }) {
    ownHead = ProfileCiphertext(
      version: version,
      blob: _WireProfileCrypto.encodeBlob(
        ownerId: localUserId,
        deviceId: deviceId,
        version: version,
        previousHash: Uint8List(32),
        recordHash: _fill(version & 0xff, 32),
        key: key,
        draft: draft,
      ),
    );
  }

  @override
  Future<Result<ProfileCiphertext?>> fetchOwnProfile() async {
    if (transientFailure case final f?) return Result.failure(f);
    return Result.success(ownHead);
  }

  @override
  Future<Result<ProfileCiphertext?>> fetchProfile({
    required String userId,
  }) async {
    if (transientFailure case final f?) return Result.failure(f);
    return Result.success(peerProfiles[userId]);
  }

  @override
  Future<Result<void>> publishOwnProfile(ProfileCiphertext profile) async {
    if (transientFailure case final f?) return Result.failure(f);
    if (staleConflictsBeforeSuccess > 0) {
      staleConflictsBeforeSuccess -= 1;
      await onStaleConflict?.call(profile.version);
      return const Result.failure(
        BackendFailure(BackendFailureCode.staleVersion),
      );
    }
    ownHead = profile;
    return const Result.success(null);
  }
}

final class _ConfigurableAuth implements PeerAuthenticationService {
  _ConfigurableAuth({
    required this.ownUserId,
    required this.contacts,
    required this.devicesByUser,
  });

  final String ownUserId;
  final DriftContactRepository contacts;
  final Map<String, List<PeerPublicDevice>> devicesByUser;
  final Set<String> verifiedUsers = {};

  Future<void> verifyUser(String userId, Uint8List masterKey) async {
    verifiedUsers.add(userId);
    await contacts.writeTrust(
      ContactTrustRecord(
        userId: userId,
        state: ContactTrustState.verified,
        identity: PeerIdentityPublic(
          masterPublic: masterKey,
          selfSigningPublic: _fill(0x22, 32),
          userSigningPublic: _fill(0x33, 32),
          masterSignature: _fill(0x44, 64),
          version: 1,
        ),
        confirmedMasterPublic: masterKey,
        attestation: UserSigningAttestation(_fill(0x77, 64)),
        etag: 'etag-$userId',
        logHeadSequence: 1,
        logHeadHash: _fill(0x66, 32),
      ),
    );
  }

  @override
  Future<Result<AuthenticatedPeer>> refreshPeer({
    required String userId,
    required bool requirePrekeys,
  }) async {
    final devices = devicesByUser[userId] ?? const [];
    final isVerified = userId == ownUserId || verifiedUsers.contains(userId);
    return Result.success(
      AuthenticatedPeer(
        trust: ContactTrustRecord(
          userId: userId,
          state: isVerified
              ? ContactTrustState.verified
              : ContactTrustState.unverified,
          identity: PeerIdentityPublic(
            masterPublic: _fill(0x11, 32),
            selfSigningPublic: _fill(0x22, 32),
            userSigningPublic: _fill(0x33, 32),
            masterSignature: _fill(0x44, 64),
            version: 1,
          ),
        ),
        devices: devices,
        claimedBundles: const [],
      ),
    );
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _FakeConfirmRemote implements PeerIdentityRemotePort {
  _FakeConfirmRemote(this.peerId, this.masterPub, this.signingPub);
  final String peerId;
  final Uint8List masterPub;
  final Uint8List signingPub;

  @override
  Future<Result<PeerIdentityRefresh>> fetchIdentity({
    required String userId,
    String? etag,
  }) async => Result.success(
    PeerIdentityUpdated(
      identity: PeerIdentityPublic(
        masterPublic: masterPub,
        selfSigningPublic: _fill(0x22, 32),
        userSigningPublic: signingPub,
        masterSignature: _fill(0x44, 64),
        version: 1,
      ),
      etag: 'id-1',
    ),
  );

  @override
  Future<Result<PeerDeviceRefresh>> fetchDevices({
    required String userId,
    String? etag,
  }) async => Result.success(
    PeerDevicesUpdated(
      devices: [_device(_testUuid(44), 0x44)],
      etag: 'dev-1',
      logHeadSequence: 0,
    ),
  );

  @override
  Future<Result<PeerDeviceLogPage>> fetchDeviceLog({
    required String userId,
    int? after,
  }) async => Result.success(
    PeerDeviceLogPage(
      records: [
        PeerDeviceLogRecord(sequence: 0, blob: Uint8List.fromList([0, 1])),
      ],
      hasMore: false,
      headSequence: 0,
    ),
  );

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _TestIdentityCrypto implements IdentityCryptoPort {
  bool unavailable = false;
  @override
  Future<Result<void>> verifyIdentity({
    required Uint8List userId,
    required PeerIdentityPublic identity,
  }) async => const Result.success(null);

  @override
  Future<Result<PeerDeviceLogInspection>> inspectPeerDeviceLog({
    required Uint8List userId,
    required Uint8List selfSigningPublic,
    required List<PeerPublicDevice> liveDevices,
    required bool requireCurrentLiveSet,
    required Uint8List record,
  }) async => Result.success(
    PeerDeviceLogInspection(
      sequence: record[0],
      previousHash: Uint8List(32),
      recordHash: _fill(0x23, 32),
      liveDeviceSetHash: _fill(0x24, 32),
      identityVersion: record[1],
    ),
  );

  @override
  Future<Result<UserSigningAttestation>> attestPeerMaster({
    required IdentityKeyPackage localIdentity,
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
  }) async => Result.success(UserSigningAttestation(_fill(0x77, 64)));

  @override
  Future<Result<void>> verifyUserAttestation({
    required Uint8List signerUserId,
    required Uint8List signerUserSigningPublic,
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
    required UserSigningAttestation attestation,
  }) async => unavailable
      ? const Result.failure(
          CryptoCoreFailure(CryptoCoreFailureCode.resourceExhausted),
        )
      : const Result.success(null);

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _ConfigurableSenders implements PairwiseLiveDeviceResolverPort {
  _ConfigurableSenders(this.auth);
  final _ConfigurableAuth auth;
  final Set<String> verifiedUsers = {};

  List<VerifiedPairwiseLiveDevice> _toVerified(String userId) => [
    for (final d in auth.devicesByUser[userId] ?? const <PeerPublicDevice>[])
      VerifiedPairwiseLiveDevice(
        userId: userId,
        device: d,
        selfSigningPublic: _fill(0x22, 32),
      ),
  ];

  @override
  Future<Result<InboundSenderResolution>> resolveInboundSender(
    String userId,
  ) async {
    if (userId == auth.ownUserId ||
        verifiedUsers.contains(userId) ||
        auth.verifiedUsers.contains(userId)) {
      return Result.success(VerifiedInboundSender(_toVerified(userId)));
    }
    return Result.success(
      UnverifiedInboundSender(
        userId: userId,
        devices: auth.devicesByUser[userId] ?? const [],
      ),
    );
  }

  @override
  Future<Result<List<VerifiedPairwiseLiveDevice>>> resolveVerifiedLiveDevices(
    String userId,
  ) async => Result.success(_toVerified(userId));

  @override
  Future<Result<Map<String, List<VerifiedPairwiseLiveDevice>>>>
  resolveVerifiedLiveDevicesForUsers(List<String> userIds) async =>
      Result.success({for (final id in userIds) id: _toVerified(id)});
}

final class _FanoutResolver implements PairwiseLiveDeviceResolverPort {
  _FanoutResolver(this.auth);
  final _ConfigurableAuth auth;

  List<VerifiedPairwiseLiveDevice> _devicesFor(String userId) => [
    for (final d in auth.devicesByUser[userId] ?? const <PeerPublicDevice>[])
      VerifiedPairwiseLiveDevice(
        userId: userId,
        device: d,
        selfSigningPublic: _fill(0x22, 32),
      ),
  ];

  @override
  Future<Result<List<VerifiedPairwiseLiveDevice>>> resolveVerifiedLiveDevices(
    String userId,
  ) async => Result.success(_devicesFor(userId));

  @override
  Future<Result<Map<String, List<VerifiedPairwiseLiveDevice>>>>
  resolveVerifiedLiveDevicesForUsers(List<String> userIds) async =>
      Result.success({for (final id in userIds) id: _devicesFor(id)});

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _TestSelectiveClaims implements PairwiseSelectiveClaimPort {
  _TestSelectiveClaims(this.resolver);
  final _FanoutResolver resolver;

  @override
  Future<Result<VerifiedPairwiseClaims>> claimVerifiedDevices({
    required String userId,
    required List<String> deviceIds,
  }) async {
    final live =
        (await resolver.resolveVerifiedLiveDevices(userId)
                as Success<List<VerifiedPairwiseLiveDevice>>)
            .value;
    return Result.success(
      VerifiedPairwiseClaims(
        liveDevices: live,
        claims: {
          for (final d in live)
            if (deviceIds.contains(d.device.deviceId))
              d.device.deviceId: VerifiedPairwiseClaim(
                device: d,
                bundle: ClaimedPrekeyBundle(
                  deviceId: d.device.deviceId,
                  registrationId: 7,
                  identityPublic: d.device.identityPublic,
                  signedPrekeyId: 1,
                  signedPrekeyPublic: _fill(7, 32),
                  signedPrekeySignature: _fill(8, 64),
                  crossSignature: _fill(0x55, 64),
                  bundleVersion: 1,
                  pqSignedPrekeyId: 2,
                  pqSignedPrekeyPublic: _fill(9, 1184),
                  pqSignedPrekeySignature: _fill(10, 64),
                ),
              ),
        },
      ),
    );
  }
}

final class _FakeSyncRemote implements SyncRemotePort {
  final List<DrainPage> pages = [];
  final List<OutboxBatch> sentBatches = [];

  @override
  Future<Result<DrainPage>> drain({required int limit}) async => Result.success(
    pages.isEmpty
        ? DrainPage(envelopes: const [], hasMore: false, prunedThrough: 0)
        : pages.removeAt(0),
  );

  @override
  Future<Result<int>> acknowledge(List<String> envelopeIds) async =>
      Result.success(envelopeIds.length);

  @override
  Future<Result<OutboxAcceptance>> send(OutboxBatch batch) async {
    sentBatches.add(batch);
    return Result.success(
      OutboxAcceptance(
        accepted: batch.targets.length,
        staleDeviceIds: const {},
        fullDeviceIds: const {},
      ),
    );
  }
}

final class _MutableClock implements TimeSource {
  _MutableClock(this._now);
  DateTime _now;
  void advance(Duration d) => _now = _now.add(d);
  @override
  DateTime now() => _now;
}

final class _ZeroJitter implements JitterSource {
  const _ZeroJitter();
  @override
  int nextInt(int max) => 0;
}

final class _NoopStaleRefresh implements StaleDeviceRefreshPort {
  const _NoopStaleRefresh();
  @override
  Future<Result<void>> refreshUserDevices(String userId) async =>
      const Result.success(null);
}

final class _NoopResolver implements ApplicationConversationResolverPort {
  const _NoopResolver();
  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _FakeDeviceControls implements DeviceControlCryptoPort {
  final encoded = <DeviceControlEvent>[];

  @override
  Future<Result<Uint8List>> encodeDeviceControl(DeviceControlEvent e) async {
    encoded.add(e);
    return Result.success(
      Uint8List.fromList([...'CPDCV001'.codeUnits, encoded.length]),
    );
  }

  @override
  Future<Result<DeviceControlEvent>> decodeDeviceControl(
    Uint8List bytes,
  ) async => Result.success(encoded[bytes.last - 1]);

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _TestAppProtocol implements ApplicationProtocolPort {
  int _next = 1;
  @override
  Future<Result<Uint8List>> generateEventId() async {
    final id = Uint8List(16);
    ByteData.sublistView(id).setUint32(12, _next++);
    return Result.success(id);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _NormalDeviceLocal implements LinkedDeviceLocalPort {
  const _NormalDeviceLocal();
  @override
  Future<Result<GlobalSecurityState>> readGlobalSecurityState() async =>
      const Result.success(GlobalSecurityState.normal);

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _FakeGroupCrypto implements GroupControlCryptoPort {
  @override
  Future<Result<SignedGroupControlEvent>> seal(GroupControlEvent e) async =>
      Result.success(
        SignedGroupControlEvent(
          event: e,
          controlStateHash: protocolBytesToHex(_fill(1, 32)),
          canonicalBytes: Uint8List.fromList([1, 2, 3]),
          signature: _fill(1, 64),
        ),
      );

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _SequentialGroupIds implements GroupIdentityPort {
  int _n = 1;
  @override
  Future<Result<Uint8List>> randomIdentifier() async =>
      Result.success(_fill(_n++, 16));
}

final class _FakeRoomCrypto implements RoomControlCryptoPort {
  @override
  Future<Result<SignedRoomControlEvent>> seal(RoomControlEvent e) async =>
      Result.success(
        SignedRoomControlEvent(
          event: e,
          controlStateHash: protocolBytesToHex(_fill(2, 32)),
          canonicalBytes: Uint8List.fromList([4, 5, 6]),
          signature: _fill(2, 64),
        ),
      );

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _SequentialRoomIds implements RoomIdentityPort {
  int _n = 10;
  @override
  Future<Result<Uint8List>> randomIdentifier() async =>
      Result.success(_fill(_n++, 16));
}

final class _UnusedGroups
    implements
        GroupRepositoryPort,
        GroupControlCryptoPort,
        GroupLiveDeviceResolverPort {
  const _UnusedGroups();
  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _UnusedRooms
    implements
        RoomRepositoryPort,
        RoomControlCryptoPort,
        RoomLiveDeviceResolverPort {
  const _UnusedRooms();
  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
