import 'dart:typed_data';

import 'package:communication_platform/core/protocol/application_message_model.dart'
    show protocolUuidString;
import 'package:communication_platform/core/protocol/contact_control_model.dart'
    show tryParseKind3VerificationNoticeBytes;
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';

enum ContactTrustState {
  unverified,
  verified,
  masterKeyChanged,
  invalidDevice,
  deviceLogFork,
  identityUnavailable,
}

final class DirectoryUser {
  const DirectoryUser({required this.userId, required this.username});

  final String userId;
  final String username;
}

/// Client-side normalization and validation matching the server's username rule.
abstract final class ContactUsernamePolicy {
  static final RegExp _pattern = RegExp(r'^[a-z0-9_]{3,32}$');

  static String normalize(String value) => value.trim().toLowerCase();

  static bool isValid(String value) => _pattern.hasMatch(normalize(value));
}

final class ProfileDraft {
  const ProfileDraft({required this.displayName, required this.avatarSeed});

  final String displayName;
  final int avatarSeed;

  String get trimmedName => ProfileProtocolV1.trimName(displayName);

  bool get isValid => ProfileProtocolV1.validContent(trimmedName, avatarSeed);
}

final class AuthenticatedProfile {
  const AuthenticatedProfile({
    required this.displayName,
    required this.avatarSeed,
    required this.version,
    required this.authorDeviceId,
  });

  final String displayName;
  final int avatarSeed;
  final int version;
  final String authorDeviceId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AuthenticatedProfile &&
          displayName == other.displayName &&
          avatarSeed == other.avatarSeed &&
          version == other.version &&
          authorDeviceId == other.authorDeviceId;

  @override
  int get hashCode =>
      Object.hash(displayName, avatarSeed, version, authorDeviceId);

  @override
  String toString() => 'AuthenticatedProfile(<redacted>)';
}

enum DirectConversationTrustState {
  blocked,
  deviceProblem,
  keyChanged,
  unverified,
  peerSaysVerified,
  awaitingPeer,
  mutual,
}

abstract final class MutualVerificationPolicy {
  static const int protocolVersion = 1;
  static const Duration unauthenticatedClaimExpiry = Duration(days: 30);
  static const int maxUnauthenticatedClaims = 64;

  static int utcDayOf(DateTime utcOrLocal) =>
      utcOrLocal.toUtc().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
}

final class PeerVerificationClaim {
  PeerVerificationClaim({
    required this.peerUserId,
    required this.signerUserId,
    required this.subjectUserId,
    required Uint8List subjectMasterPublic,
    required Uint8List signature,
    required Uint8List rawNoticeBytes,
    required this.replyRequested,
    required this.receivedAtMs,
    this.fromSnapshot = false,
  }) : subjectMasterPublic = Uint8List.fromList(
         subjectMasterPublic,
       ).asUnmodifiableView(),
       signature = Uint8List.fromList(signature).asUnmodifiableView(),
       rawNoticeBytes = Uint8List.fromList(rawNoticeBytes).asUnmodifiableView();

  final String peerUserId;
  final String signerUserId;
  final String subjectUserId;
  final Uint8List subjectMasterPublic;
  final Uint8List signature;
  final Uint8List rawNoticeBytes;
  final bool replyRequested;
  final int receivedAtMs;
  final bool fromSnapshot;

  bool isExpiredAt(int nowMs) =>
      nowMs - receivedAtMs >=
      MutualVerificationPolicy.unauthenticatedClaimExpiry.inMilliseconds;

