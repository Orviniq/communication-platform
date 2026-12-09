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
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/groups/application/group_inbound_coordinator.dart';
import 'package:communication_platform/features/groups/application/ports/group_ports.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_access_adapters.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide BlockedPeers, CarriedOverConfirmations, ContactEntries;
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_conversation_resolver.dart';
import 'package:communication_platform/features/messaging/infrastructure/pairwise_send_preparation_adapter.dart';
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_orchestration_ports.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart'
    show PairwiseRepairState;
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/pairwise/infrastructure/native_pairwise_outbound_preparation.dart';
import 'package:communication_platform/features/synchronization/application/durable_sync_engine.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/history_transfer_model.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_envelope_adapters.dart';
import 'package:communication_platform/features/synchronization/infrastructure/pairwise_opaque_envelope_inspector.dart';
import 'package:communication_platform/features/synchronization/infrastructure/pending_own_device_application_reprocessor.dart';
import 'package:communication_platform/features/voice/application/ports/room_ports.dart';
import 'package:communication_platform/features/voice/application/room_inbound_coordinator.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';

import '../../support/application_event_harness.dart';
import '../../support/contact_control_harness.dart';
import '../../support/volatile_pairwise_harness.dart';

const _userA = '00000000-0000-0000-0000-000000000001';
const _devA1 = '00000000-0000-0000-0000-000000000011';
const _devA2 = '00000000-0000-0000-0000-000000000012';
const _userB = '00000000-0000-0000-0000-000000000002';
const _devB1 = '00000000-0000-0000-0000-000000000021';

