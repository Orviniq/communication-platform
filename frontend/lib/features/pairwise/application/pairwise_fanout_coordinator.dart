import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_orchestration_ports.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_transport_store.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart';

/// Prepares one exact per-device envelope and commits all state before network I/O.
final class PairwiseFanoutCoordinator {
  const PairwiseFanoutCoordinator({
    required this.store,
    required this.liveDevices,
    required this.claims,
    required this.crypto,
    required this.clock,
    this.isDirectMutual,
  });

  Future<Result<void>> _directPermission(String peer) async {
    try {
      if (await isDirectMutual?.call(peer) ?? true) {
        return const Result.success(null);
      }
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  static const int maximumNoticePeerDevices = 10;
  static const int maximumNoticeOwnOtherDevices = 9;

  final PairwiseTransportStore store;
  final PairwiseLiveDeviceResolverPort liveDevices;
  final PairwiseSelectiveClaimPort claims;
  final PairwiseOutboundPreparationPort crypto;
  final TimeSource clock;
  final Future<bool> Function(String peerUserId)? isDirectMutual;

  /// Commits a locally originated event and records that its recipients are
  /// owed, without touching the network.
  ///
  /// This is the whole of a send, as far as the person who pressed send is
  /// concerned. What used to run first — two authenticated device lookups, a
  /// prekey claim, and one ratchet step per recipient device — is now described
  /// by a durable row and performed by [prepareOwedSend] against a message the
  /// timeline is already showing.
  Future<Result<void>> commitLocalEcho({
    required String operationId,
    required String eventId,
    required String currentUserId,
    required String currentDeviceId,
    required String peerUserId,
    required Uint8List openedOpaquePayload,
    required ApplicationEventCommit applicationEvent,
  }) async {
    if (!_isUuid(currentUserId) ||
        !_isUuid(currentDeviceId) ||
        !_isUuid(peerUserId) ||
        eventId != protocolBytesToHex(applicationEvent.event.eventId)) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    if (applicationEvent.isPeerDirectConversation) {
      final decision = await _directPermission(peerUserId);
      if (decision is FailureResult<void>) return decision;
    }
    return store.commitLocalEcho(
      operationId: operationId,
      eventId: eventId,
      currentUserId: currentUserId,
      currentDeviceId: currentDeviceId,
      peerUserId: peerUserId,
      openedLocalPayload: openedOpaquePayload,
      applicationEvent: applicationEvent,
    );
  }

  /// Runs the fan-out an echoed send still owes.
  ///
  /// Re-entrancy is decided by the outbox rather than by the operation record.
  /// The echo writes that record, so its mere presence no longer means the work
  /// was done; sealed ciphertext does, and finding some means a previous
  /// attempt committed and died before its caller heard about it.
  ///
  /// A group message is one operation, however many members it has: every
  /// live device of every member in [OwedSendPreparation.audienceUserIds]
  /// gets one copy, in the same commit, under the one event id the message's
  /// transport state is read from.
  Future<Result<void>> prepareOwedSend(
    OwedSendPreparation owed, {
    bool includeOwnDevices = true,
  }) async {
    final audience = owed.audienceUserIds ?? {owed.peerUserId};
    if (!_isUuid(owed.currentUserId) ||
        !_isUuid(owed.currentDeviceId) ||
        !_isUuid(owed.peerUserId) ||
        audience.any((userId) => !_isUuid(userId))) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    if (owed.audienceUserIds == null &&
        owed.peerUserId.toLowerCase() != owed.currentUserId.toLowerCase()) {
      final decision = await _directPermission(owed.peerUserId);
      if (decision is FailureResult<void>) return decision;
    }
    final recordResult = await store.readPreparedOperation(owed.operationId);
    if (recordResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final record = (recordResult as Success<DurablePairwiseOperation?>).value;
    if (record == null || record.eventId != owed.eventId) {
      // The message this preparation belonged to is gone, so nothing is owed to
      // anybody. Retiring the row is the only way it stops being asked for.
      return store.settleSendPreparation(owed.operationId);
    }
    if (record.targets.isNotEmpty) {
      return store.settleSendPreparation(owed.operationId);
    }
    final prepared = await _prepare(
      operationId: owed.operationId,
      eventId: owed.eventId,
      currentUserId: owed.currentUserId,
      currentDeviceId: owed.currentDeviceId,
      // A group nobody else is an active member of is a note to this
      // account's own devices.
      peerUserIds: audience.isEmpty ? {owed.currentUserId} : audience,
      openedOpaquePayload: record.openedLocalPayload,
      includeOwnDevices: includeOwnDevices,
      // A conversation whose only participant is this device resolves to no
      // recipient at all, which is a settled send and not a failed one.
      settleWithoutTargets: true,
      canCommit:
          owed.audienceUserIds == null && owed.peerUserId != owed.currentUserId
          ? () => _directPermission(owed.peerUserId)
          : null,
    );
    return prepared.fold(
      onSuccess: (_) => const Result.success(null),
      onFailure: Result.failure,
    );
  }

  Future<Result<bool>> retryFailedSend(String operationId) =>
      store.rearmFailedSend(operationId);

  /// Seals and commits a `CPCTV001` kind-3 verification notice for [peerUserId]
  /// (at most [maximumNoticePeerDevices] live devices) and, when
  /// [includeOwnDevices] is true, this account's other live devices (at most
  /// [maximumNoticeOwnOtherDevices]) into one [operationId] and one outbox batch.
  Future<Result<DurablePairwiseOperation>> prepareVerificationNoticeBatch({
    required String operationId,
    required String eventId,
    required String currentUserId,
    required String currentDeviceId,
    required String peerUserId,
    required Uint8List openedOpaquePayload,
    bool includeOwnDevices = true,
    Future<Result<void>> Function()? canCommit,
  }) async {
    if (!_isUuid(currentUserId) ||
        !_isUuid(currentDeviceId) ||
        !_isUuid(peerUserId) ||
        peerUserId.toLowerCase() == currentUserId.toLowerCase()) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final existingResult = await store.readPreparedOperation(operationId);
    if (existingResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final existing =
        (existingResult as Success<DurablePairwiseOperation?>).value;
    if (existing != null) {
      if (existing.eventId != eventId ||
          existing.currentDeviceId != currentDeviceId.toLowerCase() ||
          !_bytesEqual(existing.openedLocalPayload, openedOpaquePayload) ||
          !_matchesRequestedAudience(
            existing,
            currentUserId: currentUserId,
            peerUserId: peerUserId,
            onlyRecipientDeviceId: null,
            includeOwnDevices: includeOwnDevices,
            requirePeerTarget: false,
          )) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.conflict),
        );
      }
      final allowed = await canCommit?.call();
      if (allowed case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      return Result.success(existing);
    }
    return _prepare(
      operationId: operationId,
      eventId: eventId,
      currentUserId: currentUserId,
      currentDeviceId: currentDeviceId,
      peerUserIds: {peerUserId},
      openedOpaquePayload: openedOpaquePayload,
      includeOwnDevices: includeOwnDevices,
      settleWithoutTargets: true,
      requirePeerDevices: false,
      maxPeerDevicesPerPeer: maximumNoticePeerDevices,
      maxOwnOtherDevices: maximumNoticeOwnOtherDevices,
      canCommit: canCommit,
    );
  }

  Future<Result<DurablePairwiseOperation>> prepareAndQueue({
    required String operationId,
    required String eventId,
    required String currentUserId,
    required String currentDeviceId,
    required String peerUserId,
    required Uint8List openedOpaquePayload,

    /// For device-to-device recovery, restrict the audience to this exact
    /// already-authenticated device.  A null value preserves normal fan-out.
    String? onlyRecipientDeviceId,
    bool includeOwnDevices = true,
  }) async {
    if (!_isUuid(currentUserId) ||
        !_isUuid(currentDeviceId) ||
        !_isUuid(peerUserId)) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final existingResult = await store.readPreparedOperation(operationId);
    if (existingResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final existing =
        (existingResult as Success<DurablePairwiseOperation?>).value;
    if (existing != null) {
      if (existing.eventId != eventId ||
          existing.currentDeviceId != currentDeviceId.toLowerCase() ||
          !_bytesEqual(existing.openedLocalPayload, openedOpaquePayload) ||
          !_matchesRequestedAudience(
            existing,
            currentUserId: currentUserId,
            peerUserId: peerUserId,
            onlyRecipientDeviceId: onlyRecipientDeviceId,
          )) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.conflict),
        );
      }
      return Result.success(existing);
    }
    return _prepare(
      operationId: operationId,
      eventId: eventId,
      currentUserId: currentUserId,
      currentDeviceId: currentDeviceId,
      peerUserIds: {peerUserId},
      openedOpaquePayload: openedOpaquePayload,
      onlyRecipientDeviceId: onlyRecipientDeviceId,
      includeOwnDevices: includeOwnDevices,
    );
  }

