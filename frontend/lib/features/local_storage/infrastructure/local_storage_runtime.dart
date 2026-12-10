import 'dart:async';
import 'dart:convert';

import 'package:communication_platform/core/application/ports/pairwise_crypto_port.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/store_ownership.dart';
import 'package:drift/drift.dart';

typedef LocalDatabaseExecutorFactory =
    QueryExecutor Function(PlatformStorageUnlock unlock);

/// Result of inspecting protected storage for bootstrap without leaking
/// foreign or ambiguous state.
sealed class BootstrapStorageInspection {
  const BootstrapStorageInspection();
}

final class BootstrapStorageReady extends BootstrapStorageInspection {
  const BootstrapStorageReady({
    required this.database,
    required this.owner,
    required this.retiredAmbiguousStore,
  });

  final LocalDatabase database;
  final StoreOwnershipRecord? owner;
  final bool retiredAmbiguousStore;
}

final class BootstrapStorageUnavailable extends BootstrapStorageInspection {
  const BootstrapStorageUnavailable();
}

/// Owns the database handle, generation revocation, ownership binding, and the
/// order-sensitive cryptographic wipe flow.
final class SecureLocalStorageRuntime {
  factory SecureLocalStorageRuntime({
    required PlatformProtectedStoragePort protectedStorage,
    required LocalArtifactCleanupPort cleanup,
    required LocalDatabaseExecutorFactory executorFactory,
    DeviceOwnerInspector? inspectDeviceOwner,
    ErasureCleanupJournal? erasureCleanupJournal,
    StorageWipeJournal? wipeJournal,
    UnexpectedWipeDiagnosticJournal? unexpectedWipeJournal,
    Uri? serverOrigin,
  }) => SecureLocalStorageRuntime._(
    protectedStorage,
    cleanup,
    executorFactory,
    inspectDeviceOwner,
    erasureCleanupJournal ?? _MemoryErasureCleanupJournal(),
    wipeJournal ?? _MemoryStorageWipeJournal(),
    unexpectedWipeJournal ?? _MemoryUnexpectedWipeDiagnosticJournal(),
    normalizeServerOrigin(serverOrigin),
  );

  SecureLocalStorageRuntime._(
    this._protectedStorage,
    this._cleanup,
    this._executorFactory,
    this._inspectDeviceOwner,
    this.erasureCleanupJournal,
    this.wipeJournal,
    this._unexpectedWipeJournal,
    this._normalizedServerOrigin,
  );

  final PlatformProtectedStoragePort _protectedStorage;
  final LocalArtifactCleanupPort _cleanup;
  final LocalDatabaseExecutorFactory _executorFactory;
  final DeviceOwnerInspector? _inspectDeviceOwner;
  final ErasureCleanupJournal erasureCleanupJournal;
  final StorageWipeJournal wipeJournal;
  final UnexpectedWipeDiagnosticJournal _unexpectedWipeJournal;
  final String? _normalizedServerOrigin;

  final StreamController<StorageLifecycleEvent> _lifecycleController =
      StreamController<StorageLifecycleEvent>.broadcast(sync: true);
  final Set<StorageTeardownParticipant> _teardownParticipants =
      <StorageTeardownParticipant>{};

  LocalDatabase? _database;
  StoreOwnershipRecord? _currentOwner;
  StoreOwnershipRecord? _expectedOwner;
  int _generation = 0;
  bool _cleanupBlocked = false;
  LocalWipeReason? _incompleteWipeReason;
  String? _pendingRegistrationUserId;
  Future<void>? _activeOperation;

  LocalDatabase? get openedDatabase => _database;
  StoreOwnershipRecord? get currentOwner => _currentOwner;
  int get generation => _generation;
  bool get isCleanupIncomplete => _cleanupBlocked;
  String? get normalizedServerOrigin => _normalizedServerOrigin;
  Stream<StorageLifecycleEvent> get lifecycleEvents =>
      _lifecycleController.stream;

  /// Waits for any serialized open, close, prepare, or wipe already queued on
  /// this runtime to settle.
  Future<void> awaitPendingOperations() => _runSerialized(() async {});

  void addTeardownParticipant(StorageTeardownParticipant participant) {
    _teardownParticipants.add(participant);
  }

  void removeTeardownParticipant(StorageTeardownParticipant participant) {
    _teardownParticipants.remove(participant);
  }