void main() {
  test(
    'A1->B1+A2 three-device direct resolution works when A and B are mutual without saved contact entries',
    () async {
      final clock = _MutableClock(
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
      );
      final protocol = _SyntheticApplicationProtocol();
      final relay = _FakeRelay();

      final devA1 = await VolatileDevice.open(userId: _userA, deviceId: _devA1);
      final devB1 = await VolatileDevice.open(userId: _userB, deviceId: _devB1);
      final devA2 = await VolatileDevice.open(userId: _userA, deviceId: _devA2);
      addTearDown(() async {
        await devA1.close();
        await devB1.close();
        await devA2.close();
      });

      await _seedMutualIdentityAndTrust(
        devA1.database,
        ownUserId: _userA,
        ownDeviceId: _devA1,
        peerUserId: _userB,
      );
      await _seedMutualIdentityAndTrust(
        devB1.database,
        ownUserId: _userB,
        ownDeviceId: _devB1,
        peerUserId: _userA,
      );
      await _seedMutualIdentityAndTrust(
        devA2.database,
        ownUserId: _userA,
        ownDeviceId: _devA2,
        peerUserId: _userB,
      );

      final sessionA1B1 = _bytes(0x31, 16);
      final sessionA1A2 = _bytes(0x32, 16);
      await _seedEstablishedPairwiseSession(
        sender: devA1.store,
        senderUserId: _userA,
        senderDeviceId: _devA1,
        recipient: devB1.store,
        recipientUserId: _userB,
        recipientDeviceId: _devB1,
        sessionId: sessionA1B1,
      );
      await _seedEstablishedPairwiseSession(
        sender: devA1.store,
        senderUserId: _userA,
        senderDeviceId: _devA1,
        recipient: devA2.store,
        recipientUserId: _userA,
        recipientDeviceId: _devA2,
        sessionId: sessionA1A2,
      );

      final directConvId =
          (await protocol.deriveDirectConversationId(
                    firstUserId: protocolUuidBytes(_userA),
                    secondUserId: protocolUuidBytes(_userB),
                  )
                  as Success<Uint8List>)
              .value;
      final commit = applicationCommit(
        eventId: sequentialId(1),
        kind: ApplicationEventKind.messageCreate,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 1,
        body: MessageCreateBody(
          messageId: sequentialId(101),
          text: 'hello unsaved mutual',
        ),
        conversationKind: ConversationKind.direct,
        peer: _userB,
        localOrigin: true,
        conversationId: directConvId,
        currentUser: _userA,
        currentDevice: _devA1,
      );
      final canonical = protocol.register(commit.event);
      final storeA1WithCrypto = DriftPairwiseTransportStore(
        devA1.database,
        identityCrypto: const _FakeIdentityCrypto(),
        applicationProtocol: protocol,
        clock: clock,
      );
      final contactsA1 = DriftContactRepository(
        devA1.database,
        crypto: const _FakeIdentityCrypto(),
      );
      final liveDevicesA1 = _StaticLiveDevices({
        _userA: [_live(_userA, _devA1), _live(_userA, _devA2)],
        _userB: [_live(_userB, _devB1)],
      });
      final echoed = await storeA1WithCrypto.commitLocalEcho(
        operationId: 'op-1',
        eventId: protocolBytesToHex(commit.event.eventId),
        currentUserId: _userA,
        currentDeviceId: _devA1,
        peerUserId: _userB,
        openedLocalPayload: canonical,
        applicationEvent: commit,
      );
      expect(echoed, isA<Success<void>>());

      final sendPrep = PairwiseSendPreparationAdapter(
        PairwiseFanoutCoordinator(
          store: storeA1WithCrypto,
          liveDevices: liveDevicesA1,
          claims: _StaticClaims(),
          crypto: NativePairwiseOutboundPreparation(FakeRatchetCrypto()),
          clock: clock,
        ),
        isBlocked: (userId) async =>
            (await contactsA1.readBlockedPeer(userId))?.blocked ?? false,
        isDirectMutual: (userId) async =>
            (await contactsA1.readDirectConversationTrustState(userId)) ==
            DirectConversationTrustState.mutual,
        audience: _DirectOnlyAudience(),
      );
      final syncA1 = _Node(
        device: devA1,
        userId: _userA,
        deviceId: _devA1,
        protocol: protocol,
        relay: relay,
        clock: clock,
        liveDevices: liveDevicesA1,
        sendPreparation: sendPrep,
      );
      await syncA1.engine.synchronize();

      expect(relay.inbox[_devB1], hasLength(1));
      expect(relay.inbox[_devA2], hasLength(1));

      final liveDevicesB1 = _StaticLiveDevices({
        _userA: [_live(_userA, _devA1), _live(_userA, _devA2)],
        _userB: [_live(_userB, _devB1)],
      });
      final syncB1 = _Node(
        device: devB1,
        userId: _userB,
        deviceId: _devB1,
        protocol: protocol,
        relay: relay,
        clock: clock,
        liveDevices: liveDevicesB1,
      );
      final syncA2 = _Node(
        device: devA2,
        userId: _userA,
        deviceId: _devA2,
        protocol: protocol,
        relay: relay,
        clock: clock,
        liveDevices: liveDevicesA1,
      );

      final reportB1 =
          (await syncB1.engine.synchronize() as Success<SyncRunReport>).value;
      final reportA2 =
          (await syncA2.engine.synchronize() as Success<SyncRunReport>).value;
      expect(reportB1.inspectedEnvelopes, 1);
      expect(reportB1.quarantinedEnvelopes, 0);
      expect(reportA2.inspectedEnvelopes, 1);
      expect(reportA2.quarantinedEnvelopes, 0);

      final convB1 = await devB1.database
          .select(devB1.database.conversations)
          .getSingle();
      expect(convB1.kind, ConversationKind.direct.index);
      expect(convB1.peerUserId, _userA);
      final msgB1 = await devB1.database
          .select(devB1.database.messages)
          .getSingle();
      expect(msgB1.projectionCiphertext, isNotEmpty);
      expect(
        await devB1.database.select(devB1.database.contactEntries).get(),
        isEmpty,
      );

      final convA2 = await devA2.database
          .select(devA2.database.conversations)
          .getSingle();
      expect(convA2.kind, ConversationKind.direct.index);
      expect(convA2.peerUserId, _userB);
      expect(convA2.unreadCount, 0);
      final msgsA2 = await devA2.database.select(devA2.database.messages).get();
      expect(msgsA2, hasLength(1));
      expect(
        await devA2.database.select(devA2.database.contactEntries).get(),
        isEmpty,
      );
      expect(
        await devA2.database.select(devA2.database.groupStateRequests).get(),
        isEmpty,
      );
    },
  );

  test(
    'preserves unresolved initial+regular own-device copies across restart & duplicate delivery until trust arrives, then projects idempotently',
    () async {
      final clock = _MutableClock(
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
      );
      final protocol = _SyntheticApplicationProtocol();
      final relay = _FakeRelay();

      final devA2 = await VolatileDevice.open(userId: _userA, deviceId: _devA2);
      addTearDown(devA2.close);

      await _seedOwnAccount(devA2.database, userId: _userA, deviceId: _devA2);

      final directConvId =
          (await protocol.deriveDirectConversationId(
                    firstUserId: protocolUuidBytes(_userA),
                    secondUserId: protocolUuidBytes(_userB),
                  )
                  as Success<Uint8List>)
              .value;
      final sessionA1A2 = _bytes(0x41, 16);

      final ev1 = applicationCommit(
        eventId: sequentialId(11),
        kind: ApplicationEventKind.messageCreate,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 1,
        createdMs: 1700000001000,
        body: MessageCreateBody(
          messageId: sequentialId(211),
          text: 'first before trust',
        ),
        conversationId: directConvId,
        currentUser: _userA,
        currentDevice: _devA2,
      );
      final ev2 = applicationCommit(
        eventId: sequentialId(12),
        kind: ApplicationEventKind.messageCreate,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 2,
        createdMs: 1700000002000,
        body: MessageCreateBody(
          messageId: sequentialId(212),
          text: 'second on S1',
        ),
        conversationId: directConvId,
        currentUser: _userA,
        currentDevice: _devA2,
      );
      final inner1 = protocol.register(ev1.event);
      final inner2 = protocol.register(ev2.event);

      final env1 = SyncEnvelope(
        id: '00000000-0000-0000-0000-000000000101',
        sequence: 1,
        exactCiphertext: FakeRatchetCrypto.initialEnvelope(
          sessionId: sessionA1A2,
          senderUserId: _userA,
          senderDeviceId: _devA1,
          senderIdentityPublic: _bytes(0x55, 64),
          recipientDeviceId: _devA2,
          inner: inner1,
        ),
      );
      final env2 = SyncEnvelope(
        id: '00000000-0000-0000-0000-000000000102',
        sequence: 2,
        exactCiphertext: FakeRatchetCrypto.regularEnvelope(
          sessionId: sessionA1A2,
          messageNumber: 1,
          recipientDeviceId: _devA2,
          inner: inner2,
        ),
      );
      relay.inbox[_devA2]!.addAll([env1, env2]);

      final liveA2 = _StaticLiveDevices({
        _userA: [_live(_userA, _devA1), _live(_userA, _devA2)],
      });
      var nodeA2 = _Node(
        device: devA2,
        userId: _userA,
        deviceId: _devA2,
        protocol: protocol,
        relay: relay,
        clock: clock,
        liveDevices: liveA2,
      );

      final report1 =
          (await nodeA2.engine.synchronize() as Success<SyncRunReport>).value;
      expect(report1.inspectedEnvelopes, 2);
      expect(report1.quarantinedEnvelopes, 0);
      expect(relay.acked, containsAll([env1.id, env2.id]));
      expect(
        await devA2.database.select(devA2.database.conversations).get(),
        isEmpty,
      );
      expect(
        await devA2.database.select(devA2.database.messages).get(),
        isEmpty,
      );
      final pendingRows = await devA2.database
          .select(devA2.database.pairwiseOpenedPayloads)
          .get();
      expect(pendingRows, hasLength(2));
      expect(pendingRows.every((r) => !r.applicationApplied), isTrue);
      expect(
        await devA2.database.select(devA2.database.pairwiseSessions).get(),
        hasLength(1),
      );

      // Duplicate delivery + simulated restart before trust arrives.
      relay.inbox[_devA2]!.add(env1);
      nodeA2 = _Node(
        device: devA2,
        userId: _userA,
        deviceId: _devA2,
        protocol: protocol,
        relay: relay,
        clock: clock,
        liveDevices: liveA2,
      );
      await nodeA2.engine.synchronize();
      expect(
        await devA2.database.select(devA2.database.conversations).get(),
        isEmpty,
      );
      expect(
        await devA2.database.select(devA2.database.messages).get(),
        isEmpty,
      );
      expect(
        await devA2.database
            .select(devA2.database.pairwiseOpenedPayloads)
            .get(),
        hasLength(2),
      );

      // Trust arrives later for unsaved mutual peer B.
      await _seedMutualIdentityAndTrust(
        devA2.database,
        ownUserId: _userA,
        ownDeviceId: _devA2,
        peerUserId: _userB,
      );

      await nodeA2.engine.synchronize();
      final conv = await devA2.database
          .select(devA2.database.conversations)
          .getSingle();
      expect(conv.kind, ConversationKind.direct.index);
      expect(conv.peerUserId, _userB);
      final messages = await devA2.database
          .select(devA2.database.messages)
          .get();
      expect(messages, hasLength(2));
      expect(
        await devA2.database.select(devA2.database.contactEntries).get(),
        isEmpty,
      );
      expect(
        await devA2.database.select(devA2.database.groupStateRequests).get(),
        isEmpty,
      );
      final appliedRows = await devA2.database
          .select(devA2.database.pairwiseOpenedPayloads)
          .get();
      expect(appliedRows.every((r) => r.applicationApplied), isTrue);

      await nodeA2.engine.synchronize();
      expect(
        await devA2.database.select(devA2.database.messages).get(),
        hasLength(2),
      );
    },
  );

  test(
    'handles blocked/changed identity under existing policy, group resolution after state arrival, and terminal/expired input without unbounded retry',
    () async {
      final clock = _MutableClock(
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
      );
      final protocol = _SyntheticApplicationProtocol();
      final relay = _FakeRelay();

      final devA2 = await VolatileDevice.open(userId: _userA, deviceId: _devA2);
      addTearDown(devA2.close);
      await _seedOwnAccount(devA2.database, userId: _userA, deviceId: _devA2);

      final peerMaster = _bytes(0xb1, 32);
      final peerSigning = _bytes(0xb2, 32);
      final contacts = DriftContactRepository(
        devA2.database,
        crypto: const _FakeIdentityCrypto(),
      );
      await contacts.writeTrust(
        ContactTrustRecord(
          userId: _userB,
          state: ContactTrustState.masterKeyChanged,
          identity: PeerIdentityPublic(
            masterPublic: peerMaster,
            selfSigningPublic: _bytes(0x20, 32),
            userSigningPublic: peerSigning,
            masterSignature: _bytes(0x21, 64),
            version: 1,
          ),
          confirmedMasterPublic: peerMaster,
          attestation: UserSigningAttestation(
            _sig(
              protocolUuidBytes(_userA),
              _bytes(0xa2, 32),
              protocolUuidBytes(_userB),
              peerMaster,
            ),
          ),
          etag: '"etag-b"',
          logHeadSequence: 1,
          logHeadHash: _bytes(0x23, 32),
        ),
      );
      await contacts.applyBlockedPeerRecordsInsideTransaction([
        BlockedPeerRecord(
          targetUserId: protocolUuidBytes(_userB),
          authorDeviceId: protocolUuidBytes(_devA1),
          revision: 1,
          blocked: true,
        ),
      ], ownUserId: _userA);

      final directConvId =
          (await protocol.deriveDirectConversationId(
                    firstUserId: protocolUuidBytes(_userA),
                    secondUserId: protocolUuidBytes(_userB),
                  )
                  as Success<Uint8List>)
              .value;
      final sessionA1A2 = _bytes(0x51, 16);
      await _seedIncomingSession(
        store: devA2.store,
        remoteUserId: _userA,
        remoteDeviceId: _devA1,
        localDeviceId: _devA2,
        sessionId: sessionA1A2,
      );

      final blockedOwnEv = applicationCommit(
        eventId: sequentialId(31),
        kind: ApplicationEventKind.messageCreate,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 1,
        createdMs: 1700000001000,
        body: MessageCreateBody(
          messageId: sequentialId(331),
          text: 'own copy while peer blocked+changed',
        ),
        conversationId: directConvId,
        currentUser: _userA,
        currentDevice: _devA2,
      );
      final ghostConvId = _bytes(0xee, 32);
      final ghostEv = applicationCommit(
        eventId: sequentialId(32),
        kind: ApplicationEventKind.messageCreate,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 2,
        createdMs: 1700000002000,
        body: MessageCreateBody(messageId: sequentialId(332), text: 'ghost'),
        conversationId: ghostConvId,
        currentUser: _userA,
        currentDevice: _devA2,
      );
      final realGroupId = _bytes(0xcc, 32);
      final realGroupHex = protocolBytesToHex(realGroupId);
      final groupEv = applicationCommit(
        eventId: sequentialId(33),
        kind: ApplicationEventKind.messageCreate,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 3,
        createdMs: 1700000003000,
        body: MessageCreateBody(
          messageId: sequentialId(333),
          text: 'group before state',
        ),
        conversationId: realGroupId,
        currentUser: _userA,
        currentDevice: _devA2,
      );
      final typingEv = applicationCommit(
        eventId: sequentialId(34),
        kind: ApplicationEventKind.typingSet,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 4,
        body: const TypingSetBody(isTyping: true, expiresMs: 5000),
        conversationId: directConvId,
        currentUser: _userA,
        currentDevice: _devA2,
      );

      relay.inbox[_devA2]!.addAll([
        SyncEnvelope(
          id: '00000000-0000-0000-0000-000000000301',
          sequence: 1,
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: sessionA1A2,
            messageNumber: 0,
            recipientDeviceId: _devA2,
            inner: protocol.register(blockedOwnEv.event),
          ),
        ),
        SyncEnvelope(
          id: '00000000-0000-0000-0000-000000000302',
          sequence: 2,
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: sessionA1A2,
            messageNumber: 1,
            recipientDeviceId: _devA2,
            inner: protocol.register(ghostEv.event),
          ),
        ),
        SyncEnvelope(
          id: '00000000-0000-0000-0000-000000000303',
          sequence: 3,
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: sessionA1A2,
            messageNumber: 2,
            recipientDeviceId: _devA2,
            inner: protocol.register(groupEv.event),
          ),
        ),
        SyncEnvelope(
          id: '00000000-0000-0000-0000-000000000304',
          sequence: 4,
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: sessionA1A2,
            messageNumber: 3,
            recipientDeviceId: _devA2,
            inner: protocol.register(typingEv.event),
          ),
        ),
      ]);

      final liveA2 = _StaticLiveDevices({
        _userA: [_live(_userA, _devA1), _live(_userA, _devA2)],
      });
      final nodeA2 = _Node(
        device: devA2,
        userId: _userA,
        deviceId: _devA2,
        protocol: protocol,
        relay: relay,
        clock: clock,
        liveDevices: liveA2,
      );
      final report =
          (await nodeA2.engine.synchronize() as Success<SyncRunReport>).value;
      expect(report.quarantinedEnvelopes, 1);

      final convs1 = await devA2.database
          .select(devA2.database.conversations)
          .get();
      expect(convs1.map((c) => c.peerUserId), [_userB]);

      await devA2.database
          .into(devA2.database.groupStates)
          .insert(
            GroupStatesCompanion.insert(
              groupId: realGroupHex,
              stateVersion: 1,
              controlProjectionCiphertext: utf8.encode(
                jsonEncode({
                  'group_id': realGroupHex,
                  'metadata': {'name': 'Ops', 'description': ''},
                  'invite': 0,
                  'history': 1,
                  'revision': 1,
                  'hash': '00' * 32,
                  'lifecycle': 0,
                  'members': [
                    {'user_id': _userA, 'role': 0, 'membership': 0},
                  ],
                }),
              ),
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );
      await nodeA2.engine.synchronize();
      final groupConv = await (devA2.database.select(
        devA2.database.conversations,
      )..where((r) => r.conversationId.equals(realGroupHex))).getSingle();
      expect(groupConv.kind, ConversationKind.group.index);
      expect(groupConv.peerUserId, isNull);

      clock.advance(const Duration(days: 8));
      await nodeA2.engine.synchronize();
      final remainingPending = await (devA2.database.select(
        devA2.database.pairwiseOpenedPayloads,
      )..where((r) => r.applicationApplied.equals(false))).get();
      expect(remainingPending, isEmpty);
      final ghostConv =
          await (devA2.database.select(devA2.database.conversations)..where(
                (r) => r.conversationId.equals(protocolBytesToHex(ghostConvId)),
              ))
              .getSingleOrNull();
      expect(ghostConv, isNull);
    },
  );

  test(
    'history transfer batch preserves unresolved own-device events until snapshot trust arrives',
    () async {
      final clock = _MutableClock(
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
      );
      final protocol = _SyntheticApplicationProtocol();
      final relay = _FakeRelay();

      final devA2 = await VolatileDevice.open(userId: _userA, deviceId: _devA2);
      addTearDown(devA2.close);
      await _seedOwnAccount(devA2.database, userId: _userA, deviceId: _devA2);

      final directConvId =
          (await protocol.deriveDirectConversationId(
                    firstUserId: protocolUuidBytes(_userA),
                    secondUserId: protocolUuidBytes(_userB),
                  )
                  as Success<Uint8List>)
              .value;
      final sessionA1A2 = _bytes(0x61, 16);
      await _seedIncomingSession(
        store: devA2.store,
        remoteUserId: _userA,
        remoteDeviceId: _devA1,
        localDeviceId: _devA2,
        sessionId: sessionA1A2,
      );

      final transferId = '000000000000000000000000000000ab';
      await devA2.database
          .into(devA2.database.historyTransfers)
          .insert(
            HistoryTransfersCompanion.insert(
              transferId: transferId,
              manifestCiphertext: Uint8List(0),
              sourceDeviceId: const Value(_devA1),
              targetDeviceId: const Value(_devA2),
              direction: const Value(0),
              state: Value(HistoryTransferState.transferring.index),
              sourceCompleteness: 0,
            ),
          );

      final histEv = applicationCommit(
        eventId: sequentialId(41),
        kind: ApplicationEventKind.messageCreate,
        senderUser: _userA,
        senderDevice: _devA1,
        counter: 1,
        createdMs: 1700000001000,
        body: MessageCreateBody(
          messageId: sequentialId(441),
          text: 'transferred before trust snapshot',
        ),
        conversationId: directConvId,
        currentUser: _userA,
        currentDevice: _devA2,
      );
      final canonical = protocol.register(histEv.event);
      final batchControl = HistoryTransferBatchEvent(
        eventId: sequentialId(42),
        senderUserId: protocolUuidBytes(_userA),
        senderDeviceId: protocolUuidBytes(_devA1),
        targetDeviceId: protocolUuidBytes(_devA2),
        transferId: Uint8List.fromList([...List<int>.filled(15, 0), 0xab]),
        batchIndex: 0,
        finalBatch: true,
        sourceCompleteness: HistorySourceCompleteness.full,
        canonicalEvents: [canonical],
      );
      final controlCrypto = _StaticDeviceControlCrypto();
      final fullControlInner = Uint8List.fromList([
        ...'CPDCV001'.codeUnits,
        ..._bytes(0x43, 4),
      ]);
      controlCrypto.byBytes[protocolBytesToHex(fullControlInner)] =
          batchControl;

      relay.inbox[_devA2]!.add(
        SyncEnvelope(
          id: '00000000-0000-0000-0000-000000000401',
          sequence: 1,
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: sessionA1A2,
            messageNumber: 0,
            recipientDeviceId: _devA2,
            inner: fullControlInner,
          ),
        ),
      );

      final nodeA2 = _Node(
        device: devA2,
        userId: _userA,
        deviceId: _devA2,
        protocol: protocol,
        relay: relay,
        clock: clock,
        deviceControlCrypto: controlCrypto,
        liveDevices: _StaticLiveDevices({
          _userA: [_live(_userA, _devA1), _live(_userA, _devA2)],
        }),
      );
      final report =
          (await nodeA2.engine.synchronize() as Success<SyncRunReport>).value;
      expect(report.inspectedEnvelopes, 1);
      expect(report.quarantinedEnvelopes, 0);
      expect(
        await devA2.database.select(devA2.database.conversations).get(),
        isEmpty,
      );

      await _seedMutualIdentityAndTrust(
        devA2.database,
        ownUserId: _userA,
        ownDeviceId: _devA2,
        peerUserId: _userB,
      );
      await nodeA2.engine.synchronize();
      final conv = await devA2.database
          .select(devA2.database.conversations)
          .getSingle();
      expect(conv.peerUserId, _userB);
      expect(
        await devA2.database.select(devA2.database.messages).get(),
        hasLength(1),
      );
    },
  );
}