  Future<Result<DurablePairwiseOperation>> _prepare({
    required String operationId,
    required String eventId,
    required String currentUserId,
    required String currentDeviceId,
    required Set<String> peerUserIds,
    required Uint8List openedOpaquePayload,
    String? onlyRecipientDeviceId,
    bool includeOwnDevices = true,
    bool settleWithoutTargets = false,
    bool requirePeerDevices = true,
    int? maxPeerDevicesPerPeer,
    int? maxOwnOtherDevices,
    Future<Result<void>> Function()? canCommit,
  }) async {
    final singlePeer = peerUserIds.length == 1;
    final peerOrder = peerUserIds.toList(growable: false)..sort();
    // Every recipient is verified from one read: each peer, then this account
    // for its own other devices, in the order the per-recipient reads used to
    // run. Those were three for each recipient, so a group of fifty cost a
    // hundred and fifty round trips before its first copy was sealed.
    final resolvedResult = await liveDevices.resolveVerifiedLiveDevicesForUsers(
      {...peerOrder, currentUserId}.toList(growable: false),
    );
    if (resolvedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final resolved =
        (resolvedResult
                as Success<Map<String, List<VerifiedPairwiseLiveDevice>>>)
            .value;
    final peerDevices = {
      for (final peerUserId in peerOrder) peerUserId: resolved[peerUserId]!,
    };
    final ownDevices = resolved[currentUserId]!;
    final targetResult = _canonicalTargets(
      currentUserId: currentUserId,
      currentDeviceId: currentDeviceId,
      peerDevices: peerDevices,
      ownDevices: ownDevices,
      includeOwnDevices: includeOwnDevices,
      requirePeerDevices: requirePeerDevices && singlePeer,
      maxPeerDevicesPerPeer: maxPeerDevicesPerPeer,
      maxOwnOtherDevices: maxOwnOtherDevices,
    );
    if (targetResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    var targets =
        (targetResult as Success<List<VerifiedPairwiseLiveDevice>>).value;
    if (onlyRecipientDeviceId != null) {
      final requested = onlyRecipientDeviceId.toLowerCase();
      targets = targets
          .where((target) => target.deviceId.toLowerCase() == requested)
          .toList(growable: false);
      if (!singlePeer ||
          targets.length != 1 ||
          targets.single.userId != peerOrder.single) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
    }
    for (final peerUserId in peerOrder) {
      final peerReconciled = await store.reconcileRemoteLiveDevices(
        remoteUserId: peerUserId,
        liveDeviceIds: peerDevices[peerUserId]!
            .map((device) => device.deviceId)
            .toSet(),
      );
      if (peerReconciled case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
    }
    final ownReconciled = await store.reconcileRemoteLiveDevices(
      remoteUserId: currentUserId,
      liveDeviceIds: ownDevices
          .where((device) => device.deviceId != currentDeviceId.toLowerCase())
          .map((device) => device.deviceId)
          .toSet(),
    );
    if (ownReconciled case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    final contexts = <String, PairwisePreparationContext>{};
    final claimsByUser = <String, List<String>>{};
    for (final target in targets) {
      final contextResult = await store.readPreparationContext(
        localDeviceId: currentDeviceId,
        remoteUserId: target.userId,
        remoteDeviceId: target.deviceId,
      );
      if (contextResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final context =
          (contextResult as Success<PairwisePreparationContext>).value;
      contexts[target.deviceId] = context;
      if (context.requiresClaim) {
        (claimsByUser[target.userId] ??= []).add(target.deviceId);
      }
    }
    final deviceStateVersions = contexts.values
        .map((context) => context.deviceState.stateVersion)
        .toSet();
    if (targets.isEmpty) {
      if (requirePeerDevices &&
          singlePeer &&
          peerOrder.single != currentUserId) {
        return const Result.failure(
          ValidationFailure(ValidationFailureKind.invalidInput),
        );
      }
      final allowed = await canCommit?.call();
      if (allowed case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      if (settleWithoutTargets) {
        final settled = await store.settleSendPreparation(operationId);
        if (settled case FailureResult(failure: final failure)) {
          return Result.failure(failure);
        }
      }
      return Result.success(
        DurablePairwiseOperation(
          operationId: operationId,
          eventId: eventId,
          currentDeviceId: currentDeviceId.toLowerCase(),
          openedLocalPayload: openedOpaquePayload,
          targets: const [],
        ),
      );
    }
    if (deviceStateVersions.length != 1) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.conflict),
      );
    }
    final migrationUnixDay =
        clock.now().toUtc().millisecondsSinceEpoch ~/
        Duration.millisecondsPerDay;

    final claimedTargets = <String, VerifiedPairwiseClaim>{};
    final expectedLiveByUser = <String, Set<String>>{
      for (final entry in peerDevices.entries)
        entry.key: entry.value.map((device) => device.deviceId).toSet(),
      currentUserId: ownDevices.map((device) => device.deviceId).toSet(),
    };
    for (final entry in claimsByUser.entries) {
      entry.value.sort(_compareUuidBytes);
      final claimedResult = await claims.claimVerifiedDevices(
        userId: entry.key,
        deviceIds: entry.value,
      );
      if (claimedResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final claimed = (claimedResult as Success<VerifiedPairwiseClaims>).value;
      final requested = entry.value.toSet();
      final returned = claimed.claims.keys.toSet();
      final live = claimed.liveDevices
          .where((device) => device.userId == entry.key)
          .map((device) => device.deviceId)
          .toSet();
      final expectedLive = expectedLiveByUser[entry.key]!;
      if (returned.length != requested.length ||
          !returned.containsAll(requested) ||
          !requested.containsAll(returned) ||
          !live.containsAll(requested) ||
          live.length != expectedLive.length ||
          !live.containsAll(expectedLive) ||
          !expectedLive.containsAll(live)) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
      claimedTargets.addAll(claimed.claims);
    }

    final preparedTargets = <PreparedPairwiseSendTarget>[];
    for (final target in targets) {
      final context = contexts[target.deviceId]!;
      final claim = context.requiresClaim
          ? claimedTargets[target.deviceId]
          : null;
      final recipient = claim?.device ?? target;
      final preparedResult = await crypto.prepareOutbound(
        currentDeviceId: currentDeviceId,
        recipient: recipient,
        openedOpaquePayload: openedOpaquePayload,
        migrationUnixDay: migrationUnixDay,
        context: context,
        claim: claim,
      );
      if (preparedResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final prepared =
          (preparedResult as Success<PairwisePreparedOutbound>).value;
      final previous = context.primary;
      preparedTargets.add(
        PreparedPairwiseSendTarget(
          recipientUserId: target.userId,
          recipientDeviceId: target.deviceId,
          exactCiphertext: prepared.exactCiphertext,
          sessionTransition: PairwiseSessionTransition(
            localDeviceId: currentDeviceId,
            remoteUserId: target.userId,
            remoteDeviceId: target.deviceId,
            sessionId: prepared.sessionId,
            nextOpaqueState: prepared.nextOpaqueSessionState,
            expectedStateVersion: previous?.stateVersion,
            nextStateVersion: (previous?.stateVersion ?? 0) + 1,
            nextSkippedKeyCount: prepared.nextSkippedKeyCount,
            disposition: prepared.disposition,
            repairState: prepared.repairState,
          ),
        ),
      );
    }

    final commit = await store.commitPreparedSend(
      PairwiseSendCommit(
        operationId: operationId,
        eventId: eventId,
        currentDeviceId: currentDeviceId,
        expectedDeviceStateVersion: deviceStateVersions.single,
        openedLocalPayload: openedOpaquePayload,
        targets: preparedTargets,
        canCommit: canCommit,
      ),
    );
    if (commit case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final durableResult = await store.readPreparedOperation(operationId);
    if (durableResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final durable = (durableResult as Success<DurablePairwiseOperation?>).value;
    return durable == null
        ? const Result.failure(
            SecurityFailure(SecurityFailureKind.integrityCheckFailed),
          )
        : Result.success(durable);
  }

  bool _matchesRequestedAudience(
    DurablePairwiseOperation operation, {
    required String currentUserId,
    required String peerUserId,
    required String? onlyRecipientDeviceId,
    bool includeOwnDevices = true,
    bool requirePeerTarget = true,
  }) {
    if (onlyRecipientDeviceId != null) {
      return operation.targets.length == 1 &&
          operation.targets.single.recipientUserId == peerUserId &&
          operation.targets.single.recipientDeviceId.toLowerCase() ==
              onlyRecipientDeviceId.toLowerCase();
    }
    var hasPeer = false;
    final deviceIds = <String>{};
    for (final target in operation.targets) {
      if (target.recipientUserId == peerUserId) {
        hasPeer = true;
      } else if (!includeOwnDevices ||
          target.recipientUserId != currentUserId) {
        return false;
      }
      if (!deviceIds.add(target.recipientDeviceId.toLowerCase())) {
        return false;
      }
    }
    if (!requirePeerTarget) {
      return true;
    }
    return hasPeer ||
        (operation.targets.isEmpty && peerUserId == currentUserId);
  }

  /// Every recipient device, once, in UUID byte order.
  ///
  /// A direct message to a peer with no live device is refused, because it
  /// would reach nobody it was written for. A member of a group with no live
  /// device is simply not a recipient of this copy: [requirePeerDevices] is
  /// only set for a single peer.
  Result<List<VerifiedPairwiseLiveDevice>> _canonicalTargets({
    required String currentUserId,
    required String currentDeviceId,
    required Map<String, List<VerifiedPairwiseLiveDevice>> peerDevices,
    required List<VerifiedPairwiseLiveDevice> ownDevices,
    required bool includeOwnDevices,
    required bool requirePeerDevices,
    int? maxPeerDevicesPerPeer,
    int? maxOwnOtherDevices,
  }) {
    if (!_isUuid(currentUserId) ||
        !_isUuid(currentDeviceId) ||
        peerDevices.isEmpty ||
        peerDevices.keys.any((userId) => !_isUuid(userId)) ||
        (requirePeerDevices &&
            peerDevices.values.any((list) => list.isEmpty))) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final byDevice = <String, VerifiedPairwiseLiveDevice>{};
    bool add(
      String userId,
      VerifiedPairwiseLiveDevice device, {
      required bool allowCurrent,
    }) {
      final deviceId = device.deviceId.toLowerCase();
      if (!_isUuid(deviceId)) {
        return false;
      }
      if (deviceId == currentDeviceId.toLowerCase()) {
        return allowCurrent;
      }
      final previous = byDevice[deviceId];
      if (previous != null && previous.userId != userId) {
        return false;
      }
      byDevice[deviceId] = device;
      return true;
    }

    for (final entry in peerDevices.entries) {
      for (final device in entry.value) {
        if (device.userId != entry.key || !_isUuid(device.deviceId)) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
      }
      final selected = maxPeerDevicesPerPeer == null
          ? entry.value
          : (List<VerifiedPairwiseLiveDevice>.of(entry.value)
                  ..sort((a, b) => _compareUuidBytes(a.deviceId, b.deviceId)))
                .take(maxPeerDevicesPerPeer);
      for (final device in selected) {
        if (!add(entry.key, device, allowCurrent: entry.key == currentUserId)) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
      }
    }
    var foundCurrentDevice = false;
    final otherOwn = <VerifiedPairwiseLiveDevice>[];
    for (final device in ownDevices) {
      final isCurrent =
          device.deviceId.toLowerCase() == currentDeviceId.toLowerCase();
      foundCurrentDevice |= isCurrent;
      if (device.userId != currentUserId || !_isUuid(device.deviceId)) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
      if (includeOwnDevices && !isCurrent) {
        otherOwn.add(device);
      }
    }
    if (!foundCurrentDevice) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    if (includeOwnDevices) {
      final selectedOwn = maxOwnOtherDevices == null
          ? otherOwn
          : (otherOwn
                  ..sort((a, b) => _compareUuidBytes(a.deviceId, b.deviceId)))
                .take(maxOwnOtherDevices);
      for (final device in selectedOwn) {
        if (!add(currentUserId, device, allowCurrent: true)) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
      }
    }
    final targets = byDevice.values.toList(growable: false)
      ..sort((left, right) => _compareUuidBytes(left.deviceId, right.deviceId));
    return Result.success(List.unmodifiable(targets));
  }
}

bool _bytesEqual(List<int> left, List<int> right) {
  if (left.length != right.length) {
    return false;
  }
  var difference = 0;
  for (var index = 0; index < left.length; index += 1) {
    difference |= left[index] ^ right[index];
  }
  return difference == 0;
}

bool _isUuid(String value) => _uuid.hasMatch(value);

int _compareUuidBytes(String left, String right) {
  final leftHex = left.replaceAll('-', '').toLowerCase();
  final rightHex = right.replaceAll('-', '').toLowerCase();
  for (var index = 0; index < 32; index += 2) {
    final leftByte = int.parse(leftHex.substring(index, index + 2), radix: 16);
    final rightByte = int.parse(
      rightHex.substring(index, index + 2),
      radix: 16,
    );
    final comparison = leftByte.compareTo(rightByte);
    if (comparison != 0) {
      return comparison;
    }
  }
  return 0;
}

final RegExp _uuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
