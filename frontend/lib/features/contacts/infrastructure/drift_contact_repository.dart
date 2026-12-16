import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;

import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart'
    show
        BlockedPeerRecord,
        ContactControlFormatException,
        ContactControlProtocolV1,
        ContactEntryRecord,
        normalizeCanonicalContactUuid,
        tryFormatContactUuidBytes;
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_evidence.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/store_ownership.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:drift/drift.dart';

/// Enforces active account ownership and storage generation on repository reads,
/// writes, and long-lived reactive subscriptions.
final class ContactStoreOwnershipGuard {
  const ContactStoreOwnershipGuard({
    required this.expectedOwnerUserId,
    required this.isActive,
    this.invalidationStream,
    this.expectedDeviceId,
  });

  final String expectedOwnerUserId;
  final String? expectedDeviceId;
  final bool Function() isActive;
  final Stream<void>? invalidationStream;
}

/// Check again inside the transaction after asynchronous preparation. A
/// displaced writer rolls back as one unit, including ratchet and replay rows.
extension DeliveryTransaction on LocalDatabase {
  Future<T> guardedWrite<T>(
    ContactStoreOwnershipGuard? owner,
    Future<T> Function() action,
  ) {
    if (owner == null) return writeTransaction(action);
    return writeTransaction(() async {
      if (!owner.isActive()) throw const ContactEvidenceUnavailable();
      final value = await action();
      if (!owner.isActive()) throw const ContactEvidenceUnavailable();
      return value;
    });
  }
}

final class DriftContactRepository implements ContactLocalPort {
  const DriftContactRepository(
    this.database, {
    this.crypto,
    this.clock,
    this.ownershipGuard,
  });

  static const _trustPrefix = 'contact.trust.v1.';
  static const pendingInitialNoticePrefix =
      'contact.pending_initial_notice.v1.';
  static const failedInitialNoticePrefix = 'contact.failed_initial_notice.v1.';
  static const _identitySecretId = 'account-cross-signing-state-v1';
  static const _formatVersion = 1;

  /// A terminal refusal must be visible to a local echo even after the
  /// obligation is removed. Only relay acceptance of another notice clears it.
  Future<void> recordFailedNoticeInsideTransaction(String peerId) => database
      .into(database.localPreferences)
      .insertOnConflictUpdate(
        LocalPreferencesCompanion.insert(
          preferenceKey: '$failedInitialNoticePrefix$peerId',
          valueCiphertext: Uint8List.fromList([1]),
          valueVersion: _formatVersion,
        ),
      );

  final LocalDatabase database;
  final IdentityCryptoPort? crypto;
  final DateTime Function()? clock;
  final ContactStoreOwnershipGuard? ownershipGuard;

  @override
  Stream<List<ContactProjection>> watchContacts({required String ownUserId}) {
    final normalizedOwn = normalizeCanonicalContactUuid(ownUserId);
    if (normalizedOwn == null) {
      return Stream<List<ContactProjection>>.value(const []);
    }
    return _guardStream(
      () => _watchProjectionRows(
        'SELECT user_id FROM contact_entries WHERE state = 1 AND user_id <> ?',
        [Variable(normalizedOwn)],
      ).asyncMap(_buildProjections),
      const <ContactProjection>[],
    );
  }

  @override
  Stream<ContactProjection?> watchContact(String userId) {
    final normalizedPeer = userId.toLowerCase();
    return _guardStream(
      () => _watchProjectionRows('SELECT ? AS user_id', [
        Variable(normalizedPeer),
      ]).asyncMap((rows) async => (await _buildProjections(rows)).firstOrNull),
      null,
    );
  }

  @override
  Stream<List<ContactProjection>> watchMemberContacts(Set<String> userIds) {
    if (userIds.isEmpty) return Stream.value(const []);
    final normalizedIds = [for (final userId in userIds) userId.toLowerCase()];
    // These roster IDs are already known to the caller. Read their contact
    // labels, kept names and authenticated profiles in one reactive snapshot.
    return _guardStream(
      () => _watchProjectionRows(
        'WITH peers(user_id) AS (VALUES ${List.filled(normalizedIds.length, '(?)').join(', ')}) '
        'SELECT user_id FROM peers',
        [for (final userId in normalizedIds) Variable(userId)],
      ).asyncMap(_buildProjections),
      const <ContactProjection>[],
    );
  }

  @override
  Stream<Map<String, String>> watchCoMemberNames() => database
      .select(database.coMemberNames)
      .watch()
      .map((rows) => {for (final row in rows) row.userId: row.username});

  /// Watches this account's authenticated published profile, preferring the
  /// verified projection row (which sibling-device sync also updates) and
  /// falling back to `own_profile_states` when populated.
  Stream<AuthenticatedProfile?> watchOwnProfile(String ownUserId) {
    final normalizedOwn = ownUserId.toLowerCase();
    return database
        .customSelect(
          '''
SELECT p.profile_ciphertext, p.verification_state,
       ops.profile_version AS own_version,
       ops.display_name AS own_display_name,
       ops.avatar_seed AS own_avatar_seed
FROM (SELECT 1) AS anchor
LEFT JOIN profiles p ON LOWER(p.user_id) = ?
LEFT JOIN own_profile_states ops ON ops.singleton_id = 1
''',
          variables: [Variable(normalizedOwn)],
          readsFrom: {database.profiles, database.ownProfileStates},
        )
        .watchSingleOrNull()
        .map((row) {
          if (row == null) return null;
          final profileBytes = row.readNullable<Uint8List>(
            'profile_ciphertext',
          );
          final verificationState = row.readNullable<int>('verification_state');
          if (profileBytes != null && verificationState == 1) {
            try {
              final decoded = _decodeProfile(profileBytes).$2;
              if (decoded != null) return decoded;
            } on Object {
              // Fall through to own_profile_states if stored bytes are invalid.
            }
          }
          final ownName = row.readNullable<String>('own_display_name');
          final ownSeed = row.readNullable<int>('own_avatar_seed');
          final ownVersion = row.readNullable<int>('own_version');
          if (ownName != null &&
              ownName.isNotEmpty &&
              ownSeed != null &&
              ownVersion != null) {
            return AuthenticatedProfile(
              displayName: ownName,
              avatarSeed: ownSeed,
              version: ownVersion,
              authorDeviceId: '',
            );
          }
          return null;
        })
        .distinct();
  }

  String _expectedOwnerSqlFilter() {
    final guard = ownershipGuard;
    if (guard == null) return '';
    return normalizeCanonicalContactUuid(guard.expectedOwnerUserId) ??
        '__invalid_owner__';
  }

  Stream<List<QueryRow>> _watchProjectionRows(
    String peers,
    List<Variable<Object>> variables,
  ) {
    final expectedOwnerFilter = _expectedOwnerSqlFilter();
    return database
        .customSelect(
          '''
SELECT peer.user_id, COALESCE(NULLIF(c.username, ''), cn.username, '') AS username,
       c.state AS contact_state, b.blocked, p.profile_ciphertext,
       p.verification_state, lp.value_ciphertext AS trust_ciphertext,
       pvc.subject_user_id AS claim_subject_user_id,
       pvc.signer_user_id AS claim_signer_user_id,
       pvc.subject_master_public AS claim_subject_master_public,
       pvc.signature AS claim_signature,
       pvc.raw_notice_bytes AS claim_raw_notice_bytes,
       pvc.reply_requested AS claim_reply_requested,
       pvc.received_at_ms AS claim_received_at_ms,
       pvc.from_snapshot AS claim_from_snapshot,
       coc.peer_master_public AS carried_peer_master_public,
       coc.own_master_public AS carried_own_master_public,
       pns.last_daily_notice_utc_day AS notice_last_utc_day,
       pns.protocol_notice_version AS notice_protocol_version
FROM ($peers) peer
LEFT JOIN contact_entries c ON c.user_id = peer.user_id
LEFT JOIN co_member_names cn ON cn.user_id = peer.user_id
LEFT JOIN blocked_peers b ON b.user_id = peer.user_id
LEFT JOIN profiles p ON p.user_id = peer.user_id
LEFT JOIN local_preferences lp
  ON lp.preference_key = '$_trustPrefix' || peer.user_id
LEFT JOIN peer_verification_claims pvc
  ON pvc.peer_user_id = LOWER(peer.user_id)
 AND pvc.subject_user_id = (
   SELECT LOWER(CAST(user_id_ciphertext AS TEXT))
   FROM account_session
   WHERE (SELECT COUNT(*) FROM account_session) = 1
   LIMIT 1
 )
 AND (? = '' OR pvc.subject_user_id = ?)
LEFT JOIN carried_over_confirmations coc
  ON coc.peer_user_id = LOWER(peer.user_id)
LEFT JOIN peer_notice_states pns
  ON pns.peer_user_id = LOWER(peer.user_id)
ORDER BY username, peer.user_id
''',
          variables: [
            ...variables,
            Variable<String>(expectedOwnerFilter),
            Variable<String>(expectedOwnerFilter),
          ],
          readsFrom: {
            database.contactEntries,
            database.coMemberNames,
            database.blockedPeers,
            database.profiles,
            database.localPreferences,
            database.peerVerificationClaims,
            database.carriedOverConfirmations,
            database.peerNoticeStates,
            database.securityPostures,
            database.accountSessions,
            database.secureSecrets,
          },
        )
        .watch();
  }