  PeerVerificationClaim copyWith({
    bool? replyRequested,
    int? receivedAtMs,
    bool? fromSnapshot,
  }) => PeerVerificationClaim(
    peerUserId: peerUserId,
    signerUserId: signerUserId,
    subjectUserId: subjectUserId,
    subjectMasterPublic: subjectMasterPublic,
    signature: signature,
    rawNoticeBytes: rawNoticeBytes,
    replyRequested: replyRequested ?? this.replyRequested,
    receivedAtMs: receivedAtMs ?? this.receivedAtMs,
    fromSnapshot: fromSnapshot ?? this.fromSnapshot,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PeerVerificationClaim &&
          peerUserId == other.peerUserId &&
          signerUserId == other.signerUserId &&
          subjectUserId == other.subjectUserId &&
          replyRequested == other.replyRequested &&
          receivedAtMs == other.receivedAtMs &&
          fromSnapshot == other.fromSnapshot &&
          _sameContactBytes(subjectMasterPublic, other.subjectMasterPublic) &&
          _sameContactBytes(signature, other.signature) &&
          _sameContactBytes(rawNoticeBytes, other.rawNoticeBytes);

  @override
  int get hashCode => Object.hash(
    peerUserId,
    signerUserId,
    subjectUserId,
    replyRequested,
    receivedAtMs,
    fromSnapshot,
    Object.hashAll(subjectMasterPublic),
    Object.hashAll(signature),
    Object.hashAll(rawNoticeBytes),
  );

  @override
  String toString() => 'PeerVerificationClaim(<redacted>)';
}

final class CarriedOverConfirmation {
  CarriedOverConfirmation({
    required this.peerUserId,
    required Uint8List peerMasterPublic,
    required Uint8List ownMasterPublic,
  }) : peerMasterPublic = Uint8List.fromList(
         peerMasterPublic,
       ).asUnmodifiableView(),
       ownMasterPublic = Uint8List.fromList(
         ownMasterPublic,
       ).asUnmodifiableView();

  final String peerUserId;
  final Uint8List peerMasterPublic;
  final Uint8List ownMasterPublic;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CarriedOverConfirmation &&
          peerUserId == other.peerUserId &&
          _sameContactBytes(peerMasterPublic, other.peerMasterPublic) &&
          _sameContactBytes(ownMasterPublic, other.ownMasterPublic);

  @override
  int get hashCode => Object.hash(
    peerUserId,
    Object.hashAll(peerMasterPublic),
    Object.hashAll(ownMasterPublic),
  );

  @override
  String toString() => 'CarriedOverConfirmation(<redacted>)';
}

final class PeerNoticeState {
  const PeerNoticeState({
    required this.peerUserId,
    this.lastDailyNoticeUtcDay,
    this.protocolNoticeVersion,
  });

  final String peerUserId;
  final int? lastDailyNoticeUtcDay;
  final int? protocolNoticeVersion;

  bool isDailyQuotaUsedForDay(int utcDay) => lastDailyNoticeUtcDay == utcDay;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PeerNoticeState &&
          peerUserId == other.peerUserId &&
          lastDailyNoticeUtcDay == other.lastDailyNoticeUtcDay &&
          protocolNoticeVersion == other.protocolNoticeVersion;

  @override
  int get hashCode =>
      Object.hash(peerUserId, lastDailyNoticeUtcDay, protocolNoticeVersion);

  @override
  String toString() => 'PeerNoticeState(<redacted>)';
}

/// Durable retry obligation for an initial verification notice saved atomically
/// with the verified trust record so a pre-preparation failure recovers on sync.
final class PendingInitialVerificationNotice {
  PendingInitialVerificationNotice({
    required this.subjectUserId,
    required Uint8List subjectMasterPublic,
    required this.peerUserId,
    required Uint8List confirmedMasterPublic,
    required this.replyRequested,
    this.operationId,
    this.eventId,
    this.attempt = 0,
    this.nextAttemptAt,
    Uint8List? capturedClaimRawNoticeBytes,
  }) : subjectMasterPublic = Uint8List.fromList(
         subjectMasterPublic,
       ).asUnmodifiableView(),
       confirmedMasterPublic = Uint8List.fromList(
         confirmedMasterPublic,
       ).asUnmodifiableView(),
       capturedClaimRawNoticeBytes = capturedClaimRawNoticeBytes == null
           ? null
           : Uint8List.fromList(
               capturedClaimRawNoticeBytes,
             ).asUnmodifiableView();

  final String subjectUserId;
  final Uint8List subjectMasterPublic;
  final String peerUserId;
  final Uint8List confirmedMasterPublic;
  final bool replyRequested;
  final String? operationId;
  final String? eventId;
  final int attempt;
  final DateTime? nextAttemptAt;
  final Uint8List? capturedClaimRawNoticeBytes;

  PendingInitialVerificationNotice withPreparation({
    String? operationId,
    String? eventId,
    int? attempt,
    DateTime? nextAttemptAt,
  }) => PendingInitialVerificationNotice(
    subjectUserId: subjectUserId,
    subjectMasterPublic: subjectMasterPublic,
    peerUserId: peerUserId,
    confirmedMasterPublic: confirmedMasterPublic,
    replyRequested: replyRequested,
    operationId: operationId ?? this.operationId,
    eventId: eventId ?? this.eventId,
    attempt: attempt ?? this.attempt,
    nextAttemptAt: nextAttemptAt ?? this.nextAttemptAt,
    capturedClaimRawNoticeBytes: capturedClaimRawNoticeBytes,
  );

