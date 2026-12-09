import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/device_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/device_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/client_authentication_service.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/devices/application/ports/linked_device_ports.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/groups/application/group_inbound_coordinator.dart';
import 'package:communication_platform/features/groups/application/ports/group_ports.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide BlockedPeers, CarriedOverConfirmations, ContactEntries;
import 'package:communication_platform/features/messaging/application/ports/conversation_ports.dart';
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_orchestration_ports.dart';
import 'package:communication_platform/features/synchronization/domain/history_transfer_model.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/history_transfer_coordinator.dart';
import 'package:communication_platform/features/synchronization/infrastructure/pairwise_opaque_envelope_inspector.dart';
import 'package:communication_platform/features/voice/application/ports/room_ports.dart';
import 'package:communication_platform/features/voice/application/room_inbound_coordinator.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/contact_control_harness.dart';
import '../../support/local_send_harness.dart';
import '../../support/volatile_pairwise_harness.dart';
import '../pairwise/pairwise_fanout_coordinator_test.dart'
    show
        FakeLiveResolver,
        FakeOutboundCrypto,
        FakePairwiseStore,
        FakeSelectiveClaims,
        FixedClock,
        context,
        live,
        session,
        uuid;

Uint8List _fill(int byte, int length) =>
    Uint8List.fromList(List<int>.filled(length, byte));

Uint8List _sig(
  Uint8List signerId,
  Uint8List signingPub,
  Uint8List subjectId,
  Uint8List masterPub,
) {
  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    out[i] = signerId[i] ^ subjectId[i];
  }
  for (var i = 0; i < 32; i++) {
    out[16 + i] = signingPub[i] ^ masterPub[i];
  }
  return out;
}

