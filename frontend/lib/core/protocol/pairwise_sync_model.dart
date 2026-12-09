import 'dart:typed_data';

import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/device_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';

/// Primitive-only prepared transition crossing from pairwise crypto into sync.
/// All byte fields remain opaque to Dart and are committed by Drift under CAS.
final class PairwiseSyncSessionTransition {
  PairwiseSyncSessionTransition({
    required this.localDeviceId,
    required this.remoteUserId,
    required this.remoteDeviceId,
    required Uint8List sessionId,
    required Uint8List nextOpaqueState,
    required this.expectedStateVersion,
    required this.nextStateVersion,
    required this.nextSkippedKeyCount,
    required this.disposition,
    required this.repairState,
    Uint8List? repairAuthorization,
  }) : sessionId = Uint8List.fromList(sessionId),
       nextOpaqueState = Uint8List.fromList(nextOpaqueState),
       repairAuthorization = repairAuthorization == null
           ? null
           : Uint8List.fromList(repairAuthorization);

  final String localDeviceId;
  final String remoteUserId;
  final String remoteDeviceId;
  final Uint8List sessionId;
  final Uint8List nextOpaqueState;
  final int? expectedStateVersion;
  final int nextStateVersion;
  final int nextSkippedKeyCount;
  final int disposition;
  final int repairState;
  final Uint8List? repairAuthorization;
}

final class PairwiseSyncDeviceStateTransition {
  PairwiseSyncDeviceStateTransition({
    required Uint8List nextOpaqueState,
    required this.expectedStateVersion,
    required this.nextStateVersion,
  }) : nextOpaqueState = Uint8List.fromList(nextOpaqueState);

  final Uint8List nextOpaqueState;
  final int expectedStateVersion;
  final int nextStateVersion;
}

final class PairwiseSyncConsumedPrekey {
  const PairwiseSyncConsumedPrekey({
    required this.algorithm,
    required this.keyId,
  });

  /// 0 is classical X25519; 1 is post-quantum ML-KEM-768.
  final int algorithm;
  final int keyId;
}

final class PairwiseSyncReceiveCommit {
  PairwiseSyncReceiveCommit({
    required this.envelopeId,
    required this.opaqueEventId,
    required this.senderUserId,
    required this.senderDeviceId,
    required Uint8List replayMarker,
    required Uint8List openedOpaquePayload,
    required this.sessionTransition,
    this.demotedExistingSessionTransition,
    Uint8List? replacedSessionId,
    this.signedPrekeyId,
    this.pqSignedPrekeyId,
    this.deviceStateTransition,
    List<PairwiseSyncConsumedPrekey> consumedOneTimePrekeys = const [],
    this.applicationEvent,
    this.unsupportedApplicationEvent,
    this.deviceControlEvent,
    this.contactControl,
    this.contactControlPlan,
    this.profilePublishPlan,
    this.discardOpenedPayload = false,
    this.deferredApplicationProjection = false,
    List<ApplicationEventCommit> historyApplicationEvents = const [],
    List<DeferredHistoryApplicationEvent> deferredHistoryApplicationEvents =
        const [],
  }) : replayMarker = Uint8List.fromList(replayMarker),
       openedOpaquePayload = Uint8List.fromList(openedOpaquePayload),
       replacedSessionId = replacedSessionId == null
           ? null
           : Uint8List.fromList(replacedSessionId),
       consumedOneTimePrekeys = List.unmodifiable(consumedOneTimePrekeys),
       historyApplicationEvents = List.unmodifiable(historyApplicationEvents),
       deferredHistoryApplicationEvents = List.unmodifiable(
         deferredHistoryApplicationEvents,
       );

  final String envelopeId;
  final String opaqueEventId;
  final String senderUserId;
  final String senderDeviceId;
  final Uint8List replayMarker;
  final Uint8List openedOpaquePayload;
  final PairwiseSyncSessionTransition sessionTransition;
  final PairwiseSyncSessionTransition? demotedExistingSessionTransition;
  final Uint8List? replacedSessionId;
  final int? signedPrekeyId;
  final int? pqSignedPrekeyId;
  final PairwiseSyncDeviceStateTransition? deviceStateTransition;
  final List<PairwiseSyncConsumedPrekey> consumedOneTimePrekeys;
  final ApplicationEventCommit? applicationEvent;
  final UnsupportedApplicationCommit? unsupportedApplicationEvent;
  final DeviceControlEvent? deviceControlEvent;
  final ContactControlPayload? contactControl;
  final ContactControlCommitPlan? contactControlPlan;
  final ProfilePublishCommitPlan? profilePublishPlan;
  final bool discardOpenedPayload;
  final bool deferredApplicationProjection;
  final List<ApplicationEventCommit> historyApplicationEvents;
  final List<DeferredHistoryApplicationEvent> deferredHistoryApplicationEvents;
}