  @override
  String toString() => 'PendingInitialVerificationNotice(<redacted>)';
}

bool isValidPeerVerificationClaimEvidence(PeerVerificationClaim claim) {
  final parsed = tryParseKind3VerificationNoticeBytes(claim.rawNoticeBytes);
  if (parsed == null) {
    return false;
  }
  final wireSigner = protocolUuidString(parsed.signerUserId);
  final wireSubject = protocolUuidString(parsed.subjectUserId);
  return wireSigner == claim.peerUserId.toLowerCase() &&
      wireSigner == claim.signerUserId.toLowerCase() &&
      wireSubject == claim.subjectUserId.toLowerCase() &&
      wireSubject != wireSigner &&
      _sameContactBytes(
        parsed.subjectMasterPublic,
        claim.subjectMasterPublic,
      ) &&
      _sameContactBytes(parsed.signature, claim.signature) &&
      (parsed.replyRequested == claim.replyRequested ||
          (parsed.replyRequested && !claim.replyRequested));
}

bool isPeerVerificationClaimAuthentic({
  required ContactTrustRecord? trust,
  required PeerVerificationClaim? claim,
  required Uint8List? ownMasterPublic,
  String? ownUserId,
  required bool claimSignatureValid,
  bool ownAttestationValid = true,
}) {
  if (trust == null ||
      claim == null ||
      !ownAttestationValid ||
      !claimSignatureValid ||
      ownMasterPublic == null) {
    return false;
  }
  final identity = trust.identity;
  final confirmed = trust.confirmedMasterPublic;
  if (trust.state != ContactTrustState.verified ||
      identity == null ||
      confirmed == null ||
      !_sameContactBytes(identity.masterPublic, confirmed)) {
    return false;
  }
  if (claim.signerUserId.toLowerCase() != trust.userId.toLowerCase() ||
      claim.peerUserId.toLowerCase() != trust.userId.toLowerCase() ||
      claim.subjectUserId.toLowerCase() == trust.userId.toLowerCase()) {
    return false;
  }
  if (ownUserId != null &&
      claim.subjectUserId.toLowerCase() != ownUserId.toLowerCase()) {
    return false;
  }
  return _sameContactBytes(claim.subjectMasterPublic, ownMasterPublic);
}

bool isCarriedOverConfirmationValid({
  required ContactTrustRecord? trust,
  required CarriedOverConfirmation? confirmation,
  required Uint8List? ownMasterPublic,
  bool ownAttestationValid = true,
}) {
  if (trust == null ||
      confirmation == null ||
      !ownAttestationValid ||
      ownMasterPublic == null) {
    return false;
  }
  final identity = trust.identity;
  final confirmed = trust.confirmedMasterPublic;
  if (trust.state != ContactTrustState.verified ||
      identity == null ||
      confirmed == null ||
      !_sameContactBytes(identity.masterPublic, confirmed)) {
    return false;
  }
  if (confirmation.peerUserId.toLowerCase() != trust.userId.toLowerCase()) {
    return false;
  }
  return _sameContactBytes(confirmation.peerMasterPublic, confirmed) &&
      _sameContactBytes(confirmation.ownMasterPublic, ownMasterPublic);
}

bool hasActiveUnauthenticatedClaim({
  required PeerVerificationClaim? claim,
  required Uint8List? ownMasterPublic,
  String? ownUserId,
  required int nowMs,
}) {
  if (claim == null || claim.isExpiredAt(nowMs) || ownMasterPublic == null) {
    return false;
  }
  if (ownUserId != null &&
      claim.subjectUserId.toLowerCase() != ownUserId.toLowerCase()) {
    return false;
  }
  if (claim.signerUserId.toLowerCase() != claim.peerUserId.toLowerCase() ||
      claim.subjectUserId.toLowerCase() == claim.signerUserId.toLowerCase()) {
    return false;
  }
  return _sameContactBytes(claim.subjectMasterPublic, ownMasterPublic);
}

/// Evaluates the direct-conversation trust state using the exact §5.4 and §5.5
/// first-match precedence order from local records alone.
DirectConversationTrustState evaluateDirectConversationTrustState({
  required bool isBlocked,
  ContactTrustRecord? trust,
  bool hasAnyDeviceLogFork = false,
  PeerVerificationClaim? claim,
  CarriedOverConfirmation? carriedOverConfirmation,
  Uint8List? ownMasterPublic,
  String? ownUserId,
  bool ownAttestationValid = true,
  bool claimSignatureValid = false,
  required int nowMs,
}) {
  if (isBlocked) {
    return DirectConversationTrustState.blocked;
  }
  final rawState = trust?.state ?? ContactTrustState.unverified;
  final effectiveState =
      rawState == ContactTrustState.verified && !ownAttestationValid
      ? ContactTrustState.unverified
      : rawState;
  if (hasAnyDeviceLogFork ||
      effectiveState == ContactTrustState.invalidDevice ||
      effectiveState == ContactTrustState.deviceLogFork ||
      effectiveState == ContactTrustState.identityUnavailable) {
    return DirectConversationTrustState.deviceProblem;
  }
  if (effectiveState == ContactTrustState.masterKeyChanged) {
    return DirectConversationTrustState.keyChanged;
  }
  if (effectiveState == ContactTrustState.verified) {
    final authentic = isPeerVerificationClaimAuthentic(
      trust: trust,
      claim: claim,
      ownMasterPublic: ownMasterPublic,
      ownUserId: ownUserId,
      claimSignatureValid: claimSignatureValid,
      ownAttestationValid: ownAttestationValid,
    );
    final carriedValid = isCarriedOverConfirmationValid(
      trust: trust,
      confirmation: carriedOverConfirmation,
      ownMasterPublic: ownMasterPublic,
      ownAttestationValid: ownAttestationValid,
    );
    return authentic || carriedValid
        ? DirectConversationTrustState.mutual
        : DirectConversationTrustState.awaitingPeer;
  }
  return hasActiveUnauthenticatedClaim(
        claim: claim,
        ownMasterPublic: ownMasterPublic,
        ownUserId: ownUserId,
        nowMs: nowMs,
      )
      ? DirectConversationTrustState.peerSaysVerified
      : DirectConversationTrustState.unverified;
}

bool _sameContactBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  var diff = 0;
  for (var index = 0; index < left.length; index++) {
    diff |= left[index] ^ right[index];
  }
  return diff == 0;
}