final class _Node {
  _Node({
    required this.device,
    required String userId,
    required String deviceId,
    required ApplicationProtocolPort protocol,
    required _FakeRelay relay,
    required _MutableClock clock,
    required PairwiseLiveDeviceResolverPort liveDevices,
    SendPreparationPort? sendPreparation,
    DeviceControlCryptoPort? deviceControlCrypto,
  }) {
    final store = DriftSyncStore(device.database, clock: clock);
    final groups = DriftGroupRepository(device.database);
    final contacts = DriftContactRepository(
      device.database,
      crypto: const _FakeIdentityCrypto(),
    );
    final resolver = DriftApplicationConversationResolver(
      database: device.database,
      protocol: protocol,
      groupMembership: DriftGroupConversationMembership(groups),
      identityCrypto: const _FakeIdentityCrypto(),
    );
    final inspector = PairwiseOpaqueEnvelopeInspector(
      localDeviceId: deviceId,
      store: DriftPairwiseTransportStore(
        device.database,
        identityCrypto: const _FakeIdentityCrypto(),
        applicationProtocol: protocol,
        clock: clock,
      ),
      liveDevices: liveDevices,
      crypto: FakeRatchetCrypto(),
      applicationProtocol: protocol,
      deviceControlCrypto: deviceControlCrypto ?? _StaticDeviceControlCrypto(),
      contactControlCrypto: RecordingContactCrypto(),
      profileCrypto: const _UnusedProfileCrypto(),
      isBlocked: (id) async =>
          (await contacts.readBlockedPeer(id))?.blocked ?? false,
      conversationResolver: resolver,
      currentUserId: userId,
      clock: clock,
      groupInbound: GroupInboundCoordinator(
        repository: groups,
        crypto: const _UnusedGroups(),
        liveDevices: const _UnusedGroups(),
        clock: clock,
        localUserId: userId,
      ),
      roomInbound: RoomInboundCoordinator(
        repository: const _UnusedRooms(),
        crypto: const _UnusedRooms(),
        liveDevices: const _UnusedRooms(),
        clock: clock,
        localUserId: userId,
      ),
      heldSessions: store,
    );
    engine = DurableSyncEngine(
      store: store,
      remote: _NodeRelayPort(deviceId, relay),
      inspector: inspector,
      staleDeviceRefresh: _NoopStaleRefresh(),
      clock: clock,
      jitter: const _ZeroJitter(),
      sendPreparation: sendPreparation,
      heldSenderTrust: ContactHeldSenderTrust(contacts),
      postInboxCommitWork: PendingOwnDeviceApplicationPostInboxWork(
        PendingOwnDeviceApplicationReprocessor(
          database: device.database,
          applicationProtocol: protocol,
          conversationResolver: resolver,
          currentUserId: userId,
          currentDeviceId: deviceId,
          clock: clock,
        ),
      ),
    );
  }

