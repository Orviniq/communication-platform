import 'dart:typed_data';

import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';

/// Dispatches `CPCTV001` kind-3 verification notices through
/// [PairwiseFanoutCoordinator.prepareVerificationNoticeBatch] into one outbox
/// operation and one `POST /api/v1/envelopes` batch (§5.3, §5.7).
final class PairwiseVerificationNoticeDispatcher
    implements VerificationNoticeDispatchPort {
  const PairwiseVerificationNoticeDispatcher({
    required this.coordinator,
    required this.local,
  });

  final Future<PairwiseFanoutCoordinator> Function() coordinator;
  final ContactLocalPort local;

  @override
  Future<Result<VerificationNoticeDispatchResult>> sendNotice({
    required String operationId,
    required String eventId,
    required String peerUserId,
    required Uint8List noticeBytes,
    required bool includeOwnDevices,
    Future<Result<void>> Function()? canCommit,
  }) async {
    final identityResult = await local.readLocalIdentity();
    if (identityResult case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final identity = (identityResult as Success<LocalAccountIdentity>).value;
    final fanout = await coordinator();
    final prepared = await fanout.prepareVerificationNoticeBatch(
      operationId: operationId,
      eventId: eventId,
      currentUserId: identity.userId,
      currentDeviceId: identity.deviceId,
      peerUserId: peerUserId,
      openedOpaquePayload: noticeBytes,
      includeOwnDevices: includeOwnDevices,
      canCommit: canCommit,
    );
    final normalizedPeer = peerUserId.toLowerCase();
    return prepared.fold(
      onSuccess: (operation) => Result.success(
        VerificationNoticeDispatchResult(
          hasPeerTarget: operation.targets.any(
            (target) => target.recipientUserId.toLowerCase() == normalizedPeer,
          ),
        ),
      ),
      onFailure: Result.failure,
    );
  }
}
