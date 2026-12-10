import 'dart:convert';

import 'package:communication_platform/core/application/ports/pairwise_crypto_port.dart';
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:drift/drift.dart';

const String storeOwnershipPreferenceKey = 'protected_store.ownership.v1';
const String newAccountPreferenceKey = 'authentication.new_account.v1';
const String loginHintPreferenceKey = 'authentication.login_hint.v1';

const Set<String> deviceWidePreferenceKeys = {
  'appearance.theme.v1',
  'appearance.language.v1',
  'disclosure.acknowledged_revision.v1',
  'notifications.permission_requested.v1',
};

const _ownershipFormatVersion = 1;
const _deviceSecretId = 'current-device-key-state-v1';
const _identitySecretId = 'account-cross-signing-state-v1';
const _ownDevicesEtagPrefix = 'own.devices.etag.v1.';

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Canonicalizes an origin URI for durable server-binding comparisons.
String? normalizeServerOrigin(Uri? origin) {
  if (origin == null) {
    return null;
  }
  if ((origin.scheme == 'https' || origin.scheme == 'http') &&
      origin.hasAuthority &&
      origin.host.isNotEmpty) {
    return origin.origin;
  }
  return origin.toString();
}

/// Normalizes a canonical UUID string, or returns null when invalid.
String? normalizeCanonicalUuid(String? value) {
  if (value == null || !_uuidPattern.hasMatch(value)) {
    return null;
  }
  return value.toLowerCase();
}

sealed class StoreOwnershipInspection {
  const StoreOwnershipInspection();
}

final class StoreOwnershipUnavailable extends StoreOwnershipInspection {
  const StoreOwnershipUnavailable();
}

final class StoreOwnershipEmpty extends StoreOwnershipInspection {
  const StoreOwnershipEmpty({this.pendingNewAccountUserId});

  final String? pendingNewAccountUserId;
}

final class StoreOwnershipOwned extends StoreOwnershipInspection {
  const StoreOwnershipOwned(this.record);

  final StoreOwnershipRecord record;
}

final class StoreOwnershipLegacyAdoptable extends StoreOwnershipInspection {
  const StoreOwnershipLegacyAdoptable(this.record);

  final StoreOwnershipRecord record;
}

final class StoreOwnershipServerMismatch extends StoreOwnershipInspection {
  const StoreOwnershipServerMismatch(this.record);

  final StoreOwnershipRecord record;
}

final class StoreOwnershipAmbiguous extends StoreOwnershipInspection {
  const StoreOwnershipAmbiguous(this.reason);

  final String reason;

  UnexpectedStorageWipeCode get wipeCode => switch (reason) {
    'corrupt_ownership_record' =>
      UnexpectedStorageWipeCode.ambiguousCorruptOwnershipRecord,
    'inconsistent_bound_state' =>
      UnexpectedStorageWipeCode.ambiguousInconsistentBoundState,
    'corrupt_legacy_secret_package' =>
      UnexpectedStorageWipeCode.ambiguousCorruptLegacySecret,
    'corrupt_legacy_session_user' ||
    'corrupt_legacy_session_device' ||
    'invalid_own_device_user' ||
    'invalid_current_device_id' ||
    'invalid_enrollment_user' ||
    'invalid_enrollment_device' ||
    'invalid_mutation_user' ||
    'invalid_send_prep_owner' ||
    'invalid_local_device_id' ||
    'unknown_legacy_owner' ||
    'conflicting_legacy_owners' ||
    'conflicting_legacy_devices' ||
    'device_user_mismatch' ||
    'insufficient_legacy_evidence' =>
      UnexpectedStorageWipeCode.ambiguousLegacyEvidence,
    'corrupt_new_account_marker' =>
      UnexpectedStorageWipeCode.ambiguousOwnershipOther,
    _ => UnexpectedStorageWipeCode.ambiguousOwnershipOther,
  };
}

