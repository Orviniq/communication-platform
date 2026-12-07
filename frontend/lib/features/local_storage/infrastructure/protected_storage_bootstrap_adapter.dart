import 'dart:convert';

import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/features/bootstrap/application/ports/bootstrap_ports.dart';
import 'package:communication_platform/features/bootstrap/domain/bootstrap_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/local_storage/infrastructure/store_ownership.dart';

final class ProtectedStorageBootstrapAdapter
    implements ProtectedStorageBootstrapPort {
  const ProtectedStorageBootstrapAdapter(this.runtime);

  final SecureLocalStorageRuntime runtime;

  @override
  Future<ProtectedStorageAvailability> checkAvailability() async {
    if (await runtime.erasureCleanupJournal.read() != null) {
      return ProtectedStorageAvailability.available;
    }
    final inspection = await runtime.inspectAndOpenForBootstrap();
    return inspection is BootstrapStorageReady
        ? ProtectedStorageAvailability.available
        : ProtectedStorageAvailability.unavailable;
  }

  @override
  Future<LocalStateDiscoveryResult> discoverLocalState() async {
    if (await runtime.erasureCleanupJournal.read() != null) {
      return const LocalErasureCleanupPending();
    }
    final inspection = await runtime.inspectAndOpenForBootstrap();
    if (inspection is! BootstrapStorageReady) {
      return const LocalStateDiscoveryUnavailable();
    }
    final owner = inspection.owner;
    if (owner == null) {
      return const LocalStateDiscovered(LocalBootstrapState.fresh());
    }
    final database = inspection.database;
    final identity = await database
        .select(database.accountIdentities)
        .getSingleOrNull();
    final hasIdentity =
        identity != null &&
        await _identitySecretMatchesOwner(database, owner.userId);
    final session = await database
        .select(database.accountSessions)
        .getSingleOrNull();
    final validSession = _isSessionValidForOwner(
      session,
      owner.userId,
      owner.deviceId,
    );
    final hint =
        await (database.select(
              database.localPreferences,
            )..where((row) => row.preferenceKey.equals(loginHintPreferenceKey)))
            .getSingleOrNull();
    return LocalStateDiscovered(
      LocalBootstrapState(
        identity: hasIdentity
            ? LocalIdentityState.usable
            : LocalIdentityState.absent,
        session: session == null
            ? LocalSessionState.absent
            : validSession
            ? LocalSessionState.valid
            : LocalSessionState.expired,
        rememberedUsername: _readRememberedUsername(hint?.valueCiphertext),
      ),
    );
  }

  Future<bool> _identitySecretMatchesOwner(
    LocalDatabase database,
    String ownerUserId,
  ) async {
    final row =
        await (database.select(database.secureSecrets)..where(
              (entry) =>
                  entry.secretId.equals('account-cross-signing-state-v1'),
            ))
            .getSingleOrNull();
    if (row == null) {
      return true;
    }
    try {
      final package = IdentityKeyPackage.fromNative(
        row.wrappedCiphertextOrOpaqueHandle,
      );
      final hex = [
        for (final byte in package.userId)
          byte.toRadixString(16).padLeft(2, '0'),
      ].join();
      final decoded =
          '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
          '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}';
      return decoded == ownerUserId.toLowerCase();
    } on EnrollmentCryptoFormatException {
      return false;
    }
  }

  bool _isSessionValidForOwner(
    AccountSession? session,
    String ownerUserId,
    String? ownerDeviceId,
  ) {
    if (session == null || session.scope != 1) {
      return false;
    }
    try {
      final userId = normalizeCanonicalUuid(
        utf8.decode(session.userIdCiphertext, allowMalformed: false),
      );
      if (userId == null || userId != ownerUserId.toLowerCase()) {
        return false;
      }
      final deviceBytes = session.deviceIdCiphertext;
      if (deviceBytes == null) {
        return false;
      }
      final deviceId = normalizeCanonicalUuid(
        utf8.decode(deviceBytes, allowMalformed: false),
      );
      if (deviceId == null ||
          (ownerDeviceId != null && deviceId != ownerDeviceId.toLowerCase())) {
        return false;
      }
      return session.expiresAt?.isAfter(DateTime.now()) ?? true;
    } on FormatException {
      return false;
    }
  }

  String? _readRememberedUsername(List<int>? bytes) {
    if (bytes == null) {
      return null;
    }
    try {
      final value = jsonDecode(utf8.decode(bytes));
      final username = value is Map<String, Object?> ? value['username'] : null;
      return username is String ? username : null;
    } on Object {
      return null;
    }
  }
}
