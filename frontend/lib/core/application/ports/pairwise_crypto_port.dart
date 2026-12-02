import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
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