  final VolatileDevice device;
  late final DurableSyncEngine engine;
}

final class _MutableClock implements TimeSource {
  _MutableClock(this._now);

  DateTime _now;

  void advance(Duration delta) {
    _now = _now.add(delta);
  }

  @override
  DateTime now() => _now;
}

Uint8List _bytes(int byte, int length) =>
    Uint8List.fromList(List<int>.filled(length, byte));

Uint8List _sig(
  Uint8List signerId,
  Uint8List signingPub,
  Uint8List peerId,
  Uint8List peerMasterPub,
) {
  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    out[i] = signerId[i] ^ peerId[i];
  }
  for (var i = 0; i < 32; i++) {
    out[16 + i] = signingPub[i] ^ peerMasterPub[i];
  }
  return out;
}

Future<void> _seedOwnAccount(
  LocalDatabase db, {
  required String userId,
  required String deviceId,
}) async {
  final master = _bytes(userId == _userA ? 0xa1 : 0xb1, 32);
  final signing = _bytes(userId == _userA ? 0xa2 : 0xb2, 32);
  await db
      .into(db.accountSessions)
      .insertOnConflictUpdate(
        AccountSessionsCompanion.insert(
          singletonId: const Value(1),
          userIdCiphertext: Uint8List.fromList(utf8.encode(userId)),
          deviceIdCiphertext: Value(Uint8List.fromList(utf8.encode(deviceId))),
          scope: 1,
          tokenMetadataCiphertext: Uint8List(0),
          serverProfileCiphertext: Uint8List.fromList(utf8.encode('user')),
        ),
      );
  final pkg = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(protocolUuidBytes(userId))
    ..add(master)
    ..add(_bytes(0x22, 32))
    ..add(signing)
    ..add(_bytes(0x33, 64))
    ..add([0, 0])
    ..add([0, 0, 0, 0])
    ..add(_bytes(0x44, 96));
  await db
      .into(db.secureSecrets)
      .insertOnConflictUpdate(
        SecureSecretsCompanion.insert(
          secretId: 'account-cross-signing-state-v1',
          kind: 1,
          wrappedCiphertextOrOpaqueHandle: pkg.toBytes(),
          formatVersion: 1,
        ),
      );
}

