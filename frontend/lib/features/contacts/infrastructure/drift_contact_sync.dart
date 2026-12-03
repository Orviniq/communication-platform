import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';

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
    Future<Result<ContactControlPayload>> Function() mutation,
  ) => _atomic(() async => _stage(_value(await mutation())));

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
      await database.writeTransaction(action);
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
