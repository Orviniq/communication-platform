import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/pairwise_crypto_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';

/// Reviewed Rust pairwise boundary.
///
/// [payload] is the operation-specific body. The adapter adds and verifies the
/// fixed request/response framing so application code cannot select another
/// protocol purpose or classical-only suite.
abstract interface class PairwiseCryptoPort implements Port {
  Future<Result<PairwiseCryptoResponse>> pairwiseOperation({
    required PairwiseCryptoOperation operation,
    required Uint8List payload,
  });
}

/// Inspects version 2 opaque device state without changing it. An invalid
/// package is distinct from a worker that could not establish ownership.
typedef DeviceOwnerInspector =
    Future<DeviceOwnerInspection> Function(Uint8List);

sealed class DeviceOwnerInspection {
  const DeviceOwnerInspection();
}

final class ValidDeviceOwner extends DeviceOwnerInspection {
  ValidDeviceOwner(Uint8List bytes) : userId = Uint8List.fromList(bytes);
  final Uint8List userId;

  @override
  String toString() => 'ValidDeviceOwner(<redacted>)';
}

final class InvalidDeviceState extends DeviceOwnerInspection {
  const InvalidDeviceState();
}

final class DeviceOwnerUnavailable extends DeviceOwnerInspection {
  const DeviceOwnerUnavailable();
}

extension DeviceOwnerInspectionOperation on PairwiseCryptoPort {
  Future<DeviceOwnerInspection> inspectDeviceOwner(Uint8List state) async {
    if (state.length > maximumOpaquePackageBytes) {
      return const InvalidDeviceState();
    }
    final payload = Uint8List(4 + state.length)..setAll(4, state);
    ByteData.sublistView(payload).setUint32(0, state.length);
    try {
      final result = await pairwiseOperation(
        operation: PairwiseCryptoOperation.inspectDeviceOwner,
        payload: payload,
      );
      if (result case Success(:final value)) {
        if (value.operation == PairwiseCryptoOperation.inspectDeviceOwner &&
            value.outcome == PairwiseCryptoOutcome.ok &&
            value.body.length == 16 &&
            value.body.any((byte) => byte != 0)) {
          return ValidDeviceOwner(value.body);
        }
        return const DeviceOwnerUnavailable();
      }
      if (result case FailureResult(
        failure: SecurityFailure(
          kind: SecurityFailureKind.integrityCheckFailed,
        ),
      )) {
        return const InvalidDeviceState();
      }
      return const DeviceOwnerUnavailable();
    } on Object {
      return const DeviceOwnerUnavailable();
    } finally {
      payload.fillRange(0, payload.length, 0);
    }
  }
}

/// Reads the only two response shapes permitted to cross the inspection boundary.
extension PairwiseNoticeInspection on PairwiseCryptoPort {
  Future<Result<UnverifiedInitialNoticeInspection>>
  inspectUnverifiedInitialNotice(Uint8List payload) async {
    final result = await pairwiseOperation(
      operation: PairwiseCryptoOperation.inspectUnverifiedInitialNotice,
      payload: payload,
    );
    if (result case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final response = (result as Success<PairwiseCryptoResponse>).value;
    final body = response.body;
    if (response.operation ==
            PairwiseCryptoOperation.inspectUnverifiedInitialNotice &&
        response.outcome == PairwiseCryptoOutcome.ok &&
        body.isNotEmpty) {
      if (body[0] == 0 && body.length == 1) {
        return Result.success(UnverifiedInitialNoticeInspection(null));
      }
      if (body[0] == 1 &&
          body.length == 1 + ContactControlProtocolV1.kind3NoticeLength) {
        return Result.success(
          UnverifiedInitialNoticeInspection(Uint8List.sublistView(body, 1)),
        );
      }
    }
    return const Result.failure(
      SecurityFailure(SecurityFailureKind.malformedServerResponse),
    );
  }
}