Future<void> _seedMutualIdentityAndTrust(
  LocalDatabase db, {
  required String ownUserId,
  required String ownDeviceId,
  required String peerUserId,
}) async {
  await _seedOwnAccount(db, userId: ownUserId, deviceId: ownDeviceId);
  final ownMaster = _bytes(ownUserId == _userA ? 0xa1 : 0xb1, 32);
  final ownSigning = _bytes(ownUserId == _userA ? 0xa2 : 0xb2, 32);
  final peerMaster = _bytes(peerUserId == _userA ? 0xa1 : 0xb1, 32);
  final peerSigning = _bytes(peerUserId == _userA ? 0xa2 : 0xb2, 32);
  final contacts = DriftContactRepository(
    db,
    crypto: const _FakeIdentityCrypto(),
  );
  await contacts.writeTrust(
    ContactTrustRecord(
      userId: peerUserId,
      state: ContactTrustState.verified,
      identity: PeerIdentityPublic(
        masterPublic: peerMaster,
        selfSigningPublic: _bytes(0x20, 32),
        userSigningPublic: peerSigning,
        masterSignature: _bytes(0x21, 64),
        version: 1,
      ),
      confirmedMasterPublic: peerMaster,
      attestation: UserSigningAttestation(
        _sig(
          protocolUuidBytes(ownUserId),
          ownSigning,
          protocolUuidBytes(peerUserId),
          peerMaster,
        ),
      ),
      etag: '"etag-$peerUserId"',
      logHeadSequence: 1,
      logHeadHash: _bytes(0x23, 32),
    ),
  );
  final notice = MasterVerificationNoticeRecord(
    signerUserId: protocolUuidBytes(peerUserId),
    subjectUserId: protocolUuidBytes(ownUserId),
    subjectMasterPublic: ownMaster,
    signature: _sig(
      protocolUuidBytes(peerUserId),
      peerSigning,
      protocolUuidBytes(ownUserId),
      ownMaster,
    ),
    replyRequested: false,
  );
  await contacts.storeVerificationClaim(
    PeerVerificationClaim(
      subjectUserId: ownUserId,
      peerUserId: peerUserId,
      signerUserId: peerUserId,
      subjectMasterPublic: ownMaster,
      signature: notice.signature,
      rawNoticeBytes: encodeKind3VerificationNoticeBytes(notice),
      replyRequested: false,
      receivedAtMs: 1000,
    ),
  );
}