Future<void> _seedIdentity(
  LocalDatabase db, {
  required Uint8List master,
  required Uint8List signing,
}) async {
  await db
      .into(db.accountSessions)
      .insertOnConflictUpdate(
        AccountSessionsCompanion.insert(
          singletonId: const Value(1),
          userIdCiphertext: Uint8List.fromList(utf8.encode(localUserId)),
          deviceIdCiphertext: Value(
            Uint8List.fromList(utf8.encode(localDeviceId)),
          ),
          scope: 1,
          tokenMetadataCiphertext: Uint8List(0),
          serverProfileCiphertext: Uint8List.fromList(utf8.encode('alice')),
        ),
      );
  final pkg = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(protocolUuidBytes(localUserId))
    ..add(master)
    ..add(_fill(0x22, 32))
    ..add(signing)
    ..add(_fill(0x33, 64))
    ..add([0, 0])
    ..add([0, 0, 0, 0])
    ..add(_fill(0x44, 96));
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

ContactTrustRecord _verifiedTrust(
  String userId, {
  required Uint8List peerMaster,
  required Uint8List peerSigning,
  required Uint8List ownSigning,
}) => ContactTrustRecord(
  userId: userId,
  state: ContactTrustState.verified,
  identity: PeerIdentityPublic(
    masterPublic: peerMaster,
    selfSigningPublic: _fill(0x21, 32),
    userSigningPublic: peerSigning,
    masterSignature: _fill(0x22, 64),
    version: 1,
  ),
  confirmedMasterPublic: peerMaster,
  attestation: UserSigningAttestation(
    _sig(
      protocolUuidBytes(localUserId),
      ownSigning,
      protocolUuidBytes(userId),
      peerMaster,
    ),
  ),
  etag: '"etag-$userId"',
  logHeadSequence: 1,
  logHeadHash: _fill(0x23, 32),
);

void main() {
  test(
    '3.5 snapshot emits own kind-3, authentic forwarded kind-3 (never unauthenticated), and valid kind-6 before completion',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ownMaster = _fill(0xa1, 32);
      final ownSigning = _fill(0xa2, 32);
      final peerMaster = _fill(0xb1, 32);
      final peerSigning = _fill(0xb2, 32);
      await _seedIdentity(db, master: ownMaster, signing: ownSigning);

      final contacts = DriftContactRepository(db, crypto: const _Crypto());
      final verifiedPeer = peerUserId;
      final unverifiedPeer = uuid(99);
      await contacts.saveLocalContact(
        userId: verifiedPeer,
        username: 'bob',
        localDeviceId: localDeviceId,
        ownUserId: localUserId,
      );
      await contacts.writeTrust(
        _verifiedTrust(
          verifiedPeer,
          peerMaster: peerMaster,
          peerSigning: peerSigning,
          ownSigning: ownSigning,
        ),
      );
      final controlCrypto = _ControlCodec();
      final deviceControls = _TestDeviceControls();
      final authenticNotice = MasterVerificationNoticeRecord(
        signerUserId: protocolUuidBytes(verifiedPeer),
        subjectUserId: protocolUuidBytes(localUserId),
        subjectMasterPublic: ownMaster,
        signature: _sig(
          protocolUuidBytes(verifiedPeer),
          peerSigning,
          protocolUuidBytes(localUserId),
          ownMaster,
        ),
        replyRequested: true,
      );
      await contacts.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: localUserId,
          peerUserId: verifiedPeer,
          signerUserId: verifiedPeer,
          subjectMasterPublic: ownMaster,
          signature: authenticNotice.signature,
          rawNoticeBytes:
              (await controlCrypto.encodeContactControl(authenticNotice)
                      as Success<Uint8List>)
                  .value,
          replyRequested: true,
          receivedAtMs: 1000,
        ),
      );
      // Unauthenticated claim must NEVER be forwarded in §3.5 snapshot.
      final unverifiedSig = _fill(0x55, 64);
      await contacts.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: localUserId,
          peerUserId: unverifiedPeer,
          signerUserId: unverifiedPeer,
          subjectMasterPublic: ownMaster,
          signature: unverifiedSig,
          rawNoticeBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(unverifiedPeer),
              subjectUserId: protocolUuidBytes(localUserId),
              subjectMasterPublic: ownMaster,
              signature: unverifiedSig,
              replyRequested: true,
            ),
          ),
          replyRequested: true,
          receivedAtMs: 1001,
        ),
      );
      await contacts.storeCarriedOverConfirmations([
        CarriedOverConfirmation(
          peerUserId: verifiedPeer,
          peerMasterPublic: peerMaster,
          ownMasterPublic: ownMaster,
        ),
      ]);

      final store = FakePairwiseStore()
        ..contexts[uuid(3)] = context(primary: session(1, 3));
      final devices = FakeLiveResolver({
        localUserId: [live(1, 17), live(1, 3)],
      });
      final coordinator = HistoryTransferCoordinator(
        database: db,
        applicationProtocol: SequentialEventIds(),
        controlCrypto: deviceControls,
        contactCrypto: controlCrypto,
        identityCrypto: const _Crypto(),
        fanout: PairwiseFanoutCoordinator(
          store: store,
          liveDevices: devices,
          claims: FakeSelectiveClaims(devices),
          crypto: FakeOutboundCrypto(),
          clock: const FixedClock(),
        ),
        local: const _HistoryLocal(),
        currentUserId: localUserId,
        currentDeviceId: localDeviceId,
      );

      final transferId = '000000000000000000000000000000cd';
      await db
          .into(db.historyTransfers)
          .insert(
            HistoryTransfersCompanion.insert(
              transferId: transferId,
              manifestCiphertext: Uint8List(0),
              sourceDeviceId: Value(localDeviceId),
              targetDeviceId: Value(uuid(3)),
              direction: const Value(1),
              state: Value(HistoryTransferState.waitingForSource.index),
              sourceCompleteness: 0,
            ),
          );

      final advanced = await coordinator.sendNextBatch(
        transferId: transferId,
        targetDeviceId: uuid(3),
        batchIndex: 0,
      );
      expect(advanced, isA<Success<bool>>());
      expect((advanced as Success<bool>).value, isTrue);

      final sentPayloads = <Object>[
        for (final send in store.commits)
          controlCrypto.decoded[protocolBytesToHex(send.openedLocalPayload)] ??
              send.openedLocalPayload,
      ];
      expect(
        store.commits.last.operationId,
        startsWith('history-unavailable:'),
      );
      expect(
        deviceControls.encoded.last,
        isA<HistoryTransferUnavailableEvent>(),
      );

      final kind3Own = sentPayloads
          .whereType<MasterVerificationNoticeRecord>()
          .where((r) => protocolUuidString(r.signerUserId) == localUserId)
          .toList();
      final kind3Forwarded = sentPayloads
          .whereType<MasterVerificationNoticeRecord>()
          .where((r) => protocolUuidString(r.signerUserId) == verifiedPeer)
          .toList();
      final kind6 = sentPayloads.whereType<CarriedOverConfirmations>().toList();

      expect(kind3Own, hasLength(1));
      expect(protocolUuidString(kind3Own.single.subjectUserId), verifiedPeer);
      expect(kind3Own.single.replyRequested, isFalse);

      expect(kind3Forwarded, hasLength(1));
      expect(
        sentPayloads.whereType<MasterVerificationNoticeRecord>().where(
          (r) => protocolUuidString(r.signerUserId) == unverifiedPeer,
        ),
        isEmpty,
      );
      expect(kind6.single.records, hasLength(1));
      expect(
        protocolUuidString(kind6.single.records.single.peerUserId),
        verifiedPeer,
      );
    },
  );

  group('inbound CPCTV001 kinds 3, 4, and 6 inspection & commit', () {
    late VolatileDevice device;
    late DriftSyncStore sync;
    late DriftContactRepository contacts;
    late _ControlCodec controlCrypto;
    late _PeerRemote remote;
    late _MutableClock clock;
    late PairwiseOpaqueEnvelopeInspector inspector;
    late _Senders senders;

    final ownMaster = _fill(0xa1, 32);
    final ownSigning = _fill(0xa2, 32);
    final peerMaster = _fill(0xb1, 32);
    final peerSigning = _fill(0xb2, 32);
    var nextEnvelope = 0;
    final messageNumbers = <int, int>{};

    setUp(() async {
      nextEnvelope = 0;
      messageNumbers.clear();
      device = await VolatileDevice.open(
        userId: localUserId,
        deviceId: localDeviceId,
      );
      clock = _MutableClock(DateTime.utc(2026, 6, 1, 12));
      contacts = DriftContactRepository(
        device.database,
        crypto: const _Crypto(),
        clock: clock.now,
      );
      sync = DriftSyncStore(
        device.database,
        identityCrypto: const _Crypto(),
        clock: clock,
      );
      controlCrypto = _ControlCodec();
      remote = _PeerRemote(
        identity: PeerIdentityPublic(
          masterPublic: peerMaster,
          selfSigningPublic: _fill(0x21, 32),
          userSigningPublic: peerSigning,
          masterSignature: _fill(0x22, 64),
          version: 1,
        ),
        deviceId: peerDeviceId,
      );
      senders = _Senders({localUserId: uuid(9), peerUserId: peerDeviceId});
      await _seedIdentity(
        device.database,
        master: ownMaster,
        signing: ownSigning,
      );

      final authService = ClientAuthenticationService(
        remote: remote,
        local: contacts,
        crypto: const _Crypto(),
      );
      inspector = PairwiseOpaqueEnvelopeInspector(
        localDeviceId: localDeviceId,
        store: device.store,
        liveDevices: senders,
        crypto: FakeRatchetCrypto(),
        applicationProtocol: const _UnusedApplicationProtocol(),
        deviceControlCrypto: const _UnusedDeviceControls(),
        contactControlCrypto: controlCrypto,
        isBlocked: (id) async =>
            (await contacts.readBlockedPeer(id))?.blocked ?? false,
        contacts: contacts,
        identityCrypto: const _Crypto(),
        peerIdentityRemote: remote,
        ownDeviceVerification: authService,
        conversationResolver: const _UnusedConversations(),
        currentUserId: localUserId,
        clock: clock,
        groupInbound: GroupInboundCoordinator(
          repository: const _UnusedGroups(),
          crypto: const _UnusedGroups(),
          liveDevices: const _UnusedGroups(),
          clock: clock,
          localUserId: localUserId,
        ),
        roomInbound: RoomInboundCoordinator(
          repository: const _UnusedRooms(),
          crypto: const _UnusedRooms(),
          liveDevices: const _UnusedRooms(),
          clock: clock,
          localUserId: localUserId,
        ),
        heldSessions: sync,
      );
    });

    tearDown(() => device.close());

    Future<Result<bool>> receiveControl({
      required String senderDevice,
      required int sessionByte,
      required ContactControlPayload payload,
    }) async {
      final envelopeId =
          '00000000-0000-0000-0000-${(++nextEnvelope).toString().padLeft(12, '0')}';
      final raw =
          (await controlCrypto.encodeContactControl(payload)
                  as Success<Uint8List>)
              .value;
      final number = (messageNumbers[sessionByte] ?? 0) + 1;
      final wire = FakeRatchetCrypto.regularEnvelope(
        sessionId: _fill(sessionByte, 16),
        messageNumber: number,
        recipientDeviceId: localDeviceId,
        inner: raw,
      );
      await sync.persistDrainPage(
        DrainPage(
          envelopes: [
            SyncEnvelope(
              id: envelopeId,
              sequence: nextEnvelope,
              exactCiphertext: wire,
            ),
          ],
          hasMore: false,
          prunedThrough: 0,
        ),
      );
      await sync.beginNextEnvelopeInspection(now: clock.now());
      final inspection = await inspector.inspect(
        envelopeId: envelopeId,
        exactCiphertext: wire,
      );
      if (inspection case FailureResult(:final failure)) {
        await sync.recordEnvelopeRejection(
          envelopeId: envelopeId,
          reasonCode: 1,
        );
        return Result.failure(failure);
      }
      final outcome = (inspection as Success<OpaqueEnvelopeOutcome>).value;
      if (outcome is! OpaqueEnvelopeInspection) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        );
      }
      final committed = await sync.commitOpaqueInspection(
        envelopeId: envelopeId,
        inspection: outcome,
      );
      if (committed is Success<bool>) {
        messageNumbers[sessionByte] = number;
      }
      return committed;
    }

    test(
      'snapshot-forwarded kind-3 stores claim with fromSnapshot=true and reaches mutual once verified',
      () async {
        await device.holdSession(
          peerUserId: localUserId,
          peerDeviceId: uuid(9),
          sessionId: _fill(0x10, 16),
        );
        await contacts.writeTrust(
          _verifiedTrust(
            peerUserId,
            peerMaster: peerMaster,
            peerSigning: peerSigning,
            ownSigning: ownSigning,
          ),
        );
        final peerNotice = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(peerUserId),
          subjectUserId: protocolUuidBytes(localUserId),
          subjectMasterPublic: ownMaster,
          signature: _sig(
            protocolUuidBytes(peerUserId),
            peerSigning,
            protocolUuidBytes(localUserId),
            ownMaster,
          ),
          replyRequested: false,
        );

        final result = await receiveControl(
          senderDevice: uuid(9),
          sessionByte: 0x10,
          payload: peerNotice,
        );
        expect(result, isA<Success<bool>>());
        final claim = (await contacts.readVerificationClaim(peerUserId))!;
        expect(claim.fromSnapshot, isTrue);
        expect(
          (await contacts.watchContact(peerUserId).first)!.directTrustState,
          DirectConversationTrustState.mutual,
        );
      },
    );

    test(
      'own-device kind-3 writes verified and releases held envelopes when key matches, or masterKeyChanged on mismatch',
      () async {
        await device.holdSession(
          peerUserId: localUserId,
          peerDeviceId: uuid(9),
          sessionId: _fill(0x10, 16),
        );
        await device.database
            .into(device.database.inboxEnvelopes)
            .insert(
              InboxEnvelopesCompanion.insert(
                envelopeId: '00000000-0000-0000-0000-000000009999',
                sequence: 99,
                envelopeCiphertext: Uint8List(4),
                processingState: InboxProcessingState.held.index,
                readyToAcknowledge: const Value(false),
                heldSenderUserId: const Value(peerUserId),
              ),
            );

        final ownNotice = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(localUserId),
          subjectUserId: protocolUuidBytes(peerUserId),
          subjectMasterPublic: peerMaster,
          signature: _sig(
            protocolUuidBytes(localUserId),
            ownSigning,
            protocolUuidBytes(peerUserId),
            peerMaster,
          ),
          replyRequested: false,
        );

        final res = await receiveControl(
          senderDevice: uuid(9),
          sessionByte: 0x10,
          payload: ownNotice,
        );
        expect(res, isA<Success<bool>>());
        final trust =
            (await contacts.readTrust(peerUserId)
                    as Success<ContactTrustRecord?>)
                .value!;
        expect(trust.state, ContactTrustState.verified);
        final heldRow =
            await (device.database.select(device.database.inboxEnvelopes)
                  ..where(
                    (r) => r.envelopeId.equals(
                      '00000000-0000-0000-0000-000000009999',
                    ),
                  ))
                .getSingle();
        expect(heldRow.processingState, InboxProcessingState.received.index);

        // Now receive own-device kind-3 after server rotated peer's master key -> masterKeyChanged.
        remote.identity = PeerIdentityPublic(
          masterPublic: _fill(0xd1, 32),
          selfSigningPublic: _fill(0x21, 32),
          userSigningPublic: _fill(0xd2, 32),
          masterSignature: _fill(0x22, 64),
          version: 2,
        );
        final mismatchNotice = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(localUserId),
          subjectUserId: protocolUuidBytes(peerUserId),
          subjectMasterPublic: peerMaster,
          signature: ownNotice.signature,
          replyRequested: true,
        );
        final mismatchRes = await receiveControl(
          senderDevice: uuid(9),
          sessionByte: 0x10,
          payload: mismatchNotice,
        );
        expect(mismatchRes, isA<Success<bool>>());
        final changed =
            (await contacts.readTrust(peerUserId)
                    as Success<ContactTrustRecord?>)
                .value!;
        expect(changed.state, ContactTrustState.masterKeyChanged);
        expect(changed.confirmedMasterPublic, peerMaster);
      },
    );

    test(
      'live peer kind-3 verifies via fresh read, drops blocked/stale, and quarantines bad signature',
      () async {
        await device.holdSession(
          peerUserId: peerUserId,
          peerDeviceId: peerDeviceId,
          sessionId: _fill(0x20, 16),
        );
        final validNotice = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(peerUserId),
          subjectUserId: protocolUuidBytes(localUserId),
          subjectMasterPublic: ownMaster,
          signature: _sig(
            protocolUuidBytes(peerUserId),
            peerSigning,
            protocolUuidBytes(localUserId),
            ownMaster,
          ),
          replyRequested: true,
        );
        expect(
          await receiveControl(
            senderDevice: peerDeviceId,
            sessionByte: 0x20,
            payload: validNotice,
          ),
          isA<Success<bool>>(),
        );
        expect(
          (await contacts.readVerificationClaim(peerUserId))!.fromSnapshot,
          isFalse,
        );
        expect(remote.fetches, 1);

        // Stale subjectMasterPublic is silently dropped.
        await contacts.deleteVerificationClaim(peerUserId);
        final staleNotice = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(peerUserId),
          subjectUserId: protocolUuidBytes(localUserId),
          subjectMasterPublic: _fill(0x99, 32),
          signature: _fill(0x01, 64),
          replyRequested: true,
        );
        expect(
          await receiveControl(
            senderDevice: peerDeviceId,
            sessionByte: 0x20,
            payload: staleNotice,
          ),
          isA<Success<bool>>(),
        );
        expect(await contacts.readVerificationClaim(peerUserId), isNull);

        // Bad signature returns SecurityFailure.
        final forged = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(peerUserId),
          subjectUserId: protocolUuidBytes(localUserId),
          subjectMasterPublic: ownMaster,
          signature: _fill(0x77, 64),
          replyRequested: false,
        );
        expect(
          await receiveControl(
            senderDevice: peerDeviceId,
            sessionByte: 0x20,
            payload: forged,
          ),
          isA<FailureResult<bool>>(),
        );

        // Blocked peer drops valid notice silently.
        await contacts.setLocalBlock(
          userId: peerUserId,
          blocked: true,
          localDeviceId: localDeviceId,
          ownUserId: localUserId,
        );
        expect(
          await receiveControl(
            senderDevice: peerDeviceId,
            sessionByte: 0x20,
            payload: validNotice,
          ),
          isA<Success<bool>>(),
        );
        expect(await contacts.readVerificationClaim(peerUserId), isNull);
      },
    );

    test('kind-4 and kind-6 verification & commit rules', () async {
      await device.holdSession(
        peerUserId: localUserId,
        peerDeviceId: uuid(9),
        sessionId: _fill(0x10, 16),
      );
      await device.holdSession(
        peerUserId: peerUserId,
        peerDeviceId: peerDeviceId,
        sessionId: _fill(0x20, 16),
      );
      await contacts.writeTrust(
        _verifiedTrust(
          peerUserId,
          peerMaster: peerMaster,
          peerSigning: peerSigning,
          ownSigning: ownSigning,
        ),
      );

      // Kind 4 from peer updates version; kind 4 from own device is refused.
      expect(
        await receiveControl(
          senderDevice: peerDeviceId,
          sessionByte: 0x20,
          payload: ProtocolNoticeRecord(5),
        ),
        isA<Success<bool>>(),
      );
      expect(
        (await contacts.readPeerNoticeState(peerUserId))!.protocolNoticeVersion,
        5,
      );
      expect(
        await receiveControl(
          senderDevice: uuid(9),
          sessionByte: 0x10,
          payload: ProtocolNoticeRecord(5),
        ),
        isA<FailureResult<bool>>(),
      );

      // Kind 6 from peer is refused; own kind 6 commits only valid matching records.
      final validCarried = CarriedOverConfirmationRecord(
        peerUserId: protocolUuidBytes(peerUserId),
        peerMasterPublic: peerMaster,
        ownMasterPublic: ownMaster,
      );
      final staleOwnKeyCarried = CarriedOverConfirmationRecord(
        peerUserId: protocolUuidBytes(uuid(77)),
        peerMasterPublic: _fill(0x55, 32),
        ownMasterPublic: _fill(0x44, 32),
      );
      expect(
        await receiveControl(
          senderDevice: peerDeviceId,
          sessionByte: 0x20,
          payload: CarriedOverConfirmations([validCarried]),
        ),
        isA<FailureResult<bool>>(),
      );
      expect(
        await receiveControl(
          senderDevice: uuid(9),
          sessionByte: 0x10,
          payload: CarriedOverConfirmations([staleOwnKeyCarried, validCarried]),
        ),
        isA<Success<bool>>(),
      );
      expect(await contacts.readCarriedOverConfirmation(peerUserId), isNotNull);
      expect(await contacts.readCarriedOverConfirmation(uuid(77)), isNull);
    });

    test(
      'subject-bound intake refuses foreign-subject notices and revoked exporter omits claims',
      () async {
        final otherSubjectId = uuid(88);
        await device.holdSession(
          peerUserId: localUserId,
          peerDeviceId: uuid(9),
          sessionId: _fill(0x10, 16),
        );
        await device.holdSession(
          peerUserId: peerUserId,
          peerDeviceId: peerDeviceId,
          sessionId: _fill(0x20, 16),
        );

        // Same peer sends valid notice for A (localUserId) AND valid notice for B (otherSubjectId).
        final noticeForB = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(peerUserId),
          subjectUserId: protocolUuidBytes(otherSubjectId),
          subjectMasterPublic: ownMaster,
          signature: _sig(
            protocolUuidBytes(peerUserId),
            peerSigning,
            protocolUuidBytes(otherSubjectId),
            ownMaster,
          ),
          replyRequested: true,
        );
        expect(
          await receiveControl(
            senderDevice: peerDeviceId,
            sessionByte: 0x20,
            payload: noticeForB,
          ),
          isA<FailureResult<bool>>(),
        );
        expect(await contacts.readAllVerificationClaims(), isEmpty);

        // Live notice for A is accepted and appears in A's claims.
        final noticeForA = MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(peerUserId),
          subjectUserId: protocolUuidBytes(localUserId),
          subjectMasterPublic: ownMaster,
          signature: _sig(
            protocolUuidBytes(peerUserId),
            peerSigning,
            protocolUuidBytes(localUserId),
            ownMaster,
          ),
          replyRequested: true,
        );
        expect(
          await receiveControl(
            senderDevice: peerDeviceId,
            sessionByte: 0x20,
            payload: noticeForA,
          ),
          isA<Success<bool>>(),
        );
        final claims = await contacts.readAllVerificationClaims();
        expect(claims, hasLength(1));
        expect(claims.single.subjectUserId, localUserId);
        expect(claims.single.peerUserId, peerUserId);

        // Exporter running with mismatched userId OR revoked guard never exports A's claims.
        final deviceControls = _TestDeviceControls();
        final store = FakePairwiseStore()
          ..contexts[uuid(3)] = context(primary: session(1, 3));
        final devices = FakeLiveResolver({
          localUserId: [live(1, 17), live(1, 3)],
          otherSubjectId: [live(1, 3)],
        });
        await contacts.writeTrust(
          _verifiedTrust(
            peerUserId,
            peerMaster: peerMaster,
            peerSigning: peerSigning,
            ownSigning: ownSigning,
          ),
        );
        const transferIdMismatch = '000000000000000000000000000000ce';
        const transferIdRevoked = '000000000000000000000000000000cf';
        for (final tid in const [transferIdMismatch, transferIdRevoked]) {
          await device.database
              .into(device.database.historyTransfers)
              .insert(
                HistoryTransfersCompanion.insert(
                  transferId: tid,
                  manifestCiphertext: Uint8List(0),
                  sourceDeviceId: Value(localDeviceId),
                  targetDeviceId: Value(uuid(3)),
                  direction: const Value(1),
                  state: Value(HistoryTransferState.waitingForSource.index),
                  sourceCompleteness: 0,
                ),
              );
        }
        var exportActive = true;
        final mismatchedCoordinator = HistoryTransferCoordinator(
          database: device.database,
          applicationProtocol: SequentialEventIds(),
          controlCrypto: deviceControls,
          contactCrypto: controlCrypto,
          identityCrypto: const _Crypto(),
          fanout: PairwiseFanoutCoordinator(
            store: store,
            liveDevices: devices,
            claims: FakeSelectiveClaims(devices),
            crypto: FakeOutboundCrypto(),
            clock: const FixedClock(),
          ),
          local: const _HistoryLocal(),
          currentUserId: otherSubjectId,
          currentDeviceId: localDeviceId,
          ownershipGuard: ContactStoreOwnershipGuard(
            expectedOwnerUserId: localUserId,
            isActive: () => exportActive,
          ),
        );
        await mismatchedCoordinator.sendNextBatch(
          transferId: transferIdMismatch,
          targetDeviceId: uuid(3),
          batchIndex: 0,
        );
        final revokedCoordinator = HistoryTransferCoordinator(
          database: device.database,
          applicationProtocol: SequentialEventIds(),
          controlCrypto: deviceControls,
          contactCrypto: controlCrypto,
          identityCrypto: const _Crypto(),
          fanout: PairwiseFanoutCoordinator(
            store: store,
            liveDevices: devices,
            claims: FakeSelectiveClaims(devices),
            crypto: FakeOutboundCrypto(),
            clock: const FixedClock(),
          ),
          local: const _HistoryLocal(),
          currentUserId: localUserId,
          currentDeviceId: localDeviceId,
          ownershipGuard: ContactStoreOwnershipGuard(
            expectedOwnerUserId: localUserId,
            isActive: () => false,
          ),
        );
        exportActive = false;
        await revokedCoordinator.sendNextBatch(
          transferId: transferIdRevoked,
          targetDeviceId: uuid(3),
          batchIndex: 0,
        );
        final exportedNotices = <MasterVerificationNoticeRecord>[
          for (final send in store.commits)
            if (controlCrypto.decoded[protocolBytesToHex(
                  send.openedLocalPayload,
                )]
                case final MasterVerificationNoticeRecord record)
              record,
        ];
        expect(exportedNotices, isEmpty);
      },
    );
  });
}

