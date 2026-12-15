import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_evidence.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

const _ownId = '00000000-0000-0000-0000-000000000001';
const _otherOwnId = '00000000-0000-0000-0000-000000000002';
const _deviceId = '00000000-0000-0000-0000-000000000011';
const _verifiedPeerId = '00000000-0000-0000-0000-000000000099';
const _secondPeerId = '00000000-0000-0000-0000-000000000098';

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
  String userId = _ownId,
  required Uint8List masterPub,
  required Uint8List userSigningPub,
}) async {
  await db
      .into(db.accountSessions)
      .insertOnConflictUpdate(
        AccountSessionsCompanion.insert(
          singletonId: const Value(1),
          userIdCiphertext: Uint8List.fromList(utf8.encode(userId)),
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
            userId: protocolUuidBytes(userId),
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
    final master = _fill(0xaa, 32);
    await _seedLocalIdentity(
      db,
      masterPub: master,
      userSigningPub: _fill(0xa2, 32),
    );
    final repo = DriftContactRepository(db, clock: () => now);
    final sig = _fill(0xbb, 64);
    final raw = encodeKind3VerificationNoticeBytes(
      MasterVerificationNoticeRecord(
        signerUserId: protocolUuidBytes(_verifiedPeerId),
        subjectUserId: protocolUuidBytes(_ownId),
        subjectMasterPublic: master,
        signature: sig,
        replyRequested: true,
      ),
    );

    await repo.storeVerificationClaim(
      PeerVerificationClaim(
        subjectUserId: _ownId,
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
        subjectUserId: _ownId,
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
        subjectUserId: _ownId,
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
      final authenticSig = _sig(
        signerUserId: protocolUuidBytes(_verifiedPeerId),
        signerSigningPub: peerSigning,
        subjectUserId: protocolUuidBytes(_ownId),
        masterPub: ownMaster,
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: _ownId,
          peerUserId: _verifiedPeerId,
          signerUserId: _verifiedPeerId,
          subjectMasterPublic: ownMaster,
          signature: authenticSig,
          rawNoticeBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(_verifiedPeerId),
              subjectUserId: protocolUuidBytes(_ownId),
              subjectMasterPublic: ownMaster,
              signature: authenticSig,
              replyRequested: false,
            ),
          ),
          replyRequested: false,
          receivedAtMs: now.millisecondsSinceEpoch,
        ),
      );

      for (var index = 1; index <= 65; index++) {
        final hexTail = index.toRadixString(16).padLeft(4, '0');
        final id = '00000000-0000-0000-0000-00000001$hexTail';
        final sig = _fill(index & 0xff, 64);
        await repo.storeVerificationClaim(
          PeerVerificationClaim(
            subjectUserId: _ownId,
            peerUserId: id,
            signerUserId: id,
            subjectMasterPublic: ownMaster,
            signature: sig,
            rawNoticeBytes: encodeKind3VerificationNoticeBytes(
              MasterVerificationNoticeRecord(
                signerUserId: protocolUuidBytes(id),
                subjectUserId: protocolUuidBytes(_ownId),
                subjectMasterPublic: ownMaster,
                signature: sig,
                replyRequested: true,
              ),
            ),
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
      final authenticClaimSig = _sig(
        signerUserId: protocolUuidBytes(_verifiedPeerId),
        signerSigningPub: peerSigning,
        subjectUserId: protocolUuidBytes(_ownId),
        masterPub: ownMaster,
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: _ownId,
          peerUserId: _verifiedPeerId,
          signerUserId: _verifiedPeerId,
          subjectMasterPublic: ownMaster,
          signature: authenticClaimSig,
          rawNoticeBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(_verifiedPeerId),
              subjectUserId: protocolUuidBytes(_ownId),
              subjectMasterPublic: ownMaster,
              signature: authenticClaimSig,
              replyRequested: false,
            ),
          ),
          replyRequested: false,
          receivedAtMs: now.millisecondsSinceEpoch,
        ),
      );
      final unverifiedSig = _fill(9, 64);
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: _ownId,
          peerUserId: unverifiedPeer,
          signerUserId: unverifiedPeer,
          subjectMasterPublic: ownMaster,
          signature: unverifiedSig,
          rawNoticeBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(unverifiedPeer),
              subjectUserId: protocolUuidBytes(_ownId),
              subjectMasterPublic: ownMaster,
              signature: unverifiedSig,
              replyRequested: true,
            ),
          ),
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

  test(
    'mixed-subject store isolates same-peer claims across accounts, preserves multi-peer claims, and never grants local verification from a peer claim alone',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final masterA = _fill(0xa1, 32);
      final signingA = _fill(0xa2, 32);
      final masterB = _fill(0xb1, 32);
      final signingB = _fill(0xb2, 32);
      final now = DateTime.utc(2026, 6, 1, 12);

      await _seedLocalIdentity(
        db,
        userId: _ownId,
        masterPub: masterA,
        userSigningPub: signingA,
      );
      final repo = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
      );
      await repo.saveLocalContact(
        userId: _verifiedPeerId,
        username: 'peer_one',
        localDeviceId: _deviceId,
        ownUserId: _ownId,
      );
      await repo.saveLocalContact(
        userId: _secondPeerId,
        username: 'peer_two',
        localDeviceId: _deviceId,
        ownUserId: _ownId,
      );

      final sigPeer1ForA = _fill(0x11, 64);
      final sigPeer2ForA = _fill(0x12, 64);
      final sigPeer1ForB = _fill(0x21, 64);

      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: _ownId,
          peerUserId: _verifiedPeerId,
          signerUserId: _verifiedPeerId,
          subjectMasterPublic: masterA,
          signature: sigPeer1ForA,
          rawNoticeBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(_verifiedPeerId),
              subjectUserId: protocolUuidBytes(_ownId),
              subjectMasterPublic: masterA,
              signature: sigPeer1ForA,
              replyRequested: true,
            ),
          ),
          replyRequested: true,
          receivedAtMs: now.millisecondsSinceEpoch,
        ),
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: _ownId,
          peerUserId: _secondPeerId,
          signerUserId: _secondPeerId,
          subjectMasterPublic: masterA,
          signature: sigPeer2ForA,
          rawNoticeBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(_secondPeerId),
              subjectUserId: protocolUuidBytes(_ownId),
              subjectMasterPublic: masterA,
              signature: sigPeer2ForA,
              replyRequested: false,
            ),
          ),
          replyRequested: false,
          receivedAtMs: now.millisecondsSinceEpoch + 1,
        ),
      );

      // Multi-peer claims for A are both preserved; peer claim alone never grants local verified trust.
      final aClaims = await repo.readAllVerificationClaims();
      expect(aClaims.map((c) => c.peerUserId).toSet(), {
        _secondPeerId,
        _verifiedPeerId,
      });
      final watchedAClaims = await repo.watchAllVerificationClaims().first;
      expect(watchedAClaims.map((c) => c.peerUserId).toSet(), {
        _secondPeerId,
        _verifiedPeerId,
      });
      final contact1AsA = (await repo.watchContact(_verifiedPeerId).first)!;
      expect(contact1AsA.trustState, ContactTrustState.unverified);
      expect(
        contact1AsA.directTrustState,
        DirectConversationTrustState.peerSaysVerified,
      );
      expect(contact1AsA.hasUnauthenticatedClaim, isTrue);

      // Also seed a claim for account B directly into the mixed-subject table
      // (simulating mixed-subject store before account switch to B).
      await db
          .into(db.peerVerificationClaims)
          .insert(
            PeerVerificationClaimsCompanion.insert(
              subjectUserId: _otherOwnId,
              peerUserId: _verifiedPeerId,
              signerUserId: _verifiedPeerId,
              subjectMasterPublic: masterB,
              signature: sigPeer1ForB,
              rawNoticeBytes: encodeKind3VerificationNoticeBytes(
                MasterVerificationNoticeRecord(
                  signerUserId: protocolUuidBytes(_verifiedPeerId),
                  subjectUserId: protocolUuidBytes(_otherOwnId),
                  subjectMasterPublic: masterB,
                  signature: sigPeer1ForB,
                  replyRequested: false,
                ),
              ),
              replyRequested: false,
              receivedAtMs: now.millisecondsSinceEpoch + 2,
            ),
          );

      // Switch local owner/session/identity to B.
      await _seedLocalIdentity(
        db,
        userId: _otherOwnId,
        masterPub: masterB,
        userSigningPub: signingB,
      );

      // Account B sees ONLY B's claim for peer1 and zero claims from A (never peer2).
      final bClaims = await repo.readAllVerificationClaims();
      expect(bClaims, hasLength(1));
      expect(bClaims.single.subjectUserId, _otherOwnId);
      expect(bClaims.single.peerUserId, _verifiedPeerId);
      expect(
        (await repo.watchAllVerificationClaims().first).map(
          (c) => (c.subjectUserId, c.peerUserId),
        ),
        [(_otherOwnId, _verifiedPeerId)],
      );
      expect(await repo.readVerificationClaim(_secondPeerId), isNull);
      expect(await repo.watchVerificationClaim(_secondPeerId).first, isNull);

      final peer2AsB = (await repo.watchContact(_secondPeerId).first)!;
      expect(
        peer2AsB.directTrustState,
        DirectConversationTrustState.unverified,
      );
      expect(peer2AsB.hasUnauthenticatedClaim, isFalse);

      // Deleting B's claim never deletes A's stored row for peer1.
      await repo.deleteVerificationClaim(_verifiedPeerId);
      expect(await repo.readVerificationClaim(_verifiedPeerId), isNull);
      await _seedLocalIdentity(
        db,
        userId: _ownId,
        masterPub: masterA,
        userSigningPub: signingA,
      );
      expect(
        (await repo.readVerificationClaim(_verifiedPeerId))?.subjectUserId,
        _ownId,
      );
    },
  );

  test(
    'rejects missing local key, wrong master key, wrong subject, and revoked stale writers/subscriptions',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final masterA = _fill(0xa1, 32);
      final signingA = _fill(0xa2, 32);
      final wrongMaster = _fill(0xcc, 32);
      final now = DateTime.utc(2026, 6, 1, 12);

      // 1. No local identity/key: store & read fail closed.
      final repo = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
      );
      final sig = _fill(0x51, 64);
      final validClaimA = PeerVerificationClaim(
        subjectUserId: _ownId,
        peerUserId: _verifiedPeerId,
        signerUserId: _verifiedPeerId,
        subjectMasterPublic: masterA,
        signature: sig,
        rawNoticeBytes: encodeKind3VerificationNoticeBytes(
          MasterVerificationNoticeRecord(
            signerUserId: protocolUuidBytes(_verifiedPeerId),
            subjectUserId: protocolUuidBytes(_ownId),
            subjectMasterPublic: masterA,
            signature: sig,
            replyRequested: false,
          ),
        ),
        replyRequested: false,
        receivedAtMs: now.millisecondsSinceEpoch,
      );
      await expectLater(
        repo.storeVerificationClaim(validClaimA),
        throwsStateError,
      );
      expect(await repo.readAllVerificationClaims(), isEmpty);

      // 2. Seed local identity for A with masterA; wrong master key or wrong subject is rejected.
      await _seedLocalIdentity(
        db,
        userId: _ownId,
        masterPub: masterA,
        userSigningPub: signingA,
      );
      await repo.storeVerificationClaim(validClaimA);
      expect(await repo.readAllVerificationClaims(), hasLength(1));

      await expectLater(
        repo.storeVerificationClaim(
          PeerVerificationClaim(
            subjectUserId: _ownId,
            peerUserId: _secondPeerId,
            signerUserId: _secondPeerId,
            subjectMasterPublic: wrongMaster,
            signature: sig,
            rawNoticeBytes: encodeKind3VerificationNoticeBytes(
              MasterVerificationNoticeRecord(
                signerUserId: protocolUuidBytes(_secondPeerId),
                subjectUserId: protocolUuidBytes(_ownId),
                subjectMasterPublic: wrongMaster,
                signature: sig,
                replyRequested: false,
              ),
            ),
            replyRequested: false,
            receivedAtMs: now.millisecondsSinceEpoch,
          ),
        ),
        throwsStateError,
      );
      await expectLater(
        repo.storeVerificationClaim(
          PeerVerificationClaim(
            subjectUserId: _otherOwnId,
            peerUserId: _secondPeerId,
            signerUserId: _secondPeerId,
            subjectMasterPublic: masterA,
            signature: sig,
            rawNoticeBytes: encodeKind3VerificationNoticeBytes(
              MasterVerificationNoticeRecord(
                signerUserId: protocolUuidBytes(_secondPeerId),
                subjectUserId: protocolUuidBytes(_otherOwnId),
                subjectMasterPublic: masterA,
                signature: sig,
                replyRequested: false,
              ),
            ),
            replyRequested: false,
            receivedAtMs: now.millisecondsSinceEpoch,
          ),
        ),
        throwsStateError,
      );

      // 3. Guarded writer/subscription rejects stale operations & emits empty once invalidated.
      var active = true;
      final invalidations = StreamController<void>.broadcast();
      addTearDown(invalidations.close);
      final guardedRepo = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
        ownershipGuard: ContactStoreOwnershipGuard(
          expectedOwnerUserId: _ownId,
          isActive: () => active,
          invalidationStream: invalidations.stream,
        ),
      );

      final emissions = <List<PeerVerificationClaim>>[];
      final sub = guardedRepo.watchAllVerificationClaims().listen(
        emissions.add,
      );
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(emissions.last, hasLength(1));

      // Simulate account switch / generation revocation.
      active = false;
      invalidations.add(null);
      await pumpEventQueue();
      expect(emissions.last, isEmpty);
      expect(await guardedRepo.readAllVerificationClaims(), isEmpty);
      await expectLater(
        guardedRepo.storeVerificationClaim(
          validClaimA.copyWith(fromSnapshot: true),
        ),
        throwsA(isA<ContactEvidenceUnavailable>()),
      );
      await expectLater(
        guardedRepo.deleteVerificationClaim(_verifiedPeerId),
        throwsA(isA<ContactEvidenceUnavailable>()),
      );

      // Existing stored row for A remains intact under restarted un-revoked store.
      final restarted = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
      );
      expect(await restarted.readAllVerificationClaims(), hasLength(1));
    },
  );

  test(
    'clearVerificationClaimReplyRequested preserves a newer claim and writeVerifiedTrustWithInitialNotice persists atomically with trust',
    () async {
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final ownMaster = _fill(0xaa, 32);
      final ownSigning = _fill(0xa2, 32);
      final peerMaster = _fill(0xbb, 32);
      final peerSigning = _fill(0xb2, 32);
      final now = DateTime.utc(2026, 6, 1, 12);
      await _seedLocalIdentity(
        db,
        masterPub: ownMaster,
        userSigningPub: ownSigning,
      );
      final repo = DriftContactRepository(
        db,
        crypto: const _DeterministicCrypto(),
        clock: () => now,
      );

      final sig1 = _sig(
        signerUserId: protocolUuidBytes(_verifiedPeerId),
        signerSigningPub: peerSigning,
        subjectUserId: protocolUuidBytes(_ownId),
        masterPub: ownMaster,
      );
      final raw1 = encodeKind3VerificationNoticeBytes(
        MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(_verifiedPeerId),
          subjectUserId: protocolUuidBytes(_ownId),
          subjectMasterPublic: ownMaster,
          signature: sig1,
          replyRequested: true,
        ),
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          peerUserId: _verifiedPeerId,
          signerUserId: _verifiedPeerId,
          subjectUserId: _ownId,
          subjectMasterPublic: ownMaster,
          signature: sig1,
          rawNoticeBytes: raw1,
          replyRequested: true,
          receivedAtMs: now.millisecondsSinceEpoch,
        ),
      );

      // Replace claim with newer rawNoticeBytes before clearing the captured old bytes.
      final sig2 = Uint8List.fromList(sig1)..[63] ^= 0xff;
      final raw2 = encodeKind3VerificationNoticeBytes(
        MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(_verifiedPeerId),
          subjectUserId: protocolUuidBytes(_ownId),
          subjectMasterPublic: ownMaster,
          signature: sig2,
          replyRequested: true,
        ),
      );
      await repo.storeVerificationClaim(
        PeerVerificationClaim(
          peerUserId: _verifiedPeerId,
          signerUserId: _verifiedPeerId,
          subjectUserId: _ownId,
          subjectMasterPublic: ownMaster,
          signature: sig2,
          rawNoticeBytes: raw2,
          replyRequested: true,
          receivedAtMs: now.millisecondsSinceEpoch + 1000,
        ),
      );

      // Conditional clear with old raw1 must leave newer claim's replyRequested intact.
      await repo.clearVerificationClaimReplyRequested(
        peerUserId: _verifiedPeerId,
        rawNoticeBytes: raw1,
        subjectUserId: _ownId,
      );
      expect(
        (await repo.readVerificationClaim(_verifiedPeerId))!.replyRequested,
        isTrue,
      );

      // Conditional clear with matching subject, peer, raw2 clears replyRequested.
      await repo.clearVerificationClaimReplyRequested(
        peerUserId: _verifiedPeerId,
        rawNoticeBytes: raw2,
        subjectUserId: _ownId,
      );
      expect(
        (await repo.readVerificationClaim(_verifiedPeerId))!.replyRequested,
        isFalse,
      );

      // Atomic trust + initial notice persistence survives same-key refresh and clears on key change.
      final trust = _verifiedTrust(
        _verifiedPeerId,
        peerMaster: peerMaster,
        peerSigningPub: peerSigning,
        ownSigningPub: ownSigning,
      );
      final written = await repo.writeVerifiedTrustWithInitialNotice(
        trust: trust,
        operationId: 'verify-notice:01',
        eventId: '01',
      );
      expect(written, isA<Success<PendingInitialVerificationNotice?>>());
      expect(
        (await repo.readPendingInitialVerificationNotice(
          _verifiedPeerId,
        ))!.operationId,
        'verify-notice:01',
      );

      // Refreshing trust with the same confirmedMasterPublic keeps the pending initial obligation.
      await repo.writeTrust(trust);
      expect(
        await repo.readPendingInitialVerificationNotice(_verifiedPeerId),
        isNotNull,
      );

      // Changing trust state to masterKeyChanged clears the stale obligation.
      await repo.writeTrust(
        trust.copyWith(state: ContactTrustState.masterKeyChanged),
      );
      expect(
        await repo.readPendingInitialVerificationNotice(_verifiedPeerId),
        isNull,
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