Future<void> _seedEstablishedPairwiseSession({
  required DriftPairwiseTransportStore sender,
  required String senderUserId,
  required String senderDeviceId,
  required DriftPairwiseTransportStore recipient,
  required String recipientUserId,
  required String recipientDeviceId,
  required Uint8List sessionId,
}) async {
  await sender.database
      .into(sender.database.pairwiseSessions)
      .insertOnConflictUpdate(
        PairwiseSessionsCompanion.insert(
          localDeviceId: senderDeviceId,
          remoteUserId: Value(recipientUserId),
          remoteDeviceId: recipientDeviceId,
          sessionId: Value(sessionId),
          opaqueCryptoStateHandle: FakeRatchetCrypto.sessionState(
            remoteDeviceId: recipientDeviceId,
          ),
          stateVersion: 1,
          skippedKeyCount: const Value(0),
          disposition: const Value(0),
          repairState: Value(PairwiseRepairState.ready.index),
        ),
      );
  await _seedIncomingSession(
    store: recipient,
    remoteUserId: senderUserId,
    remoteDeviceId: senderDeviceId,
    localDeviceId: recipientDeviceId,
    sessionId: sessionId,
  );
}

Future<void> _seedIncomingSession({
  required DriftPairwiseTransportStore store,
  required String remoteUserId,
  required String remoteDeviceId,
  required String localDeviceId,
  required Uint8List sessionId,
}) => store.database
    .into(store.database.pairwiseSessions)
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
        skippedKeyCount: const Value(0),
        disposition: const Value(0),
        repairState: Value(PairwiseRepairState.ready.index),
      ),
    );