final class ContactProjection {
  const ContactProjection({
    required this.userId,
    required this.username,
    required this.trustState,
    this.authenticatedProfile,
    this.isSavedContact = true,
    this.isBlocked = false,
    DirectConversationTrustState? directTrustState,
    this.hasUnauthenticatedClaim = false,
    this.dailyNoticeQuotaUsed = false,
    this.peerProtocolNoticeVersion,
  }) : directTrustState =
           directTrustState ??
           (isBlocked
               ? DirectConversationTrustState.blocked
               : (trustState == ContactTrustState.invalidDevice ||
                         trustState == ContactTrustState.deviceLogFork ||
                         trustState == ContactTrustState.identityUnavailable
                     ? DirectConversationTrustState.deviceProblem
                     : (trustState == ContactTrustState.masterKeyChanged
                           ? DirectConversationTrustState.keyChanged
                           : (trustState == ContactTrustState.verified
                                 ? DirectConversationTrustState.awaitingPeer
                                 : DirectConversationTrustState.unverified))));

  final String userId;
  final String username;
  final bool isSavedContact;
  final bool isBlocked;
  final ContactTrustState trustState;
  final AuthenticatedProfile? authenticatedProfile;
  final DirectConversationTrustState directTrustState;
  final bool hasUnauthenticatedClaim;
  final bool dailyNoticeQuotaUsed;
  final int? peerProtocolNoticeVersion;

  bool get isVerified => trustState == ContactTrustState.verified;

  bool get isMutual => directTrustState == DirectConversationTrustState.mutual;

  bool get canNotifyAgainToday => !dailyNoticeQuotaUsed;

  bool get canInvite => isSavedContact && isVerified && !isBlocked;

  bool get canUseAuthenticatedProfile =>
      isVerified && !isBlocked && authenticatedProfile != null;

  String get presentationName =>
      canUseAuthenticatedProfile ? authenticatedProfile!.displayName : username;

  String presentationNameOr(String unknownName) {
    final name = presentationName;
    return name.isEmpty ? unknownName : name;
  }