  void setPendingRegistrationUserId(String userId) {
    _pendingRegistrationUserId = normalizeCanonicalUuid(userId);
  }

  String? takePendingRegistrationUserId(String userId) {
    final normalized = normalizeCanonicalUuid(userId);
    final pending = _pendingRegistrationUserId;
    _pendingRegistrationUserId = null;
    if (pending != null && normalized != null && pending == normalized) {
      return pending;
    }
    return null;
  }

  Future<bool> hasPendingWipe() async {
    if (_cleanupBlocked) {
      return true;
    }
    return await wipeJournal.read() != null;
  }

  Future<UnexpectedStorageWipeCode> readLastUnexpectedWipe() async {
    try {
      return await _unexpectedWipeJournal.read();
    } on Object {
      return UnexpectedStorageWipeCode.unknown;
    }
  }

  Future<void> completePendingWipe() {
    final pendingDb = _revokeHandle(reason: null, clearExpectedOwner: true);
    return _runSerialized(() async {
      final reason = await _readPendingWipeReason();
      if (reason != null) {
        await _wipeLocked(reason, databaseToClose: pendingDb, resuming: true);
      } else if (pendingDb != null) {
        await pendingDb.close();
      }
    });
  }

  Future<Result<LocalDatabase>> open({String? expectedUserId}) {
    final generation = _generation;
    return _runSerialized(
      () => _openLocked(generation, expectedUserId: expectedUserId),
    );
  }

  /// Opens the protected store for bootstrap. If an interrupted non-erasure
  /// wipe or an ambiguous/foreign-server store is found, it is retired safely
  /// before exposing a clean store.
  Future<BootstrapStorageInspection> inspectAndOpenForBootstrap() {
    final generation = _generation;
    return _runSerialized(() async {
      if (generation != _generation) {
        return const BootstrapStorageUnavailable();
      }
      try {
        final reason = await _readPendingWipeReason();
        if (reason != null) {
          final previousDb = _database;
          _database = null;
          _currentOwner = null;
          await _wipeLocked(
            reason,
            databaseToClose: previousDb,
            resuming: true,
          );
        }
      } on Object {
        return const BootstrapStorageUnavailable();
      }

      final firstAttempt = await _openLocked(generation);
      switch (firstAttempt) {
        case Success(value: final db):
          return BootstrapStorageReady(
            database: db,
            owner: _currentOwner,
            retiredAmbiguousStore: false,
          );
        case FailureResult(failure: final failure):
          if (failure is SecurityFailure && !_cleanupBlocked) {
            // An ambiguous or server-mismatched store was retired cleanly;
            // open the fresh store so bootstrap does not block on a clean slate.
            final cleanAttempt = await _openLocked(generation);
            if (cleanAttempt case Success(value: final db)) {
              return BootstrapStorageReady(
                database: db,
                owner: _currentOwner,
                retiredAmbiguousStore: true,
              );
            }
          }
          return const BootstrapStorageUnavailable();
      }
    });
  }