/// Authenticated own-device transferred application event retained with
/// `applicationApplied = false` until direct peer trust or group state arrives.
final class DeferredHistoryApplicationEvent {
  DeferredHistoryApplicationEvent({
    required this.opaqueEventId,
    required this.senderUserId,
    required Uint8List eventId,
    required Uint8List canonicalBytes,
  }) : eventId = Uint8List.fromList(eventId),
       canonicalBytes = Uint8List.fromList(canonicalBytes);

  final String opaqueEventId;
  final String senderUserId;
  final Uint8List eventId;
  final Uint8List canonicalBytes;
}

/// Verified transactional commit plan for `CPCTV001` kinds 3, 4, and 6.
sealed class ContactControlCommitPlan {
  const ContactControlCommitPlan();
}

final class StoreVerificationClaimPlan extends ContactControlCommitPlan {
  StoreVerificationClaimPlan({
    required this.peerUserId,
    required this.signerUserId,
    required this.subjectUserId,
    required Uint8List subjectMasterPublic,
    required Uint8List signature,
    required Uint8List rawNoticeBytes,
    required this.replyRequested,
    required this.receivedAtMs,
    required this.fromSnapshot,
  }) : subjectMasterPublic = Uint8List.fromList(subjectMasterPublic),
       signature = Uint8List.fromList(signature),
       rawNoticeBytes = Uint8List.fromList(rawNoticeBytes);

  final String peerUserId;
  final String signerUserId;
  final String subjectUserId;
  final Uint8List subjectMasterPublic;
  final Uint8List signature;
  final Uint8List rawNoticeBytes;
  final bool replyRequested;
  final int receivedAtMs;
  final bool fromSnapshot;

  @override
  String toString() => 'StoreVerificationClaimPlan(<redacted>)';
}

final class OwnDeviceVerificationCommitPlan extends ContactControlCommitPlan {
  OwnDeviceVerificationCommitPlan({
    required this.peerUserId,
    required this.isVerified,
    required this.identity,
    required Uint8List confirmedMasterPublic,
    required this.attestation,
    this.etag,
    this.peerStateEtag,
    this.identityEtag,
    this.logHeadSequence,
    Uint8List? logHeadHash,
    this.releaseHeldEnvelopesForUserId,
  }) : confirmedMasterPublic = Uint8List.fromList(confirmedMasterPublic),
       logHeadHash = logHeadHash == null
           ? null
           : Uint8List.fromList(logHeadHash);

  final String peerUserId;
  final bool isVerified;
  final PeerIdentityPublic identity;
  final Uint8List confirmedMasterPublic;
  final UserSigningAttestation attestation;
  final String? etag;
  final String? peerStateEtag;
  final String? identityEtag;
  final int? logHeadSequence;
  final Uint8List? logHeadHash;
  final String? releaseHeldEnvelopesForUserId;

  @override
  String toString() => 'OwnDeviceVerificationCommitPlan(<redacted>)';
}

final class StoreCarriedOverConfirmationsPlan extends ContactControlCommitPlan {
  StoreCarriedOverConfirmationsPlan(List<CarriedOverConfirmationRecord> records)
    : records = List.unmodifiable(records);

  final List<CarriedOverConfirmationRecord> records;

  @override
  String toString() => 'StoreCarriedOverConfirmationsPlan(<redacted>)';
}

final class RecordProtocolNoticePlan extends ContactControlCommitPlan {
  const RecordProtocolNoticePlan({
    required this.peerUserId,
    required this.version,
  });

  final String peerUserId;
  final int version;

  @override
  String toString() => 'RecordProtocolNoticePlan(<redacted>)';
}

/// Verified inbound `CPCTV001` kind-5 (`profile.publish`) commit actions.
final class ProfilePublishCommitPlan {
  ProfilePublishCommitPlan({
    required this.ownUserId,
    required this.fromSnapshot,
    required this.senderUserId,
    required this.senderDeviceId,
    required this.receivedAtUtcMs,
    List<AdmittedProfileKeyEntry> entries = const [],
  }) : entries = List.unmodifiable(entries);

  final String ownUserId;
  final bool fromSnapshot;
  final String senderUserId;
  final String senderDeviceId;
  final int receivedAtUtcMs;
  final List<AdmittedProfileKeyEntry> entries;

  @override
  String toString() => 'ProfilePublishCommitPlan(<redacted>)';
}

final class AdmittedProfileKeyEntry {
  AdmittedProfileKeyEntry({
    required this.ownerUserId,
    required this.profileVersion,
    required Uint8List keyBytes,
    required this.scope,
    List<String> audienceUserIds = const [],
  }) : keyBytes = Uint8List.fromList(keyBytes),
       audienceUserIds = List.unmodifiable(audienceUserIds);

  final String ownerUserId;
  final int profileVersion;
  final Uint8List keyBytes;
  final ProfileKeyScope scope;
  final List<String> audienceUserIds;

  @override
  String toString() => 'AdmittedProfileKeyEntry(<redacted>)';
}