final class _MutableClock implements TimeSource {
  _MutableClock(this._now);
  final DateTime _now;
  @override
  DateTime now() => _now;
}

final class _Crypto implements IdentityCryptoPort {
  const _Crypto();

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
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
    }
    return const Result.success(null);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _ControlCodec implements ContactControlCryptoPort {
  final decoded = <String, ContactControlPayload>{};

  @override
  Future<Result<Uint8List>> encodeContactControl(
    ContactControlPayload payload,
  ) async {
    final bytes = payload is MasterVerificationNoticeRecord
        ? Uint8List.fromList([
            ...'CPCTV001'.codeUnits,
            3,
            0,
            1,
            ...payload.signerUserId,
            ...payload.subjectUserId,
            ...payload.subjectMasterPublic,
            ...payload.signature,
            payload.replyRequested ? 1 : 0,
          ])
        : Uint8List.fromList([
            ...'CPCTV001'.codeUnits,
            switch (payload) {
              ContactEntries() => 1,
              BlockedPeers() => 2,
              ProtocolNoticeRecord() => 4,
              CarriedOverConfirmations() => 6,
              _ => 0,
            },
            decoded.length >> 8,
            decoded.length & 0xff,
          ]);
    decoded[protocolBytesToHex(bytes)] = payload;
    return Result.success(bytes);
  }

  @override
  Future<Result<ContactControlPayload>> decodeContactControl(
    Uint8List bytes,
  ) async => Result.success(decoded[protocolBytesToHex(bytes)]!);
}