VerifiedPairwiseLiveDevice _live(String userId, String deviceId) =>
    VerifiedPairwiseLiveDevice(
      userId: userId,
      device: PeerPublicDevice(
        deviceId: deviceId,
        identityPublic: _bytes(0x55, 64),
        registrationId: 7,
        bundleVersion: 1,
        crossSignature: _bytes(0x66, 64),
      ),
      selfSigningPublic: _bytes(0x77, 32),
    );

final class _SyntheticApplicationProtocol implements ApplicationProtocolPort {
  final Map<String, DecodedApplicationEvent> _byHex = {};

  Uint8List register(ApplicationEventRecord event) {
    final bodyText = switch (event.body) {
      MessageCreateBody(:final text) => text,
      TypingSetBody(:final isTyping) => 'typing:$isTyping',
      _ => 'other',
    };
    final bytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'event_id': protocolBytesToHex(event.eventId),
          'conversation_id': protocolBytesToHex(event.conversationId),
          'kind': event.kindValue,
          'sender_user': protocolUuidString(event.senderUserId),
          'sender_device': protocolUuidString(event.senderDeviceId),
          'counter': event.senderCounter,
          'created_ms': event.createdMs,
          'text': bodyText,
        }),
      ),
    );
    _byHex[protocolBytesToHex(bytes)] = SupportedApplicationEvent(
      event: event,
      canonicalBytes: bytes,
    );
    return bytes;
  }

  @override
  Future<Result<DecodedApplicationEvent>> decode(List<int> encoded) async {
    final found = _byHex[protocolBytesToHex(encoded)];
    if (found == null) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    return Result.success(found);
  }

  @override
  Future<Result<Uint8List>> encode(ApplicationEventRecord event) async =>
      Result.success(register(event));

  @override
  Future<Result<Uint8List>> generateEventId() async =>
      Result.success(_bytes(0x7f, 16));

  @override
  Future<Result<Uint8List>> deriveDirectConversationId({
    required Uint8List firstUserId,
    required Uint8List secondUserId,
  }) async {
    final a = protocolBytesToHex(firstUserId);
    final b = protocolBytesToHex(secondUserId);
    return Result.success(
      Uint8List.fromList(
        a.compareTo(b) <= 0
            ? [...firstUserId, ...secondUserId]
            : [...secondUserId, ...firstUserId],
      ),
    );
  }

  @override
  Future<Result<Uint8List>> deriveSavedConversationId(Uint8List userId) async =>
      Result.success(Uint8List.fromList([...userId, ...userId]));
}