/// Persists [record] atomically inside [database].
Future<void> writeStoreOwnership(
  LocalDatabase database,
  StoreOwnershipRecord record,
) {
  final normalizedUserId = normalizeCanonicalUuid(record.userId);
  if (normalizedUserId == null) {
    throw ArgumentError.value(record.userId, 'record.userId', 'Invalid UUID');
  }
  final normalizedDeviceId = record.deviceId == null
      ? null
      : normalizeCanonicalUuid(record.deviceId);
  if (record.deviceId != null && normalizedDeviceId == null) {
    throw ArgumentError.value(
      record.deviceId,
      'record.deviceId',
      'Invalid UUID',
    );
  }
  final payload = jsonEncode(<String, Object?>{
    'version': _ownershipFormatVersion,
    'user_id': normalizedUserId,
    'device_id': ?normalizedDeviceId,
    'server_origin': ?record.serverOrigin,
  });
  return database
      .into(database.localPreferences)
      .insertOnConflictUpdate(
        LocalPreferencesCompanion.insert(
          preferenceKey: storeOwnershipPreferenceKey,
          valueCiphertext: Uint8List.fromList(utf8.encode(payload)),
          valueVersion: _ownershipFormatVersion,
        ),
      );
}

/// Writes [record] only if no ownership row already exists.
Future<void> writeStoreOwnershipIfAbsent(
  LocalDatabase database,
  StoreOwnershipRecord record,
) async {
  final existing =
      await (database.select(database.localPreferences)..where(
            (entry) => entry.preferenceKey.equals(storeOwnershipPreferenceKey),
          ))
          .getSingleOrNull();
  if (existing != null) {
    return;
  }
  await writeStoreOwnership(database, record);
}

/// Inspects [database] to classify ownership without mutating state.
Future<StoreOwnershipInspection> inspectStoreOwnership(
  LocalDatabase database, {
  Uri? expectedServerOrigin,
  DeviceOwnerInspector? inspectDeviceOwner,
}) async {
  try {
    final expectedOrigin = normalizeServerOrigin(expectedServerOrigin);
    final ownershipRow =
        await (database.select(database.localPreferences)..where(
              (entry) =>
                  entry.preferenceKey.equals(storeOwnershipPreferenceKey),
            ))
            .getSingleOrNull();

    if (ownershipRow != null) {
      final record = _parseOwnershipRow(ownershipRow);
      if (record == null) {
        return const StoreOwnershipAmbiguous('corrupt_ownership_record');
      }
      if (!record.matchesServerOrigin(expectedOrigin)) {
        return StoreOwnershipServerMismatch(record);
      }
      final consistent = await _verifyBoundStoreConsistency(
        database,
        record,
        inspectDeviceOwner,
      );
      if (!consistent) {
        return const StoreOwnershipAmbiguous('inconsistent_bound_state');
      }
      return StoreOwnershipOwned(record);
    }

    return await _inspectUnboundStore(
      database,
      inspectDeviceOwner,
      expectedOrigin: expectedOrigin,
    );
  } on _OwnerInspectionUnavailable {
    return const StoreOwnershipUnavailable();
  }
}

StoreOwnershipRecord? _parseOwnershipRow(LocalPreference row) {
  if (row.valueVersion != _ownershipFormatVersion) {
    return null;
  }
  try {
    final decoded = jsonDecode(
      utf8.decode(row.valueCiphertext, allowMalformed: false),
    );
    if (decoded is! Map<String, Object?>) {
      return null;
    }
    final version = decoded['version'];
    final rawUserId = decoded['user_id'];
    final rawDeviceId = decoded['device_id'];
    final rawOrigin = decoded['server_origin'];
    if (version != _ownershipFormatVersion || rawUserId is! String) {
      return null;
    }
    final userId = normalizeCanonicalUuid(rawUserId);
    if (userId == null) {
      return null;
    }
    String? deviceId;
    if (rawDeviceId != null) {
      if (rawDeviceId is! String) {
        return null;
      }
      deviceId = normalizeCanonicalUuid(rawDeviceId);
      if (deviceId == null) {
        return null;
      }
    }
    String? serverOrigin;
    if (rawOrigin != null) {
      if (rawOrigin is! String || rawOrigin.isEmpty) {
        return null;
      }
      final parsed = Uri.tryParse(rawOrigin);
      if (parsed == null || !parsed.hasAuthority || parsed.host.isEmpty) {
        return null;
      }
      serverOrigin = normalizeServerOrigin(parsed);
    }
    return StoreOwnershipRecord(
      userId: userId,
      deviceId: deviceId,
      serverOrigin: serverOrigin,
    );
  } on Object {
    return null;
  }
}