  Future<List<ContactProjection>> _buildProjections(List<QueryRow> rows) async {
    if (rows.isEmpty) return const <ContactProjection>[];
    final owner = await _readOwnerConsistency();
    if (owner.conflicting) {
      return const <ContactProjection>[];
    }
    final activeSubject = await _resolveActiveSubjectContext();
    final localIdentity = activeSubject?.identity;
    final ownMasterPublic = activeSubject?.masterPublic;
    final ownUserId = activeSubject?.userId;
    final forkResult = await hasAnyDeviceLogFork();
    final hasGlobalFork = forkResult is! Success<bool> || forkResult.value;
    final now = (clock ?? DateTime.now)().toUtc();
    final nowMs = now.millisecondsSinceEpoch;
    final todayUtcDay = MutualVerificationPolicy.utcDayOf(now);

    final projections = <ContactProjection>[];
    for (final row in rows) {
      final id = row.read<String>('user_id');
      final storedTrust = _decodeTrustRecord(
        id,
        row.readNullable<Uint8List>('trust_ciphertext'),
      );
      final isBlocked = row.readNullable<bool>('blocked') ?? false;
      final claim = _validatedClaimForSubject(
        _claimFromProjectionRow(id, row),
        activeSubject,
      );
      final carriedOver = _carriedOverFromProjectionRow(id, row);
      final noticeLastDay = row.readNullable<int>('notice_last_utc_day');
      final protocolVersion = row.readNullable<int>('notice_protocol_version');

      final evaluated = await _evaluatePeerDirectTrust(
        localIdentity: localIdentity,
        isBlocked: isBlocked,
        storedTrust: storedTrust,
        hasGlobalFork: hasGlobalFork,
        claim: claim,
        carriedOver: carriedOver,
        nowMs: nowMs,
      );
      final effectiveTrustState = evaluated.effectiveTrustState;
      final directTrustState = evaluated.directTrustState;
      final hasUnauthenticatedClaim =
          directTrustState == DirectConversationTrustState.peerSaysVerified ||
          (directTrustState == DirectConversationTrustState.keyChanged &&
              claim != null &&
              ownUserId != null &&
              claim.subjectUserId.toLowerCase() == ownUserId &&
              !claim.isExpiredAt(nowMs) &&
              ownMasterPublic != null &&
              _same(claim.subjectMasterPublic, ownMasterPublic) &&
              evaluated.claimSignatureValid);

      final profileBytes = row.readNullable<Uint8List>('profile_ciphertext');
      final profileState = row.readNullable<int>('verification_state');
      AuthenticatedProfile? profile;
      try {
        profile =
            effectiveTrustState != ContactTrustState.verified ||
                isBlocked ||
                profileBytes == null ||
                profileState != 1
            ? null
            : _decodeProfile(profileBytes).$2;
      } on Object {
        profile = null;
      }

      projections.add(
        ContactProjection(
          userId: id,
          username: row.read<String>('username'),
          trustState: effectiveTrustState,
          authenticatedProfile: profile,
          isSavedContact: row.readNullable<int>('contact_state') == 1,
          isBlocked: isBlocked,
          directTrustState: directTrustState,
          hasUnauthenticatedClaim: hasUnauthenticatedClaim,
          dailyNoticeQuotaUsed: noticeLastDay == todayUtcDay,
          peerProtocolNoticeVersion: protocolVersion,
        ),
      );
    }
    return List<ContactProjection>.unmodifiable(projections);
  }

