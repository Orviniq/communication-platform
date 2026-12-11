import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart'
    show
        BlockedPeerRecord,
        ContactControlFormatException,
        ContactControlProtocolV1,
        ContactEntryRecord,
        ContactEntries;
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/legacy_directory_migration_service.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_sync.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/devices/infrastructure/drift_linked_device_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide ContactEntries, BlockedPeers;
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/contact_control_harness.dart';
import '../../../support/device_projection_fixtures.dart';

void main() {
  late LocalDatabase database;
  late DriftContactRepository repository;

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    repository = DriftContactRepository(database);
  });

  tearDown(() => database.close());

  Future<List<String>> cachedIds() async =>
      ((await repository.readDevices(_own) as Success<List<PeerPublicDevice>>)
              .value)
          .map((d) => d.deviceId)
          .toList();

  test(
    'only proven legacy placeholders of the active account are skipped',
    () async {
      await seedDeviceSession(database, _own, _device);
      await repository.replaceDevices(_own, [cachedDevice(_device)]);
      for (final (id, listed) in [(_extra, true), (_gone, false)]) {
        await database
            .into(database.devices)
            .insert(
              DevicesCompanion.insert(
                deviceId: id,
                userId: _own,
                publicBundle: Value(Uint8List(0)),
                revocationState: 0,
                ownerListing: Value(listed),
                createdDate: const Value('2026-10-01'),
                etagCiphertext: Value(utf8.encode('"old"')),
              ),
            );
      }
      expect(await cachedIds(), [_device]);
      final retired = database.update(database.devices)
        ..where((d) => d.deviceId.equals(_gone));
      Future<void> expectCorrupt(String user) async {
        expect(
          await repository.readDevices(user),
          isA<FailureResult<List<PeerPublicDevice>>>().having(
            (r) => r.failure,
            'failure',
            const SecurityFailure(SecurityFailureKind.integrityCheckFailed),
          ),
        );
      }

      await database.ensureUserAnchor(_peer);
      await retired.write(const DevicesCompanion(userId: Value(_peer)));
      await expectCorrupt(_peer);
      await retired.write(
        const DevicesCompanion(userId: Value(_own), bundleVersion: Value(2)),
      );
      await expectCorrupt(_own);
      await retired.write(
        const DevicesCompanion(
          bundleVersion: Value(null),
          etagCiphertext: Value(null),
        ),
      );
      await expectCorrupt(_own);
      await retired.write(
        DevicesCompanion(publicBundle: Value(Uint8List.fromList([255]))),
      );
      await expectCorrupt(_own);
    },
  );

  for (final listingFirst in [true, false]) {
    test(
      'independent listing and contact snapshots, listingFirst=$listingFirst',
      () async {
        await seedDeviceSession(database, _own, _device);
        final linked = DriftLinkedDeviceRepository(database);
        Future<void> list(List<String> ids) async {
          expect(
            await linked.replaceOwnDevices(
              userId: _own,
              etag: '"list"',
              devices: [
                for (final id in ids) listedDevice(id, current: id == _device),
              ],
            ),
            isA<Success<void>>(),
          );
        }

        Future<void> verify(List<String> ids) => database.writeTransaction(
          () => repository.applyOwnDeviceVerificationInsideTransaction(
            trust: _verifiedTrust(_own),
            devices: [for (final id in ids) cachedDevice(id)],
          ),
        );
        for (final (listing, contacts) in <(List<String>, List<String>)>[
          ([_device, _extra], [_device, _other]),
          ([_extra], [_other]),
          ([], [_other]),
          ([_device, _extra], []),
          ([], []),
        ]) {
          if (listingFirst) {
            await list(listing);
            await verify(contacts);
          } else {
            await verify(contacts);
            await list(listing);
          }
          expect(await cachedIds(), unorderedEquals(contacts));
          expect(
            (await linked.watchOwnDevices(_own).first).map((d) => d.deviceId),
            unorderedEquals(listing),
          );
          expect(
            (await database.select(database.devices).get())
                .where((d) => d.isCurrentDevice)
                .map((d) => d.deviceId),
            listing.contains(_device) ? [_device] : isEmpty,
          );
        }
      },
    );
  }

  test('a foreign ID rolls back each writer and its earlier rows', () async {
    await repository.replaceDevices(_peer, [cachedDevice(_gone)]);
    await repository.replaceDevices(_own, [cachedDevice(_device)]);
    final linked = DriftLinkedDeviceRepository(database);
    expect(
      await linked.replaceOwnDevices(
        userId: _own,
        etag: '"before"',
        devices: [listedDevice(_device, current: true)],
      ),
      isA<Success<void>>(),
    );
    expect(
      await repository.replaceDevices(_own, [
        cachedDevice(_other),
        cachedDevice(_gone),
      ]),
      isA<FailureResult<void>>(),
    );
    expect(
      await linked.replaceOwnDevices(
        userId: _own,
        etag: '"after"',
        devices: [listedDevice(_extra), listedDevice(_gone)],
      ),
      isA<FailureResult<void>>(),
    );
    expect(await cachedIds(), [_device]);
    expect(
      (await database.select(database.devices).get()).map(
        (d) => (d.deviceId, d.userId),
      ),
      unorderedEquals([(_gone, _peer), (_device, _own)]),
    );
    expect((await linked.watchOwnDevices(_own).first).single.deviceId, _device);
    expect(
      (await linked.readOwnDevicesEtag(_own) as Success<String?>).value,
      '"before"',
    );
  });

  test(
    'offline cache never presents a profile ahead of verified identity proof',
    () async {
      const user = DirectoryUser(userId: _peer, username: 'backend_username');
      await _save(repository, user.userId, user.username);
      await repository.writeProfile(
        user.userId,
        ProfileCiphertext(blob: Uint8List(1024), version: 1),
        const AuthenticatedProfile(
          displayName: 'Authenticated Name',
          avatarSeed: 7,
          version: 1,
          authorDeviceId: 'device',
        ),
      );

      var projection =
          (await repository.watchContacts(ownUserId: _own).first).single;
      expect(projection.presentationName, user.username);
      expect(projection.authenticatedAvatarSeed, isNull);

      await repository.writeTrust(
        ContactTrustRecord(
          userId: user.userId,
          state: ContactTrustState.verified,
        ),
      );
      projection =
          (await repository.watchContacts(ownUserId: _own).first).single;
      expect(projection.presentationName, user.username);
      expect(projection.trustState, ContactTrustState.identityUnavailable);

      final identity = PeerIdentityPublic(
        masterPublic: _bytes(32, 1),
        selfSigningPublic: _bytes(32, 2),
        userSigningPublic: _bytes(32, 3),
        masterSignature: _bytes(64, 4),
        version: 1,
      );
      await repository.writeTrust(
        ContactTrustRecord(
          userId: user.userId,
          state: ContactTrustState.verified,
          identity: identity,
          confirmedMasterPublic: identity.masterPublic,
          attestation: UserSigningAttestation(_bytes(64, 5)),
          etag: '"devices"',
          logHeadSequence: 0,
          logHeadHash: _bytes(32, 6),
        ),
      );
      projection =
          (await repository.watchContacts(ownUserId: _own).first).single;
      expect(projection.presentationName, 'Authenticated Name');
      expect(projection.authenticatedAvatarSeed, 7);
      expect(projection.trustState, ContactTrustState.verified);
    },
  );

  test(
    'registers compare revision and unsigned UUID bytes independently',
    () async {
      final low = protocolUuidBytes('00000000-0000-0000-8000-0000000000ff');
      final high = protocolUuidBytes('00000000-0000-0000-ff00-000000000000');
      ContactEntryRecord contact(
        int revision,
        Uint8List author,
        String username,
      ) => ContactEntryRecord(
        targetUserId: protocolUuidBytes(_peer),
        revision: revision,
        authorDeviceId: author,
        present: true,
        username: username,
      );
      BlockedPeerRecord block(
        int revision,
        Uint8List author, {
        required bool blocked,
      }) => BlockedPeerRecord(
        targetUserId: protocolUuidBytes(_peer),
        revision: revision,
        authorDeviceId: author,
        blocked: blocked,
      );
      await database.writeTransaction(() async {
        await repository.applyContactEntryRecordsInsideTransaction([
          contact(3, low, 'lower'),
          contact(3, high, 'winner'),
          contact(3, high, 'ignored_duplicate'),
          contact(3, low, 'ignored_lower'),
          contact(2, high, 'older_revision'),
        ], ownUserId: _own);
        await repository.applyBlockedPeerRecordsInsideTransaction([
          block(2, low, blocked: false),
          block(2, high, blocked: true),
          block(2, high, blocked: false),
          block(2, low, blocked: false),
          block(1, high, blocked: false),
        ], ownUserId: _own);
      });
      final contactWinner = (await repository.readAllContactEntries()).single;
      expect(contactWinner.username, 'winner');
      expect(contactWinner.authorDeviceId, high);
      final blockWinner = (await repository.readAllBlockedPeers()).single;
      expect(blockWinner.blocked, isTrue);
      expect(blockWinner.authorDeviceId, high);
      final saved =
          (await repository.watchContacts(ownUserId: _own).first).single;
      expect(saved.isBlocked, isTrue);
      expect(saved.isSavedContact, isTrue);

      await repository.applyContactEntryRecordsInsideTransaction([
        contact(4, low, 'new_revision'),
      ], ownUserId: _own);
      await repository.applyBlockedPeerRecordsInsideTransaction([
        block(3, low, blocked: false),
      ], ownUserId: _own);
      expect(
        (await repository.readContactEntry(_peer))!.username,
        'new_revision',
      );
      expect((await repository.readBlockedPeer(_peer))!.blocked, isFalse);
    },
  );

  test(
    'local writes serialize revisions and removal clears only the label',
    () async {
      final writes = await Future.wait([
        _save(repository, _peer, 'first_name'),
        _save(repository, _peer, 'second_name'),
      ]);
      expect(
        writes.map(
          (result) => (result as Success<ContactEntryRecord>).value.revision,
        ),
        unorderedEquals([1, 2]),
      );
      final block = await repository.setLocalBlock(
        userId: _peer,
        blocked: true,
        localDeviceId: _device,
        ownUserId: _own,
      );
      expect((block as Success<BlockedPeerRecord>).value.revision, 1);
      final removed = await repository.removeLocalContact(
        userId: _peer,
        localDeviceId: _device.toUpperCase(),
        ownUserId: _own,
      );
      final record = (removed as Success<ContactEntryRecord>).value;
      expect(record.revision, 3);
      expect(record.present, isFalse);
      expect(record.username, isEmpty);
      final row = await database.select(database.contactEntries).getSingle();
      expect(row.username, isNull);
      expect(row.authorDeviceId, _device);
      expect(await repository.watchContacts(ownUserId: _own).first, isEmpty);
      final peer = (await repository.watchContact(_peer).first)!;
      expect(peer.isSavedContact, isFalse);
      expect(peer.isBlocked, isTrue);
      expect(peer.presentationName, isEmpty);
      expect(await database.select(database.users).get(), isEmpty);
    },
  );

  test('both registers reject local writes at the uint32 ceiling', () async {
    const max = ContactControlProtocolV1.maximumUint32Revision;
    await repository.applyContactEntryRecordsInsideTransaction([
      _entry(_peer, max - 1),
    ], ownUserId: _own);
    await repository.applyBlockedPeerRecordsInsideTransaction([
      _block(_peer, max - 1),
    ], ownUserId: _own);
    final lastSave = await _save(repository, _peer, 'at_max');
    expect((lastSave as Success<ContactEntryRecord>).value.revision, max);
    final lastBlock = await repository.setLocalBlock(
      userId: _peer,
      blocked: false,
      localDeviceId: _device,
      ownUserId: _own,
    );
    expect((lastBlock as Success<BlockedPeerRecord>).value.revision, max);
    const limit = ValidationFailure(ValidationFailureKind.limitExceeded);
    expect(
      await _save(repository, _peer, 'over_max'),
      isA<FailureResult<ContactEntryRecord>>().having(
        (r) => r.failure,
        'failure',
        limit,
      ),
    );
    expect(
      await repository.removeLocalContact(
        userId: _peer,
        localDeviceId: _device,
        ownUserId: _own,
      ),
      isA<FailureResult<ContactEntryRecord>>().having(
        (r) => r.failure,
        'failure',
        limit,
      ),
    );
    expect(
      await repository.setLocalBlock(
        userId: _peer,
        blocked: true,
        localDeviceId: _device,
        ownUserId: _own,
      ),
      isA<FailureResult<BlockedPeerRecord>>().having(
        (r) => r.failure,
        'failure',
        limit,
      ),
    );
    expect((await repository.readContactEntry(_peer))!.username, 'at_max');
    expect((await repository.readBlockedPeer(_peer))!.blocked, isFalse);
  });

  test('self-user records reject whole batches and local writes', () async {
    await expectLater(
      repository.applyContactEntryRecordsInsideTransaction([
        _entry(_peer, 1),
        _entry(_own, 1),
      ], ownUserId: _own),
      throwsA(isA<ContactControlFormatException>()),
    );
    await expectLater(
      repository.applyBlockedPeerRecordsInsideTransaction([
        _block(_peer, 1),
        _block(_own, 1),
      ], ownUserId: _own),
      throwsA(isA<ContactControlFormatException>()),
    );
    expect(
      await _save(repository, _own, 'self_name'),
      isA<FailureResult<ContactEntryRecord>>(),
    );
    expect(
      await repository.removeLocalContact(
        userId: _own,
        localDeviceId: _device,
        ownUserId: _own,
      ),
      isA<FailureResult<ContactEntryRecord>>(),
    );
    expect(
      await repository.setLocalBlock(
        userId: _own,
        blocked: true,
        localDeviceId: _device,
        ownUserId: _own,
      ),
      isA<FailureResult<BlockedPeerRecord>>(),
    );
    expect(await repository.readAllContactEntries(), isEmpty);
    expect(await repository.readAllBlockedPeers(), isEmpty);
  });

  test(
    'foreign keys accept profiles, devices and logs for non-contacts',
    () async {
      expect(
        await repository.writeProfile(
          _peer,
          ProfileCiphertext(blob: Uint8List(1024), version: 1),
          null,
        ),
        isA<Success<void>>(),
      );
      expect(
        await repository.replaceDevices(_other, [
          PeerPublicDevice(
            deviceId: _device,
            identityPublic: Uint8List(64),
            registrationId: 1,
            bundleVersion: 1,
            crossSignature: Uint8List(64),
          ),
        ]),
        isA<Success<void>>(),
      );
      expect(
        await repository.appendVerifiedLogRecords(_own, [
          VerifiedDeviceLogRecord(
            sequence: 1,
            blob: Uint8List(1),
            hash: Uint8List(32),
          ),
        ]),
        isA<Success<void>>(),
      );
      final rows = await database.select(database.users).get();
      expect(
        rows.map((row) => row.userId),
        unorderedEquals([_peer, _other, _own]),
      );
      for (final row in rows) {
        expect(row.activated, isFalse);
        expect(row.directoryEntryCiphertext, isEmpty);
        expect(row.localState, 0);
      }
      expect(await repository.watchContacts(ownUserId: _own).first, isEmpty);
      expect(
        await database.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );

  test(
    'the directory migration writes revision one, retains scoped names and preserves FK children',
    () async {
      for (final (userId, username) in [
        (_peer, 'direct_peer'),
        (_other, 'kept_peer'),
        (_extra, 'anchor_peer'),
        ('00000000-0000-4000-8000-0000000000fe', 'stranger'),
        (_verified, 'verified_peer'),
        (_gone, 'room_peer'),
      ]) {
        await database
            .into(database.users)
            .insert(
              UsersCompanion.insert(
                userId: userId,
                activated: true,
                directoryEntryCiphertext: Uint8List.fromList(
                  utf8.encode(username),
                ),
                localState: 0,
              ),
            );
      }
      await repository.writeProfile(
        _extra,
        ProfileCiphertext(blob: Uint8List(1024), version: 1),
        null,
      );
      await repository.writeTrust(_verifiedTrust(_verified));
      for (final (id, peer) in [('direct', _peer), ('unlabelled', _unnamed)]) {
        await database
            .into(database.conversations)
            .insert(
              ConversationsCompanion.insert(
                conversationId: id,
                kind: 0,
                listProjectionCiphertext: Uint8List(0),
                sortKey: 0,
                peerUserId: Value(peer),
              ),
            );
      }
      await database
          .into(database.groupStates)
          .insert(
            GroupStatesCompanion.insert(
              groupId: 'group',
              stateVersion: 1,
              controlProjectionCiphertext: _roster([(_own, 0), (_other, 0)]),
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );
      await database
          .into(database.roomStates)
          .insert(
            RoomStatesCompanion.insert(
              roomId: 'room',
              stateVersion: 1,
              controlProjectionCiphertext: _roster([(_own, 0), (_gone, 0)]),
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );

      Future<List<ContactEntryRecord>> migrate() => repository
          .migrateLegacyDirectory(ownUserId: _own, localDeviceId: _device);
      await expectLater(
        database.writeTransaction(() async {
          await migrate();
          throw StateError('simulate an enqueue rollback');
        }),
        throwsStateError,
      );
      expect(await repository.readAllContactEntries(), isEmpty);
      expect((await database.select(database.users).get()).length, 6);

      final crypto = RecordingContactCrypto()
        ..failure = const StorageFailure(StorageFailureKind.unavailable);
      final coordinator = DriftContactSync(
        database: database,
        transport: DriftPairwiseTransportStore(database),
        crypto: crypto,
        protocol: SequentialEventIds(),
        userId: _own,
        deviceId: _device,
      );
      final migration = LegacyDirectoryMigrationService(
        migrate: migrate,
        stageAtomically: coordinator.stageBatch,
      );
      expect(await migration.run(), isA<FailureResult<void>>());
      expect(await repository.readAllContactEntries(), isEmpty);
      expect(await database.select(database.users).get(), hasLength(6));

      crypto.failure = null;
      expect(await migration.run(), isA<Success<void>>());
      final queued = await database
          .select(database.pendingSendPreparations)
          .getSingle();
      expect(queued.peerUserId, _own);
      final payload = crypto.encoded.values.single as ContactEntries;
      final records = await repository.readAllContactEntries();
      expect(
        payload.records.map((record) => record.targetUserId),
        unorderedEquals(records.map((record) => record.targetUserId)),
      );
      expect(await migration.run(), isA<Success<void>>());
      expect(
        await database.select(database.pendingSendPreparations).get(),
        hasLength(1),
      );
      expect(
        {
          for (final record in records)
            protocolUuidString(record.targetUserId): record.username,
        },
        {_peer: 'direct_peer', _verified: 'verified_peer', _unnamed: ''},
      );
      expect(records.map((record) => record.revision), everyElement(1));
      expect(
        records.map((record) => protocolUuidString(record.authorDeviceId)),
        everyElement(_device),
      );
      expect(await migrate(), isEmpty);
      expect(await repository.watchCoMemberNames().first, {
        _other: 'kept_peer',
        _gone: 'room_peer',
      });
      final coMember = (await repository.watchContact(_other).first)!;
      expect(coMember.username, 'kept_peer');
      expect(coMember.isSavedContact, isFalse);
      expect(
        (await database.select(database.profiles).getSingle()).userId,
        _extra,
      );
      final anchor = await database.select(database.users).getSingle();
      expect(anchor.userId, _extra);
      expect(anchor.directoryEntryCiphertext, isEmpty);
      expect(anchor.activated, isFalse);
      expect(
        await database.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );

  test(
    'pruning keeps names until the last active shared roster is gone',
    () async {
      await database
          .into(database.coMemberNames)
          .insert(
            CoMemberNamesCompanion.insert(userId: _peer, username: 'kept_peer'),
          );
      final roster = _roster([(_own, 0), (_peer, 0)]);
      await database
          .into(database.groupStates)
          .insert(
            GroupStatesCompanion.insert(
              groupId: 'group',
              stateVersion: 1,
              controlProjectionCiphertext: roster,
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );
      await database
          .into(database.roomStates)
          .insert(
            RoomStatesCompanion.insert(
              roomId: 'room',
              stateVersion: 1,
              controlProjectionCiphertext: roster,
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );
      await database
          .update(database.groupStates)
          .write(const GroupStatesCompanion(lifecycle: Value(2)));
      await repository.pruneCoMemberNames(ownUserId: _own);
      expect(await repository.watchCoMemberNames().first, {_peer: 'kept_peer'});
      await database
          .update(database.roomStates)
          .write(
            RoomStatesCompanion(
              controlProjectionCiphertext: Value(
                _roster([(_own, 0), (_peer, 1)]),
              ),
            ),
          );
      await repository.pruneCoMemberNames(ownUserId: _own);
      expect(await repository.watchCoMemberNames().first, isEmpty);

      await database
          .into(database.coMemberNames)
          .insert(
            CoMemberNamesCompanion.insert(userId: _peer, username: 'old_label'),
          );
      await _save(repository, _peer, 'saved_label');
      expect(
        (await repository.watchContact(_peer).first)?.username,
        'saved_label',
      );
      await repository.pruneCoMemberNames(ownUserId: _own);
      expect(await repository.watchCoMemberNames().first, {_peer: 'old_label'});
      await repository.removeLocalContact(
        userId: _peer,
        localDeviceId: _device,
        ownUserId: _own,
      );
      expect(await repository.watchCoMemberNames().first, isEmpty);
    },
  );

  test('a device change that has not landed yet is not a fork', () async {
    await _writePosture(database, GlobalSecurityState.pendingDeviceChange);

    final forked = await repository.hasAnyDeviceLogFork();

    // Every send resolves live devices, and that resolution refuses outright
    // on a fork. Reading the in-flight marker as a fork withheld messaging
    // with every peer - verified ones included - until the app was reinstalled.
    expect((forked as Success<bool>).value, isFalse);
  });

  test('a recorded fork still blocks globally', () async {
    await _writePosture(database, GlobalSecurityState.deviceLogFork);

    final forked = await repository.hasAnyDeviceLogFork();

    expect((forked as Success<bool>).value, isTrue);
  });

  test('a normal posture reports no fork', () async {
    await _writePosture(database, GlobalSecurityState.normal);

    final forked = await repository.hasAnyDeviceLogFork();

    expect((forked as Success<bool>).value, isFalse);
  });

  group('the stored tags', () {
    ContactTrustRecord verified({
      String? etag,
      String? peerStateEtag,
      String? identityEtag,
    }) {
      final identity = PeerIdentityPublic(
        masterPublic: _bytes(32, 1),
        selfSigningPublic: _bytes(32, 2),
        userSigningPublic: _bytes(32, 3),
        masterSignature: _bytes(64, 4),
        version: 1,
      );
      return ContactTrustRecord(
        userId: 'peer',
        state: ContactTrustState.verified,
        identity: identity,
        confirmedMasterPublic: identity.masterPublic,
        attestation: UserSigningAttestation(_bytes(64, 5)),
        etag: etag,
        peerStateEtag: peerStateEtag,
        identityEtag: identityEtag,
        logHeadSequence: 0,
        logHeadHash: _bytes(32, 6),
      );
    }

    test('are stored apart and read back apart', () async {
      await repository.writeTrust(
        verified(
          etag: '"devices"',
          peerStateEtag: '"peers"',
          identityEtag: '"identity"',
        ),
      );

      final read = await _readTrust(repository);

      expect(read.etag, '"devices"');
      expect(read.peerStateEtag, '"peers"');
      expect(read.identityEtag, '"identity"');
    });

    test('a record holding no identity tag still reads', () async {
      // Every record written before the identity read was conditional.
      await repository.writeTrust(verified(etag: '"devices"'));

      final read = await _readTrust(repository);

      expect(read.state, ContactTrustState.verified);
      expect(read.identityEtag, isNull);
    });

    test('a verified record may hold only the batched read\'s tag', () async {
      // A batched read that moved the stored state drops the device list's
      // tag, and the record it writes is no less verified for that.
      await repository.writeTrust(verified(peerStateEtag: '"peers"'));

      final read = await _readTrust(repository);

      expect(read.state, ContactTrustState.verified);
      expect(read.etag, isNull);
      expect(read.peerStateEtag, '"peers"');
    });

    test('a verified record with no tag at all is still refused', () async {
      await repository.writeTrust(verified());

      final read = await repository.readTrust('peer');

      expect(read, isA<FailureResult<ContactTrustRecord?>>());
    });
  });
}

Future<void> _writePosture(LocalDatabase database, GlobalSecurityState state) =>
    database
        .into(database.securityPostures)
        .insertOnConflictUpdate(
          SecurityPosturesCompanion.insert(
            singletonId: const Value(1),
            state: state.index,
          ),
        );

Uint8List _bytes(int length, int value) =>
    Uint8List.fromList(List<int>.filled(length, value));

Future<ContactTrustRecord> _readTrust(
  DriftContactRepository repository,
) async =>
    (await repository.readTrust('peer') as Success<ContactTrustRecord?>).value!;

const _own = '00000000-0000-0000-0000-000000000001';
const _peer = '00000000-0000-0000-0000-000000000002';
const _other = '00000000-0000-0000-0000-000000000003';
const _extra = '00000000-0000-0000-0000-000000000004';
const _verified = '00000000-0000-0000-0000-000000000005';
const _gone = '00000000-0000-0000-0000-000000000006';
const _unnamed = '00000000-0000-0000-0000-000000000007';
const _device = '00000000-0000-0000-0000-0000000000ad';

Future<Result<ContactEntryRecord>> _save(
  DriftContactRepository repository,
  String peer,
  String username,
) => repository.saveLocalContact(
  userId: peer,
  username: username,
  localDeviceId: _device,
  ownUserId: _own,
);

ContactEntryRecord _entry(String peer, int revision) => ContactEntryRecord(
  targetUserId: protocolUuidBytes(peer),
  revision: revision,
  authorDeviceId: protocolUuidBytes(_device),
  present: true,
);

BlockedPeerRecord _block(String peer, int revision) => BlockedPeerRecord(
  targetUserId: protocolUuidBytes(peer),
  revision: revision,
  authorDeviceId: protocolUuidBytes(_device),
  blocked: true,
);

Uint8List _roster(List<(String, int)> members) => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'members': [
        for (final (userId, state) in members)
          {'user_id': userId, 'membership': state},
      ],
    }),
  ),
);

ContactTrustRecord _verifiedTrust(String userId) {
  final identity = PeerIdentityPublic(
    masterPublic: _bytes(32, 1),
    selfSigningPublic: _bytes(32, 2),
    userSigningPublic: _bytes(32, 3),
    masterSignature: _bytes(64, 4),
    version: 1,
  );
  return ContactTrustRecord(
    userId: userId,
    state: ContactTrustState.verified,
    identity: identity,
    confirmedMasterPublic: identity.masterPublic,
    attestation: UserSigningAttestation(_bytes(64, 5)),
    etag: '"devices"',
    logHeadSequence: 0,
    logHeadHash: _bytes(32, 6),
  );
}