  int? get authenticatedAvatarSeed =>
      canUseAuthenticatedProfile ? authenticatedProfile!.avatarSeed : null;

  bool get sensitiveActionsBlocked => !isVerified;
}

final class DirectoryPage {
  const DirectoryPage({
    required this.contacts,
    required this.offset,
    required this.hasMore,
    required this.offline,
  });

  final List<ContactProjection> contacts;
  final int offset;
  final bool hasMore;
  final bool offline;
}

final class ContactTrustRecord {
  ContactTrustRecord({
    required this.userId,
    required this.state,
    this.identity,
    Uint8List? confirmedMasterPublic,
    this.attestation,
    this.etag,
    this.peerStateEtag,
    this.identityEtag,
    this.logHeadSequence,
    Uint8List? logHeadHash,
  }) : confirmedMasterPublic = confirmedMasterPublic == null
           ? null
           : Uint8List.fromList(confirmedMasterPublic),
       logHeadHash = logHeadHash == null
           ? null
           : Uint8List.fromList(logHeadHash);

  final String userId;
  final ContactTrustState state;
  final PeerIdentityPublic? identity;
  final Uint8List? confirmedMasterPublic;
  final UserSigningAttestation? attestation;

  /// The device-list route's `ETag` for the stored devices and log head.
  final String? etag;

  /// `POST /api/v1/peers`'s tag for the stored identity, devices and log head.
  ///
  /// Not the device list's [etag] and not the identity read's [identityEtag]:
  /// each route derives its own tag from its own inputs, so each tag goes back
  /// only to the route that issued it.
  final String? peerStateEtag;

  /// The identity read's `ETag` for the stored [identity].
  ///
  /// It covers the four public byte fields and the version and nothing else,
  /// so it is the same value whichever route delivered those bytes: the
  /// batched answer carries it inside its identity, beside its own tag.
  final String? identityEtag;
  final int? logHeadSequence;
  final Uint8List? logHeadHash;

  bool get isSensitiveActionAllowed => state == ContactTrustState.verified;

  ContactTrustRecord copyWith({
    ContactTrustState? state,
    PeerIdentityPublic? identity,
    Uint8List? confirmedMasterPublic,
    UserSigningAttestation? attestation,
    String? etag,
    String? peerStateEtag,
    String? identityEtag,
    int? logHeadSequence,
    Uint8List? logHeadHash,
  }) => ContactTrustRecord(
    userId: userId,
    state: state ?? this.state,
    identity: identity ?? this.identity,
    confirmedMasterPublic: confirmedMasterPublic ?? this.confirmedMasterPublic,
    attestation: attestation ?? this.attestation,
    etag: etag ?? this.etag,
    peerStateEtag: peerStateEtag ?? this.peerStateEtag,
    identityEtag: identityEtag ?? this.identityEtag,
    logHeadSequence: logHeadSequence ?? this.logHeadSequence,
    logHeadHash: logHeadHash ?? this.logHeadHash,
  );
}

final class LocalAccountIdentity {
  const LocalAccountIdentity({
    required this.userId,
    required this.deviceId,
    required this.username,
    required this.identityPackage,
  });

  final String userId;
  final String deviceId;
  final String username;
  final IdentityKeyPackage identityPackage;
}

final class ProfileCiphertext {
  ProfileCiphertext({required Uint8List blob, required this.version})
    : blob = Uint8List.fromList(blob);

  final Uint8List blob;
  final int version;
}

final class ProfileKeyMaterial {
  ProfileKeyMaterial(Uint8List bytes) : bytes = Uint8List.fromList(bytes);

  final Uint8List bytes;
}

final class OpenedProfile {
  const OpenedProfile({
    required this.draft,
    required this.authorUserId,
    required this.authorDeviceId,
    required this.revision,
    this.recordHash,
  });

  final ProfileDraft draft;
  final String authorUserId;
  final String authorDeviceId;
  final int revision;
  final Uint8List? recordHash;
}

/// What `GET /api/v1/users/{user_id}/identity` answered.
sealed class PeerIdentityRefresh {
  const PeerIdentityRefresh();
}

/// `304`: the tag the request carried still holds, so the identity is the one
/// stored beside that tag.
final class PeerIdentityNotModified extends PeerIdentityRefresh {
  const PeerIdentityNotModified();
}