  /// Prepares the protected store for an authenticated session, wiping any
  /// foreign, ambiguous, server-mismatched, or replaced-device store before
  /// binding [userId] (and [deviceId]).
  Future<Result<LocalDatabase>> prepareForSession({
    required String userId,
    required String? deviceId,
    required bool isRegisterScope,
    required bool replacedKnownDevice,
    String? pendingNewAccountUserId,
  }) {
    final normalizedUserId = normalizeCanonicalUuid(userId);
    final normalizedDeviceId = deviceId == null
        ? null
        : normalizeCanonicalUuid(deviceId);
    if (normalizedUserId == null ||
        (deviceId != null && normalizedDeviceId == null)) {
      return Future.value(
        const Result.failure(
          SecurityFailure(SecurityFailureKind.malformedServerResponse),
        ),
      );
    }

    final existingDb = _revokeHandle(
      reason: LocalWipeReason.ownerChange,
      clearExpectedOwner: false,
    );
    final generation = _generation;

    return _runSerialized(() async {
      LocalDatabase? db = existingDb;
      try {
        if (await erasureCleanupJournal.read() != null) {
          await _closeLocked(existingDb, reason: null);
          return const Result.failure(
            StorageFailure(StorageFailureKind.unavailable),
          );
        }
        final reason = await _readPendingWipeReason();
        if (reason != null) {
          await _wipeLocked(reason, databaseToClose: db, resuming: true);
          db = null;
        }
      } on Object {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }

      if (generation != _generation) {
        await _closeLocked(db, reason: null);
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      if (db == null) {
        final unlockResult = await _loadReadyKeyLocked(generation);
        if (unlockResult case FailureResult(failure: final failure)) {
          return Result.failure(failure);
        }
        final unlock = (unlockResult as Success<PlatformStorageUnlock>).value;
        db = LocalDatabase(_executorFactory(unlock));
        try {
          await db.customSelect('SELECT 1').getSingle();
        } on LocalDatabaseIntegrityException {
          await _safeWipeLocked(
            LocalWipeReason.authenticatedStorageTamper,
            databaseToClose: db,
          );
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.integrityCheckFailed),
          );
        } on Object {
          await db.close();
          return const Result.failure(
            StorageFailure(StorageFailureKind.migrationBlocked),
          );
        }
      }

      if (generation != _generation) {
        await db.close();
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      final inspection = await inspectStoreOwnership(
        db,
        inspectDeviceOwner: _inspectDeviceOwner,
        expectedServerOrigin: _normalizedServerOrigin == null
            ? null
            : Uri.parse(_normalizedServerOrigin),
      );

      if (generation != _generation) {
        await db.close();
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      LocalWipeReason? wipeReason;
      UnexpectedStorageWipeCode? ambiguousWipeCode;
      var deleteStaleNewAccount = false;
      StoreOwnershipRecord? existingRecord;

      switch (inspection) {
        case StoreOwnershipUnavailable():
          await db.close();
          return const Result.failure(
            StorageFailure(StorageFailureKind.unavailable),
          );
        case final StoreOwnershipAmbiguous ambiguous:
          wipeReason = LocalWipeReason.ambiguousOwnership;
          ambiguousWipeCode = ambiguous.wipeCode;
        case StoreOwnershipServerMismatch():
          wipeReason = LocalWipeReason.serverMismatch;
        case StoreOwnershipEmpty(
          pendingNewAccountUserId: final existingNewUser,
        ):
          if (existingNewUser != null && existingNewUser != normalizedUserId) {
            deleteStaleNewAccount = true;
          }
        case StoreOwnershipOwned(:final record):
        case StoreOwnershipLegacyAdoptable(:final record):
          existingRecord = record;
          if (!record.matchesUser(normalizedUserId)) {
            wipeReason = LocalWipeReason.ownerChange;
          } else if (replacedKnownDevice) {
            wipeReason = LocalWipeReason.selfRevocation;
          } else if (isRegisterScope && record.deviceId != null) {
            wipeReason = LocalWipeReason.selfRevocation;
          } else if (!isRegisterScope &&
              record.deviceId != null &&
              normalizedDeviceId != null &&
              !record.matchesDevice(normalizedDeviceId)) {
            wipeReason = LocalWipeReason.selfRevocation;
          }
      }

      if (wipeReason != null) {
        try {
          await _wipeLocked(
            wipeReason,
            databaseToClose: db,
            ambiguousWipeCode: ambiguousWipeCode,
          );
        } on Object {
          return const Result.failure(
            StorageFailure(StorageFailureKind.unavailable),
          );
        }
        db = null;

        if (generation != _generation) {
          return const Result.failure(
            CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
          );
        }

        final unlockResult = await _loadReadyKeyLocked(generation);
        if (unlockResult case FailureResult(failure: final failure)) {
          return Result.failure(failure);
        }
        final unlock = (unlockResult as Success<PlatformStorageUnlock>).value;
        db = LocalDatabase(_executorFactory(unlock));
        try {
          await db.customSelect('SELECT 1').getSingle();
        } on LocalDatabaseIntegrityException {
          await _safeWipeLocked(
            LocalWipeReason.authenticatedStorageTamper,
            databaseToClose: db,
          );
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.integrityCheckFailed),
          );
        } on Object {
          await db.close();
          return const Result.failure(
            StorageFailure(StorageFailureKind.migrationBlocked),
          );
        }
      }

      final targetRecord = StoreOwnershipRecord(
        userId: normalizedUserId,
        deviceId: wipeReason != null
            ? (isRegisterScope ? null : normalizedDeviceId)
            : isRegisterScope
            ? existingRecord?.deviceId
            : (normalizedDeviceId ?? existingRecord?.deviceId),
        serverOrigin: _normalizedServerOrigin ?? existingRecord?.serverOrigin,
      );

      if (generation != _generation || _cleanupBlocked) {
        await db.close();
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      try {
        final activeDb = db;
        await activeDb.writeTransaction(() async {
          if (deleteStaleNewAccount) {
            await (activeDb.delete(activeDb.localPreferences)..where(
                  (entry) =>
                      entry.preferenceKey.equals(newAccountPreferenceKey),
                ))
                .go();
          }
          if (pendingNewAccountUserId != null &&
              normalizeCanonicalUuid(pendingNewAccountUserId) ==
                  normalizedUserId &&
              (wipeReason != null || deleteStaleNewAccount)) {
            await activeDb
                .into(activeDb.localPreferences)
                .insertOnConflictUpdate(
                  LocalPreferencesCompanion.insert(
                    preferenceKey: newAccountPreferenceKey,
                    valueCiphertext: Uint8List.fromList(
                      utf8.encode(
                        jsonEncode(<String, Object?>{
                          'version': 1,
                          'user_id': normalizedUserId,
                        }),
                      ),
                    ),
                    valueVersion: 1,
                  ),
                );
          }
          await writeStoreOwnership(activeDb, targetRecord);
        });
      } on Object {
        await db.close();
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }

      if (generation != _generation || _cleanupBlocked) {
        await db.close();
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      _expectedOwner = targetRecord;
      _currentOwner = targetRecord;
      _database = db;
      _emitLifecycle(
        StorageHandlePublished(generation: generation, owner: targetRecord),
      );
      return Result.success(db);
    });
  }

  /// Executes [operation] after proving that the protected store belongs to
  /// [userId] (and [deviceId] when bound).
  ///
  /// Uses a write transaction whenever [bindIfEmpty] or an ownership update
  /// writes the ownership record, or when [requireTransaction] is true.
  Future<Result<T>> runOwnedWrite<T>({
    required String userId,
    String? deviceId,
    required bool bindIfEmpty,
    required bool allowDeviceBindingUpdate,
    bool requireTransaction = true,
    required Future<T> Function(LocalDatabase database) operation,
  }) {
    final normalizedUserId = normalizeCanonicalUuid(userId);
    final normalizedDeviceId = deviceId == null
        ? null
        : normalizeCanonicalUuid(deviceId);
    if (normalizedUserId == null ||
        (deviceId != null && normalizedDeviceId == null)) {
      return Future.value(
        const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        ),
      );
    }
    final generation = _generation;
    return _runSerialized(() async {
      final openResult = await _openLocked(generation);
      if (openResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final database = (openResult as Success<LocalDatabase>).value;
      if (generation != _generation || _cleanupBlocked) {
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      final current = _currentOwner;
      if (current != null) {
        if (!current.matchesUser(normalizedUserId) ||
            !current.matchesServerOrigin(_normalizedServerOrigin)) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.policyBlocked),
          );
        }
        if (normalizedDeviceId != null &&
            current.deviceId != null &&
            !current.matchesDevice(normalizedDeviceId)) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.policyBlocked),
          );
        }
      } else if (!bindIfEmpty) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        );
      }

      final updatedOwner = current == null
          ? StoreOwnershipRecord(
              userId: normalizedUserId,
              deviceId: normalizedDeviceId,
              serverOrigin: _normalizedServerOrigin,
            )
          : allowDeviceBindingUpdate &&
                current.deviceId == null &&
                normalizedDeviceId != null
          ? StoreOwnershipRecord(
              userId: current.userId,
              deviceId: normalizedDeviceId,
              serverOrigin: current.serverOrigin ?? _normalizedServerOrigin,
            )
          : current;

      final ownershipNeedsWrite = current == null || updatedOwner != current;
      try {
        final output = ownershipNeedsWrite || requireTransaction
            ? await database.writeTransaction<T>(() async {
                if (ownershipNeedsWrite) {
                  await writeStoreOwnership(database, updatedOwner);
                }
                return operation(database);
              })
            : await operation(database);
        if (generation != _generation || _cleanupBlocked) {
          return const Result.failure(
            CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
          );
        }
        _currentOwner = updatedOwner;
        _expectedOwner ??= updatedOwner;
        return Result.success(output);
      } on Object {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
    });
  }

  Future<Result<LocalDatabase>> _openLocked(
    int generation, {
    String? expectedUserId,
  }) async {
    if (generation != _generation) {
      return const Result.failure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    }
    try {
      if (_cleanupBlocked || await wipeJournal.read() != null) {
        _cleanupBlocked = true;
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
    } on Object {
      _cleanupBlocked = true;
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }

    final existing = _database;
    if (existing != null) {
      if (expectedUserId != null &&
          (_currentOwner == null ||
              !_currentOwner!.matchesUser(expectedUserId))) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        );
      }
      return Result.success(existing);
    }

    final unlockResult = await _loadReadyKeyLocked(generation);
    if (unlockResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final unlock = (unlockResult as Success<PlatformStorageUnlock>).value;

    final database = LocalDatabase(_executorFactory(unlock));
    try {
      await database.customSelect('SELECT 1').getSingle();
      if (generation != _generation) {
        await database.close();
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      final inspection = await inspectStoreOwnership(
        database,
        inspectDeviceOwner: _inspectDeviceOwner,
        expectedServerOrigin: _normalizedServerOrigin == null
            ? null
            : Uri.parse(_normalizedServerOrigin),
      );

      if (generation != _generation) {
        await database.close();
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      StoreOwnershipRecord? resolvedOwner;
      switch (inspection) {
        case StoreOwnershipUnavailable():
          await database.close();
          return const Result.failure(
            StorageFailure(StorageFailureKind.unavailable),
          );
        case final StoreOwnershipAmbiguous ambiguous:
          await _safeWipeLocked(
            LocalWipeReason.ambiguousOwnership,
            databaseToClose: database,
            ambiguousWipeCode: ambiguous.wipeCode,
          );
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.integrityCheckFailed),
          );
        case StoreOwnershipServerMismatch():
          await _safeWipeLocked(
            LocalWipeReason.serverMismatch,
            databaseToClose: database,
          );
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.integrityCheckFailed),
          );
        case StoreOwnershipLegacyAdoptable(:final record):
          await database.writeTransaction(
            () => writeStoreOwnershipIfAbsent(database, record),
          );
          resolvedOwner = record;
        case StoreOwnershipOwned(:final record):
          resolvedOwner = record;
        case StoreOwnershipEmpty():
          resolvedOwner = null;
      }

      if (generation != _generation || _cleanupBlocked) {
        await database.close();
        return const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        );
      }

      if (expectedUserId != null &&
          (resolvedOwner == null ||
              !resolvedOwner.matchesUser(expectedUserId))) {
        await database.close();
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        );
      }
      if (_expectedOwner != null &&
          resolvedOwner != null &&
          !_ownersCompatible(_expectedOwner!, resolvedOwner)) {
        await database.close();
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        );
      }

      _currentOwner = resolvedOwner;
      _database = database;
      _emitLifecycle(
        StorageHandlePublished(generation: generation, owner: resolvedOwner),
      );
      return Result.success(database);
    } on LocalDatabaseIntegrityException {
      await _safeWipeLocked(
        LocalWipeReason.authenticatedStorageTamper,
        databaseToClose: database,
      );
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    } on Object {
      await database.close();
      return const Result.failure(
        StorageFailure(StorageFailureKind.migrationBlocked),
      );
    }
  }

  Future<Result<PlatformStorageUnlock>> _loadReadyKeyLocked(
    int generation,
  ) async {
    final unlock = await _protectedStorage.loadOrCreateStorageKey();
    if (generation != _generation) {
      return const Result.failure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    }
    switch (unlock.status) {
      case PlatformStorageKeyStatus.ready:
        return Result.success(unlock);
      case PlatformStorageKeyStatus.wrappingKeyLost:
        await _safeWipeLocked(LocalWipeReason.wrappingKeyLoss);
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
      case PlatformStorageKeyStatus.integrityFailure:
        await _safeWipeLocked(LocalWipeReason.authenticatedStorageTamper);
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
      case PlatformStorageKeyStatus.unavailable:
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
    }
  }

  Future<CleanupReport> cleanupBounded({required int maximumEntries}) =>
      _runSerialized(() async {
        final database = _database;
        var databaseRemoved = 0;
        var databaseHasMore = false;
        if (database != null) {
          final report = await database.cleanupBounded(
            maximumEntries: maximumEntries,
          );
          databaseRemoved = report.removedEntries;
          databaseHasMore = report.hasMore;
        }
        final artifactBudget = (maximumEntries - databaseRemoved).clamp(
          0,
          maximumEntries,
        );
        final artifactReport = await _cleanup.cleanupBounded(
          maximumEntries: artifactBudget,
        );
        return CleanupReport(
          removedEntries: databaseRemoved + artifactReport.removedEntries,
          hasMore: databaseHasMore || artifactReport.hasMore,
        );
      });

  Future<void> close() {
    final database = _revokeHandle(reason: null, clearExpectedOwner: false);
    return _runSerialized(() => _closeLocked(database, reason: null));
  }

  Future<void> _closeLocked(
    LocalDatabase? database, {
    LocalWipeReason? reason,
  }) async {
    Object? firstError;
    StackTrace? firstTrace;
    try {
      await _notifyTeardownParticipants(reason);
    } on Object catch (error, trace) {
      firstError = error;
      firstTrace = trace;
    }
    try {
      await database?.close();
    } on Object catch (error, trace) {
      firstError ??= error;
      firstTrace ??= trace;
    }
    try {
      await _cleanup.clearVolatilePlaintext();
    } on Object catch (error, trace) {
      firstError ??= error;
      firstTrace ??= trace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstTrace!);
    }
  }

  Future<void> wipe(LocalWipeReason reason) {
    final database = _revokeHandle(reason: reason, clearExpectedOwner: true);
    return _runSerialized(() => _wipeLocked(reason, databaseToClose: database));
  }

  Future<void> _safeWipeLocked(
    LocalWipeReason reason, {
    LocalDatabase? databaseToClose,
    UnexpectedStorageWipeCode? ambiguousWipeCode,
  }) async {
    try {
      await _wipeLocked(
        reason,
        databaseToClose: databaseToClose,
        ambiguousWipeCode: ambiguousWipeCode,
      );
    } on Object {
      // Incomplete cleanup stays latched via `_cleanupBlocked` and `wipeJournal`.
    }
  }

  Future<void> _wipeLocked(
    LocalWipeReason reason, {
    LocalDatabase? databaseToClose,
    UnexpectedStorageWipeCode? ambiguousWipeCode,
    bool resuming = false,
  }) async {
    // The documented erasure boundary is deliberately order-sensitive: record
    // pending wipe outside the store, stop workers, close handles and clear
    // volatile plaintext, destroy the wrapping key, then remove persistent
    // artifacts.
    _cleanupBlocked = true;
    _incompleteWipeReason = reason;
    _currentOwner = null;
    try {
      await wipeJournal.write(reason.name);
    } on Object {
      // Continue destroying credentials/artifacts even if writing the marker fails.
    }
    await _updateUnexpectedWipeDiagnostic(reason, ambiguousWipeCode, resuming);

    Object? firstError;
    StackTrace? firstTrace;
    try {
      await _closeLocked(databaseToClose, reason: reason);
    } on Object catch (error, trace) {
      firstError = error;
      firstTrace = trace;
    }
    try {
      await _protectedStorage.destroyWrappingKey();
    } on Object catch (error, trace) {
      firstError ??= error;
      firstTrace ??= trace;
    }
    try {
      await _cleanup.erasePersistentArtifacts();
    } on Object catch (error, trace) {
      firstError ??= error;
      firstTrace ??= trace;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstTrace!);
    }
    await wipeJournal.clear();
    _cleanupBlocked = false;
    _incompleteWipeReason = null;
    _emitLifecycle(
      StorageWipeCompleted(generation: _generation, reason: reason),
    );
  }

  Future<void> _updateUnexpectedWipeDiagnostic(
    LocalWipeReason reason,
    UnexpectedStorageWipeCode? ambiguousWipeCode,
    bool resuming,
  ) async {
    final code = switch (reason) {
      LocalWipeReason.logout ||
      LocalWipeReason.selfRevocation ||
      LocalWipeReason.remoteRevocation ||
      LocalWipeReason.ownerChange => null,
      LocalWipeReason.wrappingKeyLoss =>
        UnexpectedStorageWipeCode.wrappingKeyLoss,
      LocalWipeReason.authenticatedStorageTamper =>
        UnexpectedStorageWipeCode.authenticatedStorageTamper,
      LocalWipeReason.serverMismatch =>
        UnexpectedStorageWipeCode.serverMismatch,
      LocalWipeReason.ambiguousOwnership =>
        ambiguousWipeCode ?? UnexpectedStorageWipeCode.ambiguousOwnershipOther,
    };
    try {
      if (code == null) {
        await _unexpectedWipeJournal.clear();
      } else if (!resuming) {
        await _unexpectedWipeJournal.write(code);
      }
    } on Object {
      // This diagnostic must not block cryptographic erasure or its recovery.
    }
  }

  Future<void> wipeForLogout() => wipe(LocalWipeReason.logout);

  Future<void> wipeForSelfRevocation() => wipe(LocalWipeReason.selfRevocation);

  Future<void> wipeForRemoteRevocation() =>
      wipe(LocalWipeReason.remoteRevocation);

  LocalDatabase? _revokeHandle({
    required LocalWipeReason? reason,
    required bool clearExpectedOwner,
  }) {
    _generation += 1;
    final database = _database;
    _database = null;
    final previousOwner = _currentOwner;
    if (reason != null) {
      _currentOwner = null;
    }
    if (clearExpectedOwner) {
      _expectedOwner = null;
      _pendingRegistrationUserId = null;
    }
    _emitLifecycle(
      StorageGenerationRevoked(
        generation: _generation,
        reason: reason,
        previousOwner: previousOwner,
      ),
    );
    return database;
  }

  Future<void> _notifyTeardownParticipants(LocalWipeReason? reason) async {
    if (_teardownParticipants.isEmpty) {
      return;
    }
    Object? firstError;
    StackTrace? firstTrace;
    for (final participant in List<StorageTeardownParticipant>.of(
      _teardownParticipants,
    )) {
      try {
        await participant.onBeforeStorageTeardown(reason);
      } on Object catch (error, trace) {
        firstError ??= error;
        firstTrace ??= trace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstTrace!);
    }
  }

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final previous = _activeOperation;
    final completer = Completer<void>();
    _activeOperation = completer.future;
    return () async {
      if (previous != null) {
        try {
          await previous;
        } on Object {
          // Prior operation errors must never wedge subsequent operations.
        }
      }
      try {
        return await action();
      } finally {
        if (identical(_activeOperation, completer.future)) {
          _activeOperation = null;
        }
        completer.complete();
      }
    }();
  }

  void _emitLifecycle(StorageLifecycleEvent event) {
    if (!_lifecycleController.isClosed) {
      _lifecycleController.add(event);
    }
  }

  bool _ownersCompatible(
    StoreOwnershipRecord expected,
    StoreOwnershipRecord actual,
  ) {
    if (!expected.matchesUser(actual.userId)) {
      return false;
    }
    if (!actual.matchesServerOrigin(
      expected.serverOrigin ?? _normalizedServerOrigin,
    )) {
      return false;
    }
    if (expected.deviceId != null &&
        actual.deviceId != null &&
        !expected.matchesDevice(actual.deviceId)) {
      return false;
    }
    return true;
  }

  LocalWipeReason? _parseWipeReason(String? value) {
    if (value == null) {
      return null;
    }
    for (final reason in LocalWipeReason.values) {
      if (reason.name == value) {
        return reason;
      }
    }
    return null;
  }

  Future<LocalWipeReason?> _readPendingWipeReason() async {
    final stored = await wipeJournal.read();
    if (stored == null && !_cleanupBlocked) return null;
    return _parseWipeReason(stored) ??
        _incompleteWipeReason ??
        LocalWipeReason.logout;
  }
}

final class _MemoryErasureCleanupJournal implements ErasureCleanupJournal {
  String? _status;

  @override
  Future<String?> read() async => _status;

  @override
  Future<void> write(String status) async => _status = status;

  @override
  Future<void> clear() async => _status = null;
}

final class _MemoryStorageWipeJournal implements StorageWipeJournal {
  String? _reason;

  @override
  Future<String?> read() async => _reason;

  @override
  Future<void> write(String reason) async => _reason = reason;

  @override
  Future<void> clear() async => _reason = null;
}

final class _MemoryUnexpectedWipeDiagnosticJournal
    implements UnexpectedWipeDiagnosticJournal {
  UnexpectedStorageWipeCode _code = UnexpectedStorageWipeCode.none;

  @override
  Future<UnexpectedStorageWipeCode> read() async => _code;

  @override
  Future<void> write(UnexpectedStorageWipeCode code) async => _code = code;

  @override
  Future<void> clear() async => _code = UnexpectedStorageWipeCode.none;
}
