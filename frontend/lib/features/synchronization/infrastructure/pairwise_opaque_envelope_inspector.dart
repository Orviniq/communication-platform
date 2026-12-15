import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/device_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/application/ports/pairwise_session_crypto_port.dart';
import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/application/signal_router.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/device_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/pairwise_crypto_model.dart'
    as native;
import 'package:communication_platform/core/protocol/pairwise_sync_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_evidence.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/groups/application/group_inbound_coordinator.dart';
import 'package:communication_platform/features/groups/domain/group_model.dart';
import 'package:communication_platform/features/groups/domain/group_sync_payload.dart';
import 'package:communication_platform/features/messaging/application/ports/conversation_ports.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_conversation_resolver.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_orchestration_ports.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_transport_store.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/voice/application/room_inbound_coordinator.dart';
import 'package:communication_platform/features/voice/domain/room_model.dart';
import 'package:communication_platform/features/voice/domain/room_sync_payload.dart';

/// Piece-13 bridge from opaque sync bytes to side-effect-free native pairwise
/// preparation. Application-event semantics deliberately remain opaque.
final class PairwiseOpaqueEnvelopeInspector implements OpaqueEnvelopeInspector {
  const PairwiseOpaqueEnvelopeInspector({
    required this.localDeviceId,
    required this.store,
    required this.liveDevices,
    required this.crypto,
    required this.applicationProtocol,
    required this.deviceControlCrypto,
    required this.conversationResolver,
    required this.currentUserId,
    required this.clock,
    required this.groupInbound,
    required this.roomInbound,
    required this.heldSessions,
    this.contactControlCrypto,
    this.profileCrypto,
    this.isBlocked,
    this.contacts,
    this.identityCrypto,
    this.peerIdentityRemote,
    this.ownDeviceVerification,
    this.isAuthorizedGroupContext,
    this.isActiveGroupOrRoomCoMember,
    this.isSnapshotSourceDevice,
    this.readStoredProfileKey,
  });

  final String localDeviceId;
  final PairwiseTransportStore store;
  final PairwiseLiveDeviceResolverPort liveDevices;
  final PairwiseSessionCryptoPort crypto;
  final ApplicationProtocolPort applicationProtocol;
  final DeviceControlCryptoPort deviceControlCrypto;
  final ContactControlCryptoPort? contactControlCrypto;
  final ProfileCryptoPort? profileCrypto;
  final Future<bool> Function(String userId)? isBlocked;
  final ContactLocalPort? contacts;
  final IdentityCryptoPort? identityCrypto;
  final PeerIdentityRemotePort? peerIdentityRemote;
  final OwnDeviceVerificationPort? ownDeviceVerification;
  final Future<bool> Function({
    required String conversationId,
    required String senderUserId,
  })?
  isAuthorizedGroupContext;
  final Future<bool> Function({
    required String groupOrRoomId,
    required String senderUserId,
  })?
  isActiveGroupOrRoomCoMember;
  final Future<bool> Function(String senderDeviceId)? isSnapshotSourceDevice;
  final Future<({int profileVersion, Uint8List keyBytes})?> Function(
    String ownerUserId,
  )?
  readStoredProfileKey;
  final ApplicationConversationResolverPort conversationResolver;
  final String currentUserId;
  final TimeSource clock;
  final GroupInboundCoordinator groupInbound;
  final RoomInboundCoordinator roomInbound;

  /// Which held initial a regular envelope with no session belongs to
  /// (ADR-093 D13).
  final HeldSessionLookupPort heldSessions;

