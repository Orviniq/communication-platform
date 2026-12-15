import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/mutual_trust_migration_service.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide BlockedPeers, CarriedOverConfirmations, ContactEntries;
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:drift/drift.dart';

/// Persists exact control bytes in the same preparation queue as other
/// durable sends. The delivery cycle resolves and seals only to own devices.
final class DriftContactSync implements ContactSyncWritePort {
  const DriftContactSync({
    required this.database,
    required this.transport,
    required this.crypto,
    required this.protocol,
    required this.userId,
    required this.deviceId,
  });

  final LocalDatabase database;
  final DriftPairwiseTransportStore transport;
  final ContactControlCryptoPort crypto;
  final ApplicationProtocolPort protocol;
  final String userId;
  final String deviceId;

  @override
  Future<Result<void>> write(
    Future<Result<ContactControlPayload?>> Function() mutation, {
    bool Function()? isSessionActive,
  }) => _atomic(() async {
    _requireActiveSession(isSessionActive);
    final payload = _value(await mutation());
    if (payload != null) await _stage(payload);
    _requireActiveSession(isSessionActive);
  });

  void _requireActiveSession(bool Function()? isSessionActive) {
    if (isSessionActive != null && !isSessionActive()) {
      throw const _ContactSyncFailure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    }
  }

  Future<Result<void>> stageBatch(
    Future<Iterable<ContactControlPayload>> Function() read,
  ) => _atomic(() async {
    for (final payload in await read()) {
      await _stage(payload);
    }
  });

  Future<void> _stage(ContactControlPayload payload) async {
    final bytes = _value(await crypto.encodeContactControl(payload));
    final id = protocolBytesToHex(
      _value<Uint8List>(await protocol.generateEventId()),
    );
    await transport.stageOwnControlInsideTransaction(
      eventId: id,
      currentUserId: userId,
      currentDeviceId: deviceId,
      bytes: bytes,
    );
  }

  Future<Result<void>> _atomic(Future<void> Function() action) async {
    try {
      await database.guardedWrite(transport.ownershipGuard, action);
      return const Result.success(null);
    } on _ContactSyncFailure catch (error) {
      return Result.failure(error.failure);
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }
}

T _value<T>(Result<T> result) => switch (result) {
  Success(:final value) => value,
  FailureResult(:final failure) => throw _ContactSyncFailure(failure),
};

final class _ContactSyncFailure implements Exception {
  const _ContactSyncFailure(this.failure);

  final Failure failure;
}

/// Durable storage adapter for the one-time §5.10 mutual-trust upgrade.
final class DriftMutualTrustMigrationStore {
  const DriftMutualTrustMigrationStore({
    required this.database,
    required this.transport,
    required this.userId,
    required this.deviceId,
  });

  final LocalDatabase database;
  final DriftPairwiseTransportStore transport;
  final String userId;
  final String deviceId;

  Future<bool> isMigrated() async {
    final row =
        await (database.select(database.localPreferences)..where(
              (entry) => entry.preferenceKey.equals(
                MutualTrustMigrationService.preferenceKey,
              ),
            ))
            .getSingleOrNull();
    return row != null;
  }

  Future<bool> hasPeerAuthoredDirectEvent({
    required String conversationIdHex,
    required String peerUserId,
  }) async {
    final peerId = peerUserId.toLowerCase();
    final event =
        await (database.select(database.storedApplicationEvents)
              ..where(
                (entry) =>
                    entry.conversationId.equals(conversationIdHex) &
                    entry.senderUserId.lower().equals(peerId) &
                    entry.applyState.isIn(const [0, 4]),
              )
              ..limit(1))
            .getSingleOrNull();
    if (event != null) {
      return true;
    }
    final message =
        await (database.select(database.messages)
              ..where(
                (entry) =>
                    entry.conversationId.equals(conversationIdHex) &
                    entry.senderUserId.lower().equals(peerId),
              )
              ..limit(1))
            .getSingleOrNull();
    return message != null;
  }

  Future<Result<void>> commitAtomically({
    required List<CarriedOverConfirmation> confirmations,
    required List<MutualTrustMigrationOutbound> outbound,
  }) async {
    try {
      await database.guardedWrite<void>(transport.ownershipGuard, () async {
        if (await isMigrated()) {
          return;
        }
        final contacts = DriftContactRepository(database);
        if (confirmations.isNotEmpty) {
          await contacts.storeCarriedOverConfirmationsInsideTransaction(
            confirmations,
          );
        }
        for (final item in outbound) {
          await transport.stageControlInsideTransaction(
            operationId: item.operationId,
            eventId: item.eventId,
            currentUserId: userId,
            currentDeviceId: deviceId,
            peerUserId: item.peerUserId,
            bytes: item.bytes,
          );
        }
        await database
            .into(database.localPreferences)
            .insertOnConflictUpdate(
              LocalPreferencesCompanion.insert(
                preferenceKey: MutualTrustMigrationService.preferenceKey,
                valueCiphertext: Uint8List(0),
                valueVersion: 1,
              ),
            );
      });
      return const Result.success(null);
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }
}