final class _FakeRelay {
  final Map<String, List<SyncEnvelope>> inbox = {
    _devA1: [],
    _devA2: [],
    _devB1: [],
  };
  final List<String> acked = [];
  int _seq = 100;

  void deliver({
    required String targetDeviceId,
    required String envelopeId,
    required Uint8List ciphertext,
  }) {
    inbox
        .putIfAbsent(targetDeviceId, () => [])
        .add(
          SyncEnvelope(
            id: envelopeId,
            sequence: ++_seq,
            exactCiphertext: ciphertext,
          ),
        );
  }
}

final class _NodeRelayPort implements SyncRemotePort {
  _NodeRelayPort(this.deviceId, this.relay);

  final String deviceId;
  final _FakeRelay relay;

  @override
  Future<Result<DrainPage>> drain({required int limit}) async {
    final pending = relay.inbox[deviceId] ?? const [];
    final batch = pending.take(limit).toList(growable: false);
    return Result.success(
      DrainPage(envelopes: batch, hasMore: false, prunedThrough: 0),
    );
  }

  @override
  Future<Result<int>> acknowledge(List<String> envelopeIds) async {
    relay.acked.addAll(envelopeIds);
    final idSet = envelopeIds.toSet();
    relay.inbox[deviceId]?.removeWhere((e) => idSet.contains(e.id));
    return Result.success(envelopeIds.length);
  }

  @override
  Future<Result<OutboxAcceptance>> send(OutboxBatch batch) async {
    var index = 0;
    for (final target in batch.targets) {
      index += 1;
      relay.deliver(
        targetDeviceId: target.recipientDeviceId,
        envelopeId:
            '00000000-0000-0000-0000-${index.toString().padLeft(12, '0')}',
        ciphertext: target.exactCiphertext,
      );
    }
    return Result.success(
      OutboxAcceptance(
        accepted: batch.targets.length,
        staleDeviceIds: const {},
      ),
    );
  }
}

final class _FakeIdentityCrypto implements IdentityCryptoPort {
  const _FakeIdentityCrypto();

  @override
  Future<Result<void>> verifyIdentity({
    required Uint8List userId,
    required PeerIdentityPublic identity,
  }) async => const Result.success(null);

  @override
  Future<Result<void>> verifyUserAttestation({
    required Uint8List signerUserId,
    required Uint8List signerUserSigningPublic,
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
    required UserSigningAttestation attestation,
  }) async {
    final expected = _sig(
      signerUserId,
      signerUserSigningPublic,
      peerUserId,
      peerMasterPublic,
    );
    for (var i = 0; i < 64; i++) {
      if (attestation.signature[i] != expected[i]) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
      }
    }
    return const Result.success(null);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _StaticLiveDevices implements PairwiseLiveDeviceResolverPort {
  const _StaticLiveDevices(this.devices);

  final Map<String, List<VerifiedPairwiseLiveDevice>> devices;

  @override
  Future<Result<InboundSenderResolution>> resolveInboundSender(
    String userId,
  ) async => Result.success(VerifiedInboundSender(devices[userId] ?? const []));

  @override
  Future<Result<List<VerifiedPairwiseLiveDevice>>> resolveVerifiedLiveDevices(
    String userId,
  ) async => Result.success(devices[userId] ?? const []);

  @override
  Future<Result<Map<String, List<VerifiedPairwiseLiveDevice>>>>
  resolveVerifiedLiveDevicesForUsers(List<String> userIds) async =>
      Result.success({for (final id in userIds) id: devices[id] ?? const []});
}

final class _StaticClaims implements PairwiseSelectiveClaimPort {
  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _DirectOnlyAudience implements PairwiseSendAudiencePort {
  @override
  Future<Result<Set<String>?>> resolveAudience({
    required String eventId,
    required String currentUserId,
  }) async => const Result.success(null);
}

final class _StaticDeviceControlCrypto implements DeviceControlCryptoPort {
  final Map<String, DeviceControlEvent> byBytes = {};

  @override
  Future<Result<DeviceControlEvent>> decodeDeviceControl(
    List<int> bytes,
  ) async {
    final event = byBytes[protocolBytesToHex(bytes)];
    if (event == null) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    return Result.success(event);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _ZeroJitter implements JitterSource {
  const _ZeroJitter();

  @override
  int nextInt(int upperBoundExclusive) => 0;
}

final class _NoopStaleRefresh implements StaleDeviceRefreshPort {
  @override
  Future<Result<void>> refreshUserDevices(String userId) async =>
      const Result.success(null);
}

final class _UnusedProfileCrypto implements ProfileCryptoPort {
  const _UnusedProfileCrypto();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnusedGroups
    implements
        GroupRepositoryPort,
        GroupControlCryptoPort,
        GroupLiveDeviceResolverPort {
  const _UnusedGroups();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnusedRooms
    implements
        RoomRepositoryPort,
        RoomControlCryptoPort,
        RoomLiveDeviceResolverPort {
  const _UnusedRooms();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}
