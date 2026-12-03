import 'dart:convert';

import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart'
    show
        BlockedPeerRecord,
        ContactControlFormatException,
        ContactControlProtocolV1,
        ContactEntryRecord;
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:drift/drift.dart';

final class DriftContactRepository implements ContactLocalPort {
  const DriftContactRepository(this.database);

  static const _trustPrefix = 'contact.trust.v1.';
  static const _identitySecretId = 'account-cross-signing-state-v1';
  static const _formatVersion = 1;

  final LocalDatabase database;

  @override
  Stream<List<ContactProjection>> watchContacts({required String ownUserId}) =>
      _watchProjectionRows(
        'SELECT user_id FROM contact_entries WHERE state = 1 AND user_id <> ?',
        [Variable(ownUserId.toLowerCase())],
      ).map((rows) => rows.map(_projection).toList(growable: false));

  @override
  Stream<ContactProjection?> watchContact(String userId) =>
      _watchProjectionRows('SELECT ? AS user_id', [
        Variable(userId.toLowerCase()),
      ]).map((rows) => _projection(rows.single));

  @override
  Stream<List<ContactProjection>> watchMemberContacts(Set<String> userIds) {
    if (userIds.isEmpty) return Stream.value(const []);
    // These roster IDs are already known to the caller. Read their contact
    // labels, kept names and authenticated profiles in one reactive snapshot.
    return _watchProjectionRows(
      'WITH peers(user_id) AS (VALUES ${List.filled(userIds.length, '(?)').join(', ')}) '
      'SELECT user_id FROM peers',
      [for (final userId in userIds) Variable(userId)],
    ).map((rows) => rows.map(_projection).toList(growable: false));
  }

  @override
  Stream<Map<String, String>> watchCoMemberNames() => database
      .select(database.coMemberNames)
      .watch()
      .map((rows) => {for (final row in rows) row.userId: row.username});

  Stream<List<QueryRow>> _watchProjectionRows(
    String peers,
    List<Variable<String>> variables,
  ) => database
      .customSelect(
        '''
SELECT peer.user_id, COALESCE(NULLIF(c.username, ''), cn.username, '') AS username,
       c.state AS contact_state, b.blocked, p.profile_ciphertext,
       p.verification_state, lp.value_ciphertext AS trust_ciphertext
FROM ($peers) peer
LEFT JOIN contact_entries c ON c.user_id = peer.user_id
LEFT JOIN co_member_names cn ON cn.user_id = peer.user_id
LEFT JOIN blocked_peers b ON b.user_id = peer.user_id
LEFT JOIN profiles p ON p.user_id = peer.user_id
LEFT JOIN local_preferences lp
  ON lp.preference_key = '$_trustPrefix' || peer.user_id
ORDER BY username, peer.user_id
''',
        variables: variables,
        readsFrom: {
          database.contactEntries,
          database.coMemberNames,
          database.blockedPeers,
          database.profiles,
          database.localPreferences,
        },
      )
      .watch();

  ContactProjection _projection(QueryRow row) {
    final id = row.read<String>('user_id');
    final trust = _storedTrustState(
      id,
      row.readNullable<Uint8List>('trust_ciphertext'),
    );
    final profileBytes = row.readNullable<Uint8List>('profile_ciphertext');
    final profileState = row.readNullable<int>('verification_state');
    AuthenticatedProfile? profile;
    try {
      profile = profileBytes == null || profileState != 1
          ? null
          : _decodeProfile(profileBytes).$2;
    } on Object {
      profile = null;
    }
    return ContactProjection(
      userId: id,
      username: row.read<String>('username'),
      trustState: trust,
      authenticatedProfile: profile,
      isSavedContact: row.readNullable<int>('contact_state') == 1,
      isBlocked: row.readNullable<bool>('blocked') ?? false,
    );
  }