final class _TestDeviceControls implements DeviceControlCryptoPort {
  final encoded = <DeviceControlEvent>[];

  @override
  Future<Result<Uint8List>> encodeDeviceControl(
    DeviceControlEvent event,
  ) async {
    encoded.add(event);
    return Result.success(
      Uint8List.fromList([...'CPDCV001'.codeUnits, encoded.length]),
    );
  }

  @override
  Future<Result<DeviceControlEvent>> decodeDeviceControl(
    Uint8List bytes,
  ) async => Result.success(encoded[bytes[8] - 1]);

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _PeerRemote implements PeerIdentityRemotePort {
  _PeerRemote({required this.identity, required this.deviceId});

  PeerIdentityPublic identity;
  final String deviceId;
  var fetches = 0;

  @override
  Future<Result<PeerIdentityRefresh>> fetchIdentity({
    required String userId,
    String? etag,
  }) async {
    fetches += 1;
    return Result.success(
      PeerIdentityUpdated(identity: identity, etag: '"id-$fetches"'),
    );
  }

  @override
  Future<Result<PeerDeviceRefresh>> fetchDevices({
    required String userId,
    String? etag,
  }) async => Result.success(
    PeerDevicesUpdated(
      devices: [
        PeerPublicDevice(
          deviceId: deviceId,
          identityPublic: _fill(0x25, 64),
          registrationId: 1,
          crossSignature: _fill(0x26, 64),
          bundleVersion: 1,
        ),
      ],
      logHeadSequence: 0,
      etag: '"dev-1"',
    ),
  );

  @override
  Future<Result<PeerDeviceLogPage>> fetchDeviceLog({
    required String userId,
    int? after,
  }) async => Result.success(
    PeerDeviceLogPage(
      records: after == null
          ? [
              PeerDeviceLogRecord(
                sequence: 0,
                blob: Uint8List.fromList([0, identity.version]),
              ),
            ]
          : const [],
      hasMore: false,
      headSequence: 0,
    ),
  );

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _Senders implements PairwiseLiveDeviceResolverPort {
  _Senders(this.devices);
  final Map<String, String> devices;

  @override
  Future<Result<List<VerifiedPairwiseLiveDevice>>> resolveVerifiedLiveDevices(
    String userId,
  ) async => Result.success([
    liveDevice(userId, devices[userId.toLowerCase()] ?? localDeviceId),
  ]);

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _HistoryLocal implements LinkedDeviceLocalPort {
  const _HistoryLocal();

  @override
  Future<Result<GlobalSecurityState>> readGlobalSecurityState() async =>
      const Result.success(GlobalSecurityState.normal);

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _UnusedApplicationProtocol implements ApplicationProtocolPort {
  const _UnusedApplicationProtocol();

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _UnusedDeviceControls implements DeviceControlCryptoPort {
  const _UnusedDeviceControls();

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _UnusedConversations
    implements ApplicationConversationResolverPort {
  const _UnusedConversations();

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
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
