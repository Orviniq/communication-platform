import 'dart:convert';

import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/local_storage/infrastructure/store_ownership.dart';
import 'package:communication_platform/features/networking/application/ports/token_ports.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';
import 'package:drift/drift.dart';

/// Persists the session token inside the Keystore-protected SQLCipher store.
///
/// There is one token now, so the store holds one token (ADR-0023). The pair it
/// used to hold was split — a refresh token durable, an access token in this
/// adapter's memory and nowhere else — and restoration wrote back an expired
/// placeholder so that the first authenticated request had to rotate before it
/// could be sent. Nothing rotates, and a session token outlives a cold start,
/// so the row carries the credential itself and restoration returns a token
/// that is ready to use.
///
/// A row written by a build that stored a pair has no readable shape here: the
/// guard in [_readDurableRow] finds no `token`, deletes the row, and the user
/// signs in once more.
///
/// Beside the token the row keeps its lifetime, the `expires_in` of the answer
/// that issued it, which is what the coordinator times a renewal from
/// (ADR-085). The key is optional: a row written before it existed restores
/// with no lifetime, and the coordinator assumes the deployment default for
/// that one token.
final class SecureSessionTokenAdapter implements SessionTokenStore {
  SecureSessionTokenAdapter(this.runtime);

  static const _loginHintKey = loginHintPreferenceKey;
  static const _formatVersion = 1;
  static const _identitySecretId = 'account-cross-signing-state-v1';

  final SecureLocalStorageRuntime runtime;
  SessionTokens? _memoryTokens;
  int? _cachedGeneration;
  bool _erasurePending = false;

  @override
  Future<SessionTokens?> read() async {
    if (_erasurePending) {
      return null;
    }
    final memory = _memoryTokens;
    if (memory != null) {
      final owner = runtime.currentOwner;
      final sameGeneration = _cachedGeneration == runtime.generation;
      final ownerMatches =
          owner != null &&
          memory.userId != null &&
          owner.matchesUser(memory.userId!);
      if (sameGeneration && ownerMatches) {
        return memory;
      }
      _memoryTokens = null;
      _cachedGeneration = null;
    }
    final generation = runtime.generation;
    final restored = await _readDurableRow();
    if (_erasurePending || generation != runtime.generation) {
      return null;
    }
    if (restored != null) {
      _memoryTokens = restored;
      _cachedGeneration = runtime.generation;
    }
    return restored;
  }

  Future<SessionTokens?> _readDurableRow() async {
    final database = await _database();
    if (database == null) {
      return null;
    }
    final owner = runtime.currentOwner;
    if (owner == null ||
        !owner.matchesServerOrigin(runtime.normalizedServerOrigin)) {
      return null;
    }
    final row = await database
        .select(database.accountSessions)
        .getSingleOrNull();
    if (row == null || row.scope != SessionScope.full.index) {
      return null;
    }
    try {
      final metadata = _decodeObject(row.tokenMetadataCiphertext);
      final token = metadata['token'];
      final version = metadata['version'];
      final lifetime = metadata['lifetime'];
      final expiresAt = row.expiresAt;
      final userId = utf8.decode(row.userIdCiphertext);
      final deviceBytes = row.deviceIdCiphertext;
      final deviceId = deviceBytes == null ? null : utf8.decode(deviceBytes);
      final username = utf8.decode(row.serverProfileCiphertext);
      if (version != _formatVersion ||
          token is! String ||
          token.isEmpty ||
          (lifetime != null && (lifetime is! int || lifetime <= 0)) ||
          expiresAt == null ||
          !_uuid.hasMatch(userId) ||
          deviceId == null ||
          !_uuid.hasMatch(deviceId) ||
          !AuthenticationInputPolicy.isUsernameValid(username)) {
        await _deleteSession(database);
        return null;
      }
      if (!owner.matchesUser(userId) ||
          (owner.deviceId != null && !owner.matchesDevice(deviceId))) {
        return null;
      }
      final restored = SessionTokens(
        accessToken: AccessToken(
          value: token,
          expiresAt: expiresAt.toUtc(),
          scope: SessionScope.full,
          lifetime: lifetime is int ? Duration(seconds: lifetime) : null,
        ),
        userId: userId,
        deviceId: deviceId,
        username: username,
      );
      return restored;
    } on Object {
      await _deleteSession(database);
      return null;
    }
  }

  @override
  Future<void> replace(SessionTokens tokens) async {
    if (_erasurePending) {
      throw StateError('Protected session storage is unavailable.');
    }
    final generation = runtime.generation;
    final merged = await _merge(tokens);
    _requireGeneration(generation);
    final userId = merged.userId;
    if (userId == null || !_uuid.hasMatch(userId)) {
      throw StateError('Session user identity is required.');
    }
    if (merged.accessToken.scope == SessionScope.register) {
      final result = await runtime.runOwnedWrite<void>(
        userId: userId,
        bindIfEmpty: true,
        allowDeviceBindingUpdate: false,
        requireTransaction: false,
        operation: _deleteSession,
      );
      if (result is FailureResult<void>) {
        throw StateError('Protected session storage is unavailable.');
      }
      _requireGeneration(generation);
      _memoryTokens = merged;
      _cachedGeneration = runtime.generation;
      return;
    }
    _validateFullSession(merged);
    final result = await runtime.runOwnedWrite<void>(
      userId: userId,
      deviceId: merged.deviceId,
      bindIfEmpty: true,
      allowDeviceBindingUpdate: true,
      requireTransaction: false,
      operation: (database) => _writeFullSession(database, merged),
    );
    if (result is FailureResult<void>) {
      throw StateError('Protected session storage is unavailable.');
    }
    _requireGeneration(generation);
    _memoryTokens = merged;
    _cachedGeneration = generation;
  }