Future<bool> _verifyBoundStoreConsistency(
  LocalDatabase database,
  StoreOwnershipRecord record,
  DeviceOwnerInspector? inspectDeviceOwner,
) async {
  final session = await database
      .select(database.accountSessions)
      .getSingleOrNull();
  if (session != null) {
    final sessionUserId = _decodeUuidBytes(session.userIdCiphertext);
    if (sessionUserId == null || !record.matchesUser(sessionUserId)) {
      return false;
    }
    final deviceBytes = session.deviceIdCiphertext;
    if (deviceBytes != null) {
      final sessionDeviceId = _decodeUuidBytes(deviceBytes);
      if (sessionDeviceId == null ||
          (record.deviceId != null && !record.matchesDevice(sessionDeviceId))) {
        return false;
      }
    }
  }

  final secretUsers = await _readCryptographicSecretUserIds(
    database,
    inspectDeviceOwner,
  );
  if (secretUsers == null) {
    return false;
  }
  for (final secretUserId in secretUsers) {
    if (!record.matchesUser(secretUserId)) {
      return false;
    }
  }

  final ownDevices =
      await (database.select(database.devices)..where(
            (entry) =>
                entry.isCurrentDevice.equals(true) |
                entry.ownerListing.equals(true),
          ))
          .get();
  for (final device in ownDevices) {
    final deviceUserId = normalizeCanonicalUuid(device.userId);
    if (deviceUserId == null || !record.matchesUser(deviceUserId)) {
      return false;
    }
    if (device.isCurrentDevice && record.deviceId != null) {
      final currentId = normalizeCanonicalUuid(device.deviceId);
      if (currentId == null || !record.matchesDevice(currentId)) {
        return false;
      }
    }
  }

  final prepRows = await database
      .select(database.pendingSendPreparations)
      .get();
  for (final row in prepRows) {
    final localUser = normalizeCanonicalUuid(row.localUserId);
    if (localUser == null || !record.matchesUser(localUser)) {
      return false;
    }
    if (record.deviceId != null) {
      final localDevice = normalizeCanonicalUuid(row.localDeviceId);
      if (localDevice == null || !record.matchesDevice(localDevice)) {
        return false;
      }
    }
  }

  final mutationRows = await database.select(database.deviceLogMutations).get();
  for (final row in mutationRows) {
    final mutationUser = normalizeCanonicalUuid(row.userId);
    if (mutationUser == null || !record.matchesUser(mutationUser)) {
      return false;
    }
  }

  return true;
}