  ContactTrustState _storedTrustState(String userId, Uint8List? bytes) {
    if (bytes == null) return ContactTrustState.unverified;
    try {
      return _decodeTrust(userId, bytes).state;
    } on Exception {
      return ContactTrustState.identityUnavailable;
    } on ArgumentError {
      return ContactTrustState.identityUnavailable;
    } on TypeError {
      return ContactTrustState.identityUnavailable;
    }
  }

  ContactEntryRecord _contactRecord(ContactEntry row) => ContactEntryRecord(
    targetUserId: protocolUuidBytes(row.userId),
    authorDeviceId: protocolUuidBytes(row.authorDeviceId),
    revision: row.revision,
    present: row.state == 1,
    username: row.username ?? '',
  );

  BlockedPeerRecord _blockRecord(BlockedPeer row) => BlockedPeerRecord(
    targetUserId: protocolUuidBytes(row.userId),
    authorDeviceId: protocolUuidBytes(row.authorDeviceId),
    revision: row.revision,
    blocked: row.blocked,
  );

  @override
  Future<List<ContactEntryRecord>> readAllContactEntries() async =>
      (await (database.select(
            database.contactEntries,
          )..orderBy([(row) => OrderingTerm.asc(row.userId)])).get())
          .map(_contactRecord)
          .toList(growable: false);

  @override
  Future<List<BlockedPeerRecord>> readAllBlockedPeers() async =>
      (await (database.select(
            database.blockedPeers,
          )..orderBy([(row) => OrderingTerm.asc(row.userId)])).get())
          .map(_blockRecord)
          .toList(growable: false);

  @override
  Future<ContactEntryRecord?> readContactEntry(String userId) async {
    final row =
        await (database.select(database.contactEntries)
              ..where((row) => row.userId.equals(userId.toLowerCase())))
            .getSingleOrNull();
    return row == null ? null : _contactRecord(row);
  }

  @override
  Future<BlockedPeerRecord?> readBlockedPeer(String userId) async {
    final row =
        await (database.select(database.blockedPeers)
              ..where((row) => row.userId.equals(userId.toLowerCase())))
            .getSingleOrNull();
    return row == null ? null : _blockRecord(row);
  }

  @override
  Future<Result<ContactEntryRecord>> saveLocalContact({
    required String userId,
    required String? username,
    required String localDeviceId,
    required String ownUserId,
  }) => _writeLocalContact(
    userId: userId,
    username: username ?? '',
    present: true,
    localDeviceId: localDeviceId,
    ownUserId: ownUserId,
  );

  @override
  Future<Result<ContactEntryRecord>> removeLocalContact({
    required String userId,
    required String localDeviceId,
    required String ownUserId,
  }) => _writeLocalContact(
    userId: userId,
    username: '',
    present: false,
    localDeviceId: localDeviceId,
    ownUserId: ownUserId,
  );

  Future<Result<ContactEntryRecord>> _writeLocalContact({
    required String userId,
    required String username,
    required bool present,
    required String localDeviceId,
    required String ownUserId,
  }) =>
      _mutateRegister(userId, localDeviceId, ownUserId, (target, author) async {
        final previous = await readContactEntry(protocolUuidString(target));
        final revision = _nextRevision(previous?.revision);
        if (revision == null) return const Result.failure(_revisionLimit);
        final record = ContactEntryRecord(
          targetUserId: target,
          authorDeviceId: author,
          revision: revision,
          present: present,
          username: username,
        );
        await _writeContactEntry(record);
        if (present) await _deleteCoMemberName(protocolUuidString(target));
        return Result.success(record);
      });

  @override
  Future<Result<BlockedPeerRecord>> setLocalBlock({
    required String userId,
    required bool blocked,
    required String localDeviceId,
    required String ownUserId,
  }) =>
      _mutateRegister(userId, localDeviceId, ownUserId, (target, author) async {
        final previous = await readBlockedPeer(protocolUuidString(target));
        final revision = _nextRevision(previous?.revision);
        if (revision == null) return const Result.failure(_revisionLimit);
        final record = BlockedPeerRecord(
          targetUserId: target,
          authorDeviceId: author,
          revision: revision,
          blocked: blocked,
        );
        await _writeBlockedPeer(record);
        return Result.success(record);
      });

