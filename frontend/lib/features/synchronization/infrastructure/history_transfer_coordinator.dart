import 'dart:convert';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/device_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/device_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/devices/application/ports/linked_device_ports.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide BlockedPeers, CarriedOverConfirmations, ContactEntries;
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/history_transfer_model.dart';
import 'package:drift/drift.dart';

/// Resumable history transfer over ordinary pairwise envelopes.
///
/// This coordinator deliberately has no vault/history REST dependency. The
/// source reads only its local canonical application-event table and the
/// receiver commits each bounded batch transactionally with a unique control
/// event and event-id deduplication.
final class HistoryTransferCoordinator {
  const HistoryTransferCoordinator({
    required this.database,
    required this.applicationProtocol,
    required this.controlCrypto,
    required this.contactCrypto,
    required this.fanout,
    required this.local,
    required this.currentUserId,
    required this.currentDeviceId,
    this.identityCrypto,
    this.profileCrypto,
    this.ownershipGuard,
  });

  final LocalDatabase database;
  final ApplicationProtocolPort applicationProtocol;
  final DeviceControlCryptoPort controlCrypto;
  final ContactControlCryptoPort contactCrypto;
  final IdentityCryptoPort? identityCrypto;
  final ProfileCryptoPort? profileCrypto;
  final PairwiseFanoutCoordinator fanout;
  final LinkedDeviceLocalPort local;
  final String currentUserId;
  final String currentDeviceId;
  final ContactStoreOwnershipGuard? ownershipGuard;