/// `200`: the published identity, and the route's tag for it.
final class PeerIdentityUpdated extends PeerIdentityRefresh {
  const PeerIdentityUpdated({required this.identity, required this.etag});

  final PeerIdentityPublic identity;
  final String etag;
}

sealed class PeerDeviceRefresh {
  const PeerDeviceRefresh();
}

final class PeerDevicesNotModified extends PeerDeviceRefresh {
  const PeerDevicesNotModified();
}

final class PeerDevicesUpdated extends PeerDeviceRefresh {
  const PeerDevicesUpdated({
    required this.devices,
    required this.etag,
    required this.logHeadSequence,
  });

  final List<PeerPublicDevice> devices;
  final String etag;
  final int? logHeadSequence;
}

/// One peer named in a `POST /api/v1/peers` request.
final class PeerStateQuery {
  const PeerStateQuery({required this.userId, this.etag});

  final String userId;

  /// The tag this route gave for [userId] before, which is what lets it answer
  /// [PeerStateUnchanged].
  final String? etag;
}

/// What `POST /api/v1/peers` said about one peer.
sealed class PeerStateRead {
  const PeerStateRead();
}

/// The tag the request carried still holds: the identity, the live devices,
/// their bundle versions and the log head are as this client last read them
/// with it.
final class PeerStateUnchanged extends PeerStateRead {
  const PeerStateUnchanged({required this.etag});

  final String etag;
}

/// A peer's whole state: the bytes the per-user identity read and device-list
/// read serve, under this route's own tag.
final class PeerStateUpdated extends PeerStateRead {
  const PeerStateUpdated({
    required this.identity,
    required this.identityEtag,
    required this.devices,
    required this.logHeadSequence,
    required this.etag,
  });

  /// Null when the peer has published none.
  final PeerIdentityPublic? identity;

  /// The identity read's own tag for [identity], served inside it, and null
  /// exactly when [identity] is. It is not [etag].
  final String? identityEtag;
  final List<PeerPublicDevice> devices;
  final int? logHeadSequence;

  /// This route's tag for the whole answer.
  final String etag;
}

/// Left out of the answer: the user does not exist, is not activated or was
/// deactivated, and the route does not say which.
final class PeerStateAbsent extends PeerStateRead {
  const PeerStateAbsent();
}

final class PeerDeviceLogPage {
  const PeerDeviceLogPage({
    required this.records,
    required this.hasMore,
    required this.headSequence,
  });

  final List<PeerDeviceLogRecord> records;
  final bool hasMore;
  final int? headSequence;
}

final class PeerDeviceLogRecord {
  PeerDeviceLogRecord({required this.sequence, required Uint8List blob})
    : blob = Uint8List.fromList(blob);

  final int sequence;
  final Uint8List blob;
}

final class AuthenticatedPeer {
  const AuthenticatedPeer({
    required this.trust,
    required this.devices,
    required this.claimedBundles,
  });

  final ContactTrustRecord trust;
  final List<PeerPublicDevice> devices;
  final List<ClaimedPrekeyBundle> claimedBundles;

  bool get canPerformSensitiveActions =>
      trust.isSensitiveActionAllowed && claimedBundles.length == devices.length;
}

final class PlaceholderAvatarStyle {
  const PlaceholderAvatarStyle({
    required this.initials,
    required this.paletteIndex,
  });

  factory PlaceholderAvatarStyle.fromUsername(
    String username, {
    String? placeholderUserId,
  }) {
    final normalized = username.trim().toLowerCase();
    final seed = normalized.isEmpty ? placeholderUserId ?? '' : normalized;
    var hash = 0x811c9dc5;
    for (final byte in 'chat:v1:placeholder-avatar:$seed'.codeUnits) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    final parts = normalized
        .split(RegExp(r'[_\s]+'))
        .where((part) => part.isNotEmpty)
        .toList(growable: false);
    final initials = parts.isEmpty
        ? '?'
        : parts.length == 1
        ? parts.first.characters.take(2).join().toUpperCase()
        : '${parts.first.characters.first}${parts.last.characters.first}'
              .toUpperCase();
    return PlaceholderAvatarStyle(initials: initials, paletteIndex: hash % 8);
  }

  final String initials;
  final int paletteIndex;
}

extension _CodePointCharacters on String {
  Iterable<String> get characters sync* {
    for (final rune in runes) {
      yield String.fromCharCode(rune);
    }
  }
}