  Future<void> replaceWithAtomicMutation(
    SessionTokens tokens,
    Future<void> Function(LocalDatabase database) mutation,
  ) async {
    if (_erasurePending) {
      throw StateError('Protected session storage is unavailable.');
    }
    final generation = runtime.generation;
    final merged = await _merge(tokens);
    _requireGeneration(generation);
    if (merged.accessToken.scope != SessionScope.full) {
      throw StateError('Atomic enrollment commit requires full scope.');
    }
    _validateFullSession(merged);
    final result = await runtime.runOwnedWrite<void>(
      userId: merged.userId!,
      deviceId: merged.deviceId,
      bindIfEmpty: true,
      allowDeviceBindingUpdate: true,
      operation: (database) async {
        await _writeFullSession(database, merged);
        await mutation(database);
      },
    );
    if (result is FailureResult<void>) {
      throw StateError('Protected session storage is unavailable.');
    }
    _requireGeneration(generation);
    _memoryTokens = merged;
    _cachedGeneration = generation;
  }

  void _requireGeneration(int generation) {
    if (_erasurePending || runtime.generation != generation) {
      throw StateError('Protected session storage is unavailable.');
    }
  }

  Future<SessionTokens> _merge(SessionTokens tokens) async {
    final memory =
        _memoryTokens != null && _cachedGeneration == runtime.generation
        ? _memoryTokens
        : null;
    final previous = memory ?? await read();
    return SessionTokens(
      accessToken: tokens.accessToken,
      userId: tokens.userId ?? previous?.userId,
      deviceId: tokens.deviceId ?? previous?.deviceId,
      username: tokens.username ?? previous?.username,
    );
  }

  void _validateFullSession(SessionTokens merged) {
    final token = merged.accessToken.value;
    final userId = merged.userId;
    final deviceId = merged.deviceId;
    final username = merged.username;
    if (token.isEmpty ||
        userId == null ||
        !_uuid.hasMatch(userId) ||
        deviceId == null ||
        !_uuid.hasMatch(deviceId) ||
        username == null ||
        !AuthenticationInputPolicy.isUsernameValid(username)) {
      throw StateError('Incomplete full-scope session.');
    }
  }