  static const _revisionLimit = ValidationFailure(
    ValidationFailureKind.limitExceeded,
  );
  static const _invalidInput = ValidationFailure(
    ValidationFailureKind.invalidInput,
  );

  int? _nextRevision(int? stored) =>
      stored == ContactControlProtocolV1.maximumUint32Revision
      ? null
      : (stored ?? 0) + 1;

  Future<Result<T>> _mutateRegister<T>(
    String userId,
    String deviceId,
    String ownUserId,
    Future<Result<T>> Function(Uint8List target, Uint8List author) operation,
  ) async {
    try {
      final target = protocolUuidBytes(userId);
      final author = protocolUuidBytes(deviceId);
      if (protocolUuidString(target) ==
          protocolUuidString(protocolUuidBytes(ownUserId))) {
        return const Result.failure(_invalidInput);
      }
      return await database.writeTransaction(() => operation(target, author));
    } on FormatException {
      return const Result.failure(_invalidInput);
    } on ContactControlFormatException {
      return const Result.failure(_invalidInput);
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<void> applyContactEntryRecordsInsideTransaction(
    List<ContactEntryRecord> records, {
    required String ownUserId,
  }) => database.writeTransaction(() async {
    _rejectSelf(records.map((record) => record.targetUserId), ownUserId);
    for (final record in records) {
      final userId = protocolUuidString(record.targetUserId);
      final stored = await readContactEntry(userId);
      if (stored != null &&
          !_wins(
            record.revision,
            record.authorDeviceId,
            stored.revision,
            stored.authorDeviceId,
          )) {
        continue;
      }
      await _writeContactEntry(record);
      if (record.present) await _deleteCoMemberName(userId);
    }
  });

  @override
  Future<void> applyBlockedPeerRecordsInsideTransaction(
    List<BlockedPeerRecord> records, {
    required String ownUserId,
  }) => database.writeTransaction(() async {
    _rejectSelf(records.map((record) => record.targetUserId), ownUserId);
    for (final record in records) {
      final userId = protocolUuidString(record.targetUserId);
      final stored = await readBlockedPeer(userId);
      if (stored != null &&
          !_wins(
            record.revision,
            record.authorDeviceId,
            stored.revision,
            stored.authorDeviceId,
          )) {
        continue;
      }
      await _writeBlockedPeer(record);
    }
  });

  void _rejectSelf(Iterable<Uint8List> targets, String ownUserId) {
    final own = protocolUuidString(protocolUuidBytes(ownUserId));
    if (targets.any((target) => protocolUuidString(target) == own)) {
      throw const ContactControlFormatException();
    }
  }

  bool _wins(
    int revision,
    Uint8List author,
    int storedRevision,
    Uint8List storedAuthor,
  ) {
    if (revision != storedRevision) return revision > storedRevision;
    for (var index = 0; index < author.length; index++) {
      if (author[index] != storedAuthor[index]) {
        return author[index] > storedAuthor[index];
      }
    }
    return false;
  }

  Future<void> _writeContactEntry(ContactEntryRecord record) async {
    await database
        .into(database.contactEntries)
        .insertOnConflictUpdate(
          ContactEntriesCompanion.insert(
            userId: protocolUuidString(record.targetUserId),
            revision: record.revision,
            authorDeviceId: protocolUuidString(record.authorDeviceId),
            state: record.present ? 1 : 0,
            username: Value(record.username.isEmpty ? null : record.username),
          ),
        );
  }

  Future<void> _writeBlockedPeer(BlockedPeerRecord record) async {
    await database
        .into(database.blockedPeers)
        .insertOnConflictUpdate(
          BlockedPeersCompanion.insert(
            userId: protocolUuidString(record.targetUserId),
            revision: record.revision,
            authorDeviceId: protocolUuidString(record.authorDeviceId),
            blocked: record.blocked,
          ),
        );
  }

  Future<void> _deleteCoMemberName(String userId) async {
    await (database.delete(
      database.coMemberNames,
    )..where((row) => row.userId.equals(userId))).go();
  }

  @override
  Future<void> pruneCoMemberNames({String? ownUserId}) =>
      database.pruneCoMemberNames(ownUserId);

  static const _directoryMigrationKey = 'contact.directory-migrated.v1';

  /// Converts the legacy cache once. The session bootstrap can join this
  /// transaction with its durable enqueue of the returned kind-1 records.
  Future<List<ContactEntryRecord>> migrateLegacyDirectory({
    required String ownUserId,
    required String localDeviceId,
  }) => database.writeTransaction(() async {
    final own = protocolUuidString(protocolUuidBytes(ownUserId));
    final author = protocolUuidBytes(localDeviceId);
    final marker =
        await (database.select(
              database.localPreferences,
            )..where((row) => row.preferenceKey.equals(_directoryMigrationKey)))
            .getSingleOrNull();
    if (marker != null) return const [];

    final legacy = await (database.select(
      database.users,
    )..where((row) => row.activated.equals(true))).get();
    final names = <String, String>{};
    for (final user in legacy) {
      final name = utf8.decode(
        user.directoryEntryCiphertext,
        allowMalformed: true,
      );
      if (ContactUsernamePolicy.isValid(name) &&
          name == ContactUsernamePolicy.normalize(name)) {
        names[user.userId] = name;
      }
    }

    final direct =
        await (database.select(database.conversations)..where(
              (row) =>
                  row.kind.equals(ConversationKind.direct.index) &
                  row.peerUserId.isNotNull(),
            ))
            .get();
    final trust = await (database.select(
      database.localPreferences,
    )..where((row) => row.preferenceKey.like('$_trustPrefix%'))).get();
    final peers = {for (final conversation in direct) conversation.peerUserId!};
    for (final row in trust) {
      final userId = row.preferenceKey.substring(_trustPrefix.length);
      if (_storedTrustState(userId, row.valueCiphertext) ==
          ContactTrustState.verified) {
        peers.add(userId);
      }
    }
    peers.remove(own);

    final records = <ContactEntryRecord>[];
    for (final peer in peers) {
      // A save or tombstone already authored on schema 27 wins over the cache.
      if (await readContactEntry(peer) != null) continue;
      final record = ContactEntryRecord(
        targetUserId: protocolUuidBytes(peer),
        authorDeviceId: author,
        revision: 1,
        present: true,
        username: names[peer] ?? '',
      );
      await _writeContactEntry(record);
      records.add(record);
    }
    final coMembers = await database.readActiveCoMemberIds(own);
    for (final peer in coMembers) {
      final name = names[peer];
      if (peer == own || name == null) continue;
      await database
          .into(database.coMemberNames)
          .insert(
            CoMemberNamesCompanion.insert(userId: peer, username: name),
            mode: InsertMode.insertOrIgnore,
          );
    }
    await pruneCoMemberNames(ownUserId: own);

    // Delete unneeded rows before marking the remainder as unlabelled anchors.
    // Retain every parent of an FK child to preserve local trust material.
    await database.customUpdate(
      '''
DELETE FROM users
WHERE user_id <> ?
  AND NOT EXISTS (SELECT 1 FROM profiles WHERE user_id = users.user_id)
  AND NOT EXISTS (SELECT 1 FROM devices WHERE user_id = users.user_id)
  AND NOT EXISTS (SELECT 1 FROM ${database.deviceLogRecords.actualTableName} WHERE user_id = users.user_id)
''',
      variables: [Variable(own)],
      updates: {database.users},
      updateKind: UpdateKind.delete,
    );
    await database
        .update(database.users)
        .write(
          UsersCompanion(
            activated: const Value(false),
            directoryEntryCiphertext: Value(Uint8List(0)),
            localState: const Value(0),
          ),
        );
    await database
        .into(database.localPreferences)
        .insert(
          LocalPreferencesCompanion.insert(
            preferenceKey: _directoryMigrationKey,
            valueCiphertext: Uint8List(0),
            valueVersion: _formatVersion,
          ),
        );
    return records;
  });

  @override
  Future<Result<ContactTrustRecord?>> readTrust(String userId) async {
    try {
      final row =
          await (database.select(database.localPreferences)..where(
                (entry) => entry.preferenceKey.equals('$_trustPrefix$userId'),
              ))
              .getSingleOrNull();
      if (row == null) {
        return const Result.success(null);
      }
      return Result.success(_decodeTrust(userId, row.valueCiphertext));
    } on Object {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
  }

  @override
  Future<Result<bool>> hasAnyDeviceLogFork() async {
    try {
      final global = await database
          .select(database.securityPostures)
          .getSingleOrNull();
      // Only a fork blocks. `pendingDeviceChange` is the in-flight marker an
      // own device-log mutation sets before it appends and clears once the
      // append is confirmed, so a mutation that never confirmed - a dropped
      // connection mid-enrolment is enough - used to latch it forever. Reading
      // it as a fork here withheld every send to every peer, including fully
      // verified ones, through a posture no screen displays and no user action
      // clears. The equivocation alert is global by design; a device change
      // that has not landed yet is not equivocation.
      if (global != null &&
          global.state == GlobalSecurityState.deviceLogFork.index) {
        return const Result.success(true);
      }
      final rows = await (database.select(
        database.localPreferences,
      )..where((entry) => entry.preferenceKey.like('$_trustPrefix%'))).get();
      for (final row in rows) {
        final userId = row.preferenceKey.substring(_trustPrefix.length);
        if (_decodeTrust(userId, row.valueCiphertext).state ==
            ContactTrustState.deviceLogFork) {
          return const Result.success(true);
        }
      }
      return const Result.success(false);
    } on Object {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
  }

  @override
  Future<Result<void>> writeTrust(ContactTrustRecord trust) async {
    try {
      await database
          .into(database.localPreferences)
          .insertOnConflictUpdate(
            LocalPreferencesCompanion.insert(
              preferenceKey: '$_trustPrefix${trust.userId}',
              valueCiphertext: _encodeTrust(trust),
              valueVersion: _formatVersion,
            ),
          );
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<List<PeerPublicDevice>>> readDevices(String userId) async {
    try {
      final rows =
          await (database.select(database.devices)
                ..where((entry) => entry.userId.equals(userId))
                ..orderBy([(entry) => OrderingTerm.asc(entry.deviceId)]))
              .get();
      return Result.success(
        rows
            .map((row) => _decodeDevice(row.publicBundle))
            .toList(growable: false),
      );
    } on Object {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
  }

  @override
  Future<Result<void>> replaceDevices(
    String userId,
    List<PeerPublicDevice> devices,
  ) async {
    try {
      await database.writeTransaction<void>(() async {
        await database.ensureUserAnchor(userId);
        await (database.delete(
          database.devices,
        )..where((entry) => entry.userId.equals(userId))).go();
        for (final device in devices) {
          await database
              .into(database.devices)
              .insert(
                DevicesCompanion.insert(
                  deviceId: device.deviceId,
                  userId: userId,
                  publicBundle: _encodeDevice(device),
                  revocationState: device.isUnsigned ? 1 : 0,
                  bundleVersion: Value(device.bundleVersion),
                ),
              );
        }
      });
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> appendVerifiedLogRecords(
    String userId,
    List<VerifiedDeviceLogRecord> records,
  ) async {
    try {
      await database.writeTransaction<void>(() async {
        await database.ensureUserAnchor(userId);
        for (final record in records) {
          await database
              .into(database.deviceLogRecords)
              .insert(
                DeviceLogRecordsCompanion.insert(
                  userId: userId,
                  sequence: record.sequence,
                  signedOpaqueRecord: record.blob,
                  recordHash: record.hash,
                  forkState: 0,
                  gossipState: 0,
                ),
                mode: InsertMode.insertOrIgnore,
              );
        }
      });
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> writeProfile(
    String userId,
    ProfileCiphertext ciphertext,
    AuthenticatedProfile? authenticated,
  ) async {
    try {
      final value = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'format': _formatVersion,
            'blob': base64Encode(ciphertext.blob),
            'version': ciphertext.version,
            if (authenticated != null) ...{
              'display_name': authenticated.displayName,
              'avatar_seed': authenticated.avatarSeed,
              'author_device_id': authenticated.authorDeviceId,
            },
          }),
        ),
      );
      await database.writeTransaction(() async {
        await database.ensureUserAnchor(userId);
        await database
            .into(database.profiles)
            .insertOnConflictUpdate(
              ProfilesCompanion.insert(
                userId: userId,
                profileCiphertext: value,
                version: ciphertext.version,
                verificationState: authenticated == null ? 0 : 1,
              ),
            );
      });
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<LocalAccountIdentity>> readLocalIdentity() async {
    try {
      final session = await database
          .select(database.accountSessions)
          .getSingle();
      final secret =
          await (database.select(database.secureSecrets)
                ..where((entry) => entry.secretId.equals(_identitySecretId)))
              .getSingle();
      return Result.success(
        LocalAccountIdentity(
          userId: utf8.decode(session.userIdCiphertext),
          deviceId: utf8.decode(session.deviceIdCiphertext!),
          username: utf8.decode(session.serverProfileCiphertext),
          identityPackage: IdentityKeyPackage.fromNative(
            secret.wrappedCiphertextOrOpaqueHandle,
          ),
        ),
      );
    } on EnrollmentCryptoFormatException {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Uint8List _encodeTrust(ContactTrustRecord trust) => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'format': _formatVersion,
        'state': trust.state.index,
        if (trust.identity case final identity?) ...{
          'master': base64Encode(identity.masterPublic),
          'self': base64Encode(identity.selfSigningPublic),
          'user': base64Encode(identity.userSigningPublic),
          'master_sig': base64Encode(identity.masterSignature),
          'identity_version': identity.version,
        },
        if (trust.confirmedMasterPublic != null)
          'confirmed_master': base64Encode(trust.confirmedMasterPublic!),
        if (trust.attestation != null)
          'attestation': base64Encode(trust.attestation!.signature),
        if (trust.etag != null) 'etag': trust.etag,
        if (trust.peerStateEtag != null) 'peer_etag': trust.peerStateEtag,
        if (trust.identityEtag != null) 'identity_etag': trust.identityEtag,
        if (trust.logHeadSequence != null) 'head_seq': trust.logHeadSequence,
        if (trust.logHeadHash != null)
          'head_hash': base64Encode(trust.logHeadHash!),
      }),
    ),
  );

  ContactTrustRecord _decodeTrust(String userId, Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?> || json['format'] != _formatVersion) {
      throw const FormatException();
    }
    final stateIndex = json['state'];
    if (stateIndex is! int ||
        stateIndex < 0 ||
        stateIndex >= ContactTrustState.values.length) {
      throw const FormatException();
    }
    final master = _decodeFixed(json['master'], 32);
    final self = _decodeFixed(json['self'], 32);
    final user = _decodeFixed(json['user'], 32);
    final masterSig = _decodeFixed(json['master_sig'], 64);
    final identityVersion = json['identity_version'];
    final hasIdentity =
        master != null || self != null || user != null || masterSig != null;
    if (hasIdentity &&
        (master == null ||
            self == null ||
            user == null ||
            masterSig == null ||
            identityVersion is! int)) {
      throw const FormatException();
    }
    final attestation = _decodeFixed(json['attestation'], 64);
    final confirmedMaster = _decodeFixed(json['confirmed_master'], 32);
    final headHash = _decodeFixed(json['head_hash'], 32);
    final state = ContactTrustState.values[stateIndex];
    final identity = !hasIdentity
        ? null
        : PeerIdentityPublic(
            masterPublic: master!,
            selfSigningPublic: self!,
            userSigningPublic: user!,
            masterSignature: masterSig!,
            version: identityVersion! as int,
          );
    final etag = json['etag'];
    final peerStateEtag = json['peer_etag'];
    final identityEtag = json['identity_etag'];
    if ((etag != null && etag is! String) ||
        (peerStateEtag != null && peerStateEtag is! String) ||
        (identityEtag != null && identityEtag is! String)) {
      throw const FormatException();
    }
    // A verified record is the product of an answer this client accepted, so
    // it holds the tag of the route that gave it. Which route that was is not
    // part of the claim: a batched read keeps the device list's tag only when
    // nothing it vouched for moved.
    if (state == ContactTrustState.verified &&
        (identity == null ||
            confirmedMaster == null ||
            !_same(identity.masterPublic, confirmedMaster) ||
            attestation == null ||
            (etag == null && peerStateEtag == null) ||
            json['head_seq'] is! int ||
            headHash == null)) {
      throw const FormatException();
    }
    return ContactTrustRecord(
      userId: userId,
      state: state,
      identity: identity,
      confirmedMasterPublic: confirmedMaster,
      attestation: attestation == null
          ? null
          : UserSigningAttestation(attestation),
      etag: etag as String?,
      peerStateEtag: peerStateEtag as String?,
      identityEtag: identityEtag as String?,
      logHeadSequence: json['head_seq'] as int?,
      logHeadHash: headHash,
    );
  }

  Uint8List _encodeDevice(PeerPublicDevice device) => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'format': _formatVersion,
        'device_id': device.deviceId,
        'ik': base64Encode(device.identityPublic),
        'registration': device.registrationId,
        if (device.crossSignature != null)
          'cross': base64Encode(device.crossSignature!),
        if (device.bundleVersion != null)
          'bundle_version': device.bundleVersion,
      }),
    ),
  );

  PeerPublicDevice _decodeDevice(Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?> || json['format'] != _formatVersion) {
      throw const FormatException();
    }
    return PeerPublicDevice(
      deviceId: json['device_id']! as String,
      identityPublic: _decodeFixed(json['ik'], 64)!,
      registrationId: json['registration']! as int,
      crossSignature: _decodeFixed(json['cross'], 64),
      bundleVersion: json['bundle_version'] as int?,
    );
  }

  (ProfileCiphertext, AuthenticatedProfile?) _decodeProfile(Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, Object?> || json['format'] != _formatVersion) {
      throw const FormatException();
    }
    final blob = base64Decode(json['blob']! as String);
    final version = json['version']! as int;
    final displayName = json['display_name'];
    final avatarSeed = json['avatar_seed'];
    final authorDeviceId = json['author_device_id'];
    return (
      ProfileCiphertext(blob: blob, version: version),
      displayName is String && avatarSeed is int && authorDeviceId is String
          ? AuthenticatedProfile(
              displayName: displayName,
              avatarSeed: avatarSeed,
              version: version,
              authorDeviceId: authorDeviceId,
            )
          : null,
    );
  }

  Uint8List? _decodeFixed(Object? value, int length) {
    if (value == null) {
      return null;
    }
    if (value is! String) {
      throw const FormatException();
    }
    final bytes = base64Decode(value);
    if (bytes.length != length || base64Encode(bytes) != value) {
      throw const FormatException();
    }
    return Uint8List.fromList(bytes);
  }

  bool _same(List<int> left, List<int> right) {
    if (left.length != right.length) {
      return false;
    }
    var difference = 0;
    for (var index = 0; index < left.length; index += 1) {
      difference |= left[index] ^ right[index];
    }
    return difference == 0;
  }
}
