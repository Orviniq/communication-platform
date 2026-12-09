import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/native_profile_protection_adapter.dart';
import 'package:communication_platform/features/contacts/infrastructure/pairwise_profile_key_distribution_adapter.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/shared/infrastructure/crypto/crypto_core_runtime.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

String _id(int n) => '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
T _ok<T>(Result<T> r) {
  expect(r, isA<Success<T>>());
  return (r as Success<T>).value;
}

void registerProfileAdapterTests(
  CryptoCoreRuntime Function() runtime,
  DeviceKeyPackage Function(Uint8List) newDevice,
) {
  final owner = _id(1),
      device = _id(2),
      direct = _id(3),
      shared = _id(4),
      blocked = _id(5),
      removed = _id(6),
      unverified = _id(7),
      inactive = _id(8),
      groupOnly = _id(9);
  late LocalDatabase db;
  late DriftPairwiseTransportStore store;
  late _Trust contacts;
  late PairwiseProfileKeyDistributionAdapter distribution;
  const draft = ProfileDraft(displayName: 'Example', avatarSeed: 5);

  setUp(() {
    db = LocalDatabase(NativeDatabase.memory());
    store = DriftPairwiseTransportStore(db);
    contacts = _Trust();
    distribution = PairwiseProfileKeyDistributionAdapter(
      transport: store,
      contacts: contacts,
      crypto: runtime(),
      protocol: runtime(),
      ownUserId: owner,
      deviceId: device,
    );
  });
  tearDown(() => db.close());

  test(
    'a saved mutual contact triggers a grant while the account holds only the key',
    () async {
      await db
          .into(db.profileKeys)
          .insert(
            ProfileKeysCompanion.insert(
              ownerUserId: owner,
              profileVersion: 7,
              keyBytes: Uint8List(32),
            ),
          );
      final firstScan = Completer<void>();
      final subscription = distribution.watchGrants().listen((result) {
        expect(result, isA<Success<void>>());
        if (!firstScan.isCompleted) firstScan.complete();
      });
      try {
        await firstScan.future;
        contacts.mutual.add(direct);
        await db
            .into(db.contactEntries)
            .insert(
              ContactEntriesCompanion.insert(
                userId: direct,
                revision: 1,
                authorDeviceId: device,
                state: 1,
              ),
            );
        final queued = await db
            .select(db.pendingSendPreparations)
            .watch()
            .firstWhere((rows) => rows.isNotEmpty)
            .timeout(const Duration(seconds: 5));
        expect(queued.single.peerUserId == direct, isTrue);
        final operation = _ok(
          await store.readPreparedOperation(queued.single.operationId),
        )!;
        expect(
          _ok(
            await runtime().decodeProfilePublish(operation.openedLocalPayload),
          ).single.version,
          7,
        );
      } finally {
        await subscription.cancel();
      }
    },
  );

  test(
    'native profile adapter chains confirmed records and rejects the wrong signing key',
    () async {
      final package = newDevice(protocolUuidBytes(owner));
      final signer = ProfileSigner(
        deviceId: protocolUuidBytes(device),
        signingPublic: package.public.ikPub.sublist(0, 32),
      );
      await db
          .into(db.secureSecrets)
          .insert(
            SecureSecretsCompanion.insert(
              secretId: 'current-device-key-state-v1',
              kind: 0,
              formatVersion: 1,
              wrappedCiphertextOrOpaqueHandle: package.opaqueBytes,
            ),
          );
      final adapter = NativeProfileProtectionAdapter(
        transport: store,
        crypto: runtime(),
        maxDevicesPerUser: 4,
      );
      Uint8List previous = Uint8List(32);
      for (final version in [1, 2]) {
        final (blob, key, hash) = _ok(
          await adapter.seal(
            profile: draft,
            authorUserId: owner,
            authorDeviceId: device,
            revision: version,
          ),
        );
        final opened = _ok(
          await adapter.open(
            ciphertext: blob,
            ownerUserId: owner,
            liveSigners: [signer],
            key: key,
          ),
        );
        expect(opened.revision, version);
        expect(opened.draft.trimmedName == draft.trimmedName, isTrue);
        final verified = _ok(
          await runtime().openProfile(
            ownerId: protocolUuidBytes(owner),
            version: version,
            key: key.bytes,
            blob: blob.blob,
            liveSigners: [signer],
            maxDevicesPerUser: 4,
          ),
        );
        expect(_same(verified.previousHash, previous), isTrue);
        expect(
          await adapter.open(
            ciphertext: blob,
            ownerUserId: owner,
            liveSigners: [
              ProfileSigner(
                deviceId: signer.deviceId,
                signingPublic: Uint8List(32),
              ),
            ],
            key: key,
          ),
          isA<FailureResult<OpenedProfile>>(),
        );
        _ok(
          await distribution.publish(
            ownerUserId: owner,
            profileVersion: version,
            key: key,
            draft: draft,
            recordHash: hash,
          ),
        );
        previous = hash;
      }
    },
  );

  test(
    'profile audience queues own devices first and grants the exact current key only to eligible peers',
    () async {
      for (final peer in [direct, blocked, removed, unverified]) {
        await db
            .into(db.contactEntries)
            .insert(
              ContactEntriesCompanion.insert(
                userId: peer,
                revision: 1,
                authorDeviceId: device,
                state: peer == removed ? 0 : 1,
              ),
            );
      }
      contacts.mutual.addAll([direct, blocked, removed]);
      await db
          .into(db.blockedPeers)
          .insert(
            BlockedPeersCompanion.insert(
              userId: blocked,
              revision: 1,
              authorDeviceId: device,
              blocked: true,
            ),
          );
      final room = '10' * 32, group = 'af' * 32;
      final members = [
        for (final peer in [owner, direct, shared, blocked, inactive])
          {
            'user_id': peer,
            'role': peer == owner ? 0 : 2,
            'membership': peer == inactive ? 1 : 0,
          },
      ];
      final fields = {
        'members': members,
        'hash': '00' * 32,
        'revision': 1,
        'lifecycle': 0,
      };
      await db
          .into(db.groupStates)
          .insert(
            GroupStatesCompanion.insert(
              groupId: group,
              stateVersion: 1,
              controlProjectionCiphertext: utf8.encode(
                jsonEncode({
                  ...fields,
                  'group_id': group,
                  'members': [
                    ...members,
                    {'user_id': groupOnly, 'role': 2, 'membership': 0},
                  ],
                  'metadata': {'name': 'Test', 'description': ''},
                  'invite': 0,
                  'history': 1,
                }),
              ),
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );
      await db
          .into(db.roomStates)
          .insert(
            RoomStatesCompanion.insert(
              roomId: room,
              stateVersion: 1,
              controlProjectionCiphertext: utf8.encode(
                jsonEncode({...fields, 'room_id': room, 'name': 'Test'}),
              ),
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );
      final key = ProfileKeyMaterial(Uint8List(32)..[0] = 1);
      _ok(
        await distribution.publish(
          ownerUserId: owner,
          profileVersion: 1,
          key: key,
          recordHash: Uint8List(32)..[0] = 9,
          draft: draft,
        ),
      );
      final pending = await (db.select(db.pendingSendPreparations)).get();
      expect(pending.length, 4);
      final first = _ok(
        await DriftSyncStore(
          db,
        ).beginNextSendPreparation(now: DateTime.now().toUtc()),
      );
      expect(first?.peerUserId == owner, isTrue);
      final records = <String, ProfileKeyRecord>{};
      for (final p in pending) {
        final local = _ok(await store.readPreparedOperation(p.operationId))!;
        records[p.peerUserId] = _ok(
          await runtime().decodeProfilePublish(local.openedLocalPayload),
        ).single;
      }
      expect(records[owner]!.scope, ProfileKeyScope.own);
      expect(
        records[owner]!.audience.map(protocolUuidString).join() ==
            [direct, shared, groupOnly].join(),
        isTrue,
      );
      expect(records[direct]!.scope, ProfileKeyScope.direct);
      expect(records[shared]!.scope, ProfileKeyScope.groupOrRoom);
      expect(
        protocolBytesToHex(records[groupOnly]!.groupOrRoomId!) == group,
        isTrue,
      );
      expect(
        protocolBytesToHex(records[shared]!.groupOrRoomId!) == room,
        isTrue,
      );
      expect(
        _ok(await distribution.receive(ownerUserId: owner, profileVersion: 2)),
        isNull,
      );
      expect(
        _same(
          _ok(
            await distribution.receive(ownerUserId: owner, profileVersion: 1),
          )!.bytes,
          key.bytes,
        ),
        isTrue,
      );
      // Saving an eligible co-member keeps its current grant and route.
      contacts.mutual.add(shared);
      await db
          .into(db.contactEntries)
          .insert(
            ContactEntriesCompanion.insert(
              userId: shared,
              revision: 1,
              authorDeviceId: device,
              state: 1,
            ),
          );
      _ok(await distribution.grantCurrentKeyToPeerIfEligible(shared));
      _ok(await distribution.reconcileGrants());
      final sharedGrant = pending.singleWhere(
        (row) => row.peerUserId == shared,
      );
      expect(
        (await db.select(db.pendingSendPreparations).get())
            .where((row) => row.peerUserId == shared)
            .map((row) => row.operationId),
        [sharedGrant.operationId],
      );
      expect(
        await distribution.mayDeliver(sharedGrant.operationId, shared),
        isTrue,
      );

      // A sibling can hold the current key before it opens the profile blob.
      await db.delete(db.ownProfileStates).go();
      contacts.mutual.add(unverified);
      _ok(await distribution.grantCurrentKeyToPeerIfEligible(unverified));
      _ok(await distribution.grantCurrentKeyToPeerIfEligible(unverified));
      final grants = await (db.select(
        db.pendingSendPreparations,
      )..where((p) => p.peerUserId.equals(unverified))).get();
      expect(grants.length, 1);
      final granted = _ok(
        await store.readPreparedOperation(grants.single.operationId),
      )!;
      final record = _ok(
        await runtime().decodeProfilePublish(granted.openedLocalPayload),
      ).single;
      expect(record.version, 1);
      expect(_same(record.key, key.bytes), isTrue);
      expect(
        await distribution.mayDeliver(grants.single.operationId, unverified),
        isTrue,
      );
      contacts.mutual.remove(unverified);
      expect(
        await distribution.mayDeliver(grants.single.operationId, unverified),
        isFalse,
      );
    },
  );

  test(
    'native adapter exposes recordHash, accepts explicit previousHash, and preserves convergenceCount',
    () async {
      final package = newDevice(protocolUuidBytes(owner));
      final signer = ProfileSigner(
        deviceId: protocolUuidBytes(device),
        signingPublic: package.public.ikPub.sublist(0, 32),
      );
      await db
          .into(db.secureSecrets)
          .insert(
            SecureSecretsCompanion.insert(
              secretId: 'current-device-key-state-v1',
              kind: 0,
              formatVersion: 1,
              wrappedCiphertextOrOpaqueHandle: package.opaqueBytes,
            ),
          );
      final adapter = NativeProfileProtectionAdapter(
        transport: store,
        crypto: runtime(),
        maxDevicesPerUser: 4,
      );
      final (v1Blob, v1Key, v1Hash) = _ok(
        await adapter.seal(
          profile: draft,
          authorUserId: owner,
          authorDeviceId: device,
          revision: 1,
        ),
      );
      _ok(
        await distribution.publish(
          ownerUserId: owner,
          profileVersion: 1,
          key: v1Key,
          draft: draft,
          recordHash: v1Hash,
        ),
      );
      await (db.update(
        db.ownProfileStates,
      )..where((r) => r.singletonId.equals(1))).write(
        const OwnProfileStatesCompanion(
          convergenceUtcDay: Value(20400),
          convergenceCount: Value(3),
          pendingRotation: Value(true),
          pendingTargetVersion: Value(2),
        ),
      );

      final opened = _ok(
        await adapter.open(
          ciphertext: v1Blob,
          ownerUserId: owner,
          liveSigners: [signer],
          key: v1Key,
        ),
      );
      expect(opened.recordHash, isNotNull);
      expect(_same(opened.recordHash!, v1Hash), isTrue);

      // Simulate sibling device ahead at v2: sealing v3 with explicit previousHash succeeds.
      final (v3Blob, v3Key, v3Hash) = _ok(
        await adapter.seal(
          profile: draft,
          authorUserId: owner,
          authorDeviceId: device,
          revision: 3,
          previousHash: opened.recordHash,
        ),
      );
      final openedV3 = _ok(
        await adapter.open(
          ciphertext: v3Blob,
          ownerUserId: owner,
          liveSigners: [signer],
          key: v3Key,
        ),
      );
      expect(openedV3.revision, 3);
      expect(_same(openedV3.recordHash!, v3Hash), isTrue);

      _ok(
        await distribution.publish(
          ownerUserId: owner,
          profileVersion: 3,
          key: v3Key,
          draft: draft,
          recordHash: v3Hash,
        ),
      );
      final state = await db.select(db.ownProfileStates).getSingle();
      expect(state.profileVersion, 3);
      expect(state.convergenceUtcDay, 20400);
      expect(state.convergenceCount, 3);
      expect(state.pendingRotation, isFalse);
      expect(state.pendingTargetVersion, isNull);
    },
  );

  test(
    'native encodeProfileKeyBatch / decodeProfileKeyBatch round-trips CPCTV001 kind 5',
    () async {
      final batchBytes = _ok(
        await runtime().encodeProfileKeyBatch([
          ProfileKeyRecord(
            ownerId: protocolUuidBytes(owner),
            version: 4,
            key: Uint8List.fromList(List<int>.generate(32, (i) => i + 1)),
            scope: ProfileKeyScope.own,
            audience: [protocolUuidBytes(direct), protocolUuidBytes(shared)],
          ),
        ]),
      );
      expect(ProfileProtocolV1.matches(batchBytes), isTrue);
      final decoded = _ok(await runtime().decodeProfileKeyBatch(batchBytes));
      expect(decoded, hasLength(1));
      expect(decoded.single.version, 4);
      expect(decoded.single.scope, ProfileKeyScope.own);
      expect(decoded.single.audience.map(protocolUuidString).toList(), [
        direct,
        shared,
      ]);

      final zeroHashRejection = await runtime().openProfile(
        ownerId: protocolUuidBytes(owner),
        version: 2,
        key: Uint8List(32),
        blob: Uint8List(1024),
        liveSigners: const [],
        maxDevicesPerUser: 4,
      );
      expect(zeroHashRejection, isA<FailureResult<VerifiedAccountProfile>>());
    },
  );
}

bool _same(List<int> left, List<int> right) =>
    left.length == right.length &&
    left.indexed.every((p) => p.$2 == right[p.$1]);

final class _Trust implements ContactLocalPort {
  final mutual = <String>{};
  @override
  Future<DirectConversationTrustState> readDirectConversationTrustState(
    String peerUserId,
  ) async => mutual.contains(peerUserId)
      ? DirectConversationTrustState.mutual
      : DirectConversationTrustState.unverified;
  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}
