import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

const _ownId = '00000000-0000-0000-0000-000000000001';
const _deviceId = '00000000-0000-0000-0000-000000000011';
const _verifiedPeerId = '00000000-0000-0000-0000-000000000099';

Uint8List _fill(int byte, int length) =>
    Uint8List.fromList(List<int>.filled(length, byte));

Uint8List _sig({
  required Uint8List signerUserId,
  required Uint8List signerSigningPub,
  required Uint8List subjectUserId,
  required Uint8List masterPub,
}) {
  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    out[i] = signerUserId[i] ^ subjectUserId[i];
  }
  for (var i = 0; i < 32; i++) {
    out[16 + i] = signerSigningPub[i] ^ masterPub[i];
    out[48 + (i % 16)] ^= masterPub[i];
  }
  return out;
}

Uint8List _identityPackageBytes({
  required Uint8List userId,
  required Uint8List masterPub,
  required Uint8List userSigningPub,
}) {
  final builder = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(userId)
    ..add(masterPub)
    ..add(_fill(0x31, 32))
    ..add(userSigningPub)
    ..add(_fill(0x41, 64))
    ..add([0, 0])
    ..add([0, 0, 0, 0])
    ..add(_fill(0x51, 96));
  return builder.toBytes();
}

Future<void> _seedLocalIdentity(
  LocalDatabase db, {
  required Uint8List masterPub,
  required Uint8List userSigningPub,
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
  await db
      .into(db.secureSecrets)
      .insertOnConflictUpdate(
        SecureSecretsCompanion.insert(
          secretId: 'account-cross-signing-state-v1',
          kind: 1,
          wrappedCiphertextOrOpaqueHandle: _identityPackageBytes(
            userId: protocolUuidBytes(_ownId),
            masterPub: masterPub,
            userSigningPub: userSigningPub,
          ),
          formatVersion: 1,
        ),
      );
}

ContactTrustRecord _verifiedTrust(
  String userId, {
  required Uint8List peerMaster,
  required Uint8List peerSigningPub,
  required Uint8List ownSigningPub,
}) => ContactTrustRecord(
  userId: userId,
  state: ContactTrustState.verified,
  identity: PeerIdentityPublic(
    masterPublic: peerMaster,
    selfSigningPublic: _fill(0x21, 32),
    userSigningPublic: peerSigningPub,
    masterSignature: _fill(0x22, 64),
    version: 1,
  ),
  confirmedMasterPublic: peerMaster,
  attestation: UserSigningAttestation(
    _sig(
      signerUserId: protocolUuidBytes(_ownId),
      signerSigningPub: ownSigningPub,
      subjectUserId: protocolUuidBytes(userId),
      masterPub: peerMaster,
    ),
  ),
  etag: '"etag-$userId"',
  logHeadSequence: 1,
  logHeadHash: _fill(0x23, 32),
);

void main() {
  test('idempotent duplicate notice bytes and snapshot flag clearing', () async {
    final db = LocalDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    var now = DateTime.utc(2026, 6, 1, 12);
    final repo = DriftContactRepository(db, clock: () => now);
    final master = _fill(0xaa, 32);
    final sig = _fill(0xbb, 64);
    final raw = Uint8List.fromList([140, ...List<int>.filled(139, 7)]);

    await repo.storeVerificationClaim(
      PeerVerificationClaim(
        peerUserId: _verifiedPeerId,
        signerUserId: _verifiedPeerId,
        subjectMasterPublic: master,
        signature: sig,
        rawNoticeBytes: raw,
        replyRequested: true,
        receivedAtMs: now.millisecondsSinceEpoch,
        fromSnapshot: true,
      ),
    );
    now = now.add(const Duration(days: 5));
    // Identical bytes from snapshot again: no timestamp change.
    await repo.storeVerificationClaim(
      PeerVerificationClaim(
        peerUserId: _verifiedPeerId,
        signerUserId: _verifiedPeerId,
        subjectMasterPublic: master,
        signature: sig,
        rawNoticeBytes: raw,
        replyRequested: true,
        receivedAtMs: now.millisecondsSinceEpoch,
        fromSnapshot: true,
      ),
    );
    var stored = (await repo.readVerificationClaim(_verifiedPeerId))!;
    expect(stored.fromSnapshot, isTrue);
    expect(
      stored.receivedAtMs,
      DateTime.utc(2026, 6, 1, 12).millisecondsSinceEpoch,
    );

    // Live notice with identical bytes clears fromSnapshot without changing receivedAtMs.
    await repo.storeVerificationClaim(
      PeerVerificationClaim(
        peerUserId: _verifiedPeerId,
        signerUserId: _verifiedPeerId,
        subjectMasterPublic: master,
        signature: sig,
        rawNoticeBytes: raw,
        replyRequested: true,
        receivedAtMs: now.millisecondsSinceEpoch,
        fromSnapshot: false,
      ),
    );
    stored = (await repo.readVerificationClaim(_verifiedPeerId))!;
    expect(stored.fromSnapshot, isFalse);
    expect(
      stored.receivedAtMs,
      DateTime.utc(2026, 6, 1, 12).millisecondsSinceEpoch,
    );
  });

  test(
    '64-unauthenticated-claim cap evicts oldest while preserving authentic claims',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ownMaster = _fill(0xa1, 32);
      final ownSigning = _fill(0xa2, 32);
      final peerMaster = _fill(0xb1, 32);
      final peerSigning = _fill(0xb2, 32);
      await _seedLocalIdentity(
        db,
        masterPub: ownMaster,
        userSigningPub: ownSigning,
      );

      final now = DateTime.utc(2026, 6, 1);
      final repo = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
      );

      await repo.writeTrust(
        _verifiedTrust(
          _verifiedPeerId,
          peerMaster: peerMaster,
          peerSigningPub: peerSigning,
          ownSigningPub: ownSigning,
        ),
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          peerUserId: _verifiedPeerId,
          signerUserId: _verifiedPeerId,
          subjectMasterPublic: ownMaster,
          signature: _sig(
            signerUserId: protocolUuidBytes(_verifiedPeerId),
            signerSigningPub: peerSigning,
            subjectUserId: protocolUuidBytes(_ownId),
            masterPub: ownMaster,
          ),
          rawNoticeBytes: Uint8List(140)..[0] = 0xfe,
          replyRequested: false,
          receivedAtMs: now.millisecondsSinceEpoch,
        ),
      );

      for (var index = 1; index <= 65; index++) {
        final hexTail = index.toRadixString(16).padLeft(4, '0');
        final id = '00000000-0000-0000-0000-00000001$hexTail';
        await repo.storeVerificationClaim(
          PeerVerificationClaim(
            peerUserId: id,
            signerUserId: id,
            subjectMasterPublic: ownMaster,
            signature: _fill(index & 0xff, 64),
            rawNoticeBytes: Uint8List(140)
              ..[0] = index & 0xff
              ..[1] = (index >> 8) & 0xff,
            replyRequested: true,
            receivedAtMs: now.millisecondsSinceEpoch + index,
          ),
        );
      }

      // Authentic claim is retained even though it had the earliest timestamp,
      // while the oldest unauthenticated claim (index 1) is evicted to stay at 64.
      expect(await repo.readVerificationClaim(_verifiedPeerId), isNotNull);
      expect(
        await repo.readVerificationClaim(
          '00000000-0000-0000-0000-000000010001',
        ),
        isNull,
      );
      expect(
        await repo.readVerificationClaim(
          '00000000-0000-0000-0000-000000010002',
        ),
        isNotNull,
      );
      final all = await repo.readAllVerificationClaims();
      expect(all, hasLength(65));
    },
  );

  test(
    '30-day expiry prunes unauthenticated claims reactively and preserves authentic claims',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ownMaster = _fill(0xa1, 32);
      final ownSigning = _fill(0xa2, 32);
      final peerMaster = _fill(0xb1, 32);
      final peerSigning = _fill(0xb2, 32);
      const unverifiedPeer = '00000000-0000-0000-0000-000000000055';
      await _seedLocalIdentity(
        db,
        masterPub: ownMaster,
        userSigningPub: ownSigning,
      );

      var now = DateTime.utc(2026, 6, 1);
      final repo = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
      );
      await repo.saveLocalContact(
        userId: unverifiedPeer,
        username: 'bob_unverified',
        localDeviceId: _deviceId,
        ownUserId: _ownId,
      );
      await repo.writeTrust(
        _verifiedTrust(
          _verifiedPeerId,
          peerMaster: peerMaster,
          peerSigningPub: peerSigning,
          ownSigningPub: ownSigning,
        ),
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          peerUserId: _verifiedPeerId,
          signerUserId: _verifiedPeerId,
          subjectMasterPublic: ownMaster,
          signature: _sig(
            signerUserId: protocolUuidBytes(_verifiedPeerId),
            signerSigningPub: peerSigning,
            subjectUserId: protocolUuidBytes(_ownId),
            masterPub: ownMaster,
          ),
          rawNoticeBytes: Uint8List(140)..[0] = 1,
          replyRequested: false,
          receivedAtMs: now.millisecondsSinceEpoch,
        ),
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          peerUserId: unverifiedPeer,
          signerUserId: unverifiedPeer,
          subjectMasterPublic: ownMaster,
          signature: _fill(9, 64),
          rawNoticeBytes: Uint8List(140)..[0] = 2,
          replyRequested: true,
          receivedAtMs: now.millisecondsSinceEpoch,
        ),
      );

      now = now.add(const Duration(days: 29, hours: 23));
      expect(
        (await repo.watchContact(unverifiedPeer).first)!.directTrustState,
        DirectConversationTrustState.peerSaysVerified,
      );

      now = now.add(const Duration(hours: 1));
      expect(
        (await repo.watchContact(unverifiedPeer).first)!.directTrustState,
        DirectConversationTrustState.unverified,
      );
      final pruned = await repo.pruneExpiredUnauthenticatedClaims();
      expect(pruned, 1);
      expect(await repo.readVerificationClaim(unverifiedPeer), isNull);
      expect(await repo.readVerificationClaim(_verifiedPeerId), isNotNull);
    },
  );

  test(
    'UTC-day notice quota, kind-4 version, carried-over persistence, and own key change',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ownMaster = _fill(0xa1, 32);
      final ownSigning = _fill(0xa2, 32);
      final newOwnMaster = _fill(0xc1, 32);
      final newOwnSigning = _fill(0xc2, 32);
      final peerMaster = _fill(0xb1, 32);
      final peerSigning = _fill(0xb2, 32);
      await _seedLocalIdentity(
        db,
        masterPub: ownMaster,
        userSigningPub: ownSigning,
      );

      var now = DateTime.utc(2026, 6, 1, 23, 50);
      final repo = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
      );

      await repo.writeTrust(
        _verifiedTrust(
          _verifiedPeerId,
          peerMaster: peerMaster,
          peerSigningPub: peerSigning,
          ownSigningPub: ownSigning,
        ),
      );
      await repo.storeCarriedOverConfirmations([
        CarriedOverConfirmation(
          peerUserId: _verifiedPeerId,
          peerMasterPublic: peerMaster,
          ownMasterPublic: ownMaster,
        ),
      ]);
      await repo.recordDailyNoticeSent(
        peerUserId: _verifiedPeerId,
        utcDay: MutualVerificationPolicy.utcDayOf(now),
      );
      await repo.recordProtocolNoticeVersion(
        peerUserId: _verifiedPeerId,
        version: 4,
      );

      var projection = (await repo.watchContact(_verifiedPeerId).first)!;
      expect(projection.directTrustState, DirectConversationTrustState.mutual);
      expect(projection.isMutual, isTrue);
      expect(projection.canNotifyAgainToday, isFalse);
      expect(projection.peerProtocolNoticeVersion, 4);

      // Next UTC day resets daily quota while keeping kind-4 version.
      now = now.add(const Duration(minutes: 15));
      projection = (await repo.watchContact(_verifiedPeerId).first)!;
      expect(projection.canNotifyAgainToday, isTrue);
      expect(projection.peerProtocolNoticeVersion, 4);

      // Own master key rotation invalidates own attestation -> drops verified & mutual -> unverified.
      await _seedLocalIdentity(
        db,
        masterPub: newOwnMaster,
        userSigningPub: newOwnSigning,
      );
      projection = (await repo.watchContact(_verifiedPeerId).first)!;
      expect(projection.trustState, ContactTrustState.unverified);
      expect(
        projection.directTrustState,
        DirectConversationTrustState.unverified,
      );

      // Master key changed cleanup removes stale carried-over confirmation.
      await _seedLocalIdentity(
        db,
        masterPub: ownMaster,
        userSigningPub: ownSigning,
      );
      await repo.writeTrust(
        _verifiedTrust(
          _verifiedPeerId,
          peerMaster: peerMaster,
          peerSigningPub: peerSigning,
          ownSigningPub: ownSigning,
        ).copyWith(state: ContactTrustState.masterKeyChanged),
      );
      expect(await repo.readCarriedOverConfirmation(_verifiedPeerId), isNull);
      expect(
        (await repo.watchContact(_verifiedPeerId).first)!.directTrustState,
        DirectConversationTrustState.keyChanged,
      );
    },
  );
}

final class _DeterministicCrypto implements IdentityCryptoPort {
  const _DeterministicCrypto();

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
      signerUserId: signerUserId,
      signerSigningPub: signerUserSigningPublic,
      subjectUserId: peerUserId,
      masterPub: peerMasterPublic,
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