  @override
  Future<Result<OpaqueEnvelopeOutcome>> inspect({
    required String envelopeId,
    required Uint8List exactCiphertext,
  }) async {
    if (!_isUuid(envelopeId) || !_isUuid(localDeviceId)) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final headerResult = await crypto.inspectPublicHeader(
      envelope: exactCiphertext,
    );
    if (headerResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final header =
        (headerResult as Success<native.PairwisePublicHeaderInspection>).value;
    try {
      return await switch (header.kind) {
        native.PairwisePublicEnvelopeKind.regular => _inspectRegular(
          envelopeId: envelopeId,
          envelope: exactCiphertext,
          sessionId: header.sessionId,
        ),
        native.PairwisePublicEnvelopeKind.initial => _inspectInitial(
          envelopeId: envelopeId,
          envelope: exactCiphertext,
          sessionId: header.sessionId,
        ),
      };
    } on ContactEvidenceUnavailable {
      return const Result.failure(ContactEvidenceUnavailable.failure);
    }
  }

  Future<Result<OpaqueEnvelopeOutcome>> _inspectRegular({
    required String envelopeId,
    required Uint8List envelope,
    required Uint8List sessionId,
  }) async {
    final contextResult = await store.readInboundContext(
      localDeviceId: localDeviceId,
      sessionId: sessionId,
    );
    if (contextResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final context =
        (contextResult as Success<PairwiseInboundPreparationContext>).value;
    final session = context.session;
    if (session == null) {
      return _holdFollowUp(sessionId);
    }
    if (session.disposition !=
        PairwiseSessionDisposition.primaryBidirectional) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final decryptedResult = await crypto.decrypt(
      deviceState: context.deviceState.opaqueState,
      unixDay: _unixDay(),
      recipientDeviceId: _uuidBytes(localDeviceId),
      session: _nativeSession(session),
      envelope: envelope,
      otherSessionsSkippedKeys: context.otherSessionsSkippedKeyCount,
    );
    if (decryptedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final decrypted =
        (decryptedResult as Success<native.PairwiseRatchetDecryptResult>).value;
    if (decrypted is native.PairwiseRatchetRepairRequired) {
      final queued = await _queueRepair(
        envelopeId: envelopeId,
        context: context,
        session: session,
      );
      if (queued case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      return Result.success(
        OpaqueEnvelopeInspection(
          opaqueEventId: 'pairwise-repair-trigger:$envelopeId',
          dependency: EnvelopeDependency.directOrLocal,
        ),
      );
    }
    final opened = decrypted as native.PairwiseRatchetDecryption;
    if (opened.openedPayload.isEmpty) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.malformedServerResponse),
      );
    }

    var next = opened.nextSession;
    var repairState = session.repairState;
    Uint8List? repairAuthorization = session.repairAuthorization;
    if (opened.payloadKind ==
        native.PairwiseOpenedPayloadKind.authenticatedRepairControl) {
      final authorizationResult = await crypto
          .consumeAuthenticatedRepairRequest(
            deviceState: context.deviceState.opaqueState,
            unixDay: _unixDay(),
            session: next,
          );
      if (authorizationResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final authorization =
          (authorizationResult
                  as Success<native.AuthenticatedRepairAuthorization>)
              .value;
      next = authorization.nextSession;
      repairState = PairwiseRepairState.replacementPending;
      repairAuthorization = authorization.authorization;
    }

    final preparedResult =
        opened.payloadKind ==
            native.PairwiseOpenedPayloadKind.authenticatedRepairControl
        ? Result<_PreparedApplication>.success(
            _PreparedApplication(
              opaqueEventId: 'pairwise-repair-control:$envelopeId',
            ),
          )
        : await _prepareOpenedPayload(
            envelopeId: envelopeId,
            senderUserId: session.remoteUserId,
            senderDeviceId: session.remoteDeviceId,
            openedPayload: opened.openedPayload,
          );
    if (preparedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final prepared = (preparedResult as Success<_PreparedApplication>).value;
    final pairwiseCommit = PairwiseSyncReceiveCommit(
      envelopeId: envelopeId,
      opaqueEventId: prepared.opaqueEventId,
      senderUserId: session.remoteUserId,
      senderDeviceId: session.remoteDeviceId,
      replayMarker: opened.replayMarker,
      openedOpaquePayload: opened.openedPayload,
      sessionTransition: _syncTransition(
        session: session,
        next: next,
        disposition: session.disposition,
        repairState: repairState,
        repairAuthorization: repairAuthorization,
      ),
      applicationEvent: prepared.applicationEvent,
      unsupportedApplicationEvent: prepared.unsupportedApplicationEvent,
      deviceControlEvent: prepared.deviceControlEvent,
      contactControl: prepared.contactControl,
      contactControlPlan: prepared.contactControlPlan,
      profilePublishPlan: prepared.profilePublishPlan,
      discardOpenedPayload: prepared.discardOpenedPayload,
      deferredApplicationProjection: prepared.deferredApplicationProjection,
      historyApplicationEvents: prepared.historyApplicationEvents,
      deferredHistoryApplicationEvents:
          prepared.deferredHistoryApplicationEvents,
    );
    if (prepared.droppedByAdmissionPolicy) {
      return Result.success(
        DroppedEnvelopeOutcome(
          opaqueEventId: prepared.opaqueEventId,
          pairwiseCommit: pairwiseCommit,
        ),
      );
    }
    return Result.success(
      OpaqueEnvelopeInspection(
        opaqueEventId: prepared.opaqueEventId,
        dependency: prepared.dependency,
        groupCommit: prepared.groupCommit,
        roomCommit: prepared.roomCommit,
        pairwiseCommit: pairwiseCommit,
      ),
    );
  }

  /// A regular envelope with no session here is a follow-up of a held first
  /// message when exactly one held initial carries its session id, and is
  /// held with it (ADR-093 D13). Otherwise it is what it always was: bytes
  /// this device cannot open, quarantined at once.
  Future<Result<OpaqueEnvelopeOutcome>> _holdFollowUp(
    Uint8List sessionId,
  ) async {
    final senderResult = await heldSessions.heldInitialSender(sessionId);
    if (senderResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final sender = (senderResult as Success<String?>).value;
    if (sender == null) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    return Result.success(
      HeldEnvelopeInspection(
        claimedSenderUserId: sender,
        sessionId: sessionId,
        initial: false,
      ),
    );
  }

  Future<Result<OpaqueEnvelopeOutcome>> _inspectInitial({
    required String envelopeId,
    required Uint8List envelope,
    required Uint8List sessionId,
  }) async {
    var inboundResult = await store.readInboundContext(
      localDeviceId: localDeviceId,
    );
    if (inboundResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    var inbound =
        (inboundResult as Success<PairwiseInboundPreparationContext>).value;
    final probeResult = await crypto.probeInitial(
      deviceState: inbound.deviceState.opaqueState,
      unixDay: _unixDay(),
      recipientDeviceId: _uuidBytes(localDeviceId),
      envelope: envelope,
    );
    if (probeResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final probe =
        (probeResult as Success<native.PairwiseInitialSenderProjection>).value;
    final senderUserId = _uuidString(probe.senderUserId);
    final senderDeviceId = _uuidString(probe.senderDeviceId);

    // A repair replacement needs a session this account accepted, so it is
    // never a first message: an unverified sender's stays refused. Any other
    // initial from an unverified sender is held (ADR-093 D12).
    final List<VerifiedPairwiseLiveDevice> liveDevicesOfSender;
    if (probe.isRepairReplacement) {
      final liveResult = await liveDevices.resolveVerifiedLiveDevices(
        senderUserId,
      );
      if (liveResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      liveDevicesOfSender =
          (liveResult as Success<List<VerifiedPairwiseLiveDevice>>).value;
    } else {
      final resolutionResult = await liveDevices.resolveInboundSender(
        senderUserId,
      );
      if (resolutionResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      switch ((resolutionResult as Success<InboundSenderResolution>).value) {
        case VerifiedInboundSender(:final devices):
          liveDevicesOfSender = devices;
        case UnverifiedInboundSender(
          :final userId,
          :final devices,
          :final userSigningPublic,
        ):
          // The checks the accepting path runs, against the server's own
          // records: not authentication, which only a verification and
          // `acceptVerifiedInitial` give, but enough to keep out of the held
          // set an envelope that could never open after a verification
          // either. Nothing past the probe runs, nothing is consumed and
          // nothing is written — except the §5.3 non-committing probe when a
          // valid unauthenticated kind-3 notice is present.
          final matches = devices
              .where((device) => device.deviceId == senderDeviceId)
              .toList(growable: false);
          if (matches.length != 1 ||
              userId != senderUserId ||
              !_probeMatches(probe, matches.single)) {
            return const Result.failure(
              SecurityFailure(SecurityFailureKind.unauthenticatedInput),
            );
          }
          final unverifiedClaim = await _probeUnverifiedInitialNotice(
            envelope: envelope,
            inbound: inbound,
            probe: probe,
            senderDevice: matches.single,
            senderUserId: senderUserId,
            userSigningPublic: userSigningPublic,
          );
          return Result.success(
            HeldEnvelopeInspection(
              claimedSenderUserId: senderUserId,
              sessionId: sessionId,
              initial: true,
              unverifiedNoticeClaim: unverifiedClaim,
            ),
          );
      }
    }
    final matches = liveDevicesOfSender
        .where((device) => device.deviceId == senderDeviceId)
        .toList(growable: false);
    if (matches.length != 1) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final sender = matches.single;
    if (sender.userId != senderUserId || !_probeMatches(probe, sender.device)) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }

    final preparationResult = await store.readPreparationContext(
      localDeviceId: localDeviceId,
      remoteUserId: senderUserId,
      remoteDeviceId: senderDeviceId,
    );
    if (preparationResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final preparation =
        (preparationResult as Success<PairwisePreparationContext>).value;
    PairwiseSessionSnapshot? replaced;
    if (probe.replacedSessionId != null) {
      inboundResult = await store.readInboundContext(
        localDeviceId: localDeviceId,
        sessionId: probe.replacedSessionId,
      );
      if (inboundResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      inbound =
          (inboundResult as Success<PairwiseInboundPreparationContext>).value;
      replaced = inbound.session;
      if (replaced == null ||
          replaced.disposition !=
              PairwiseSessionDisposition.primaryBidirectional ||
          replaced.repairState !=
              PairwiseRepairState.authenticatedRequestPending ||
          replaced.remoteUserId != senderUserId ||
          replaced.remoteDeviceId != senderDeviceId) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
    }

    final acceptedResult = await crypto.acceptVerifiedInitial(
      deviceState: preparation.deviceState.opaqueState,
      unixDay: _unixDay(),
      recipientDeviceId: _uuidBytes(localDeviceId),
      envelope: envelope,
      probe: probe,
      authenticatedSenderDevice: sender.device,
      otherSessionsSkippedKeys: probe.isRepairReplacement
          ? inbound.otherSessionsSkippedKeyCount
          : preparation.otherSessionsSkippedKeyCount,
      existingPrimarySession: probe.isRepairReplacement
          ? null
          : _nativeSessionOrNull(preparation.primary),
      replacedSession: _nativeSessionOrNull(replaced),
    );
    if (acceptedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final accepted =
        (acceptedResult as Success<native.AcceptedPairwiseInitial>).value;
    if (accepted.openedPayload.isEmpty ||
        !_same(accepted.senderUserId, probe.senderUserId) ||
        !_same(accepted.senderDeviceId, probe.senderDeviceId)) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
    final disposition = switch (accepted.disposition) {
      native.PairwiseSessionDisposition.primary =>
        PairwiseSessionDisposition.primaryBidirectional,
      native.PairwiseSessionDisposition.receiveOnlyAlternate =>
        PairwiseSessionDisposition.alternateReceiveOnly,
    };
    PairwiseSyncSessionTransition? demoted;
    final updatedExisting = accepted.updatedExistingSession;
    if (updatedExisting != null) {
      final existing = preparation.primary;
      if (existing == null ||
          !_same(existing.sessionId, updatedExisting.sessionId)) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
      }
      demoted = _syncTransition(
        session: existing,
        next: updatedExisting,
        disposition: PairwiseSessionDisposition.alternateReceiveOnly,
        repairState: existing.repairState,
        repairAuthorization: existing.repairAuthorization,
      );
    }

    final consumed = <PairwiseSyncConsumedPrekey>[
      if (accepted.consumedOneTimePrekeyId case final id?)
        PairwiseSyncConsumedPrekey(algorithm: 0, keyId: id),
      if (accepted.consumedPqOneTimePrekeyId case final id?)
        PairwiseSyncConsumedPrekey(algorithm: 1, keyId: id),
    ];
    final preparedResult = probe.isRepairReplacement
        ? Result<_PreparedApplication>.success(
            _PreparedApplication(
              opaqueEventId: 'pairwise-repair-replacement:$envelopeId',
            ),
          )
        : await _prepareOpenedPayload(
            envelopeId: envelopeId,
            senderUserId: senderUserId,
            senderDeviceId: senderDeviceId,
            openedPayload: accepted.openedPayload,
          );
    if (preparedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final prepared = (preparedResult as Success<_PreparedApplication>).value;
    final pairwiseCommit = PairwiseSyncReceiveCommit(
      envelopeId: envelopeId,
      opaqueEventId: prepared.opaqueEventId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      replayMarker: accepted.replayMarker,
      openedOpaquePayload: accepted.openedPayload,
      signedPrekeyId: accepted.referencedSignedPrekeyId,
      pqSignedPrekeyId: accepted.referencedPqSignedPrekeyId,
      replacedSessionId: accepted.replacedSessionId,
      sessionTransition: PairwiseSyncSessionTransition(
        localDeviceId: localDeviceId,
        remoteUserId: senderUserId,
        remoteDeviceId: senderDeviceId,
        sessionId: accepted.nextSession.sessionId,
        nextOpaqueState: accepted.nextSession.opaqueState,
        expectedStateVersion: null,
        nextStateVersion: 1,
        nextSkippedKeyCount: accepted.nextSession.skippedKeyCount,
        disposition: disposition.index,
        repairState: PairwiseRepairState.ready.index,
      ),
      demotedExistingSessionTransition: demoted,
      deviceStateTransition: PairwiseSyncDeviceStateTransition(
        nextOpaqueState: accepted.nextDeviceState,
        expectedStateVersion: preparation.deviceState.stateVersion,
        nextStateVersion: preparation.deviceState.stateVersion + 1,
      ),
      consumedOneTimePrekeys: consumed,
      applicationEvent: prepared.applicationEvent,
      unsupportedApplicationEvent: prepared.unsupportedApplicationEvent,
      deviceControlEvent: prepared.deviceControlEvent,
      contactControl: prepared.contactControl,
      contactControlPlan: prepared.contactControlPlan,
      profilePublishPlan: prepared.profilePublishPlan,
      discardOpenedPayload: prepared.discardOpenedPayload,
      deferredApplicationProjection: prepared.deferredApplicationProjection,
      historyApplicationEvents: prepared.historyApplicationEvents,
      deferredHistoryApplicationEvents:
          prepared.deferredHistoryApplicationEvents,
    );
    if (prepared.droppedByAdmissionPolicy) {
      return Result.success(
        DroppedEnvelopeOutcome(
          opaqueEventId: prepared.opaqueEventId,
          pairwiseCommit: pairwiseCommit,
        ),
      );
    }
    return Result.success(
      OpaqueEnvelopeInspection(
        opaqueEventId: prepared.opaqueEventId,
        dependency: prepared.dependency,
        groupCommit: prepared.groupCommit,
        roomCommit: prepared.roomCommit,
        pairwiseCommit: pairwiseCommit,
      ),
    );
  }

  Future<Result<_PreparedApplication>> _prepareOpenedPayload({
    required String envelopeId,
    required String senderUserId,
    required String senderDeviceId,
    required Uint8List openedPayload,
  }) async {
    if (ProfileProtocolV1.matches(openedPayload)) {
      return _prepareProfilePublish(
        envelopeId: envelopeId,
        senderUserId: senderUserId,
        senderDeviceId: senderDeviceId,
        bytes: openedPayload,
      );
    }
    if (ContactControlProtocolV1.matches(openedPayload)) {
      return _prepareContactControl(envelopeId, senderUserId, openedPayload);
    }
    final blocked =
        senderUserId.toLowerCase() != currentUserId.toLowerCase() &&
        (await isBlocked?.call(senderUserId) ?? false);
    // A volatile channel's payload is accepted only from the channel it
    // belongs to, a `signal` frame, and never applied from the queue
    // (ADR-098 D1), as the typing event is not.
    if (SignalChannel.of(openedPayload) != null) {
      if (blocked) return _discardBlocked(envelopeId);
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    if (RoomSyncPayloadCodec.matches(openedPayload)) {
      return _prepareRoomPayload(
        envelopeId: envelopeId,
        senderUserId: senderUserId,
        senderDeviceId: senderDeviceId,
        openedPayload: openedPayload,
      );
    }
    if (!GroupSyncPayloadCodec.matches(openedPayload)) {
      return _prepareApplication(
        envelopeId: envelopeId,
        senderUserId: senderUserId,
        senderDeviceId: senderDeviceId,
        openedPayload: openedPayload,
        blocked: blocked,
      );
    }
    // A group payload is an ordinary pairwise envelope whose plaintext names
    // its group. The group feature decides what it means; this layer commits
    // that decision in the same transaction as the receive that carried it.
    final preparedResult = await groupInbound.prepare(
      envelopeId: envelopeId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      payload: openedPayload,
    );
    if (preparedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return Result.success(
      switch ((preparedResult as Success<GroupInboundPreparation>).value) {
        GroupInboundChange(:final commit) => _PreparedApplication(
          opaqueEventId: commit.opaqueEventId,
          dependency: EnvelopeDependency.groupState,
          groupCommit: commit,
        ),
        GroupInboundNoChange(:final opaqueEventId) => _PreparedApplication(
          opaqueEventId: opaqueEventId,
        ),
      },
    );
  }

  /// A voice room's payload arrives the way a group's does, in an ordinary
  /// durable envelope whose plaintext names the room
  /// (`docs/contracts/VOICE-V1.md`, The payload). The voice feature decides what
  /// it means; this layer commits that decision in the same transaction as
  /// the receive that carried it. Only a durable envelope reaches here: the
  /// signal path drops a room payload unopened.
  Future<Result<_PreparedApplication>> _prepareRoomPayload({
    required String envelopeId,
    required String senderUserId,
    required String senderDeviceId,
    required Uint8List openedPayload,
  }) async {
    final preparedResult = await roomInbound.prepare(
      envelopeId: envelopeId,
      senderUserId: senderUserId,
      senderDeviceId: senderDeviceId,
      payload: openedPayload,
    );
    if (preparedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return Result.success(
      switch ((preparedResult as Success<RoomInboundPreparation>).value) {
        RoomInboundChange(:final commit) => _PreparedApplication(
          opaqueEventId: commit.opaqueEventId,
          dependency: EnvelopeDependency.groupState,
          roomCommit: commit,
        ),
        RoomInboundNoChange(:final opaqueEventId) => _PreparedApplication(
          opaqueEventId: opaqueEventId,
        ),
      },
    );
  }

  Future<Result<_PreparedApplication>> _prepareProfilePublish({
    required String envelopeId,
    required String senderUserId,
    required String senderDeviceId,
    required Uint8List bytes,
  }) async {
    const refused = SecurityFailure(SecurityFailureKind.unauthenticatedInput);
    final decoder = profileCrypto;
    if (decoder == null) {
      return const Result.failure(
        UnsupportedProtocolFailure(UnsupportedProtocolFailureKind.capability),
      );
    }
    final decoded = await decoder.decodeProfileKeyBatch(bytes);
    if (decoded case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final records = (decoded as Success<List<ProfileKeyRecord>>).value;
    if (records.isEmpty || records.length > ProfileProtocolV1.maxRecords) {
      return const Result.failure(refused);
    }

    final normalizedSender = senderUserId.toLowerCase();
    final normalizedSenderDevice = senderDeviceId.toLowerCase();
    final normalizedOwn = currentUserId.toLowerCase();
    final isOwnSender = normalizedSender == normalizedOwn;

    bool? blocked;
    bool? snapshotActive;
    final admitted = <AdmittedProfileKeyEntry>[];
    final seenInBatch = <String, ({int version, Uint8List key})>{};
    var anyAdvance = false;

    for (final record in records) {
      final String ownerId;
      final List<String> audienceUserIds;
      try {
        ownerId = protocolUuidString(record.ownerId);
        audienceUserIds = [
          for (final id in record.audience) protocolUuidString(id),
        ];
      } on FormatException {
        return const Result.failure(refused);
      }
      if (record.version <= 0 || record.key.length != 32) {
        return const Result.failure(refused);
      }
      final prevInBatch = seenInBatch[ownerId];
      if (prevInBatch != null) {
        if (prevInBatch.version == record.version &&
            !_same(prevInBatch.key, record.key)) {
          return const Result.failure(refused);
        }
        if (record.version > prevInBatch.version) {
          seenInBatch[ownerId] = (version: record.version, key: record.key);
        }
      } else {
        seenInBatch[ownerId] = (version: record.version, key: record.key);
      }

      switch (record.scope) {
        case ProfileKeyScope.own:
          if (!isOwnSender || record.groupOrRoomId != null) {
            return const Result.failure(refused);
          }
          if (ownerId != normalizedOwn) {
            if (audienceUserIds.isNotEmpty) {
              return const Result.failure(refused);
            }
            snapshotActive ??= await _isSnapshotSource(normalizedSenderDevice);
            if (!snapshotActive) {
              return const Result.failure(refused);
            }
          }
        case ProfileKeyScope.direct:
          if (isOwnSender ||
              ownerId != normalizedSender ||
              audienceUserIds.isNotEmpty ||
              record.groupOrRoomId != null) {
            return const Result.failure(refused);
          }
          blocked ??= await isBlocked?.call(normalizedSender) ?? false;
          if (blocked) {
            return _discardBlocked(envelopeId);
          }
          if (!await _isDirectPeerMutual(normalizedSender, blocked: false)) {
            return _dropAdmission(envelopeId);
          }
        case ProfileKeyScope.groupOrRoom:
          if (isOwnSender ||
              ownerId != normalizedSender ||
              audienceUserIds.isNotEmpty ||
              record.groupOrRoomId == null ||
              record.groupOrRoomId!.length != 32) {
            return const Result.failure(refused);
          }
          blocked ??= await isBlocked?.call(normalizedSender) ?? false;
          if (blocked) {
            return _discardBlocked(envelopeId);
          }
          final groupOrRoomId = protocolBytesToHex(record.groupOrRoomId!);
          if (!await _isActiveCoMember(
            groupOrRoomId: groupOrRoomId,
            senderUserId: normalizedSender,
          )) {
            return _dropAdmission(envelopeId);
          }
      }

      final existingKey = await _readProfileKey(ownerId);
      if (existingKey != null) {
        if (record.version == existingKey.profileVersion &&
            !_same(existingKey.keyBytes, record.key)) {
          return const Result.failure(refused);
        }
        if (record.version > existingKey.profileVersion) {
          anyAdvance = true;
        }
      } else {
        anyAdvance = true;
      }

      admitted.add(
        AdmittedProfileKeyEntry(
          ownerUserId: ownerId,
          profileVersion: record.version,
          keyBytes: record.key,
          scope: record.scope,
          audienceUserIds: audienceUserIds,
        ),
      );
    }

    return Result.success(
      _PreparedApplication(
        opaqueEventId: 'profile-publish:$envelopeId',
        discardOpenedPayload: !anyAdvance,
        profilePublishPlan: ProfilePublishCommitPlan(
          ownUserId: normalizedOwn,
          fromSnapshot: snapshotActive == true,
          senderUserId: normalizedSender,
          senderDeviceId: normalizedSenderDevice,
          receivedAtUtcMs: clock.now().toUtc().millisecondsSinceEpoch,
          entries: admitted,
        ),
      ),
    );
  }

  Future<bool> _isSnapshotSource(String senderDeviceId) async {
    final override = isSnapshotSourceDevice;
    if (override != null) {
      return override(senderDeviceId);
    }
    final activeStore = store;
    if (activeStore is DriftPairwiseTransportStore) {
      return activeStore.hasActiveInboundHistoryTransferFrom(
        senderDeviceId,
        localDeviceId: localDeviceId,
      );
    }
    return false;
  }

  Future<bool> _isActiveCoMember({
    required String groupOrRoomId,
    required String senderUserId,
  }) async {
    final override = isActiveGroupOrRoomCoMember;
    if (override != null) {
      return override(groupOrRoomId: groupOrRoomId, senderUserId: senderUserId);
    }
    final activeStore = store;
    if (activeStore is DriftPairwiseTransportStore) {
      return activeStore.isActiveGroupOrRoomCoMember(
        groupOrRoomId: groupOrRoomId,
        currentUserId: currentUserId,
        senderUserId: senderUserId,
      );
    }
    return false;
  }

  Future<({int profileVersion, Uint8List keyBytes})?> _readProfileKey(
    String ownerUserId,
  ) async {
    final override = readStoredProfileKey;
    if (override != null) {
      return override(ownerUserId);
    }
    final activeStore = store;
    if (activeStore is DriftPairwiseTransportStore) {
      return activeStore.readProfileKeyRecord(ownerUserId);
    }
    return null;
  }

  Future<Result<_PreparedApplication>> _prepareContactControl(
    String envelopeId,
    String senderUserId,
    Uint8List bytes,
  ) async {
    const refused = SecurityFailure(SecurityFailureKind.unauthenticatedInput);
    final decoder = contactControlCrypto;
    if (decoder == null) {
      return const Result.failure(refused);
    }
    final decoded = await decoder.decodeContactControl(bytes);
    if (decoded case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final payload = (decoded as Success<ContactControlPayload>).value;
    final normalizedSender = senderUserId.toLowerCase();
    final normalizedOwn = currentUserId.toLowerCase();
    final isOwnSender = normalizedSender == normalizedOwn;

    switch (payload) {
      case ContactEntries(:final records):
        if (!isOwnSender ||
            records.any(
              (r) => protocolUuidString(r.targetUserId) == normalizedOwn,
            )) {
          return const Result.failure(refused);
        }
        return Result.success(
          _PreparedApplication(
            opaqueEventId: 'contact-control:$envelopeId',
            contactControl: payload,
          ),
        );
      case BlockedPeers(:final records):
        if (!isOwnSender ||
            records.any(
              (r) => protocolUuidString(r.targetUserId) == normalizedOwn,
            )) {
          return const Result.failure(refused);
        }
        return Result.success(
          _PreparedApplication(
            opaqueEventId: 'contact-control:$envelopeId',
            contactControl: payload,
          ),
        );
      case MasterVerificationNoticeRecord():
        return _prepareMasterVerificationNotice(
          envelopeId: envelopeId,
          normalizedSender: normalizedSender,
          normalizedOwn: normalizedOwn,
          isOwnSender: isOwnSender,
          record: payload,
          rawBytes: bytes,
        );
      case ProtocolNoticeRecord(:final version):
        if (isOwnSender) {
          return const Result.failure(refused);
        }
        if (await isBlocked?.call(normalizedSender) ?? false) {
          return Result.success(
            _PreparedApplication(
              opaqueEventId: 'contact-control:$envelopeId',
              contactControl: payload,
              discardOpenedPayload: true,
            ),
          );
        }
        return Result.success(
          _PreparedApplication(
            opaqueEventId: 'contact-control:$envelopeId',
            contactControl: payload,
            contactControlPlan: RecordProtocolNoticePlan(
              peerUserId: normalizedSender,
              version: version,
            ),
          ),
        );
      case CarriedOverConfirmations(:final records):
        if (!isOwnSender ||
            records.any(
              (r) => protocolUuidString(r.peerUserId) == normalizedOwn,
            )) {
          return const Result.failure(refused);
        }
        return _prepareCarriedOverConfirmations(
          envelopeId: envelopeId,
          normalizedOwn: normalizedOwn,
          payload: payload,
        );
      case PrivacySettingsRecord():
        if (!isOwnSender) {
          return const Result.failure(refused);
        }
        return Result.success(
          _PreparedApplication(
            opaqueEventId: 'contact-control:$envelopeId',
            contactControl: payload,
            discardOpenedPayload: true,
          ),
        );
    }
  }

  Future<Result<_PreparedApplication>> _prepareMasterVerificationNotice({
    required String envelopeId,
    required String normalizedSender,
    required String normalizedOwn,
    required bool isOwnSender,
    required MasterVerificationNoticeRecord record,
    required Uint8List rawBytes,
  }) async {
    const refused = SecurityFailure(SecurityFailureKind.unauthenticatedInput);
    if (rawBytes.length != ContactControlProtocolV1.kind3NoticeLength) {
      return const Result.failure(refused);
    }
    final signerId = protocolUuidString(record.signerUserId);
    final subjectId = protocolUuidString(record.subjectUserId);
    if (signerId != normalizedOwn && subjectId != normalizedOwn) {
      return const Result.failure(refused);
    }
    if (isOwnSender && signerId == normalizedOwn) {
      final verifier = ownDeviceVerification;
      if (verifier == null) {
        return const Result.failure(
          UnsupportedProtocolFailure(UnsupportedProtocolFailureKind.capability),
        );
      }
      final preparedResult = await verifier.prepareOwnDeviceVerification(
        record: record,
      );
      if (preparedResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final prepared =
          (preparedResult as Success<PreparedOwnDeviceVerification>).value;
      final trust = prepared.trust;
      final identity = trust.identity;
      final confirmedMaster = trust.confirmedMasterPublic;
      final attestation = trust.attestation;
      if (identity == null || confirmedMaster == null || attestation == null) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
      return Result.success(
        _PreparedApplication(
          opaqueEventId: 'contact-control:$envelopeId',
          contactControl: record,
          contactControlPlan: OwnDeviceVerificationCommitPlan(
            peerUserId: trust.userId,
            isVerified: trust.state == ContactTrustState.verified,
            identity: identity,
            confirmedMasterPublic: confirmedMaster,
            attestation: attestation,
            etag: trust.etag,
            peerStateEtag: trust.peerStateEtag,
            identityEtag: trust.identityEtag,
            logHeadSequence: trust.logHeadSequence,
            logHeadHash: trust.logHeadHash,
            releaseHeldEnvelopesForUserId:
                prepared.releaseHeldEnvelopesForUserId,
          ),
        ),
      );
    }

    if (subjectId != normalizedOwn) {
      return const Result.failure(refused);
    }
    if (!isOwnSender && signerId != normalizedSender) {
      return const Result.failure(refused);
    }
    final peerId = signerId;
    if (await isBlocked?.call(peerId) ?? false) {
      return Result.success(
        _PreparedApplication(
          opaqueEventId: 'contact-control:$envelopeId',
          contactControl: record,
          discardOpenedPayload: true,
        ),
      );
    }

    final localContacts = contacts;
    final verifier = identityCrypto;
    if (localContacts == null || verifier == null) {
      return const Result.failure(
        UnsupportedProtocolFailure(UnsupportedProtocolFailureKind.capability),
      );
    }
    final localIdentityResult = await localContacts.readLocalIdentity();
    if (localIdentityResult case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final localIdentity =
        (localIdentityResult as Success<LocalAccountIdentity>).value;
    if (localIdentity.userId.toLowerCase() != normalizedOwn ||
        tryFormatContactUuidBytes(localIdentity.identityPackage.userId) !=
            normalizedOwn) {
      return const Result.failure(refused);
    }
    final parsedNotice = tryParseKind3VerificationNoticeBytes(rawBytes);
    if (parsedNotice == null ||
        protocolUuidString(parsedNotice.signerUserId) != signerId ||
        protocolUuidString(parsedNotice.subjectUserId) != subjectId ||
        !_same(parsedNotice.subjectMasterPublic, record.subjectMasterPublic) ||
        !_same(parsedNotice.signature, record.signature) ||
        parsedNotice.replyRequested != record.replyRequested) {
      return const Result.failure(refused);
    }
    if (!_same(
      record.subjectMasterPublic,
      localIdentity.identityPackage.masterPub,
    )) {
      return Result.success(
        _PreparedApplication(
          opaqueEventId: 'contact-control:$envelopeId',
          contactControl: record,
          discardOpenedPayload: true,
        ),
      );
    }

    final storedTrustResult = await localContacts.readTrust(peerId);
    final storedIdentity = requireContactEvidence(storedTrustResult)?.identity;
    var verified = await _verifyPeerNoticeSignature(
      crypto: verifier,
      identity: storedIdentity,
      record: record,
    );
    if (!verified && peerIdentityRemote != null) {
      final freshResult = await peerIdentityRemote!.fetchIdentity(
        userId: peerId,
      );
      switch (freshResult) {
        case FailureResult(:final failure):
          if (failure is SecurityFailure) {
            return const Result.failure(refused);
          }
          return Result.failure(failure);
        case Success(:final value):
          if (value case PeerIdentityUpdated(:final identity)) {
            verified = await _verifyPeerNoticeSignature(
              crypto: verifier,
              identity: identity,
              record: record,
            );
          }
      }
    }
    if (!verified) {
      return const Result.failure(refused);
    }

    return Result.success(
      _PreparedApplication(
        opaqueEventId: 'contact-control:$envelopeId',
        contactControl: record,
        contactControlPlan: StoreVerificationClaimPlan(
          subjectUserId: subjectId,
          peerUserId: peerId,
          signerUserId: signerId,
          subjectMasterPublic: record.subjectMasterPublic,
          signature: record.signature,
          rawNoticeBytes: rawBytes,
          replyRequested: record.replyRequested,
          receivedAtMs: clock.now().toUtc().millisecondsSinceEpoch,
          fromSnapshot: isOwnSender,
        ),
      ),
    );
  }

  Future<Result<_PreparedApplication>> _prepareCarriedOverConfirmations({
    required String envelopeId,
    required String normalizedOwn,
    required CarriedOverConfirmations payload,
  }) async {
    final localContacts = contacts;
    final verifier = identityCrypto;
    if (localContacts == null || verifier == null) {
      return const Result.failure(
        UnsupportedProtocolFailure(UnsupportedProtocolFailureKind.capability),
      );
    }
    final localIdentityResult = await localContacts.readLocalIdentity();
    if (localIdentityResult case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final localIdentity =
        (localIdentityResult as Success<LocalAccountIdentity>).value;
    final ownUuid = _uuidBytes(normalizedOwn);
    final ownMasterPublic = localIdentity.identityPackage.masterPub;
    final ownUserSigningPublic = localIdentity.identityPackage.userSigningPub;

    final verifiedRecords = <CarriedOverConfirmationRecord>[];
    for (final record in payload.records) {
      final peerId = protocolUuidString(record.peerUserId);
      if (await isBlocked?.call(peerId) ?? false) {
        continue;
      }
      if (!_same(record.ownMasterPublic, ownMasterPublic)) {
        continue;
      }
      final trustResult = await localContacts.readTrust(peerId);
      final trust = requireContactEvidence(trustResult);
      final confirmedMaster = trust?.confirmedMasterPublic;
      final attestation = trust?.attestation;
      if (trust == null ||
          trust.state != ContactTrustState.verified ||
          confirmedMaster == null ||
          attestation == null ||
          !_same(confirmedMaster, record.peerMasterPublic)) {
        continue;
      }
      final validAttestation = await verifier.verifyUserAttestation(
        signerUserId: ownUuid,
        signerUserSigningPublic: ownUserSigningPublic,
        peerUserId: record.peerUserId,
        peerMasterPublic: record.peerMasterPublic,
        attestation: attestation,
      );
      if (verifiedContactEvidence(validAttestation)) {
        verifiedRecords.add(record);
      }
    }

    return Result.success(
      _PreparedApplication(
        opaqueEventId: 'contact-control:$envelopeId',
        contactControl: payload,
        contactControlPlan: StoreCarriedOverConfirmationsPlan(verifiedRecords),
        discardOpenedPayload: verifiedRecords.isEmpty,
      ),
    );
  }

  Future<bool> _verifyPeerNoticeSignature({
    required IdentityCryptoPort crypto,
    required PeerIdentityPublic? identity,
    required MasterVerificationNoticeRecord record,
  }) async {
    if (identity == null) {
      return false;
    }
    final verifiedIdentity = await crypto.verifyIdentity(
      userId: record.signerUserId,
      identity: identity,
    );
    if (!verifiedContactEvidence(verifiedIdentity)) {
      return false;
    }
    final verifiedSignature = await crypto.verifyUserAttestation(
      signerUserId: record.signerUserId,
      signerUserSigningPublic: identity.userSigningPublic,
      peerUserId: record.subjectUserId,
      peerMasterPublic: record.subjectMasterPublic,
      attestation: UserSigningAttestation(record.signature),
    );
    return verifiedContactEvidence(verifiedSignature);
  }

  Result<_PreparedApplication> _discardBlocked(String envelopeId) =>
      Result.success(
        _PreparedApplication(
          opaqueEventId: 'blocked-direct:$envelopeId',
          discardOpenedPayload: true,
        ),
      );

  Result<_PreparedApplication> _dropAdmission(String envelopeId) =>
      Result.success(
        _PreparedApplication(
          opaqueEventId: 'dropped-direct:$envelopeId',
          discardOpenedPayload: true,
          droppedByAdmissionPolicy: true,
        ),
      );

  Future<bool> _isDirectPeerMutual(
    String peerUserId, {
    required bool blocked,
  }) async {
    if (blocked) {
      return false;
    }
    final localContacts = contacts;
    if (localContacts == null) {
      return true;
    }
    return (await localContacts.readDirectConversationTrustState(peerUserId)) ==
        DirectConversationTrustState.mutual;
  }

  Future<bool> _isAuthorizedGroupHeader(
    ApplicationEventRecord? header,
    String senderUserId,
  ) async {
    if (header == null) {
      return false;
    }
    final directResult = await applicationProtocol.deriveDirectConversationId(
      firstUserId: _uuidBytes(currentUserId),
      secondUserId: _uuidBytes(senderUserId),
    );
    if (directResult case Success(
      :final value,
    ) when _same(value, header.conversationId)) {
      return false;
    }
    final checker = isAuthorizedGroupContext;
    if (checker == null) {
      return false;
    }
    return checker(
      conversationId: protocolBytesToHex(header.conversationId),
      senderUserId: senderUserId,
    );
  }

  Future<StoreVerificationClaimPlan?> _probeUnverifiedInitialNotice({
    required Uint8List envelope,
    required PairwiseInboundPreparationContext inbound,
    required native.PairwiseInitialSenderProjection probe,
    required PeerPublicDevice senderDevice,
    required String senderUserId,
    required Uint8List? userSigningPublic,
  }) async {
    if (senderUserId.toLowerCase() == currentUserId.toLowerCase()) {
      return null;
    }
    if (await isBlocked?.call(senderUserId) ?? false) {
      return null;
    }
    final decoder = contactControlCrypto;
    final localContacts = contacts;
    final verifier = identityCrypto;
    if (decoder == null ||
        localContacts == null ||
        verifier == null ||
        userSigningPublic == null ||
        userSigningPublic.length != 32) {
      return null;
    }
    try {
      final inspection = await crypto.inspectUnverifiedInitialNotice(
        deviceState: inbound.deviceState.opaqueState,
        unixDay: _unixDay(),
        recipientDeviceId: _uuidBytes(localDeviceId),
        recipientUserId: _uuidBytes(currentUserId),
        envelope: envelope,
        probe: probe,
        senderUserId: _uuidBytes(senderUserId),
        senderDevice: senderDevice,
        senderUserSigningPublic: userSigningPublic,
      );
      if (inspection case FailureResult(:final failure)) {
        if (verificationUnavailable(failure)) {
          throw const ContactEvidenceUnavailable();
        }
        return null;
      }
      final noticeBytes =
          (inspection as Success<native.UnverifiedInitialNoticeInspection>)
              .value
              .noticeBytes;
      if (noticeBytes == null ||
          noticeBytes.length != ContactControlProtocolV1.kind3NoticeLength) {
        return null;
      }
      final decoded = await decoder.decodeContactControl(noticeBytes);
      if (decoded case FailureResult(:final failure)) {
        if (verificationUnavailable(failure)) {
          throw const ContactEvidenceUnavailable();
        }
        return null;
      }
      final payload = (decoded as Success<ContactControlPayload>).value;
      if (payload is! MasterVerificationNoticeRecord) {
        return null;
      }
      final normalizedSender = senderUserId.toLowerCase();
      final normalizedOwn = currentUserId.toLowerCase();
      final signerId = protocolUuidString(payload.signerUserId);
      final subjectId = protocolUuidString(payload.subjectUserId);
      if (signerId != normalizedSender || subjectId != normalizedOwn) {
        return null;
      }
      final parsedNotice = tryParseKind3VerificationNoticeBytes(noticeBytes);
      if (parsedNotice == null) {
        return null;
      }
      final localIdentityResult = await localContacts.readLocalIdentity();
      if (localIdentityResult case FailureResult()) {
        throw const ContactEvidenceUnavailable();
      }
      final localIdentity =
          (localIdentityResult as Success<LocalAccountIdentity>).value;
      if (localIdentity.userId.toLowerCase() != normalizedOwn ||
          tryFormatContactUuidBytes(localIdentity.identityPackage.userId) !=
              normalizedOwn) {
        return null;
      }
      if (!_same(
        payload.subjectMasterPublic,
        localIdentity.identityPackage.masterPub,
      )) {
        return null;
      }
      final sigResult = await verifier.verifyUserAttestation(
        signerUserId: payload.signerUserId,
        signerUserSigningPublic: userSigningPublic,
        peerUserId: payload.subjectUserId,
        peerMasterPublic: payload.subjectMasterPublic,
        attestation: UserSigningAttestation(payload.signature),
      );
      if (!verifiedContactEvidence(sigResult)) {
        return null;
      }
      return StoreVerificationClaimPlan(
        subjectUserId: subjectId,
        peerUserId: normalizedSender,
        signerUserId: normalizedSender,
        subjectMasterPublic: payload.subjectMasterPublic,
        signature: payload.signature,
        rawNoticeBytes: noticeBytes,
        replyRequested: payload.replyRequested,
        receivedAtMs: clock.now().toUtc().millisecondsSinceEpoch,
        fromSnapshot: false,
      );
    } on ContactEvidenceUnavailable {
      rethrow;
    } on Object {
      return null;
    }
  }

  Future<Result<_PreparedApplication>> _prepareApplication({
    required String envelopeId,
    required String senderUserId,
    required String senderDeviceId,
    required Uint8List openedPayload,
    required bool blocked,
  }) async {
    if (_isDeviceControl(openedPayload)) {
      final controlResult = await deviceControlCrypto.decodeDeviceControl(
        openedPayload,
      );
      if (controlResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final control = (controlResult as Success<DeviceControlEvent>).value;
      if (protocolUuidString(control.senderUserId) !=
              senderUserId.toLowerCase() ||
          protocolUuidString(control.senderDeviceId) !=
              senderDeviceId.toLowerCase()) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
      if (control.targetDeviceId != null &&
          !_same(control.targetDeviceId!, _uuidBytes(localDeviceId))) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
      if (control is HistoryTransferRequestEvent ||
          control is HistoryTransferBatchEvent ||
          control is HistoryTransferCompleteEvent ||
          control is HistoryTransferUnavailableEvent) {
        if (senderUserId != currentUserId.toLowerCase()) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
      }
      final historyEvents = <ApplicationEventCommit>[];
      final deferredHistoryEvents = <DeferredHistoryApplicationEvent>[];
      if (control is HistoryTransferBatchEvent) {
        for (final canonical in control.canonicalEvents) {
          final prepared = await _prepareTransferredApplication(canonical);
          if (prepared case FailureResult(failure: final failure)) {
            return Result.failure(failure);
          }
          switch ((prepared as Success<_PreparedTransferredApplication>)
              .value) {
            case _ResolvedTransferredApplication(:final commit):
              historyEvents.add(commit);
            case _DeferredTransferredApplication(:final deferred):
              deferredHistoryEvents.add(deferred);
          }
        }
      }
      return Result.success(
        _PreparedApplication(
          opaqueEventId:
              'device-control:${protocolBytesToHex(control.eventId)}',
          deviceControlEvent: control,
          historyApplicationEvents: historyEvents,
          deferredHistoryApplicationEvents: deferredHistoryEvents,
        ),
      );
    }
    final decodedResult = await applicationProtocol.decode(openedPayload);
    if (decodedResult case FailureResult(failure: final failure)) {
      return blocked ? _discardBlocked(envelopeId) : Result.failure(failure);
    }
    final peerSender =
        senderUserId.toLowerCase() != currentUserId.toLowerCase();
    final decoded = (decodedResult as Success<DecodedApplicationEvent>).value;
    if (decoded is UnsupportedApplicationEvent) {
      if (blocked) {
        return _dropAdmission(envelopeId);
      }
      final header = decoded.header;
      if (header != null &&
          (protocolUuidString(header.senderUserId) !=
                  senderUserId.toLowerCase() ||
              protocolUuidString(header.senderDeviceId) !=
                  senderDeviceId.toLowerCase())) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
      if (peerSender &&
          !await _isAuthorizedGroupHeader(header, senderUserId) &&
          !await _isDirectPeerMutual(senderUserId, blocked: blocked)) {
        return _dropAdmission(envelopeId);
      }
      final eventId = header == null
          ? null
          : protocolBytesToHex(header.eventId);
      final recordKey = eventId == null
          ? 'unsupported-envelope:$envelopeId'
          : 'unsupported-event:$eventId';
      return Result.success(
        _PreparedApplication(
          opaqueEventId: recordKey,
          unsupportedApplicationEvent: UnsupportedApplicationCommit(
            recordKey: recordKey,
            version: decoded.version,
            kindValue: decoded.kindValue,
            senderUserId: senderUserId,
            senderDeviceId: senderDeviceId,
            eventId: header?.eventId,
            conversationId: header?.conversationId,
            senderCounter: header?.senderCounter,
            currentUserId: currentUserId.toLowerCase(),
            retainedBytes: decoded.retainedBytes,
            authenticatedAt: clock.now().toUtc(),
          ),
        ),
      );
    }
    final supported = decoded as SupportedApplicationEvent;
    final event = supported.event;
    if (blocked && event.kind == ApplicationEventKind.typingSet) {
      return _discardBlocked(envelopeId);
    }
    if (protocolUuidString(event.senderUserId) != senderUserId.toLowerCase() ||
        protocolUuidString(event.senderDeviceId) !=
            senderDeviceId.toLowerCase() ||
        event.kind == ApplicationEventKind.typingSet) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final resolved = await _resolveWithOwnDeviceDeferral(
      event: event,
      peerSender: peerSender,
    );
    if (resolved.result case FailureResult(failure: final failure)) {
      if (resolved.unresolvedOwnDevice) {
        final eventId = protocolBytesToHex(event.eventId);
        return Result.success(
          _PreparedApplication(
            opaqueEventId: 'application:$eventId',
            deferredApplicationProjection: true,
          ),
        );
      }
      return Result.failure(failure);
    }
    final conversation =
        (resolved.result as Success<ResolvedApplicationConversation>).value;
    if (peerSender &&
        conversation.kind == ConversationKind.direct &&
        !await _isDirectPeerMutual(senderUserId, blocked: blocked)) {
      return _dropAdmission(envelopeId);
    }
    final eventId = protocolBytesToHex(event.eventId);
    return Result.success(
      _PreparedApplication(
        opaqueEventId: 'application:$eventId',
        applicationEvent: ApplicationEventCommit(
          event: event,
          canonicalBytes: supported.canonicalBytes,
          currentUserId: currentUserId.toLowerCase(),
          currentDeviceId: localDeviceId.toLowerCase(),
          conversationKind: conversation.kind.index,
          peerUserId: conversation.peerUserId,
          localOrigin: false,
          authenticatedAt: clock.now().toUtc(),
        ),
      ),
    );
  }

  Future<
    ({Result<ResolvedApplicationConversation> result, bool unresolvedOwnDevice})
  >
  _resolveWithOwnDeviceDeferral({
    required ApplicationEventRecord event,
    required bool peerSender,
  }) async {
    final resolver = conversationResolver;
    if (!peerSender && resolver is DriftApplicationConversationResolver) {
      return resolver.resolveOrDeferOwnDevice(
        event: event,
        currentUserId: currentUserId,
        openGroupStateRequest: true,
      );
    }
    final result = await resolver.resolve(
      event: event,
      currentUserId: currentUserId,
    );
    return (result: result, unresolvedOwnDevice: false);
  }

  Future<Result<_PreparedTransferredApplication>>
  _prepareTransferredApplication(Uint8List canonical) async {
    final decodedResult = await applicationProtocol.decode(canonical);
    if (decodedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final decoded = (decodedResult as Success<DecodedApplicationEvent>).value;
    if (decoded is! SupportedApplicationEvent ||
        decoded.event.kind == ApplicationEventKind.typingSet ||
        !_same(decoded.canonicalBytes, canonical)) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final peerSender =
        protocolUuidString(decoded.event.senderUserId) !=
        currentUserId.toLowerCase();
    final resolved = await _resolveWithOwnDeviceDeferral(
      event: decoded.event,
      peerSender: peerSender,
    );
    if (resolved.result case FailureResult(failure: final failure)) {
      if (resolved.unresolvedOwnDevice) {
        final eventId = protocolBytesToHex(decoded.event.eventId);
        return Result.success(
          _DeferredTransferredApplication(
            DeferredHistoryApplicationEvent(
              opaqueEventId: 'application:$eventId',
              senderUserId: currentUserId.toLowerCase(),
              eventId: decoded.event.eventId,
              canonicalBytes: decoded.canonicalBytes,
            ),
          ),
        );
      }
      return Result.failure(failure);
    }
    final conversation =
        (resolved.result as Success<ResolvedApplicationConversation>).value;
    return Result.success(
      _ResolvedTransferredApplication(
        ApplicationEventCommit(
          event: decoded.event,
          canonicalBytes: decoded.canonicalBytes,
          currentUserId: currentUserId.toLowerCase(),
          currentDeviceId: localDeviceId.toLowerCase(),
          conversationKind: conversation.kind.index,
          peerUserId: conversation.peerUserId,
          localOrigin: false,
          authenticatedAt: clock.now().toUtc(),
        ),
      ),
    );
  }

  Future<Result<void>> _queueRepair({
    required String envelopeId,
    required PairwiseInboundPreparationContext context,
    required PairwiseSessionSnapshot session,
  }) async {
    final operationId = 'pairwise-repair:$envelopeId';
    final existingResult = await store.readPreparedOperation(operationId);
    if (existingResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final existing =
        (existingResult as Success<DurablePairwiseOperation?>).value;
    if (existing != null) {
      if (existing.currentDeviceId != localDeviceId.toLowerCase() ||
          existing.targets.length != 1 ||
          existing.targets.single.recipientUserId != session.remoteUserId ||
          existing.targets.single.recipientDeviceId != session.remoteDeviceId) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
      }
      return const Result.success(null);
    }
    if (session.repairState != PairwiseRepairState.ready) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    final preparedResult = await crypto.createAuthenticatedRepairRequest(
      deviceState: context.deviceState.opaqueState,
      unixDay: _unixDay(),
      recipientDeviceId: _uuidBytes(session.remoteDeviceId),
      session: _nativeSession(session),
      otherSessionsSkippedKeys: context.otherSessionsSkippedKeyCount,
    );
    if (preparedResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final prepared =
        (preparedResult as Success<native.PreparedPairwiseEnvelope>).value;
    final marker = Uint8List.fromList(
      utf8.encode('session.repair:$envelopeId'),
    );
    return store.commitPreparedSend(
      PairwiseSendCommit(
        operationId: operationId,
        eventId: operationId,
        currentDeviceId: localDeviceId,
        expectedDeviceStateVersion: context.deviceState.stateVersion,
        openedLocalPayload: marker,
        targets: [
          PreparedPairwiseSendTarget(
            recipientUserId: session.remoteUserId,
            recipientDeviceId: session.remoteDeviceId,
            exactCiphertext: prepared.ciphertext,
            sessionTransition: PairwiseSessionTransition(
              localDeviceId: localDeviceId,
              remoteUserId: session.remoteUserId,
              remoteDeviceId: session.remoteDeviceId,
              sessionId: prepared.nextSession.sessionId,
              nextOpaqueState: prepared.nextSession.opaqueState,
              expectedStateVersion: session.stateVersion,
              nextStateVersion: session.stateVersion + 1,
              nextSkippedKeyCount: prepared.nextSession.skippedKeyCount,
              disposition: PairwiseSessionDisposition.primaryBidirectional,
              repairState: PairwiseRepairState.authenticatedRequestPending,
            ),
          ),
        ],
      ),
    );
  }

  /// Whether the probed sender block names [device] as it stands: signed, at
  /// a bundle version not in the future, with its registration id and its
  /// identity key.
  bool _probeMatches(
    native.PairwiseInitialSenderProjection probe,
    PeerPublicDevice device,
  ) {
    final currentVersion = device.bundleVersion;
    return !device.isUnsigned &&
        currentVersion != null &&
        probe.senderBundleVersion <= currentVersion &&
        probe.senderRegistrationId == device.registrationId &&
        _same(probe.senderIdentityPublic, device.identityPublic);
  }

  PairwiseSyncSessionTransition _syncTransition({
    required PairwiseSessionSnapshot session,
    required native.PairwiseSessionState next,
    required PairwiseSessionDisposition disposition,
    required PairwiseRepairState repairState,
    required Uint8List? repairAuthorization,
  }) => PairwiseSyncSessionTransition(
    localDeviceId: localDeviceId,
    remoteUserId: session.remoteUserId,
    remoteDeviceId: session.remoteDeviceId,
    sessionId: next.sessionId,
    nextOpaqueState: next.opaqueState,
    expectedStateVersion: session.stateVersion,
    nextStateVersion: session.stateVersion + 1,
    nextSkippedKeyCount: next.skippedKeyCount,
    disposition: disposition.index,
    repairState: repairState.index,
    repairAuthorization: repairAuthorization,
  );

  native.PairwiseSessionState _nativeSession(PairwiseSessionSnapshot session) =>
      native.PairwiseSessionState(
        sessionId: session.sessionId,
        opaqueState: session.opaqueState,
        skippedKeyCount: session.skippedKeyCount,
      );

  native.PairwiseSessionState? _nativeSessionOrNull(
    PairwiseSessionSnapshot? session,
  ) => session == null ? null : _nativeSession(session);

  int _unixDay() =>
      clock.now().toUtc().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
}

Uint8List _uuidBytes(String value) {
  final compact = value.replaceAll('-', '').toLowerCase();
  if (compact.length != 32 || !RegExp(r'^[0-9a-f]{32}$').hasMatch(compact)) {
    throw const FormatException('invalid UUID');
  }
  return Uint8List.fromList([
    for (var index = 0; index < 32; index += 2)
      int.parse(compact.substring(index, index + 2), radix: 16),
  ]);
}

String _uuidString(Uint8List bytes) {
  if (bytes.length != 16) {
    throw const FormatException('invalid UUID bytes');
  }
  final compact = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${compact.substring(0, 8)}-${compact.substring(8, 12)}-'
      '${compact.substring(12, 16)}-${compact.substring(16, 20)}-'
      '${compact.substring(20)}';
}

bool _same(List<int> left, List<int> right) {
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

final RegExp _uuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

final class _PreparedApplication {
  const _PreparedApplication({
    required this.opaqueEventId,
    this.dependency = EnvelopeDependency.directOrLocal,
    this.groupCommit,
    this.roomCommit,
    this.applicationEvent,
    this.unsupportedApplicationEvent,
    this.deviceControlEvent,
    this.contactControl,
    this.contactControlPlan,
    this.profilePublishPlan,
    this.discardOpenedPayload = false,
    this.deferredApplicationProjection = false,
    this.droppedByAdmissionPolicy = false,
    this.historyApplicationEvents = const [],
    this.deferredHistoryApplicationEvents = const [],
  });

  final String opaqueEventId;
  final EnvelopeDependency dependency;
  final PreparedGroupInboxCommit? groupCommit;
  final PreparedRoomInboxCommit? roomCommit;
  final ApplicationEventCommit? applicationEvent;
  final UnsupportedApplicationCommit? unsupportedApplicationEvent;
  final DeviceControlEvent? deviceControlEvent;
  final ContactControlPayload? contactControl;
  final ContactControlCommitPlan? contactControlPlan;
  final ProfilePublishCommitPlan? profilePublishPlan;
  final bool discardOpenedPayload;
  final bool deferredApplicationProjection;
  final bool droppedByAdmissionPolicy;
  final List<ApplicationEventCommit> historyApplicationEvents;
  final List<DeferredHistoryApplicationEvent> deferredHistoryApplicationEvents;
}

sealed class _PreparedTransferredApplication {
  const _PreparedTransferredApplication();
}

final class _ResolvedTransferredApplication
    extends _PreparedTransferredApplication {
  const _ResolvedTransferredApplication(this.commit);

  final ApplicationEventCommit commit;
}

final class _DeferredTransferredApplication
    extends _PreparedTransferredApplication {
  const _DeferredTransferredApplication(this.deferred);

  final DeferredHistoryApplicationEvent deferred;
}

bool _isDeviceControl(List<int> bytes) =>
    bytes.length >= 8 &&
    bytes[0] == 0x43 &&
    bytes[1] == 0x50 &&
    bytes[2] == 0x44 &&
    bytes[3] == 0x43 &&
    bytes[4] == 0x56 &&
    bytes[5] == 0x30 &&
    bytes[6] == 0x30 &&
    bytes[7] == 0x31;
