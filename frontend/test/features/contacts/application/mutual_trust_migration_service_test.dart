import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/mutual_trust_migration_service.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_sync.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide BlockedPeers, CarriedOverConfirmations, ContactEntries;
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

const _ownId = '00000000-0000-0000-0000-000000000001';
const _deviceId = '00000000-0000-0000-0000-000000000011';
const _peerWithDmId = '00000000-0000-0000-0000-000000000002';
const _peerWithoutDmId = '00000000-0000-0000-0000-000000000003';
const _peerBadAttestationId = '00000000-0000-0000-0000-000000000004';
const _peerBlockedId = '00000000-0000-0000-0000-000000000005';
const _peerViaMessagesId = '00000000-0000-0000-0000-000000000006';

Uint8List _fill(int byte, int length) =>
    Uint8List.fromList(List<int>.filled(length, byte));

Uint8List _sig(Uint8List signerSigning, Uint8List peerId, Uint8List master) {
  final out = Uint8List(64);
  for (var i = 0; i < 32; i++) {
    out[i] = signerSigning[i] ^ master[i];
  }
  for (var i = 0; i < 16; i++) {
    out[32 + i] = peerId[i];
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
          userIdCiphertext: Uint8List.fromList(utf8.encode(_ownId)),
          deviceIdCiphertext: Value(Uint8List.fromList(utf8.encode(_deviceId))),
          scope: 1,
          tokenMetadataCiphertext: Uint8List(0),
          serverProfileCiphertext: Uint8List.fromList(utf8.encode('alice')),
        ),
      );
  final pkg = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(protocolUuidBytes(_ownId))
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

ContactTrustRecord _trust(
  String userId, {
  required Uint8List master,
  required Uint8List signing,
}) => ContactTrustRecord(
  userId: userId,
  state: ContactTrustState.verified,
  identity: PeerIdentityPublic(
    masterPublic: master,
    selfSigningPublic: _fill(0x21, 32),
    userSigningPublic: _fill(0x22, 32),
    masterSignature: _fill(0x23, 64),
    version: 1,
  ),
  confirmedMasterPublic: master,
  attestation: UserSigningAttestation(
    _sig(signing, protocolUuidBytes(userId), master),
  ),
  etag: '"etag-$userId"',
  logHeadSequence: 1,
  logHeadHash: _fill(0x24, 32),
);

String _directHex(String peerId) {
  final own = protocolUuidBytes(_ownId);
  final peer = protocolUuidBytes(peerId);
  final bytes = Uint8List(32);
  for (var i = 0; i < 16; i++) {
    final lo = own[i] < peer[i] ? own[i] : peer[i];
    final hi = own[i] < peer[i] ? peer[i] : own[i];
    bytes[i] = lo;
    bytes[16 + i] = hi;
  }
  return protocolBytesToHex(bytes);
}