  ContactTrustRecord? _decodeTrustRecord(String userId, Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      return _decodeTrust(userId, bytes);
    } on Exception {
      return ContactTrustRecord(
        userId: userId,
        state: ContactTrustState.identityUnavailable,
      );
    } on ArgumentError {
      return ContactTrustRecord(
        userId: userId,
        state: ContactTrustState.identityUnavailable,
      );
    } on TypeError {
      return ContactTrustRecord(
        userId: userId,
        state: ContactTrustState.identityUnavailable,
      );
    }
  }

  PeerVerificationClaim? _claimFromProjectionRow(String userId, QueryRow row) {
    final subject = row.readNullable<String>('claim_subject_user_id');
    final signer = row.readNullable<String>('claim_signer_user_id');
    final master = row.readNullable<Uint8List>('claim_subject_master_public');
    final signature = row.readNullable<Uint8List>('claim_signature');
    final rawBytes = row.readNullable<Uint8List>('claim_raw_notice_bytes');
    final replyRequested = row.readNullable<bool>('claim_reply_requested');
    final receivedAtMs = row.readNullable<int>('claim_received_at_ms');
    final fromSnapshot = row.readNullable<bool>('claim_from_snapshot');
    if (subject == null ||
        signer == null ||
        master == null ||
        signature == null ||
        rawBytes == null ||
        replyRequested == null ||
        receivedAtMs == null ||
        fromSnapshot == null) {
      return null;
    }
    return PeerVerificationClaim(
      peerUserId: userId.toLowerCase(),
      subjectUserId: subject.toLowerCase(),
      signerUserId: signer.toLowerCase(),
      subjectMasterPublic: master,
      signature: signature,
      rawNoticeBytes: rawBytes,
      replyRequested: replyRequested,
      receivedAtMs: receivedAtMs,
      fromSnapshot: fromSnapshot,
    );
  }

  CarriedOverConfirmation? _carriedOverFromProjectionRow(
    String userId,
    QueryRow row,
  ) {
    final peerMaster = row.readNullable<Uint8List>(
      'carried_peer_master_public',
    );
    final ownMaster = row.readNullable<Uint8List>('carried_own_master_public');
    if (peerMaster == null || ownMaster == null) {
      return null;
    }
    return CarriedOverConfirmation(
      peerUserId: userId.toLowerCase(),
      peerMasterPublic: peerMaster,
      ownMasterPublic: ownMaster,
    );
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
  Future<String?> readKnownContactUsername(String userId) async {
    bool reliable(String username) =>
        username == ContactUsernamePolicy.normalize(username) &&
        ContactUsernamePolicy.isValid(username);

    final entry = await readContactEntry(userId);
    if (entry != null && reliable(entry.username)) return entry.username;
    // This cache contains usernames carried over from the legacy directory.
    // It is separate from roster labels and authenticated display names.
    final retained =
        await (database.select(database.coMemberNames)
              ..where((row) => row.userId.equals(userId.toLowerCase())))
            .getSingleOrNull();
    final username = retained?.username;
    return username != null && reliable(username) ? username : null;
  }

  @override
  Future<BlockedPeerRecord?> readBlockedPeer(String userId) async {
    try {
      final row =
          await (database.select(database.blockedPeers)
                ..where((row) => row.userId.equals(userId.toLowerCase())))
              .getSingleOrNull();
      return row == null ? null : _blockRecord(row);
    } on Exception {
      throw const ContactEvidenceUnavailable();
    }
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
        if (!present) await pruneCoMemberNames(ownUserId: ownUserId);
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
      return await database.guardedWrite(
        ownershipGuard,
        () => operation(target, author),
      );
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
  }) => database.guardedWrite(ownershipGuard, () async {
    _rejectSelf(records.map((record) => record.targetUserId), ownUserId);
    var removed = false;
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
      removed = removed || !record.present;
    }
    if (removed) await pruneCoMemberNames(ownUserId: ownUserId);
  });

  @override
  Future<void> applyBlockedPeerRecordsInsideTransaction(
    List<BlockedPeerRecord> records, {
    required String ownUserId,
  }) => database.guardedWrite(ownershipGuard, () async {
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

  @override
  Future<void> pruneCoMemberNames({String? ownUserId}) =>
      database.pruneCoMemberNames(ownUserId);

  static const _directoryMigrationKey = 'contacts.directory_migrated.v1';

  /// Converts the legacy cache once. The session bootstrap can join this
  /// transaction with its durable enqueue of the returned kind-1 records.
  Future<List<ContactEntryRecord>> migrateLegacyDirectory({
    required String ownUserId,
    required String localDeviceId,
  }) => database.guardedWrite(ownershipGuard, () async {
    final own = protocolUuidString(protocolUuidBytes(ownUserId));
    final author = protocolUuidBytes(localDeviceId);
    final marker =
        await (database.select(
              database.localPreferences,
            )..where((row) => row.preferenceKey.equals(_directoryMigrationKey)))
            .getSingleOrNull();
    if (marker != null) return const [];

    final legacy = await database.select(database.users).get();
    final names = <String, String>{};
    for (final user in legacy) {
      final name = utf8.decode(
        user.directoryEntryCiphertext,
        allowMalformed: true,
      );
      if (ContactUsernamePolicy.isValid(name) &&
          name == ContactUsernamePolicy.normalize(name)) {
        names[user.userId.toLowerCase()] = name;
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
    final peers = {
      for (final conversation in direct) conversation.peerUserId!.toLowerCase(),
    };
    for (final row in trust) {
      final userId = row.preferenceKey.substring(_trustPrefix.length);
      if (_decodeTrustRecord(userId, row.valueCiphertext)?.state ==
          ContactTrustState.verified) {
        peers.add(userId.toLowerCase());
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
WHERE NOT EXISTS (SELECT 1 FROM profiles WHERE user_id = users.user_id)
  AND NOT EXISTS (SELECT 1 FROM devices WHERE user_id = users.user_id)
  AND NOT EXISTS (SELECT 1 FROM ${database.deviceLogRecords.actualTableName} WHERE user_id = users.user_id)
''',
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
      return const Result.failure(ContactEvidenceUnavailable.failure);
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
      return const Result.failure(ContactEvidenceUnavailable.failure);
    }
  }

  @override
  Future<Result<void>> writeTrust(ContactTrustRecord trust) async {
    try {
      await database.guardedWrite<void>(
        ownershipGuard,
        () => _writeTrustInsideTransaction(trust),
      );
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<void> _writeTrustInsideTransaction(ContactTrustRecord trust) async {
    await database
        .into(database.localPreferences)
        .insertOnConflictUpdate(
          LocalPreferencesCompanion.insert(
            preferenceKey: '$_trustPrefix${trust.userId}',
            valueCiphertext: _encodeTrust(trust),
            valueVersion: _formatVersion,
          ),
        );
    final normalizedId = trust.userId.toLowerCase();
    if (trust.state == ContactTrustState.masterKeyChanged ||
        trust.state == ContactTrustState.unverified ||
        trust.confirmedMasterPublic == null) {
      await deleteCarriedOverConfirmationInsideTransaction(normalizedId);
    } else if (trust.state == ContactTrustState.verified) {
      final carried = await readCarriedOverConfirmation(normalizedId);
      if (carried != null &&
          !_same(carried.peerMasterPublic, trust.confirmedMasterPublic!)) {
        await deleteCarriedOverConfirmationInsideTransaction(normalizedId);
      }
    }
    await _reconcilePendingInitialNoticeWithTrustInsideTransaction(trust);
  }

  Future<void> _reconcilePendingInitialNoticeWithTrustInsideTransaction(
    ContactTrustRecord trust,
  ) async {
    final peerId = trust.userId.toLowerCase();
    final key = '$pendingInitialNoticePrefix$peerId';
    if (trust.state != ContactTrustState.verified ||
        trust.confirmedMasterPublic == null) {
      await (database.delete(
        database.localPreferences,
      )..where((entry) => entry.preferenceKey.equals(key))).go();
      return;
    }
    final row = await (database.select(
      database.localPreferences,
    )..where((entry) => entry.preferenceKey.equals(key))).getSingleOrNull();
    if (row == null) {
      return;
    }
    final decoded = _decodePendingInitialNotice(peerId, row.valueCiphertext);
    if (decoded == null ||
        !_same(decoded.confirmedMasterPublic, trust.confirmedMasterPublic!)) {
      await (database.delete(
        database.localPreferences,
      )..where((entry) => entry.preferenceKey.equals(key))).go();
    }
  }

  @override
  Future<Result<List<PeerPublicDevice>>> readDevices(String userId) async {
    final List<Device> rows;
    try {
      rows =
          await (database.select(database.devices)
                ..where((entry) => entry.userId.equals(userId))
                ..orderBy([(entry) => OrderingTerm.asc(entry.deviceId)]))
              .get();
    } on Object {
      return const Result.failure(ContactEvidenceUnavailable.failure);
    }
    try {
      final devices = <PeerPublicDevice>[];
      bool? ownAccount;
      for (final row in rows) {
        final bytes = row.publicBundle;
        if (bytes == null || bytes.isEmpty) {
          if (ownAccount == null) {
            final owner = await _readOwnerConsistency();
            ownAccount =
                !owner.conflicting &&
                (owner.sessionUserId ?? owner.storedOwner) == userId;
          }
          // Old listings wrote an empty blob and kept the ETag and date
          // when retiring a row. A versioned empty blob is always invalid.
          if (ownAccount && (bytes == null || row.isLegacyListingPlaceholder)) {
            continue;
          }
          throw const FormatException();
        }
        final device = _decodeDevice(bytes);
        if (device.deviceId != row.deviceId) throw const FormatException();
        devices.add(device);
      }
      return Result.success(devices);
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
      await database.guardedWrite<void>(
        ownershipGuard,
        () => _replaceDevicesInsideTransaction(userId, devices),
      );
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<void> _replaceDevicesInsideTransaction(
    String userId,
    List<PeerPublicDevice> devices,
  ) async {
    await database.ensureUserAnchor(userId);
    final previous = await (database.select(
      database.devices,
    )..where((entry) => entry.userId.equals(userId))).get();
    final remaining = {for (final row in previous) row.deviceId: row};
    final session = await database
        .select(database.accountSessions)
        .getSingleOrNull();
    final sessionDevice = session?.deviceIdCiphertext;
    final localId =
        session != null &&
            sessionDevice != null &&
            utf8.decode(session.userIdCiphertext) == userId
        ? utf8.decode(sessionDevice)
        : null;
    // Older enrollment rows have a rotation day but no current-device flag.
    bool hasMaintenanceState(Device row) =>
        row.isCurrentDevice ||
        row.deviceId == localId ||
        row.lastSignedPrekeyRotationUnixDay > 0;
    for (final device in devices) {
      final old = remaining.remove(device.deviceId);
      final bundle = Value(_encodeDevice(device));
      final state = device.isUnsigned ? 1 : 0;
      if (old == null) {
        // A plain insert rejects duplicate IDs and IDs owned by another user.
        await database
            .into(database.devices)
            .insert(
              DevicesCompanion.insert(
                deviceId: device.deviceId,
                userId: userId,
                publicBundle: bundle,
                revocationState: state,
                bundleVersion: Value(device.bundleVersion),
              ),
            );
      } else {
        await (database.update(
          database.devices,
        )..where((d) => d.deviceId.equals(device.deviceId))).write(
          DevicesCompanion(
            publicBundle: bundle,
            revocationState: Value(state),
            // Native prekey commit advances the local version atomically
            // with the secret. The refreshed version is in publicBundle.
            bundleVersion: hasMaintenanceState(old) && old.bundleVersion != null
                ? const Value.absent()
                : Value(device.bundleVersion),
          ),
        );
      }
    }
    for (final old in remaining.values) {
      final local = hasMaintenanceState(old);
      if (old.ownerListing || local) {
        await (database.update(
          database.devices,
        )..where((d) => d.deviceId.equals(old.deviceId))).write(
          DevicesCompanion(
            publicBundle: const Value(null),
            revocationState: const Value(1),
            bundleVersion: local ? const Value.absent() : const Value(null),
          ),
        );
      } else {
        await (database.delete(
          database.devices,
        )..where((d) => d.deviceId.equals(old.deviceId))).go();
      }
    }
  }

  @override
  Future<Result<void>> appendVerifiedLogRecords(
    String userId,
    List<VerifiedDeviceLogRecord> records,
  ) async {
    try {
      await database.guardedWrite<void>(
        ownershipGuard,
        () => _appendVerifiedLogRecordsInsideTransaction(userId, records),
      );
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<void> _appendVerifiedLogRecordsInsideTransaction(
    String userId,
    List<VerifiedDeviceLogRecord> records,
  ) async {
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
  }

  @override
  Future<PeerVerificationClaim?> readVerificationClaim(
    String peerUserId,
  ) async {
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) return null;
    return _readSubjectClaim(peerUserId, activeSubject);
  }

  Future<PeerVerificationClaim?> _readSubjectClaim(
    String peerUserId,
    ({String userId, Uint8List masterPublic, LocalAccountIdentity identity})
    activeSubject,
  ) async {
    final row =
        await (database.select(database.peerVerificationClaims)..where(
              (entry) =>
                  entry.subjectUserId.equals(activeSubject.userId) &
                  entry.peerUserId.equals(peerUserId.toLowerCase()),
            ))
            .getSingleOrNull();
    return _validatedClaimRowForSubject(row, activeSubject);
  }

  @override
  Future<List<PeerVerificationClaim>> readAllVerificationClaims() async {
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) return const [];
    final rows =
        await (database.select(database.peerVerificationClaims)
              ..where(
                (entry) => entry.subjectUserId.equals(activeSubject.userId),
              )
              ..orderBy([(entry) => OrderingTerm.asc(entry.peerUserId)]))
            .get();
    final claims = <PeerVerificationClaim>[];
    for (final row in rows) {
      final claim = _validatedClaimRowForSubject(row, activeSubject);
      if (claim != null) {
        claims.add(claim);
      }
    }
    return List<PeerVerificationClaim>.unmodifiable(claims);
  }

  @override
  Stream<PeerVerificationClaim?> watchVerificationClaim(String peerUserId) {
    final peerId = peerUserId.toLowerCase();
    final expectedOwnerFilter = _expectedOwnerSqlFilter();
    return _guardStream(
      () => database
          .customSelect(
            '''
SELECT subject_user_id, peer_user_id, signer_user_id, subject_master_public,
       signature, raw_notice_bytes, reply_requested, received_at_ms, from_snapshot
FROM peer_verification_claims
WHERE peer_user_id = ?
  AND subject_user_id = (
    SELECT LOWER(CAST(user_id_ciphertext AS TEXT))
    FROM account_session
    WHERE (SELECT COUNT(*) FROM account_session) = 1
    LIMIT 1
  )
  AND (? = '' OR subject_user_id = ?)
LIMIT 1
''',
            variables: [
              Variable<String>(peerId),
              Variable<String>(expectedOwnerFilter),
              Variable<String>(expectedOwnerFilter),
            ],
            readsFrom: {
              database.peerVerificationClaims,
              database.accountSessions,
              database.secureSecrets,
              database.localPreferences,
            },
          )
          .watchSingleOrNull()
          .asyncMap((row) async {
            if (row == null) return null;
            final activeSubject = await _resolveActiveSubjectContext();
            if (activeSubject == null) return null;
            return _validatedClaimForSubject(
              _claimFromSelectRow(row),
              activeSubject,
            );
          })
          .distinct(),
      null,
    );
  }

  @override
  Stream<List<PeerVerificationClaim>> watchAllVerificationClaims() {
    final expectedOwnerFilter = _expectedOwnerSqlFilter();
    return _guardStream(
      () => database
          .customSelect(
            '''
SELECT subject_user_id, peer_user_id, signer_user_id, subject_master_public,
       signature, raw_notice_bytes, reply_requested, received_at_ms, from_snapshot
FROM peer_verification_claims
WHERE subject_user_id = (
  SELECT LOWER(CAST(user_id_ciphertext AS TEXT))
  FROM account_session
  WHERE (SELECT COUNT(*) FROM account_session) = 1
  LIMIT 1
)
  AND (? = '' OR subject_user_id = ?)
ORDER BY peer_user_id
''',
            variables: [
              Variable<String>(expectedOwnerFilter),
              Variable<String>(expectedOwnerFilter),
            ],
            readsFrom: {
              database.peerVerificationClaims,
              database.accountSessions,
              database.secureSecrets,
              database.localPreferences,
            },
          )
          .watch()
          .asyncMap((rows) async {
            final activeSubject = await _resolveActiveSubjectContext();
            if (activeSubject == null) return const <PeerVerificationClaim>[];
            final claims = <PeerVerificationClaim>[];
            for (final row in rows) {
              final claim = _validatedClaimForSubject(
                _claimFromSelectRow(row),
                activeSubject,
              );
              if (claim != null) {
                claims.add(claim);
              }
            }
            return List<PeerVerificationClaim>.unmodifiable(claims);
          })
          .distinct(_sameClaimList),
      const <PeerVerificationClaim>[],
    );
  }

  static bool _sameClaimList(
    List<PeerVerificationClaim> left,
    List<PeerVerificationClaim> right,
  ) {
    if (identical(left, right)) return true;
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index += 1) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }

  @override
  Future<void> storeVerificationClaim(PeerVerificationClaim claim) =>
      database.guardedWrite<void>(
        ownershipGuard,
        () => storeVerificationClaimInsideTransaction(claim),
      );

  @override
  Future<void> storeVerificationClaimInsideTransaction(
    PeerVerificationClaim claim,
  ) async {
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) {
      throw StateError(
        'Cannot store a verification claim without active account ownership.',
      );
    }
    final normalizedClaim = PeerVerificationClaim(
      peerUserId: claim.peerUserId.toLowerCase(),
      subjectUserId: claim.subjectUserId.toLowerCase(),
      signerUserId: claim.signerUserId.toLowerCase(),
      subjectMasterPublic: claim.subjectMasterPublic,
      signature: claim.signature,
      rawNoticeBytes: claim.rawNoticeBytes,
      replyRequested: claim.replyRequested,
      receivedAtMs: claim.receivedAtMs,
      fromSnapshot: claim.fromSnapshot,
    );
    if (_validatedClaimForSubject(normalizedClaim, activeSubject) == null) {
      throw StateError(
        'Verification claim evidence does not match active subject or key.',
      );
    }
    final subjectId = activeSubject.userId;
    final peerId = normalizedClaim.peerUserId;
    final signerId = normalizedClaim.signerUserId;
    final existing =
        await (database.select(database.peerVerificationClaims)..where(
              (entry) =>
                  entry.subjectUserId.equals(subjectId) &
                  entry.peerUserId.equals(peerId),
            ))
            .getSingleOrNull();
    if (existing != null &&
        _same(existing.rawNoticeBytes, normalizedClaim.rawNoticeBytes)) {
      if (existing.fromSnapshot && !normalizedClaim.fromSnapshot) {
        await (database.update(database.peerVerificationClaims)..where(
              (entry) =>
                  entry.subjectUserId.equals(subjectId) &
                  entry.peerUserId.equals(peerId),
            ))
            .write(
              const PeerVerificationClaimsCompanion(fromSnapshot: Value(false)),
            );
      }
      return;
    }

    await database
        .into(database.peerVerificationClaims)
        .insertOnConflictUpdate(
          PeerVerificationClaimsCompanion.insert(
            subjectUserId: subjectId,
            peerUserId: peerId,
            signerUserId: signerId,
            subjectMasterPublic: Uint8List.fromList(
              normalizedClaim.subjectMasterPublic,
            ),
            signature: Uint8List.fromList(normalizedClaim.signature),
            rawNoticeBytes: Uint8List.fromList(normalizedClaim.rawNoticeBytes),
            replyRequested: normalizedClaim.replyRequested,
            receivedAtMs: normalizedClaim.receivedAtMs,
            fromSnapshot: Value(normalizedClaim.fromSnapshot),
          ),
        );
    await _pruneUnauthenticatedClaimsInsideTransaction(
      expiryCutoffMs: clock == null
          ? null
          : max(
              clock!.call().toUtc().millisecondsSinceEpoch,
              normalizedClaim.receivedAtMs,
            ),
    );
  }

  @override
  Future<int> pruneExpiredUnauthenticatedClaims({int? nowMs}) =>
      database.guardedWrite<int>(
        ownershipGuard,
        () => _pruneUnauthenticatedClaimsInsideTransaction(
          expiryCutoffMs:
              nowMs ?? (clock ?? DateTime.now)().toUtc().millisecondsSinceEpoch,
        ),
      );

  @override
  Future<void> deleteVerificationClaim(String peerUserId) =>
      database.guardedWrite<void>(
        ownershipGuard,
        () => deleteVerificationClaimInsideTransaction(peerUserId),
      );

  @override
  Future<void> deleteVerificationClaimInsideTransaction(
    String peerUserId,
  ) async {
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) {
      throw StateError(
        'Cannot delete a verification claim without active account ownership.',
      );
    }
    await (database.delete(database.peerVerificationClaims)..where(
          (entry) =>
              entry.subjectUserId.equals(activeSubject.userId) &
              entry.peerUserId.equals(peerUserId.toLowerCase()),
        ))
        .go();
  }

  @override
  Future<CarriedOverConfirmation?> readCarriedOverConfirmation(
    String peerUserId,
  ) async {
    final row =
        await (database.select(database.carriedOverConfirmations)..where(
              (entry) => entry.peerUserId.equals(peerUserId.toLowerCase()),
            ))
            .getSingleOrNull();
    return row == null ? null : _carriedOverFromRow(row);
  }

  @override
  Future<List<CarriedOverConfirmation>>
  readAllCarriedOverConfirmations() async {
    final rows = await (database.select(
      database.carriedOverConfirmations,
    )..orderBy([(entry) => OrderingTerm.asc(entry.peerUserId)])).get();
    return rows.map(_carriedOverFromRow).toList(growable: false);
  }

  @override
  Future<void> storeCarriedOverConfirmations(
    List<CarriedOverConfirmation> confirmations,
  ) => database.guardedWrite<void>(
    ownershipGuard,
    () => storeCarriedOverConfirmationsInsideTransaction(confirmations),
  );

  @override
  Future<void> storeCarriedOverConfirmationsInsideTransaction(
    List<CarriedOverConfirmation> confirmations,
  ) async {
    for (final confirmation in confirmations) {
      await database
          .into(database.carriedOverConfirmations)
          .insertOnConflictUpdate(
            CarriedOverConfirmationsCompanion.insert(
              peerUserId: confirmation.peerUserId.toLowerCase(),
              peerMasterPublic: Uint8List.fromList(
                confirmation.peerMasterPublic,
              ),
              ownMasterPublic: Uint8List.fromList(confirmation.ownMasterPublic),
            ),
          );
    }
  }

  @override
  Future<void> deleteCarriedOverConfirmation(String peerUserId) =>
      database.guardedWrite<void>(
        ownershipGuard,
        () => deleteCarriedOverConfirmationInsideTransaction(peerUserId),
      );

  @override
  Future<void> deleteCarriedOverConfirmationInsideTransaction(
    String peerUserId,
  ) async {
    await (database.delete(database.carriedOverConfirmations)
          ..where((entry) => entry.peerUserId.equals(peerUserId.toLowerCase())))
        .go();
  }

  @override
  Future<PeerNoticeState?> readPeerNoticeState(String peerUserId) async {
    final row =
        await (database.select(database.peerNoticeStates)..where(
              (entry) => entry.peerUserId.equals(peerUserId.toLowerCase()),
            ))
            .getSingleOrNull();
    return row == null
        ? null
        : PeerNoticeState(
            peerUserId: row.peerUserId,
            lastDailyNoticeUtcDay: row.lastDailyNoticeUtcDay,
            protocolNoticeVersion: row.protocolNoticeVersion,
          );
  }

  @override
  Future<void> recordDailyNoticeSent({
    required String peerUserId,
    required int utcDay,
  }) => database.guardedWrite<void>(ownershipGuard, () async {
    final peerId = peerUserId.toLowerCase();
    await database
        .into(database.peerNoticeStates)
        .insert(
          PeerNoticeStatesCompanion.insert(
            peerUserId: peerId,
            lastDailyNoticeUtcDay: Value(utcDay),
          ),
          onConflict: DoUpdate(
            (_) =>
                PeerNoticeStatesCompanion(lastDailyNoticeUtcDay: Value(utcDay)),
          ),
        );
  });

  @override
  Future<void> recordProtocolNoticeVersion({
    required String peerUserId,
    required int version,
  }) => database.guardedWrite<void>(
    ownershipGuard,
    () => recordProtocolNoticeInsideTransaction(
      peerUserId: peerUserId,
      version: version,
    ),
  );

  @override
  Future<void> recordProtocolNoticeInsideTransaction({
    required String peerUserId,
    required int version,
  }) async {
    final peerId = peerUserId.toLowerCase();
    await database
        .into(database.peerNoticeStates)
        .insert(
          PeerNoticeStatesCompanion.insert(
            peerUserId: peerId,
            protocolNoticeVersion: Value(version),
          ),
          onConflict: DoUpdate(
            (_) => PeerNoticeStatesCompanion(
              protocolNoticeVersion: Value(version),
            ),
          ),
        );
  }

  @override
  Future<DirectConversationTrustState> readDirectConversationTrustState(
    String peerUserId,
  ) async {
    try {
      final peerId = peerUserId.toLowerCase();
      final subject = await _resolveActiveSubjectContext();
      if (subject == null) throw const ContactEvidenceUnavailable();
      final evaluated = await _evaluatePeerDirectTrust(
        localIdentity: subject.identity,
        isBlocked: (await readBlockedPeer(peerId))?.blocked ?? false,
        storedTrust: requireContactEvidence(await readTrust(peerId)),
        hasGlobalFork: requireContactEvidence(await hasAnyDeviceLogFork()),
        claim: await _readSubjectClaim(peerId, subject),
        carriedOver: await readCarriedOverConfirmation(peerId),
        nowMs: (clock ?? DateTime.now)().toUtc().millisecondsSinceEpoch,
      );
      if (ownershipGuard?.isActive() == false) {
        throw const ContactEvidenceUnavailable();
      }
      return evaluated.directTrustState;
    } on Exception {
      throw const ContactEvidenceUnavailable();
    }
  }

  @override
  Future<List<String>> readAwaitingPeerUserIds() async {
    final forkResult = await hasAnyDeviceLogFork();
    if (requireContactEvidence(forkResult)) return const [];
    final trusts = await readAllTrustRecords();
    if (trusts.isEmpty) {
      return const [];
    }
    final localIdentity = requireContactEvidence(await readLocalIdentity());
    final nowMs = (clock ?? DateTime.now)().toUtc().millisecondsSinceEpoch;
    final awaiting = <String>[];
    for (final trust in trusts) {
      if (trust.state != ContactTrustState.verified) {
        continue;
      }
      final peerId = trust.userId.toLowerCase();
      final blocked = (await readBlockedPeer(peerId))?.blocked ?? false;
      final claim = await readVerificationClaim(peerId);
      final carriedOver = await readCarriedOverConfirmation(peerId);
      final evaluated = await _evaluatePeerDirectTrust(
        localIdentity: localIdentity,
        isBlocked: blocked,
        storedTrust: trust,
        hasGlobalFork: false,
        claim: claim,
        carriedOver: carriedOver,
        nowMs: nowMs,
      );
      if (evaluated.directTrustState ==
          DirectConversationTrustState.awaitingPeer) {
        awaiting.add(peerId);
      }
    }
    return List<String>.unmodifiable(awaiting);
  }

  @override
  Future<void> clearVerificationClaimReplyRequested({
    required String peerUserId,
    required Uint8List rawNoticeBytes,
    String? subjectUserId,
  }) async {
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) {
      return;
    }
    if (subjectUserId != null &&
        activeSubject.userId != subjectUserId.toLowerCase()) {
      return;
    }
    final peerId = peerUserId.toLowerCase();
    await (database.update(database.peerVerificationClaims)..where(
          (entry) =>
              entry.subjectUserId.equals(activeSubject.userId) &
              entry.peerUserId.equals(peerId) &
              entry.rawNoticeBytes.equals(rawNoticeBytes) &
              entry.replyRequested.equals(true),
        ))
        .write(
          const PeerVerificationClaimsCompanion(replyRequested: Value(false)),
        );
  }

  @override
  Future<Result<PendingInitialVerificationNotice?>>
  writeVerifiedTrustWithInitialNotice({
    required ContactTrustRecord trust,
    LocalAccountIdentity? expectedOwner,
    String? operationId,
    String? eventId,
  }) async {
    try {
      return await database.guardedWrite(ownershipGuard, () async {
        final activeSubject = await _resolveActiveSubjectContext();
        if (activeSubject == null) {
          return const Result.failure(
            StorageFailure(StorageFailureKind.unavailable),
          );
        }
        if (expectedOwner != null &&
            (activeSubject.userId != expectedOwner.userId.toLowerCase() ||
                activeSubject.identity.deviceId != expectedOwner.deviceId ||
                !_same(
                  activeSubject.masterPublic,
                  expectedOwner.identityPackage.masterPub,
                ))) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.policyBlocked),
          );
        }
        final peerId = normalizeCanonicalContactUuid(trust.userId);
        if (peerId == null ||
            peerId == activeSubject.userId ||
            trust.state != ContactTrustState.verified ||
            trust.confirmedMasterPublic == null ||
            trust.attestation == null) {
          return const Result.failure(
            ValidationFailure(ValidationFailureKind.invalidInput),
          );
        }
        if ((operationId == null) != (eventId == null)) {
          return const Result.failure(
            ValidationFailure(ValidationFailureKind.invalidInput),
          );
        }
        final isBlocked = (await readBlockedPeer(peerId))?.blocked ?? false;
        if (isBlocked) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.policyBlocked),
          );
        }
        await _writeTrustInsideTransaction(trust);
        final forkResult = await hasAnyDeviceLogFork();
        final hasGlobalFork = requireContactEvidence(forkResult);
        final claim = await readVerificationClaim(peerId);
        final carriedOver = await readCarriedOverConfirmation(peerId);
        final nowMs = (clock ?? DateTime.now)().toUtc().millisecondsSinceEpoch;
        final evaluated = await _evaluatePeerDirectTrust(
          localIdentity: activeSubject.identity,
          isBlocked: isBlocked,
          storedTrust: trust,
          hasGlobalFork: hasGlobalFork,
          claim: claim,
          carriedOver: carriedOver,
          nowMs: nowMs,
        );
        final replyRequested =
            evaluated.directTrustState != DirectConversationTrustState.mutual;
        Uint8List? capturedClaimBytes;
        if (!replyRequested &&
            claim != null &&
            claim.replyRequested &&
            claim.subjectUserId.toLowerCase() == activeSubject.userId &&
            claim.peerUserId.toLowerCase() == peerId) {
          capturedClaimBytes = claim.rawNoticeBytes;
        }
        final notice = PendingInitialVerificationNotice(
          subjectUserId: activeSubject.userId,
          subjectMasterPublic: activeSubject.masterPublic,
          peerUserId: peerId,
          confirmedMasterPublic: trust.confirmedMasterPublic!,
          replyRequested: replyRequested,
          operationId: operationId,
          eventId: eventId,
          capturedClaimRawNoticeBytes: capturedClaimBytes,
        );
        await database
            .into(database.localPreferences)
            .insertOnConflictUpdate(
              LocalPreferencesCompanion.insert(
                preferenceKey: '$pendingInitialNoticePrefix$peerId',
                valueCiphertext: _encodePendingInitialNotice(notice),
                valueVersion: _formatVersion,
              ),
            );
        return Result.success(notice);
      });
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<PendingInitialVerificationNotice?>
  readPendingInitialVerificationNotice(String peerUserId) async {
    final peerId = normalizeCanonicalContactUuid(peerUserId);
    if (peerId == null) {
      return null;
    }
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) {
      return null;
    }
    final row =
        await (database.select(database.localPreferences)..where(
              (entry) => entry.preferenceKey.equals(
                '$pendingInitialNoticePrefix$peerId',
              ),
            ))
            .getSingleOrNull();
    if (row == null) {
      return null;
    }
    return _validatedPendingInitialNotice(
      peerId: peerId,
      bytes: row.valueCiphertext,
      activeSubject: activeSubject,
    );
  }

  @override
  Future<List<PendingInitialVerificationNotice>>
  readAllPendingInitialVerificationNotices() async {
    final rows =
        await (database.select(database.localPreferences)
              ..where(
                (entry) =>
                    entry.preferenceKey.like('$pendingInitialNoticePrefix%'),
              )
              ..orderBy([(entry) => OrderingTerm.asc(entry.preferenceKey)]))
            .get();
    if (rows.isEmpty) return const [];
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) {
      return const [];
    }
    final notices = <PendingInitialVerificationNotice>[];
    for (final row in rows) {
      final peerId = row.preferenceKey.substring(
        pendingInitialNoticePrefix.length,
      );
      final notice = _validatedPendingInitialNotice(
        peerId: peerId,
        bytes: row.valueCiphertext,
        activeSubject: activeSubject,
      );
      if (notice != null) {
        notices.add(notice);
      }
    }
    return List<PendingInitialVerificationNotice>.unmodifiable(notices);
  }

  Future<List<PendingInitialVerificationNotice>>
  readScheduledInitialVerificationNotices() async {
    final notices = await readAllPendingInitialVerificationNotices();
    if (notices.isEmpty) return notices;
    final posture = await hasAnyDeviceLogFork();
    if (posture is! Success<bool> || posture.value) return const [];
    final blocked = await database.select(database.blockedPeers).get();
    final blockedIds = {
      for (final peer in blocked)
        if (_blockRecord(peer).blocked) peer.userId,
    };
    return [
      for (final notice in notices)
        if (!blockedIds.contains(notice.peerUserId)) notice,
    ];
  }

  @override
  Future<Result<bool>> replacePendingInitialVerificationNotice({
    required PendingInitialVerificationNotice expected,
    required PendingInitialVerificationNotice? replacement,
    bool failed = false,
    String? satisfiedClaimSubjectUserId,
  }) async {
    try {
      return await database.guardedWrite(ownershipGuard, () async {
        final existing = await readPendingInitialVerificationNotice(
          expected.peerUserId,
        );
        if (existing == null ||
            !_same(
              _encodePendingInitialNotice(existing),
              _encodePendingInitialNotice(expected),
            )) {
          return const Result.success(false);
        }
        final key = '$pendingInitialNoticePrefix${expected.peerUserId}';
        if (replacement == null) {
          if (failed) {
            await recordFailedNoticeInsideTransaction(expected.peerUserId);
          }
          final captured = expected.capturedClaimRawNoticeBytes;
          if (satisfiedClaimSubjectUserId != null && captured != null) {
            await clearVerificationClaimReplyRequested(
              peerUserId: expected.peerUserId,
              rawNoticeBytes: captured,
              subjectUserId: satisfiedClaimSubjectUserId,
            );
          }
          await (database.delete(
            database.localPreferences,
          )..where((entry) => entry.preferenceKey.equals(key))).go();
        } else {
          await (database.update(
            database.localPreferences,
          )..where((entry) => entry.preferenceKey.equals(key))).write(
            LocalPreferencesCompanion(
              valueCiphertext: Value(_encodePendingInitialNotice(replacement)),
            ),
          );
        }
        return const Result.success(true);
      });
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<
    ({
      ContactTrustState effectiveTrustState,
      DirectConversationTrustState directTrustState,
      bool claimSignatureValid,
    })
  >
  _evaluatePeerDirectTrust({
    required LocalAccountIdentity? localIdentity,
    required bool isBlocked,
    required ContactTrustRecord? storedTrust,
    required bool hasGlobalFork,
    required PeerVerificationClaim? claim,
    required CarriedOverConfirmation? carriedOver,
    required int nowMs,
  }) async {
    var ownAttestationValid = true;
    var effectiveTrustState =
        storedTrust?.state ?? ContactTrustState.unverified;
    if (storedTrust != null &&
        storedTrust.state == ContactTrustState.verified) {
      ownAttestationValid = await _verifyOwnAttestation(
        localIdentity,
        storedTrust,
      );
      if (!ownAttestationValid) {
        effectiveTrustState = ContactTrustState.unverified;
      }
    }
    final claimSignatureValid = await _verifyClaimSignature(
      localIdentity,
      claim,
      storedTrust,
    );
    final directTrustState = evaluateDirectConversationTrustState(
      isBlocked: isBlocked,
      trust: storedTrust,
      hasAnyDeviceLogFork: hasGlobalFork,
      claim: claim,
      carriedOverConfirmation: carriedOver,
      ownMasterPublic: localIdentity?.identityPackage.masterPub,
      ownUserId: localIdentity?.userId,
      ownAttestationValid: ownAttestationValid,
      claimSignatureValid: claimSignatureValid,
      nowMs: nowMs,
    );
    return (
      effectiveTrustState: effectiveTrustState,
      directTrustState: directTrustState,
      claimSignatureValid: claimSignatureValid,
    );
  }

  @override
  Future<List<ContactTrustRecord>> readAllTrustRecords() async {
    final rows =
        await (database.select(database.localPreferences)
              ..where((entry) => entry.preferenceKey.like('$_trustPrefix%'))
              ..orderBy([(entry) => OrderingTerm.asc(entry.preferenceKey)]))
            .get();
    final records = <ContactTrustRecord>[];
    for (final row in rows) {
      final userId = row.preferenceKey.substring(_trustPrefix.length);
      final trust = _decodeTrustRecord(userId, row.valueCiphertext);
      if (trust != null) {
        records.add(trust);
      }
    }
    return List<ContactTrustRecord>.unmodifiable(records);
  }

  /// Distinct canonical peer UUIDs from this account's local contact,
  /// direct conversation, block, and authoritative trust/identity tables,
  /// excluding [currentUserId] and failing closed on owner mismatch.
  Future<List<String>> readEligibleDirectPeerCandidates({
    required String currentUserId,
  }) async {
    final current = normalizeCanonicalContactUuid(currentUserId);
    if (current == null) {
      return const [];
    }
    final owner = await _readOwnerConsistency();
    if (owner.conflicting ||
        (owner.sessionUserId != null && owner.sessionUserId != current) ||
        (owner.storedOwner != null && owner.storedOwner != current)) {
      return const [];
    }
    final identitySecret = await _readConsistentIdentityPackage(current);
    if (identitySecret.rejected) {
      return const [];
    }
    final localIdentity = await _readLocalIdentityOrNull();
    if (localIdentity != null &&
        normalizeCanonicalContactUuid(localIdentity.userId) != current) {
      return const [];
    }
    final effectiveIdentity =
        localIdentity ??
        (identitySecret.package == null
            ? null
            : LocalAccountIdentity(
                userId: current,
                deviceId: '',
                username: '',
                identityPackage: identitySecret.package!,
              ));
    final candidates = <String>{};
    void addCandidate(String? rawUserId) {
      final normalized = normalizeCanonicalContactUuid(rawUserId);
      if (normalized != null &&
          normalized == rawUserId &&
          normalized != current) {
        candidates.add(normalized);
      }
    }

    final contactRows = await database
        .customSelect(
          'SELECT user_id FROM contact_entries WHERE user_id <> ?',
          variables: [Variable<String>(current)],
          readsFrom: {database.contactEntries},
        )
        .get();
    for (final row in contactRows) {
      addCandidate(row.read<String>('user_id'));
    }

    final conversationRows = await database
        .customSelect(
          '''
SELECT peer_user_id AS user_id
FROM conversations
WHERE kind = ? AND peer_user_id IS NOT NULL AND peer_user_id <> ?
''',
          variables: [
            Variable<int>(ConversationKind.direct.index),
            Variable<String>(current),
          ],
          readsFrom: {database.conversations},
        )
        .get();
    for (final row in conversationRows) {
      addCandidate(row.read<String>('user_id'));
    }

    final trustByUserId = <String, ContactTrustRecord>{};
    for (final trust in await readAllTrustRecords()) {
      final normalized = normalizeCanonicalContactUuid(trust.userId);
      if (normalized == null ||
          normalized != trust.userId ||
          normalized == current) {
        continue;
      }
      trustByUserId[normalized] = trust;
      if (await _isEligibleTrustCandidate(effectiveIdentity, trust)) {
        candidates.add(normalized);
      }
    }

    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject != null && activeSubject.userId == current) {
      for (final claim in await readAllVerificationClaims()) {
        final normalized = normalizeCanonicalContactUuid(claim.peerUserId);
        if (normalized == null ||
            normalized != claim.peerUserId ||
            normalized == current) {
          continue;
        }
        if (await _isStoredClaimAuthentic(
          activeSubject.identity,
          claim,
          trustByUserId[normalized],
        )) {
          candidates.add(normalized);
        }
      }
    }

    final ownMasterPublic =
        activeSubject?.masterPublic ?? identitySecret.package?.masterPub;
    if (ownMasterPublic != null) {
      for (final carried in await readAllCarriedOverConfirmations()) {
        if (_same(carried.ownMasterPublic, ownMasterPublic)) {
          addCandidate(carried.peerUserId);
        }
      }
    }

    for (final blocked in await database.select(database.blockedPeers).get()) {
      if (blocked.blocked) {
        addCandidate(blocked.userId);
      }
    }

    final sorted = candidates.toList(growable: false)..sort();
    return List<String>.unmodifiable(sorted);
  }

  Future<({bool rejected, IdentityKeyPackage? package})>
  _readConsistentIdentityPackage(String currentUserId) async {
    final row =
        await (database.select(database.secureSecrets)
              ..where((entry) => entry.secretId.equals(_identitySecretId)))
            .getSingleOrNull();
    if (row == null) {
      return (rejected: false, package: null);
    }
    try {
      final pkg = IdentityKeyPackage.fromNative(
        row.wrappedCiphertextOrOpaqueHandle,
      );
      if (tryFormatContactUuidBytes(pkg.userId) != currentUserId ||
          pkg.masterPub.length != 32) {
        return (rejected: true, package: null);
      }
      return (rejected: false, package: pkg);
    } on EnrollmentCryptoFormatException {
      return (rejected: true, package: null);
    }
  }

  Future<bool> _isEligibleTrustCandidate(
    LocalAccountIdentity? localIdentity,
    ContactTrustRecord trust,
  ) async {
    switch (trust.state) {
      case ContactTrustState.verified:
        return _verifyOwnAttestation(localIdentity, trust);
      case ContactTrustState.masterKeyChanged:
      case ContactTrustState.invalidDevice:
      case ContactTrustState.deviceLogFork:
        if (trust.attestation != null && trust.confirmedMasterPublic != null) {
          return _verifyOwnAttestation(localIdentity, trust);
        }
        return trust.identity != null;
      case ContactTrustState.unverified:
      case ContactTrustState.identityUnavailable:
        return false;
    }
  }

  @override
  Future<void> applyOwnDeviceVerificationInsideTransaction({
    required ContactTrustRecord trust,
    List<PeerPublicDevice>? devices,
    List<VerifiedDeviceLogRecord>? logRecords,
  }) async {
    if (devices != null) {
      await _replaceDevicesInsideTransaction(trust.userId, devices);
    }
    if (logRecords != null && logRecords.isNotEmpty) {
      await _appendVerifiedLogRecordsInsideTransaction(
        trust.userId,
        logRecords,
      );
    }
    await _writeTrustInsideTransaction(trust);
  }

  Future<int> _pruneUnauthenticatedClaimsInsideTransaction({
    int? expiryCutoffMs,
  }) async {
    final activeSubject = await _resolveActiveSubjectContext();
    if (activeSubject == null) {
      return 0;
    }
    final rows =
        await (database.select(database.peerVerificationClaims)
              ..where(
                (entry) => entry.subjectUserId.equals(activeSubject.userId),
              )
              ..orderBy([
                (entry) => OrderingTerm.asc(entry.receivedAtMs),
                (entry) => OrderingTerm.asc(entry.peerUserId),
              ]))
            .get();
    if (rows.isEmpty) return 0;

    final unauthenticated = <PeerVerificationClaim>[];
    for (final row in rows) {
      final claim = _validatedClaimRowForSubject(row, activeSubject);
      if (claim == null) {
        await (database.delete(database.peerVerificationClaims)..where(
              (entry) =>
                  entry.subjectUserId.equals(activeSubject.userId) &
                  entry.peerUserId.equals(row.peerUserId),
            ))
            .go();
        continue;
      }
      final trustResult = await readTrust(claim.peerUserId);
      final trust = requireContactEvidence(trustResult);
      final authentic = await _isStoredClaimAuthentic(
        activeSubject.identity,
        claim,
        trust,
      );
      if (!authentic) {
        unauthenticated.add(claim);
      }
    }

    var deleted = 0;
    final remaining = <PeerVerificationClaim>[];
    for (final claim in unauthenticated) {
      if (expiryCutoffMs != null && claim.isExpiredAt(expiryCutoffMs)) {
        await deleteVerificationClaimInsideTransaction(claim.peerUserId);
        deleted += 1;
      } else {
        remaining.add(claim);
      }
    }
    while (remaining.length >
        MutualVerificationPolicy.maxUnauthenticatedClaims) {
      final evicted = remaining.removeAt(0);
      await deleteVerificationClaimInsideTransaction(evicted.peerUserId);
      deleted += 1;
    }
    return deleted;
  }

  PeerVerificationClaim _claimFromRow(StoredPeerVerificationClaimRow row) =>
      PeerVerificationClaim(
        peerUserId: row.peerUserId,
        subjectUserId: row.subjectUserId,
        signerUserId: row.signerUserId,
        subjectMasterPublic: row.subjectMasterPublic,
        signature: row.signature,
        rawNoticeBytes: row.rawNoticeBytes,
        replyRequested: row.replyRequested,
        receivedAtMs: row.receivedAtMs,
        fromSnapshot: row.fromSnapshot,
      );

  PeerVerificationClaim _claimFromSelectRow(QueryRow row) =>
      PeerVerificationClaim(
        peerUserId: row.read<String>('peer_user_id'),
        subjectUserId: row.read<String>('subject_user_id'),
        signerUserId: row.read<String>('signer_user_id'),
        subjectMasterPublic: row.read<Uint8List>('subject_master_public'),
        signature: row.read<Uint8List>('signature'),
        rawNoticeBytes: row.read<Uint8List>('raw_notice_bytes'),
        replyRequested: row.read<bool>('reply_requested'),
        receivedAtMs: row.read<int>('received_at_ms'),
        fromSnapshot: row.read<bool>('from_snapshot'),
      );

  PeerVerificationClaim? _validatedClaimRowForSubject(
    StoredPeerVerificationClaimRow? row,
    ({String userId, Uint8List masterPublic, LocalAccountIdentity identity})
    activeSubject,
  ) {
    if (row == null) return null;
    return _validatedClaimForSubject(_claimFromRow(row), activeSubject);
  }

  PeerVerificationClaim? _validatedClaimForSubject(
    PeerVerificationClaim? claim,
    ({String userId, Uint8List masterPublic, LocalAccountIdentity identity})?
    activeSubject,
  ) {
    if (claim == null || activeSubject == null) {
      return null;
    }
    final normalizedSubject = normalizeCanonicalContactUuid(
      claim.subjectUserId,
    );
    final normalizedPeer = normalizeCanonicalContactUuid(claim.peerUserId);
    final normalizedSigner = normalizeCanonicalContactUuid(claim.signerUserId);
    if (normalizedSubject == null ||
        normalizedPeer == null ||
        normalizedSigner == null ||
        normalizedSubject != activeSubject.userId ||
        normalizedPeer == activeSubject.userId ||
        normalizedSigner != normalizedPeer) {
      return null;
    }
    if (!_same(claim.subjectMasterPublic, activeSubject.masterPublic)) {
      return null;
    }
    if (!isValidPeerVerificationClaimEvidence(claim)) {
      return null;
    }
    return claim;
  }

  Stream<T> _guardStream<T>(Stream<T> Function() sourceFactory, T emptyValue) {
    final guard = ownershipGuard;
    if (guard == null) {
      return sourceFactory();
    }
    if (!guard.isActive()) {
      return Stream<T>.value(emptyValue);
    }
    final controller = StreamController<T>();
    StreamSubscription<T>? sourceSub;
    StreamSubscription<void>? invalidationSub;
    var terminated = false;

    void handleInvalidation() {
      if (terminated) return;
      terminated = true;
      if (sourceSub != null) {
        unawaited(sourceSub!.cancel());
        sourceSub = null;
      }
      if (invalidationSub != null) {
        unawaited(invalidationSub!.cancel());
        invalidationSub = null;
      }
      if (!controller.isClosed) {
        controller.add(emptyValue);
      }
    }

    controller.onListen = () {
      if (!guard.isActive()) {
        handleInvalidation();
        return;
      }
      invalidationSub = guard.invalidationStream?.listen((_) {
        if (!guard.isActive()) {
          handleInvalidation();
        }
      });
      sourceSub = sourceFactory().listen(
        (value) {
          if (!guard.isActive()) {
            handleInvalidation();
            return;
          }
          if (!controller.isClosed) {
            controller.add(value);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!guard.isActive()) {
            handleInvalidation();
            return;
          }
          if (!controller.isClosed) {
            controller.addError(error, stackTrace);
          }
        },
        onDone: () {
          if (!controller.isClosed) {
            unawaited(controller.close());
          }
        },
      );
    };
    controller.onCancel = () async {
      terminated = true;
      await sourceSub?.cancel();
      await invalidationSub?.cancel();
    };
    return controller.stream;
  }

  Future<({String? storedOwner, String? sessionUserId, bool conflicting})>
  _readOwnerConsistency() async {
    final ownerRow =
        await (database.select(database.localPreferences)..where(
              (entry) =>
                  entry.preferenceKey.equals(storeOwnershipPreferenceKey),
            ))
            .getSingleOrNull();
    String? storedOwner;
    if (ownerRow != null) {
      storedOwner = _decodeStoredOwnershipUserId(ownerRow);
      if (storedOwner == null) {
        return (storedOwner: null, sessionUserId: null, conflicting: true);
      }
    }
    final sessions = await database.select(database.accountSessions).get();
    if (sessions.length > 1) {
      return (storedOwner: storedOwner, sessionUserId: null, conflicting: true);
    }
    String? sessionUserId;
    if (sessions.length == 1) {
      try {
        sessionUserId = normalizeCanonicalContactUuid(
          utf8.decode(sessions.single.userIdCiphertext),
        );
      } on FormatException {
        return (
          storedOwner: storedOwner,
          sessionUserId: null,
          conflicting: true,
        );
      }
      if (sessionUserId == null) {
        return (
          storedOwner: storedOwner,
          sessionUserId: null,
          conflicting: true,
        );
      }
    }
    if (storedOwner != null &&
        sessionUserId != null &&
        storedOwner != sessionUserId) {
      return (
        storedOwner: storedOwner,
        sessionUserId: sessionUserId,
        conflicting: true,
      );
    }
    final guard = ownershipGuard;
    if (guard != null) {
      if (!guard.isActive()) {
        return (
          storedOwner: storedOwner,
          sessionUserId: sessionUserId,
          conflicting: true,
        );
      }
      final expectedOwner = normalizeCanonicalContactUuid(
        guard.expectedOwnerUserId,
      );
      if (expectedOwner == null ||
          (storedOwner != null && storedOwner != expectedOwner) ||
          (sessionUserId != null && sessionUserId != expectedOwner)) {
        return (
          storedOwner: storedOwner,
          sessionUserId: sessionUserId,
          conflicting: true,
        );
      }
    }
    return (
      storedOwner: storedOwner,
      sessionUserId: sessionUserId,
      conflicting: false,
    );
  }

  String? _decodeStoredOwnershipUserId(LocalPreference row) {
    if (row.valueVersion != 1) return null;
    try {
      final decoded = jsonDecode(
        utf8.decode(row.valueCiphertext, allowMalformed: false),
      );
      if (decoded is! Map<String, Object?>) return null;
      if (decoded['version'] != 1) return null;
      final rawUserId = decoded['user_id'];
      if (rawUserId is! String) return null;
      return normalizeCanonicalContactUuid(rawUserId);
    } on Object {
      return null;
    }
  }

  Future<
    ({String userId, Uint8List masterPublic, LocalAccountIdentity identity})?
  >
  _resolveActiveSubjectContext() async {
    final owner = await _readOwnerConsistency();
    if (owner.conflicting || owner.sessionUserId == null) {
      return null;
    }
    final identityResult = await readLocalIdentity();
    if (identityResult case Success<LocalAccountIdentity>(:final value)) {
      final identityUserId = normalizeCanonicalContactUuid(value.userId);
      if (identityUserId == null || identityUserId != owner.sessionUserId) {
        return null;
      }
      final packageUserId = tryFormatContactUuidBytes(
        value.identityPackage.userId,
      );
      if (packageUserId != identityUserId ||
          value.identityPackage.masterPub.length != 32) {
        return null;
      }
      return (
        userId: identityUserId,
        masterPublic: Uint8List.fromList(value.identityPackage.masterPub),
        identity: value,
      );
    }
    return null;
  }

  CarriedOverConfirmation _carriedOverFromRow(
    StoredCarriedOverConfirmationRow row,
  ) => CarriedOverConfirmation(
    peerUserId: row.peerUserId,
    peerMasterPublic: row.peerMasterPublic,
    ownMasterPublic: row.ownMasterPublic,
  );

  Future<LocalAccountIdentity?> _readLocalIdentityOrNull() async {
    final result = await readLocalIdentity();
    return result is Success<LocalAccountIdentity> ? result.value : null;
  }

  Future<bool> _verifyOwnAttestation(
    LocalAccountIdentity? localIdentity,
    ContactTrustRecord trust,
  ) async {
    final attestation = trust.attestation;
    if (attestation == null) {
      return false;
    }
    if (crypto == null) {
      return true;
    }
    if (localIdentity == null) {
      return false;
    }
    final ownUuid = _tryUuidBytes(localIdentity.userId);
    final peerUuid = _tryUuidBytes(trust.userId);
    final confirmedMaster = trust.confirmedMasterPublic;
    if (ownUuid == null || peerUuid == null || confirmedMaster == null) {
      return true;
    }
    final verified = await crypto!.verifyUserAttestation(
      signerUserId: ownUuid,
      signerUserSigningPublic: localIdentity.identityPackage.userSigningPub,
      peerUserId: peerUuid,
      peerMasterPublic: confirmedMaster,
      attestation: attestation,
    );
    return verifiedContactEvidence(verified);
  }

  Future<bool> _verifyClaimSignature(
    LocalAccountIdentity? localIdentity,
    PeerVerificationClaim? claim,
    ContactTrustRecord? trust,
  ) async {
    if (crypto == null ||
        localIdentity == null ||
        claim == null ||
        trust?.identity == null) {
      return false;
    }
    if (claim.signerUserId.toLowerCase() != trust!.userId.toLowerCase()) {
      return false;
    }
    final ownUuid = _tryUuidBytes(localIdentity.userId);
    final peerUuid = _tryUuidBytes(trust.userId);
    if (ownUuid == null || peerUuid == null) {
      return false;
    }
    final identityResult = await crypto!.verifyIdentity(
      userId: peerUuid,
      identity: trust.identity!,
    );
    if (!verifiedContactEvidence(identityResult)) return false;
    final signatureResult = await crypto!.verifyUserAttestation(
      signerUserId: peerUuid,
      signerUserSigningPublic: trust.identity!.userSigningPublic,
      peerUserId: ownUuid,
      peerMasterPublic: claim.subjectMasterPublic,
      attestation: UserSigningAttestation(claim.signature),
    );
    return verifiedContactEvidence(signatureResult);
  }

  Future<bool> _isStoredClaimAuthentic(
    LocalAccountIdentity? localIdentity,
    PeerVerificationClaim claim,
    ContactTrustRecord? trust,
  ) async {
    if (trust == null || trust.state != ContactTrustState.verified) {
      return false;
    }
    final ownAttestationValid = await _verifyOwnAttestation(
      localIdentity,
      trust,
    );
    final claimSignatureValid = await _verifyClaimSignature(
      localIdentity,
      claim,
      trust,
    );
    return isValidPeerVerificationClaimEvidence(claim) &&
        isPeerVerificationClaimAuthentic(
          trust: trust,
          claim: claim,
          ownMasterPublic: localIdentity?.identityPackage.masterPub,
          ownUserId: localIdentity?.userId,
          claimSignatureValid: claimSignatureValid,
          ownAttestationValid: ownAttestationValid,
        );
  }

  Uint8List? _tryUuidBytes(String value) {
    final compact = value.replaceAll('-', '');
    if (compact.length != 32 ||
        !RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(compact)) {
      return null;
    }
    return Uint8List.fromList([
      for (var index = 0; index < compact.length; index += 2)
        int.parse(compact.substring(index, index + 2), radix: 16),
    ]);
  }

  @override
  Future<Result<AuthenticatedProfile?>> retainLiveProfile(
    String userId,
    Set<String> liveDeviceIds,
  ) async {
    try {
      return await database.guardedWrite(ownershipGuard, () async {
        final query = database.select(database.profiles)
          ..where((p) => p.userId.equals(userId));
        final stored = await query.getSingleOrNull();
        if (stored == null || stored.verificationState != 1) {
          return const Result.success(null);
        }
        final profile = _decodeProfile(stored.profileCiphertext).$2;
        if (profile != null && liveDeviceIds.contains(profile.authorDeviceId)) {
          return Result.success(profile);
        }
        await (database.update(database.profiles)
              ..where((p) => p.userId.equals(userId)))
            .write(const ProfilesCompanion(verificationState: Value(0)));
        return const Result.success(null);
      });
    } on Exception {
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
      await database.guardedWrite(ownershipGuard, () async {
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
      final owner = await _readOwnerConsistency();
      if (owner.conflicting || owner.sessionUserId == null) {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
      final session = await database
          .select(database.accountSessions)
          .getSingle();
      final expectedDevice = ownershipGuard?.expectedDeviceId;
      if (expectedDevice != null &&
          (session.deviceIdCiphertext == null ||
              utf8.decode(session.deviceIdCiphertext!).toLowerCase() !=
                  expectedDevice)) {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
      final secret =
          await (database.select(database.secureSecrets)
                ..where((entry) => entry.secretId.equals(_identitySecretId)))
              .getSingle();
      final identityPackage = IdentityKeyPackage.fromNative(
        secret.wrappedCiphertextOrOpaqueHandle,
      );
      final packageUserId = tryFormatContactUuidBytes(identityPackage.userId);
      if (packageUserId != owner.sessionUserId) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
      }
      return Result.success(
        LocalAccountIdentity(
          userId: owner.sessionUserId!,
          deviceId: utf8.decode(session.deviceIdCiphertext!),
          username: utf8.decode(session.serverProfileCiphertext),
          identityPackage: identityPackage,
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

  Uint8List _encodePendingInitialNotice(
    PendingInitialVerificationNotice notice,
  ) => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'format': _formatVersion,
        'subject_user_id': notice.subjectUserId,
        'subject_master_public': base64Encode(notice.subjectMasterPublic),
        'peer_user_id': notice.peerUserId,
        'confirmed_master_public': base64Encode(notice.confirmedMasterPublic),
        'reply_requested': notice.replyRequested,
        if (notice.operationId != null) 'operation_id': notice.operationId,
        if (notice.eventId != null) 'event_id': notice.eventId,
        if (notice.attempt != 0) 'attempt': notice.attempt,
        if (notice.nextAttemptAt case final deadline?)
          'next_attempt_ms': deadline.millisecondsSinceEpoch,
        if (notice.capturedClaimRawNoticeBytes != null)
          'captured_claim_raw': base64Encode(
            notice.capturedClaimRawNoticeBytes!,
          ),
      }),
    ),
  );

  PendingInitialVerificationNotice? _decodePendingInitialNotice(
    String expectedPeerId,
    Uint8List bytes,
  ) {
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, Object?> || json['format'] != _formatVersion) {
        return null;
      }
      final subjectUserId = normalizeCanonicalContactUuid(
        json['subject_user_id'] as String?,
      );
      final peerUserId = normalizeCanonicalContactUuid(
        json['peer_user_id'] as String?,
      );
      final subjectMasterPublic = _decodeFixed(
        json['subject_master_public'],
        32,
      );
      final confirmedMasterPublic = _decodeFixed(
        json['confirmed_master_public'],
        32,
      );
      final replyRequested = json['reply_requested'];
      final operationId = json['operation_id'];
      final eventId = json['event_id'];
      final attempt = json['attempt'] ?? 0;
      final deadline = json['next_attempt_ms'] as int?;
      final capturedClaimRaw = _decodeFixed(json['captured_claim_raw'], 140);
      if (subjectUserId == null ||
          peerUserId == null ||
          peerUserId != expectedPeerId.toLowerCase() ||
          peerUserId == subjectUserId ||
          subjectMasterPublic == null ||
          confirmedMasterPublic == null ||
          replyRequested is! bool ||
          attempt is! int ||
          attempt < 0 ||
          (operationId != null &&
              (operationId is! String || operationId.isEmpty)) ||
          (eventId != null && (eventId is! String || eventId.isEmpty)) ||
          ((operationId == null) != (eventId == null))) {
        return null;
      }
      if (replyRequested && capturedClaimRaw != null) {
        return null;
      }
      return PendingInitialVerificationNotice(
        subjectUserId: subjectUserId,
        subjectMasterPublic: subjectMasterPublic,
        peerUserId: peerUserId,
        confirmedMasterPublic: confirmedMasterPublic,
        replyRequested: replyRequested,
        operationId: operationId as String?,
        eventId: eventId as String?,
        attempt: attempt,
        nextAttemptAt: deadline == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(deadline, isUtc: true),
        capturedClaimRawNoticeBytes: capturedClaimRaw,
      );
    } on Object {
      return null;
    }
  }

  PendingInitialVerificationNotice? _validatedPendingInitialNotice({
    required String peerId,
    required Uint8List bytes,
    required ({
      String userId,
      Uint8List masterPublic,
      LocalAccountIdentity identity,
    })
    activeSubject,
  }) {
    final decoded = _decodePendingInitialNotice(peerId, bytes);
    if (decoded == null) {
      return null;
    }
    if (decoded.subjectUserId != activeSubject.userId ||
        decoded.peerUserId == activeSubject.userId ||
        !_same(decoded.subjectMasterPublic, activeSubject.masterPublic)) {
      return null;
    }
    return decoded;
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