Future<StoreOwnershipInspection> _inspectUnboundStore(
  LocalDatabase database,
  DeviceOwnerInspector? inspectDeviceOwner, {
  required String? expectedOrigin,
}) async {
  final allPrefs = await database.select(database.localPreferences).get();
  String? pendingNewAccountUserId;
  var hasAccountPreferences = false;
  final etagUserIds = <String>{};

  for (final pref in allPrefs) {
    if (pref.preferenceKey == newAccountPreferenceKey) {
      final parsed = _parseNewAccountMarker(pref);
      if (parsed == null) {
        return const StoreOwnershipAmbiguous('corrupt_new_account_marker');
      }
      pendingNewAccountUserId = parsed;
      continue;
    }
    if (deviceWidePreferenceKeys.contains(pref.preferenceKey)) {
      continue;
    }
    hasAccountPreferences = true;
    if (pref.preferenceKey.startsWith(_ownDevicesEtagPrefix)) {
      final candidate = normalizeCanonicalUuid(
        pref.preferenceKey.substring(_ownDevicesEtagPrefix.length),
      );
      if (candidate != null) {
        etagUserIds.add(candidate);
      }
    }
  }

  final populatedTables = await _findPopulatedAccountTables(database);
  if (populatedTables.isEmpty && !hasAccountPreferences) {
    return StoreOwnershipEmpty(
      pendingNewAccountUserId: pendingNewAccountUserId,
    );
  }

  // Populated legacy store without an explicit ownership record: adopt only if
  // consistent preexisting evidence proves exclusive ownership. A matching
  // login_hint alone never proves ownership.
  final userIds = <String>{...etagUserIds};
  if (pendingNewAccountUserId != null) {
    userIds.add(pendingNewAccountUserId);
  }
  final deviceIds = <String>{};
  var hasSessionAnchor = false;
  var hasCryptographicAnchor = false;
  var hasEnrollmentAnchor = false;
  var hasOwnDeviceAnchor = false;

  final session = await database
      .select(database.accountSessions)
      .getSingleOrNull();
  if (session != null) {
    final sessionUserId = _decodeUuidBytes(session.userIdCiphertext);
    if (sessionUserId == null) {
      return const StoreOwnershipAmbiguous('corrupt_legacy_session_user');
    }
    userIds.add(sessionUserId);
    hasSessionAnchor = true;
    final deviceBytes = session.deviceIdCiphertext;
    if (deviceBytes != null) {
      final sessionDeviceId = _decodeUuidBytes(deviceBytes);
      if (sessionDeviceId == null) {
        return const StoreOwnershipAmbiguous('corrupt_legacy_session_device');
      }
      deviceIds.add(sessionDeviceId);
    }
  }

  final secretUsers = await _readCryptographicSecretUserIds(
    database,
    inspectDeviceOwner,
  );
  if (secretUsers == null) {
    return const StoreOwnershipAmbiguous('corrupt_legacy_secret_package');
  }
  if (secretUsers.isNotEmpty) {
    userIds.addAll(secretUsers);
    hasCryptographicAnchor = true;
  }

  final ownDevices =
      await (database.select(database.devices)..where(
            (entry) =>
                entry.isCurrentDevice.equals(true) |
                entry.ownerListing.equals(true),
          ))
          .get();
  if (ownDevices.isNotEmpty) {
    hasOwnDeviceAnchor = true;
    for (final row in ownDevices) {
      final userId = normalizeCanonicalUuid(row.userId);
      if (userId == null) {
        return const StoreOwnershipAmbiguous('invalid_own_device_user');
      }
      userIds.add(userId);
      if (row.isCurrentDevice) {
        final deviceId = normalizeCanonicalUuid(row.deviceId);
        if (deviceId == null) {
          return const StoreOwnershipAmbiguous('invalid_current_device_id');
        }
        deviceIds.add(deviceId);
      }
    }
  }

  final enrollments = await database.select(database.enrollmentIntents).get();
  if (enrollments.isNotEmpty) {
    hasEnrollmentAnchor = true;
    for (final row in enrollments) {
      final userId = normalizeCanonicalUuid(row.userId);
      if (userId == null) {
        return const StoreOwnershipAmbiguous('invalid_enrollment_user');
      }
      userIds.add(userId);
      if (row.deviceId != null) {
        final deviceId = normalizeCanonicalUuid(row.deviceId);
        if (deviceId == null) {
          return const StoreOwnershipAmbiguous('invalid_enrollment_device');
        }
        deviceIds.add(deviceId);
      }
    }
  }

  final mutations = await database.select(database.deviceLogMutations).get();
  for (final row in mutations) {
    final userId = normalizeCanonicalUuid(row.userId);
    if (userId == null) {
      return const StoreOwnershipAmbiguous('invalid_mutation_user');
    }
    userIds.add(userId);
  }

  final preps = await database.select(database.pendingSendPreparations).get();
  for (final row in preps) {
    final userId = normalizeCanonicalUuid(row.localUserId);
    final deviceId = normalizeCanonicalUuid(row.localDeviceId);
    if (userId == null || deviceId == null) {
      return const StoreOwnershipAmbiguous('invalid_send_prep_owner');
    }
    userIds.add(userId);
    deviceIds.add(deviceId);
  }

  final localDeviceRows = await _readLocalDeviceIdsFromPairwiseTables(database);
  for (final rawId in localDeviceRows) {
    final normalized = normalizeCanonicalUuid(rawId);
    if (normalized == null) {
      return const StoreOwnershipAmbiguous('invalid_local_device_id');
    }
    deviceIds.add(normalized);
  }

  if (userIds.length != 1) {
    return StoreOwnershipAmbiguous(
      userIds.isEmpty ? 'unknown_legacy_owner' : 'conflicting_legacy_owners',
    );
  }
  if (deviceIds.length > 1) {
    return const StoreOwnershipAmbiguous('conflicting_legacy_devices');
  }

  final soleUserId = userIds.single;
  final soleDeviceId = deviceIds.firstOrNull;

  if (soleDeviceId != null) {
    final matchingDevice = await (database.select(
      database.devices,
    )..where((entry) => entry.deviceId.equals(soleDeviceId))).getSingleOrNull();
    if (matchingDevice != null &&
        normalizeCanonicalUuid(matchingDevice.userId) != soleUserId) {
      return const StoreOwnershipAmbiguous('device_user_mismatch');
    }
  }

  final onlySessionOrEnrollment =
      populatedTables.difference(const {
        'account_session',
        'enrollment_intent',
      }).isEmpty &&
      !hasAccountPreferences;
  final hasStrongAnchor =
      hasCryptographicAnchor ||
      hasEnrollmentAnchor ||
      (hasOwnDeviceAnchor && hasSessionAnchor);

  if (!onlySessionOrEnrollment && !hasStrongAnchor) {
    return const StoreOwnershipAmbiguous('insufficient_legacy_evidence');
  }

  return StoreOwnershipLegacyAdoptable(
    StoreOwnershipRecord(
      userId: soleUserId,
      deviceId: soleDeviceId,
      serverOrigin: expectedOrigin,
    ),
  );
}