void main() {
  test(
    '5.10 migration records carried-over only for verified peers with peer-authored DM events, stages notices and batches, and runs once',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ownMaster = _fill(0xa1, 32);
      final ownSigning = _fill(0xa2, 32);
      final dmMaster = _fill(0xb1, 32);
      final noDmMaster = _fill(0xb2, 32);
      final badMaster = _fill(0xb3, 32);
      final blockedMaster = _fill(0xb4, 32);
      final messagesMaster = _fill(0xb5, 32);
      await _seedIdentity(db, master: ownMaster, signing: ownSigning);

      final contacts = DriftContactRepository(db);
      final transport = DriftPairwiseTransportStore(db);
      final controlCrypto = _ControlCodec();
      final protocol = _Protocol();
      const identityCrypto = _Crypto();

      await contacts.saveLocalContact(
        userId: _peerWithDmId,
        username: 'peer_with_dm',
        localDeviceId: _deviceId,
        ownUserId: _ownId,
      );
      await contacts.saveLocalContact(
        userId: _peerWithoutDmId,
        username: 'peer_no_dm',
        localDeviceId: _deviceId,
        ownUserId: _ownId,
      );
      await contacts.setLocalBlock(
        userId: _peerBlockedId,
        blocked: true,
        localDeviceId: _deviceId,
        ownUserId: _ownId,
      );

      await contacts.writeTrust(
        _trust(_peerWithDmId, master: dmMaster, signing: ownSigning),
      );
      await contacts.writeTrust(
        _trust(_peerWithoutDmId, master: noDmMaster, signing: ownSigning),
      );
      await contacts.writeTrust(
        _trust(
          _peerBadAttestationId,
          master: badMaster,
          signing: _fill(0xff, 32),
        ),
      );
      await contacts.writeTrust(
        _trust(_peerBlockedId, master: blockedMaster, signing: ownSigning),
      );
      await contacts.writeTrust(
        _trust(_peerViaMessagesId, master: messagesMaster, signing: ownSigning),
      );

      // Peer A: committed peer-authored event in application_events (applyState = 0).
      await db
          .into(db.storedApplicationEvents)
          .insert(
            StoredApplicationEventsCompanion.insert(
              eventId: 'evt-peer-dm',
              conversationId: _directHex(_peerWithDmId),
              kind: 1,
              senderUserId: _peerWithDmId,
              senderDeviceId: '00000000-0000-0000-0000-000000000022',
              senderCounter: 1,
              createdMs: 1000,
              orderingMs: 1000,
              canonicalEvent: Uint8List(8),
              bodyProjection: Uint8List(4),
              applyState: 0,
            ),
          );

      // Peer B (no carried-over): only an OWN-authored DM event and a REJECTED peer event!
      await db
          .into(db.storedApplicationEvents)
          .insert(
            StoredApplicationEventsCompanion.insert(
              eventId: 'evt-own-only',
              conversationId: _directHex(_peerWithoutDmId),
              kind: 1,
              senderUserId: _ownId,
              senderDeviceId: _deviceId,
              senderCounter: 1,
              createdMs: 1000,
              orderingMs: 1000,
              canonicalEvent: Uint8List(8),
              bodyProjection: Uint8List(4),
              applyState: 0,
            ),
          );
      await db
          .into(db.storedApplicationEvents)
          .insert(
            StoredApplicationEventsCompanion.insert(
              eventId: 'evt-peer-rejected',
              conversationId: _directHex(_peerWithoutDmId),
              kind: 1,
              senderUserId: _peerWithoutDmId,
              senderDeviceId: '00000000-0000-0000-0000-000000000033',
              senderCounter: 1,
              createdMs: 1001,
              orderingMs: 1001,
              canonicalEvent: Uint8List(8),
              bodyProjection: Uint8List(4),
              applyState: 3,
            ),
          );

      // Peer E: peer-authored direct message materialized in messages table.
      final msgConvId = _directHex(_peerViaMessagesId);
      await db
          .into(db.conversations)
          .insert(
            ConversationsCompanion.insert(
              conversationId: msgConvId,
              kind: 1,
              listProjectionCiphertext: Uint8List(0),
              sortKey: 1,
              peerUserId: Value(_peerViaMessagesId),
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              messageId: 'msg-peer-e',
              conversationId: msgConvId,
              currentEventId: 'evt-msg-e',
              projectionCiphertext: Uint8List(4),
              status: 1,
              revision: 1,
              createdAt: DateTime.utc(2026, 6, 1),
              senderUserId: Value(_peerViaMessagesId),
              senderDeviceId: const Value(
                '00000000-0000-0000-0000-000000000066',
              ),
            ),
          );

      var directoryMigrationCalls = 0;
      final store = DriftMutualTrustMigrationStore(
        database: db,
        transport: transport,
        userId: _ownId,
        deviceId: _deviceId,
      );
      final service = MutualTrustMigrationService(
        runDirectoryMigration: () async {
          directoryMigrationCalls += 1;
          return const Result.success(null);
        },
        local: contacts,
        crypto: identityCrypto,
        applicationProtocol: protocol,
        controlCrypto: controlCrypto,
        ownUserId: _ownId,
        isMigrated: store.isMigrated,
        hasPeerAuthoredDirectEvent: store.hasPeerAuthoredDirectEvent,
        commitAtomically: store.commitAtomically,
      );

      final result = await service.run();
      expect(result, isA<Success<void>>());
      expect(directoryMigrationCalls, 1);
      expect(await store.isMigrated(), isTrue);

      // Carried-over created ONLY for peerWithDm and peerViaMessages.
      final carried = await contacts.readAllCarriedOverConfirmations();
      expect(carried.map((c) => c.peerUserId).toSet(), {
        _peerWithDmId,
        _peerViaMessagesId,
      });
      expect(
        await contacts.readCarriedOverConfirmation(_peerWithoutDmId),
        isNull,
      );
      expect(
        await contacts.readCarriedOverConfirmation(_peerBadAttestationId),
        isNull,
      );
      expect(
        await contacts.readCarriedOverConfirmation(_peerBlockedId),
        isNull,
      );

      // Inspect staged pending send preparations and payloads.
      final preps = await (db.select(
        db.pendingSendPreparations,
      )..orderBy([(row) => OrderingTerm.asc(row.operationId)])).get();
      final locals = {
        for (final app in await db.select(db.pairwiseLocalApplications).get())
          app.operationId: controlCrypto
              .decoded[protocolBytesToHex(app.openedOpaquePayload)]!,
      };

      final noticesByPeer = <String, MasterVerificationNoticeRecord>{};
      final ownKind1 = <ContactEntries>[];
      final ownKind6 = <CarriedOverConfirmations>[];
      for (final prep in preps) {
        final payload = locals[prep.operationId];
        if (payload is MasterVerificationNoticeRecord) {
          noticesByPeer[prep.peerUserId] = payload;
        } else if (payload is ContactEntries) {
          expect(prep.peerUserId, _ownId);
          ownKind1.add(payload);
        } else if (payload is CarriedOverConfirmations) {
          expect(prep.peerUserId, _ownId);
          ownKind6.add(payload);
        }
      }

      // Kind 3 notices: Peer A (replyRequested == false), Peer B (replyRequested == true),
      // Peer E (replyRequested == false); bad-attestation & blocked peers skipped.
      expect(noticesByPeer.keys.toSet(), {
        _peerWithDmId,
        _peerWithoutDmId,
        _peerViaMessagesId,
      });
      expect(noticesByPeer[_peerWithDmId]!.replyRequested, isFalse);
      expect(noticesByPeer[_peerWithoutDmId]!.replyRequested, isTrue);
      expect(noticesByPeer[_peerViaMessagesId]!.replyRequested, isFalse);

      // Own-device kind-1 and kind-6 batches queued after kind-3 notices.
      expect(ownKind1.single.records, hasLength(2));
      expect(
        ownKind6.single.records
            .map((r) => protocolUuidString(r.peerUserId))
            .toSet(),
        {_peerWithDmId, _peerViaMessagesId},
      );
      expect(
        preps.indexWhere(
          (p) => p.operationId.startsWith('mutual-migration:2-kind6:'),
        ),
        greaterThan(
          preps.lastIndexWhere(
            (p) => p.operationId.startsWith('mutual-migration:0-kind3:'),
          ),
        ),
      );

      // Re-running does nothing.
      final prepCount = preps.length;
      expect(await service.run(), isA<Success<void>>());
      expect(directoryMigrationCalls, 1);
      expect(
        await db.select(db.pendingSendPreparations).get(),
        hasLength(prepCount),
      );
    },
  );

  test(
    'directory migration failure aborts §5.10 without setting marker',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = DriftMutualTrustMigrationStore(
        database: db,
        transport: DriftPairwiseTransportStore(db),
        userId: _ownId,
        deviceId: _deviceId,
      );
      final service = MutualTrustMigrationService(
        runDirectoryMigration: () async => const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        ),
        local: DriftContactRepository(db),
        crypto: const _Crypto(),
        applicationProtocol: _Protocol(),
        controlCrypto: _ControlCodec(),
        ownUserId: _ownId,
        isMigrated: store.isMigrated,
        hasPeerAuthoredDirectEvent: store.hasPeerAuthoredDirectEvent,
        commitAtomically: store.commitAtomically,
      );

      expect(await service.run(), isA<FailureResult<void>>());
      expect(await store.isMigrated(), isFalse);
    },
  );
}

final class _Crypto implements IdentityCryptoPort {
  const _Crypto();

  @override
  Future<Result<void>> verifyUserAttestation({
    required Uint8List signerUserId,
    required Uint8List signerUserSigningPublic,
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
    required UserSigningAttestation attestation,
  }) async {
    final expected = _sig(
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
            payload is ContactEntries ? 1 : 6,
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

final class _Protocol implements ApplicationProtocolPort {
  var _next = 0;

  @override
  Future<Result<Uint8List>> deriveDirectConversationId({
    required Uint8List firstUserId,
    required Uint8List secondUserId,
  }) async {
    final bytes = Uint8List(32);
    for (var i = 0; i < 16; i++) {
      bytes[i] = firstUserId[i] < secondUserId[i]
          ? firstUserId[i]
          : secondUserId[i];
      bytes[16 + i] = firstUserId[i] < secondUserId[i]
          ? secondUserId[i]
          : firstUserId[i];
    }
    return Result.success(bytes);
  }

  @override
  Future<Result<Uint8List>> generateEventId() async {
    final out = Uint8List(16);
    ByteData.sublistView(out).setUint32(12, ++_next);
    return Result.success(out);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