  Future<void> _writeFullSession(
    LocalDatabase database,
    SessionTokens merged,
  ) async {
    final token = merged.accessToken.value;
    final lifetime = merged.accessToken.lifetime;
    final userId = merged.userId!;
    final deviceId = merged.deviceId!;
    final username = merged.username!;

    await database
        .into(database.accountSessions)
        .insertOnConflictUpdate(
          AccountSessionsCompanion.insert(
            // Stated rather than left to the column default. `singleton_id` is
            // the sole INTEGER PRIMARY KEY of a rowid table, so SQLite treats
            // it as an alias for the rowid and assigns `max(rowid) + 1` when an
            // insert omits it — the `DEFAULT 1` is never reached. Omitting it
            // therefore works exactly once per database and fails the
            // `singleton_id = 1` check on every write after that.
            singletonId: const Value(1),
            userIdCiphertext: Uint8List.fromList(utf8.encode(userId)),
            deviceIdCiphertext: Value(
              Uint8List.fromList(utf8.encode(deviceId)),
            ),
            scope: SessionScope.full.index,
            tokenMetadataCiphertext: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'version': _formatVersion,
                  'token': token,
                  if (lifetime != null) 'lifetime': lifetime.inSeconds,
                }),
              ),
            ),
            serverProfileCiphertext: Uint8List.fromList(utf8.encode(username)),
            expiresAt: Value(merged.accessToken.expiresAt),
          ),
        );
    await _writeLoginHintToDatabase(
      database,
      LoginHint(username: username, deviceId: deviceId),
    );
  }

  @override
  Future<void> clear() async {
    clearMemory();
    final database = await _database();
    if (database != null) {
      await _deleteSession(database);
    }
  }

  Future<LoginHint> readLoginHint() async {
    if (_erasurePending) {
      return const LoginHint();
    }
    final memory = _memoryTokens;
    if (memory?.username != null && _cachedGeneration == runtime.generation) {
      return LoginHint(username: memory!.username, deviceId: memory.deviceId);
    }
    final database = await _database();
    if (database == null || runtime.currentOwner == null) {
      return const LoginHint();
    }
    final row =
        await (database.select(database.localPreferences)
              ..where((entry) => entry.preferenceKey.equals(_loginHintKey)))
            .getSingleOrNull();
    if (row == null || row.valueVersion != _formatVersion) {
      return const LoginHint();
    }
    try {
      final json = _decodeObject(row.valueCiphertext);
      final username = json['username'];
      final deviceId = json['device_id'];
      if (username is! String ||
          !AuthenticationInputPolicy.isUsernameValid(username) ||
          (deviceId != null &&
              (deviceId is! String || !_uuid.hasMatch(deviceId)))) {
        return const LoginHint();
      }
      return LoginHint(username: username, deviceId: deviceId as String?);
    } on Object {
      return const LoginHint();
    }
  }

  Future<void> writeLoginHint(LoginHint hint) async {
    final username = hint.username;
    if (username == null ||
        !AuthenticationInputPolicy.isUsernameValid(username)) {
      return;
    }
    final database = await _database();
    if (database == null || runtime.currentOwner == null) {
      throw StateError('Protected session storage is unavailable.');
    }
    await _writeLoginHintToDatabase(database, hint);
  }

  Future<void> _writeLoginHintToDatabase(
    LocalDatabase database,
    LoginHint hint,
  ) async {
    final username = hint.username;
    if (username == null ||
        !AuthenticationInputPolicy.isUsernameValid(username)) {
      return;
    }
    await database
        .into(database.localPreferences)
        .insertOnConflictUpdate(
          LocalPreferencesCompanion.insert(
            preferenceKey: _loginHintKey,
            valueCiphertext: Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'username': username,
                  if (hint.deviceId != null) 'device_id': hint.deviceId,
                }),
              ),
            ),
            valueVersion: _formatVersion,
          ),
        );
  }

  Future<bool> hasUsableIdentity({String? expectedUserId}) async {
    final database = await _database(expectedUserId: expectedUserId);
    if (database == null) {
      return false;
    }
    final owner = runtime.currentOwner;
    if (owner == null ||
        (expectedUserId != null && !owner.matchesUser(expectedUserId))) {
      return false;
    }
    final identity = await database
        .select(database.accountIdentities)
        .getSingleOrNull();
    if (identity == null) {
      return false;
    }
    return _identitySecretMatchesOwner(database, owner.userId);
  }

  Future<bool> hasCompletedSecureSetup({String? expectedUserId}) async {
    final database = await _database(expectedUserId: expectedUserId);
    if (database == null) {
      return false;
    }
    final userId = expectedUserId ?? (await read())?.userId;
    final owner = runtime.currentOwner;
    if (userId == null || owner == null || !owner.matchesUser(userId)) {
      return false;
    }
    final identity = await database
        .select(database.accountIdentities)
        .getSingleOrNull();
    if (identity?.recoveryStatus != 4) {
      return false;
    }
    if (!await _identitySecretMatchesOwner(database, owner.userId)) {
      return false;
    }
    // Scoped to this session's user, like every other reader of this table.
    // `enrollment_intent` is keyed by user id and holds one row per account
    // that has enrolled on this install, so an unscoped `getSingleOrNull`
    // throws `Bad state: Too many elements` the moment a second account has
    // ever reached enrollment — and a leftover row belonging to a *different*
    // account is not evidence about this one either way.
    final enrollment = await (database.select(
      database.enrollmentIntents,
    )..where((entry) => entry.userId.equals(userId))).getSingleOrNull();
    return enrollment == null;
  }

  Future<bool> _identitySecretMatchesOwner(
    LocalDatabase database,
    String ownerUserId,
  ) async {
    final secret =
        await (database.select(database.secureSecrets)
              ..where((entry) => entry.secretId.equals(_identitySecretId)))
            .getSingleOrNull();
    if (secret == null) {
      return true;
    }
    try {
      final package = IdentityKeyPackage.fromNative(
        secret.wrappedCiphertextOrOpaqueHandle,
      );
      final hex = [
        for (final byte in package.userId)
          byte.toRadixString(16).padLeft(2, '0'),
      ].join();
      final decoded =
          '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
          '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
          '${hex.substring(20, 32)}';
      return decoded == ownerUserId.toLowerCase();
    } on EnrollmentCryptoFormatException {
      return false;
    }
  }

  void clearMemory() {
    _memoryTokens = null;
    _cachedGeneration = null;
  }

  void blockForErasure() {
    _erasurePending = true;
    clearMemory();
  }

  void allowAfterErasure() {
    clearMemory();
    _erasurePending = false;
  }

  Future<LocalDatabase?> _database({String? expectedUserId}) async {
    final result = await runtime.open(expectedUserId: expectedUserId);
    return result.fold(
      onSuccess: (database) => database,
      onFailure: (_) => null,
    );
  }

  Future<void> _deleteSession(LocalDatabase database) =>
      database.delete(database.accountSessions).go();

  Map<String, Object?> _decodeObject(Uint8List bytes) {
    final value = jsonDecode(utf8.decode(bytes));
    if (value is! Map<String, Object?>) {
      throw const FormatException();
    }
    return value;
  }
}

final RegExp _uuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