String? _parseNewAccountMarker(LocalPreference pref) {
  if (pref.valueVersion != 1) {
    return null;
  }
  try {
    final value = jsonDecode(
      utf8.decode(pref.valueCiphertext, allowMalformed: false),
    );
    if (value is! Map<String, Object?> || value['version'] != 1) {
      return null;
    }
    final userId = value['user_id'];
    return userId is String ? normalizeCanonicalUuid(userId) : null;
  } on Object {
    return null;
  }
}

Future<List<String>?> _readCryptographicSecretUserIds(
  LocalDatabase database,
  DeviceOwnerInspector? inspectDeviceOwner,
) async {
  final rows =
      await (database.select(database.secureSecrets)..where(
            (entry) =>
                entry.secretId.isIn(const [_identitySecretId, _deviceSecretId]),
          ))
          .get();
  final users = <String>[];
  for (final row in rows) {
    try {
      final bytes = row.wrappedCiphertextOrOpaqueHandle;
      if (bytes.length > maximumOpaquePackageBytes) return null;
      final owner = row.secretId == _identitySecretId
          ? IdentityKeyPackage.fromNative(bytes).userId
          : await _readDeviceOwner(
              row.formatVersion,
              bytes,
              inspectDeviceOwner,
            );
      users.add(_uuidFrom16Bytes(owner));
    } on EnrollmentCryptoFormatException {
      return null;
    }
  }
  return users;
}

Future<Uint8List> _readDeviceOwner(
  int version,
  Uint8List bytes,
  DeviceOwnerInspector? inspectDeviceOwner,
) async {
  if (version == 1) return DeviceKeyPackage.fromNative(bytes).public.userId;
  if (version != 2 ||
      bytes.length < 8 ||
      String.fromCharCodes(bytes, 0, 8) != 'CPDVV002') {
    throw const EnrollmentCryptoFormatException();
  }
  if (inspectDeviceOwner == null) throw const _OwnerInspectionUnavailable();
  late final DeviceOwnerInspection inspection;
  try {
    inspection = await inspectDeviceOwner(bytes);
  } on Object {
    throw const _OwnerInspectionUnavailable();
  }
  return switch (inspection) {
    ValidDeviceOwner(:final userId) when userId.length == 16 => userId,
    InvalidDeviceState() => throw const EnrollmentCryptoFormatException(),
    _ => throw const _OwnerInspectionUnavailable(),
  };
}