  Future<Result<String>> requestHistory({
    required String sourceDeviceId,
  }) async {
    if (!_uuid(sourceDeviceId) ||
        sourceDeviceId.toLowerCase() == currentDeviceId.toLowerCase()) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final posture = await local.readGlobalSecurityState();
    if (posture case Success(
      value: final state,
    ) when state != GlobalSecurityState.normal) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    final eventId = await applicationProtocol.generateEventId();
    if (eventId case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final transferBytes = (eventId as Success<Uint8List>).value;
    final generated = await applicationProtocol.generateEventId();
    if (generated case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final id = (generated as Success<Uint8List>).value;
    final request = HistoryTransferRequestEvent(
      eventId: transferBytes,
      senderUserId: protocolUuidBytes(currentUserId),
      senderDeviceId: protocolUuidBytes(currentDeviceId),
      targetDeviceId: protocolUuidBytes(sourceDeviceId),
      transferId: id,
      resumeAfterBatch: 0,
    );
    final encoded = await controlCrypto.encodeDeviceControl(request);
    if (encoded case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    await database
        .into(database.historyTransfers)
        .insertOnConflictUpdate(
          HistoryTransfersCompanion.insert(
            transferId: _hex(id),
            manifestCiphertext: Uint8List.fromList(
              utf8.encode('opaque-transfer-v1'),
            ),
            sourceDeviceId: Value(sourceDeviceId.toLowerCase()),
            targetDeviceId: Value(currentDeviceId.toLowerCase()),
            direction: const Value(0),
            state: Value(HistoryTransferState.waitingForSource.index),
            sourceCompleteness: 1,
          ),
        );
    final queued = await fanout.prepareAndQueue(
      operationId: 'history-request:${_hex(id)}',
      eventId: _hex(request.eventId),
      currentUserId: currentUserId,
      currentDeviceId: currentDeviceId,
      peerUserId: currentUserId,
      openedOpaquePayload: (encoded as Success<Uint8List>).value,
      onlyRecipientDeviceId: sourceDeviceId,
    );
    if (queued case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return Result.success(_hex(id));
  }

  Future<Result<bool>> sendNextBatch({
    required String transferId,
    required String targetDeviceId,
    required int batchIndex,
    HistorySourceCompleteness completeness = HistorySourceCompleteness.full,
  }) async {
    final posture = await local.readGlobalSecurityState();
    if (posture case Success(
      value: final state,
    ) when state != GlobalSecurityState.normal) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    final row = await (database.select(
      database.historyTransfers,
    )..where((t) => t.transferId.equals(transferId))).getSingleOrNull();
    if (row == null ||
        row.direction != 1 ||
        row.sourceDeviceId != currentDeviceId.toLowerCase() ||
        row.targetDeviceId != targetDeviceId.toLowerCase() ||
        row.nextBatchIndex != batchIndex) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final pending = await _pendingSourceControl(row.manifestCiphertext);
    if (pending != null) {
      return _queuePendingSourceControl(
        transferId: transferId,
        targetDeviceId: targetDeviceId,
        row: row,
        control: pending.$1,
        exactControl: pending.$2,
      );
    }
    final candidates =
        await (database.select(database.storedApplicationEvents)
              ..orderBy([
                (e) => OrderingTerm.asc(e.createdMs),
                (e) => OrderingTerm.asc(e.eventId),
              ])
              ..limit(
                DeviceControlProtocolV1.maximumHistoryEventsPerBatch + 1,
                offset: row.eventProgress,
              ))
            .get();
    if (candidates.isEmpty && row.eventProgress > 0) {
      final complete = HistoryTransferCompleteEvent(
        eventId: await _eventId(),
        senderUserId: protocolUuidBytes(currentUserId),
        senderDeviceId: protocolUuidBytes(currentDeviceId),
        targetDeviceId: protocolUuidBytes(targetDeviceId),
        transferId: protocolUuidBytesFromHex(transferId),
        confirmedBatches: row.nextBatchIndex,
      );
      return _stageAndQueueTerminal(row, complete);
    }
    if (candidates.isEmpty) {
      final unavailable = HistoryTransferUnavailableEvent(
        eventId: await _eventId(),
        senderUserId: protocolUuidBytes(currentUserId),
        senderDeviceId: protocolUuidBytes(currentDeviceId),
        targetDeviceId: protocolUuidBytes(targetDeviceId),
        transferId: protocolUuidBytesFromHex(transferId),
        reason: HistoryUnavailableReason.noLocalHistory,
      );
      return _stageAndQueueTerminal(row, unavailable);
    }
    final canonical = <Uint8List>[];
    var total = 0;
    for (final event in candidates.take(
      DeviceControlProtocolV1.maximumHistoryEventsPerBatch,
    )) {
      final bytes = Uint8List.fromList(event.canonicalEvent);
      if (total + bytes.length >
          DeviceControlProtocolV1.maximumHistoryBatchBytes) {
        break;
      }
      canonical.add(bytes);
      total += bytes.length;
    }
    if (canonical.isEmpty) {
      final unavailable = HistoryTransferUnavailableEvent(
        eventId: await _eventId(),
        senderUserId: protocolUuidBytes(currentUserId),
        senderDeviceId: protocolUuidBytes(currentDeviceId),
        targetDeviceId: protocolUuidBytes(targetDeviceId),
        transferId: protocolUuidBytesFromHex(transferId),
        reason: HistoryUnavailableReason.sourcePartial,
      );
      return _stageAndQueueTerminal(row, unavailable);
    }
    final batch = HistoryTransferBatchEvent(
      eventId: await _eventId(),
      senderUserId: protocolUuidBytes(currentUserId),
      senderDeviceId: protocolUuidBytes(currentDeviceId),
      targetDeviceId: protocolUuidBytes(targetDeviceId),
      transferId: protocolUuidBytesFromHex(transferId),
      batchIndex: batchIndex,
      // Completion follows the contact snapshot. Receivers of older transfers
      // still accept their final-batch completion marker.
      finalBatch: false,
      sourceCompleteness: completeness,
      canonicalEvents: canonical,
    );
    final encoded = await controlCrypto.encodeDeviceControl(batch);
    if (encoded case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final exact = (encoded as Success<Uint8List>).value;
    final saved = await _savePendingControl(row: row, exactControl: exact);
    if (saved case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final queued = await _queuePendingSourceControl(
      transferId: transferId,
      targetDeviceId: targetDeviceId,
      row: row,
      control: batch,
      exactControl: exact,
    );
    if (queued is FailureResult<bool> ||
        candidates.length != canonical.length) {
      return queued;
    }
    return sendNextBatch(
      transferId: transferId,
      targetDeviceId: targetDeviceId,
      batchIndex: batchIndex + 1,
      completeness: completeness,
    );
  }

  Future<Result<void>> markNoSource(String transferId) =>
      _updateState(transferId, HistoryTransferState.noSource);
  Future<Result<void>> markGroupReinviteRequired(String transferId) =>
      _updateState(transferId, HistoryTransferState.groupReinviteRequired);
  Future<Result<void>> markQueueGapRecovery(String transferId) =>
      _updateState(transferId, HistoryTransferState.queueGapRecovery);

  Future<Result<void>> _send(
    Uint8List encoded,
    String target,
    String op,
  ) async =>
      (await fanout.prepareAndQueue(
        operationId: op,
        eventId: op,
        currentUserId: currentUserId,
        currentDeviceId: currentDeviceId,
        peerUserId: currentUserId,
        openedOpaquePayload: encoded,
        onlyRecipientDeviceId: target,
      )).fold(
        onSuccess: (_) => const Result.success(null),
        onFailure: Result.failure,
      );

  Future<Result<void>> _updateState(
    String transferId,
    HistoryTransferState state,
  ) async {
    try {
      await (database.update(
        database.historyTransfers,
      )..where((t) => t.transferId.equals(transferId))).write(
        HistoryTransfersCompanion(
          state: Value(state.index),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<(DeviceControlEvent, Uint8List)?> _pendingSourceControl(
    Uint8List bytes,
  ) async {
    const magic = <int>[67, 80, 68, 67, 86, 48, 48, 49];
    if (bytes.length < magic.length ||
        !Iterable<int>.generate(
          magic.length,
        ).every((index) => bytes[index] == magic[index])) {
      return null;
    }
    final decoded = await controlCrypto.decodeDeviceControl(bytes);
    if (decoded case Success(value: final control)) {
      return (control, Uint8List.fromList(bytes));
    }
    throw const _CorruptTransfer();
  }

  Future<Result<void>> _savePendingControl({
    required HistoryTransfer row,
    required Uint8List exactControl,
  }) async {
    try {
      final changed =
          await (database.update(database.historyTransfers)..where(
                (transfer) =>
                    transfer.transferId.equals(row.transferId) &
                    transfer.nextBatchIndex.equals(row.nextBatchIndex) &
                    transfer.direction.equals(1) &
                    transfer.manifestCiphertext.equals(row.manifestCiphertext),
              ))
              .write(
                HistoryTransfersCompanion(
                  manifestCiphertext: Value(exactControl),
                  updatedAt: Value(DateTime.now().toUtc()),
                ),
              );
      return changed == 1
          ? const Result.success(null)
          : const Result.failure(
              ValidationFailure(ValidationFailureKind.conflict),
            );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  bool _sameBytes(Uint8List first, Uint8List second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }

  String _snapshotPrefix(String transferId) => 'history-snapshot:$transferId:';

  Future<Result<bool>> _stageAndQueueTerminal(
    HistoryTransfer row,
    DeviceControlEvent control,
  ) async {
    final encoded = await controlCrypto.encodeDeviceControl(control);
    if (encoded case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final exact = (encoded as Success<Uint8List>).value;
    final prefix = _snapshotPrefix(row.transferId);
    final staged = await database.writeTransaction(() async {
      final current = await (database.select(
        database.historyTransfers,
      )..where((t) => t.transferId.equals(row.transferId))).getSingle();
      if (current.nextBatchIndex != row.nextBatchIndex ||
          current.state != row.state ||
          !_sameBytes(current.manifestCiphertext, row.manifestCiphertext)) {
        return const Result<void>.failure(
          ValidationFailure(ValidationFailureKind.conflict),
        );
      }
      final contacts = DriftContactRepository(
        database,
        crypto: identityCrypto,
        ownershipGuard: ownershipGuard,
      );
      final payloads = <ContactControlPayload>[
        ...contactControlBatches(
          await contacts.readAllContactEntries(),
          ContactEntries.new,
        ),
        ...contactControlBatches(
          await contacts.readAllBlockedPeers(),
          BlockedPeers.new,
        ),
      ];
      final localIdentityResult = await contacts.readLocalIdentity();
      final verifier = identityCrypto;
      if ((ownershipGuard == null || ownershipGuard!.isActive()) &&
          verifier != null &&
          localIdentityResult is Success<LocalAccountIdentity>) {
        final value = localIdentityResult.value;
        final ownUserIdLower = value.userId.toLowerCase();
        if (_uuid(ownUserIdLower) &&
            ownUserIdLower == currentUserId.toLowerCase() &&
            protocolUuidBytesToString(value.identityPackage.userId) ==
                ownUserIdLower) {
          final ownUuid = protocolUuidBytes(ownUserIdLower);
          final ownMasterPublic = value.identityPackage.masterPub;
          final ownUserSigningPublic = value.identityPackage.userSigningPub;
          final blockedIds = {
            for (final block in await contacts.readAllBlockedPeers())
              if (block.blocked) protocolUuidBytesToString(block.targetUserId),
          };
          final verifiedByPeer = <String, ContactTrustRecord>{};
          final trusts = await contacts.readAllTrustRecords();
          for (final trust in trusts) {
            final peerId = trust.userId.toLowerCase();
            if (trust.state != ContactTrustState.verified ||
                peerId == ownUserIdLower ||
                blockedIds.contains(peerId) ||
                !_uuid(peerId)) {
              continue;
            }
            final identity = trust.identity;
            final confirmedMaster = trust.confirmedMasterPublic;
            final attestation = trust.attestation;
            if (identity == null ||
                confirmedMaster == null ||
                attestation == null ||
                !_sameBytes(identity.masterPublic, confirmedMaster)) {
              continue;
            }
            final peerUuid = protocolUuidBytes(peerId);
            final ownAtt = await verifier.verifyUserAttestation(
              signerUserId: ownUuid,
              signerUserSigningPublic: ownUserSigningPublic,
              peerUserId: peerUuid,
              peerMasterPublic: confirmedMaster,
              attestation: attestation,
            );
            if (ownAtt case FailureResult()) {
              continue;
            }
            verifiedByPeer[peerId] = trust;
            payloads.add(
              MasterVerificationNoticeRecord(
                signerUserId: ownUuid,
                subjectUserId: peerUuid,
                subjectMasterPublic: confirmedMaster,
                signature: attestation.signature,
                replyRequested: false,
              ),
            );
          }

          for (final claim in await contacts.readAllVerificationClaims()) {
            final peerId = claim.peerUserId.toLowerCase();
            final trust = verifiedByPeer[peerId];
            if (trust == null ||
                claim.subjectUserId.toLowerCase() != ownUserIdLower ||
                claim.signerUserId.toLowerCase() != peerId ||
                !_sameBytes(claim.subjectMasterPublic, ownMasterPublic) ||
                !isValidPeerVerificationClaimEvidence(claim) ||
                !_uuid(peerId)) {
              continue;
            }
            final peerUuid = protocolUuidBytes(peerId);
            final idVerified = await verifier.verifyIdentity(
              userId: peerUuid,
              identity: trust.identity!,
            );
            if (idVerified case FailureResult()) {
              continue;
            }
            final claimVerified = await verifier.verifyUserAttestation(
              signerUserId: peerUuid,
              signerUserSigningPublic: trust.identity!.userSigningPublic,
              peerUserId: ownUuid,
              peerMasterPublic: claim.subjectMasterPublic,
              attestation: UserSigningAttestation(claim.signature),
            );
            if (claimVerified case FailureResult()) {
              continue;
            }
            payloads.add(
              MasterVerificationNoticeRecord(
                signerUserId: peerUuid,
                subjectUserId: ownUuid,
                subjectMasterPublic: claim.subjectMasterPublic,
                signature: claim.signature,
                replyRequested: claim.replyRequested,
              ),
            );
          }

          final validCarried = <CarriedOverConfirmationRecord>[];
          for (final carried
              in await contacts.readAllCarriedOverConfirmations()) {
            final peerId = carried.peerUserId.toLowerCase();
            final trust = verifiedByPeer[peerId];
            if (trust == null ||
                !_uuid(peerId) ||
                !_sameBytes(
                  carried.peerMasterPublic,
                  trust.confirmedMasterPublic!,
                ) ||
                !_sameBytes(carried.ownMasterPublic, ownMasterPublic)) {
              continue;
            }
            validCarried.add(
              CarriedOverConfirmationRecord(
                peerUserId: protocolUuidBytes(peerId),
                peerMasterPublic: carried.peerMasterPublic,
                ownMasterPublic: carried.ownMasterPublic,
              ),
            );
          }
          payloads.addAll(
            contactControlBatches(validCarried, CarriedOverConfirmations.new),
          );
        }
      }
      final batches = <Uint8List>[];
      for (final payload in payloads) {
        final result = await contactCrypto.encodeContactControl(payload);
        if (result case FailureResult(:final failure)) {
          return Result<void>.failure(failure);
        }
        batches.add((result as Success<Uint8List>).value);
      }

      final keyRows = await (database.select(
        database.profileKeys,
      )..orderBy([(row) => OrderingTerm.asc(row.ownerUserId)])).get();
      if (keyRows.isNotEmpty) {
        final profileCodec = profileCrypto;
        if (profileCodec == null) {
          return const Result<void>.failure(
            UnsupportedProtocolFailure(
              UnsupportedProtocolFailureKind.capability,
            ),
          );
        }
        final ownUserIdLower =
            localIdentityResult is Success<LocalAccountIdentity> &&
                _uuid(localIdentityResult.value.userId.toLowerCase())
            ? localIdentityResult.value.userId.toLowerCase()
            : currentUserId.toLowerCase();
        var ownRecord = <ProfileKeyRecord>[];
        final peerRecords = <ProfileKeyRecord>[];
        for (final keyRow in keyRows) {
          final owner = keyRow.ownerUserId.toLowerCase();
          if (!_uuid(owner)) {
            continue;
          }
          if (owner == ownUserIdLower) {
            final routesResult = await DriftPairwiseTransportStore(
              database,
              identityCrypto: identityCrypto,
            ).computeEligibleAudience(ownUserIdLower, contacts: contacts);
            if (routesResult case FailureResult(:final failure)) {
              return Result<void>.failure(failure);
            }
            final routes =
                (routesResult as Success<Map<String, String?>>).value;
            ownRecord = [
              ProfileKeyRecord(
                ownerId: protocolUuidBytes(owner),
                version: keyRow.profileVersion,
                key: keyRow.keyBytes,
                scope: ProfileKeyScope.own,
                audience: routes.keys.map(protocolUuidBytes).toList(),
              ),
            ];
          } else {
            peerRecords.add(
              ProfileKeyRecord(
                ownerId: protocolUuidBytes(owner),
                version: keyRow.profileVersion,
                key: keyRow.keyBytes,
                scope: ProfileKeyScope.own,
                audience: const [],
              ),
            );
          }
        }
        final profileRecords = [...ownRecord, ...peerRecords];
        for (
          var start = 0;
          start < profileRecords.length;
          start += ProfileProtocolV1.maxRecords
        ) {
          final end = (start + ProfileProtocolV1.maxRecords).clamp(
            0,
            profileRecords.length,
          );
          final encodedKeys = await profileCodec.encodeProfileKeyBatch(
            profileRecords.sublist(start, end),
          );
          if (encodedKeys case FailureResult(:final failure)) {
            return Result<void>.failure(failure);
          }
          batches.add((encodedKeys as Success<Uint8List>).value);
        }
      }
      final saved = await _savePendingControl(row: row, exactControl: exact);
      if (saved case FailureResult<void>()) return saved;
      for (final (index, bytes) in batches.indexed) {
        await database
            .into(database.localPreferences)
            .insert(
              LocalPreferencesCompanion.insert(
                preferenceKey: '$prefix${index.toString().padLeft(10, '0')}',
                valueCiphertext: bytes,
                valueVersion: 1,
              ),
            );
      }
      return const Result<void>.success(null);
    });
    if (staged case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    return _queuePendingSourceControl(
      transferId: row.transferId,
      targetDeviceId: row.targetDeviceId,
      row: row,
      control: control,
      exactControl: exact,
    );
  }

  Future<Result<bool>> _queuePendingSourceControl({
    required String transferId,
    required String targetDeviceId,
    required HistoryTransfer row,
    required DeviceControlEvent control,
    required Uint8List exactControl,
  }) async {
    if (control.transferId == null ||
        _hex(control.transferId!) != transferId ||
        control.targetDeviceId == null ||
        _hex(control.targetDeviceId!) !=
            targetDeviceId.replaceAll('-', '').toLowerCase()) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
    final op = switch (control) {
      HistoryTransferBatchEvent(:final batchIndex) =>
        'history-batch:$transferId:$batchIndex',
      HistoryTransferCompleteEvent() => 'history-transfer-complete:$transferId',
      HistoryTransferUnavailableEvent() => 'history-unavailable:$transferId',
      _ => '',
    };
    if (op.isEmpty) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
    final terminal =
        control is HistoryTransferCompleteEvent ||
        control is HistoryTransferUnavailableEvent;
    final snapshotQuery = database.select(database.localPreferences)
      ..where(
        (row) => row.preferenceKey.like('${_snapshotPrefix(transferId)}%'),
      )
      ..orderBy([(row) => OrderingTerm.asc(row.preferenceKey)]);
    if (terminal) {
      for (final batch in await snapshotQuery.get()) {
        final queued = await _send(
          batch.valueCiphertext,
          targetDeviceId,
          batch.preferenceKey,
        );
        if (queued case FailureResult(:final failure)) {
          return Result.failure(failure);
        }
      }
    }
    final queued = await _send(exactControl, targetDeviceId, op);
    if (queued case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    try {
      final (nextBatch, nextProgress, nextState, isFinal) = switch (control) {
        HistoryTransferBatchEvent(
          :final batchIndex,
          :final canonicalEvents,
          :final sourceCompleteness,
        ) =>
          (
            batchIndex + 1,
            row.eventProgress + canonicalEvents.length,
            sourceCompleteness == HistorySourceCompleteness.partial
                ? HistoryTransferState.partialTransfer
                : HistoryTransferState.transferring,
            false,
          ),
        HistoryTransferCompleteEvent() => (
          row.nextBatchIndex,
          row.eventProgress,
          HistoryTransferState.done,
          true,
        ),
        HistoryTransferUnavailableEvent(:final reason) => (
          row.nextBatchIndex,
          row.eventProgress,
          reason == HistoryUnavailableReason.sourcePartial
              ? HistoryTransferState.done
              : HistoryTransferState.noSource,
          true,
        ),
        _ => throw const _CorruptTransfer(),
      };
      await database.writeTransaction(() async {
        await (database.update(database.historyTransfers)..where(
              (transfer) =>
                  transfer.transferId.equals(transferId) &
                  transfer.nextBatchIndex.equals(row.nextBatchIndex),
            ))
            .write(
              HistoryTransfersCompanion(
                manifestCiphertext: Value(
                  Uint8List.fromList(utf8.encode('opaque-transfer-v1')),
                ),
                nextBatchIndex: Value(nextBatch),
                eventProgress: Value(nextProgress),
                state: Value(nextState.index),
                updatedAt: Value(DateTime.now().toUtc()),
              ),
            );
        if (terminal) {
          await (database.delete(database.localPreferences)..where(
                (item) =>
                    item.preferenceKey.like('${_snapshotPrefix(transferId)}%'),
              ))
              .go();
        }
      });
      return Result.success(isFinal);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<Uint8List> _eventId() async {
    final result = await applicationProtocol.generateEventId();
    if (result case Success(value: final value)) return value;
    throw const _CorruptTransfer();
  }

  String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  bool _uuid(String value) => RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  ).hasMatch(value);
  Uint8List protocolUuidBytes(String value) => Uint8List.fromList([
    for (var i = 0; i < 32; i += 2)
      int.parse(value.replaceAll('-', '').substring(i, i + 2), radix: 16),
  ]);
  Uint8List protocolUuidBytesFromHex(String value) => Uint8List.fromList([
    for (var i = 0; i < 32; i += 2)
      int.parse(value.substring(i, i + 2), radix: 16),
  ]);
  String protocolUuidBytesToString(List<int> bytes) {
    final hex = _hex(bytes);
    return '${hex.substring(0, 8)}-'
        '${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }
}

final class _CorruptTransfer implements Exception {
  const _CorruptTransfer();
}

/// Bounded post-inbox sender. A newly authenticated request is persisted by the
/// ordinary pairwise receive transaction before this work is allowed to run.
final class HistoryTransferPostInboxWork implements PostInboxCommitWorkPort {
  const HistoryTransferPostInboxWork(
    this.coordinator, {
    this.maximumBatchesPerRun = 4,
  });

  final HistoryTransferCoordinator coordinator;
  final int maximumBatchesPerRun;

  @override
  Future<void> run() async {
    final rows =
        await (coordinator.database.select(
                coordinator.database.historyTransfers,
              )
              ..where(
                (row) =>
                    row.direction.equals(1) &
                    row.state.isIn([
                      HistoryTransferState.waitingForSource.index,
                      HistoryTransferState.transferring.index,
                      HistoryTransferState.partialTransfer.index,
                    ]),
              )
              ..orderBy([(row) => OrderingTerm.asc(row.updatedAt)])
              ..limit(maximumBatchesPerRun))
            .get();
    for (final row in rows) {
      final checkpoint = await coordinator.database
          .select(coordinator.database.syncCheckpoints)
          .getSingleOrNull();
      final completeness =
          row.sourceCompleteness == 1 || (checkpoint?.queueGapState ?? 0) != 0
          ? HistorySourceCompleteness.partial
          : HistorySourceCompleteness.full;
      await coordinator.sendNextBatch(
        transferId: row.transferId,
        targetDeviceId: row.targetDeviceId,
        batchIndex: row.nextBatchIndex,
        completeness: completeness,
      );
    }
  }
}