final class _OwnerInspectionUnavailable implements Exception {
  const _OwnerInspectionUnavailable();
}

Future<Set<String>> _readLocalDeviceIdsFromPairwiseTables(
  LocalDatabase database,
) async {
  final result = <String>{};
  for (final query in const [
    "SELECT DISTINCT local_device_id AS id FROM pairwise_sessions WHERE local_device_id != ''",
    "SELECT DISTINCT local_device_id AS id FROM pairwise_session_alternates WHERE local_device_id != ''",
    "SELECT DISTINCT local_device_id AS id FROM pairwise_local_applications WHERE local_device_id != ''",
    "SELECT DISTINCT local_device_id AS id FROM pending_application_receipts WHERE local_device_id != ''",
    "SELECT DISTINCT local_device_id AS id FROM pairwise_consumed_prekeys WHERE local_device_id != ''",
    "SELECT DISTINCT device_id AS id FROM application_sender_counters WHERE device_id != ''",
    "SELECT DISTINCT device_id AS id FROM prekey_maintenance_plans WHERE device_id != ''",
  ]) {
    final rows = await database.customSelect(query).get();
    for (final row in rows) {
      result.add(row.read<String>('id'));
    }
  }
  return result;
}

Future<Set<String>> _findPopulatedAccountTables(LocalDatabase database) async {
  const accountTables = [
    'account_session',
    'secure_secrets',
    'account_identity',
    'enrollment_intent',
    'users',
    'profiles',
    'profile_keys',
    'own_profile_states',
    'devices',
    'device_log',
    'device_log_mutations',
    'security_posture',
    'pairwise_sessions',
    'pairwise_session_alternates',
    'prekeys',
    'prekey_maintenance_plans',
    'group_states',
    'group_control_events',
    'group_outbound_objects',
    'group_state_requests',
    'conversations',
    'messages',
    'message_events',
    'application_events',
    'application_event_targets',
    'unsupported_application_events',
    'application_sender_counters',
    'message_reactions',
    'attachments',
    'inbox_envelopes',
    'outbox_operations',
    'inbox_event_deduplication',
    'pairwise_replay_markers',
    'pairwise_opened_payloads',
    'pairwise_local_applications',
    'pending_send_preparations',
    'pairwise_consumed_prekeys',
    'stale_device_refresh_requests',
    'receipts',
    'pending_application_receipts',
    'room_states',
    'room_control_events',
    'room_outbound_objects',
    'room_state_requests',
    'history_transfers',
    'history_transfer_batches',
    'sync_checkpoint',
    'presence_devices',
    'quarantine',
    'contact_entries',
    'blocked_peers',
    'co_member_names',
    'peer_verification_claims',
    'carried_over_confirmations',
    'peer_notice_states',
  ];
  final populated = <String>{};
  for (final table in accountTables) {
    final row = await database
        .customSelect(
          'SELECT EXISTS(SELECT 1 FROM "$table" LIMIT 1) AS present',
        )
        .getSingle();
    if (row.read<int>('present') != 0) {
      populated.add(table);
    }
  }
  return populated;
}

String? _decodeUuidBytes(Uint8List bytes) {
  try {
    return normalizeCanonicalUuid(utf8.decode(bytes, allowMalformed: false));
  } on FormatException {
    return null;
  }
}

String _uuidFrom16Bytes(Uint8List bytes) {
  if (bytes.length != 16 || bytes.every((byte) => byte == 0)) {
    throw const EnrollmentCryptoFormatException();
  }
  final hex = [
    for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
  ].join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}';
}
