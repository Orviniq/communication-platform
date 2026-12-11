import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';

abstract interface class UserLookupRemotePort implements Port {
  Future<Result<DirectoryUser>> lookupUsername(String username);
}

abstract interface class AccountDiscoverabilityRemotePort implements Port {
  Future<Result<bool>> fetchDiscoverability();

  Future<Result<bool>> updateDiscoverability({required bool discoverable});
}

abstract interface class ProfileRemotePort implements Port {
  Future<Result<ProfileCiphertext?>> fetchProfile({required String userId});

  Future<Result<ProfileCiphertext?>> fetchOwnProfile();

  Future<Result<void>> publishOwnProfile(ProfileCiphertext profile);
}

/// What the server says about a peer now.
///
/// Every call is a request. Nothing may stand between this port and the
/// server to answer one from memory: a send verifies the state its recipients
/// hold at that moment, and a remembered answer is state this client did not
/// check again. What a repeat read may save is the body, through the tag the
/// stored state was read with, and never the request.
abstract interface class PeerIdentityRemotePort implements Port {
  /// Reads [userId]'s published identity, sending [etag] as `If-None-Match`.
  ///
  /// An identity that was never published is `404 not_found` whatever [etag]
  /// holds: there is no tag for a row that does not exist, so that answer is
  /// never [PeerIdentityNotModified].
  Future<Result<PeerIdentityRefresh>> fetchIdentity({
    required String userId,
    String? etag,
  });

  Future<Result<PeerDeviceRefresh>> fetchDevices({
    required String userId,
    String? etag,
  });

  Future<Result<List<ClaimedPrekeyBundle>>> claimPrekeyBundles({
    required String userId,
    required List<String> deviceIds,
  });

  Future<Result<PeerDeviceLogPage>> fetchDeviceLog({
    required String userId,
    int? after,
  });

  /// Reads the identity, live devices and log head of every peer in [peers]
  /// through `POST /api/v1/peers`, in as few calls as its 64-peer ceiling
  /// allows.
  ///
  /// Every queried user has an entry, keyed as it was asked. A user the route
  /// left out is [PeerStateAbsent].
  Future<Result<Map<String, PeerStateRead>>> fetchPeerStates(
    List<PeerStateQuery> peers,
  );
}

abstract interface class ContactLocalPort implements Port {
  Stream<List<ContactProjection>> watchContacts({required String ownUserId});

  Stream<ContactProjection?> watchContact(String userId);

  Stream<Map<String, String>> watchCoMemberNames();

  Stream<List<ContactProjection>> watchMemberContacts(Set<String> userIds);

  Future<List<ContactEntryRecord>> readAllContactEntries();

  Future<List<BlockedPeerRecord>> readAllBlockedPeers();

  Future<ContactEntryRecord?> readContactEntry(String userId);

  /// Returns a locally retained username bound to this account ID.
  Future<String?> readKnownContactUsername(String userId);

  Future<BlockedPeerRecord?> readBlockedPeer(String userId);

  Future<Result<ContactEntryRecord>> saveLocalContact({
    required String userId,
    required String? username,
    required String localDeviceId,
    required String ownUserId,
  });

  Future<Result<ContactEntryRecord>> removeLocalContact({
    required String userId,
    required String localDeviceId,
    required String ownUserId,
  });

  Future<Result<BlockedPeerRecord>> setLocalBlock({
    required String userId,
    required bool blocked,
    required String localDeviceId,
    required String ownUserId,
  });

  Future<void> applyContactEntryRecordsInsideTransaction(
    List<ContactEntryRecord> records, {
    required String ownUserId,
  });

  Future<void> applyBlockedPeerRecordsInsideTransaction(
    List<BlockedPeerRecord> records, {
    required String ownUserId,
  });

  Future<void> pruneCoMemberNames({String? ownUserId});

  Future<Result<ContactTrustRecord?>> readTrust(String userId);

  Future<Result<bool>> hasAnyDeviceLogFork();

  Future<Result<void>> writeTrust(ContactTrustRecord trust);

  Future<Result<List<PeerPublicDevice>>> readDevices(String userId);

  Future<Result<void>> replaceDevices(
    String userId,
    List<PeerPublicDevice> devices,
  );

  Future<Result<void>> appendVerifiedLogRecords(
    String userId,
    List<VerifiedDeviceLogRecord> records,
  );

  /// Returns the last authenticated projection if its author is still live.
  Future<Result<AuthenticatedProfile?>> retainLiveProfile(
    String userId,
    Set<String> liveDeviceIds,
  );

  Future<Result<void>> writeProfile(
    String userId,
    ProfileCiphertext ciphertext,
    AuthenticatedProfile? authenticated,
  );

  Future<Result<LocalAccountIdentity>> readLocalIdentity();

  Future<PeerVerificationClaim?> readVerificationClaim(String peerUserId);

  Future<List<PeerVerificationClaim>> readAllVerificationClaims();

  Stream<PeerVerificationClaim?> watchVerificationClaim(String peerUserId);

  Stream<List<PeerVerificationClaim>> watchAllVerificationClaims();

  Future<void> storeVerificationClaim(PeerVerificationClaim claim);

  Future<void> storeVerificationClaimInsideTransaction(
    PeerVerificationClaim claim,
  );

  Future<int> pruneExpiredUnauthenticatedClaims({int? nowMs});

  Future<void> deleteVerificationClaim(String peerUserId);

  Future<void> deleteVerificationClaimInsideTransaction(String peerUserId);

  Future<CarriedOverConfirmation?> readCarriedOverConfirmation(
    String peerUserId,
  );

  Future<List<CarriedOverConfirmation>> readAllCarriedOverConfirmations();

  Future<void> storeCarriedOverConfirmations(
    List<CarriedOverConfirmation> confirmations,
  );

  Future<void> storeCarriedOverConfirmationsInsideTransaction(
    List<CarriedOverConfirmation> confirmations,
  );

  Future<void> deleteCarriedOverConfirmation(String peerUserId);

  Future<void> deleteCarriedOverConfirmationInsideTransaction(
    String peerUserId,
  );

  Future<PeerNoticeState?> readPeerNoticeState(String peerUserId);

  Future<void> recordDailyNoticeSent({
    required String peerUserId,
    required int utcDay,
  });

  Future<void> recordProtocolNoticeVersion({
    required String peerUserId,
    required int version,
  });

  Future<void> recordProtocolNoticeInsideTransaction({
    required String peerUserId,
    required int version,
  });

  Future<DirectConversationTrustState> readDirectConversationTrustState(
    String peerUserId,
  );

  Future<List<String>> readAwaitingPeerUserIds();

  Future<void> clearVerificationClaimReplyRequested({
    required String peerUserId,
    required Uint8List rawNoticeBytes,
    String? subjectUserId,
  });

  Future<Result<PendingInitialVerificationNotice?>>
  writeVerifiedTrustWithInitialNotice({
    required ContactTrustRecord trust,
    String? operationId,
    String? eventId,
  });

  Future<PendingInitialVerificationNotice?>
  readPendingInitialVerificationNotice(String peerUserId);

  Future<List<PendingInitialVerificationNotice>>
  readAllPendingInitialVerificationNotices();

  Future<Result<void>> updatePendingInitialVerificationNoticeOperation({
    required String peerUserId,
    required String operationId,
    required String eventId,
    required Uint8List confirmedMasterPublic,
  });

  Future<void> clearPendingInitialVerificationNotice({
    required String peerUserId,
    String? operationId,
    Uint8List? confirmedMasterPublic,
  });

  Future<List<ContactTrustRecord>> readAllTrustRecords();

  Future<void> applyOwnDeviceVerificationInsideTransaction({
    required ContactTrustRecord trust,
    List<PeerPublicDevice>? devices,
    List<VerifiedDeviceLogRecord>? logRecords,
  });
}

final class PreparedOwnDeviceVerification {
  const PreparedOwnDeviceVerification({
    required this.trust,
    this.releaseHeldEnvelopesForUserId,
  });

  final ContactTrustRecord trust;
  final String? releaseHeldEnvelopesForUserId;
}

abstract interface class OwnDeviceVerificationPort implements Port {
  Future<Result<PreparedOwnDeviceVerification>> prepareOwnDeviceVerification({
    required MasterVerificationNoticeRecord record,
  });
}

abstract interface class PeerAuthenticationService implements Port {
  Future<Result<AuthenticatedPeer>> refreshPeer({
    required String userId,
    required bool requirePrekeys,
  });

  Future<Result<ContactTrustRecord>> confirmOutOfBand({
    required String userId,
    required Uint8List exactMasterPublic,
  });

  Future<Result<void>> sendManualVerificationNotice(String userId);

  Future<Result<SafetyFingerprint>> safetyFingerprint(String userId);
}

/// Outcome of preparing a verification notice batch through
/// [VerificationNoticeDispatchPort].
final class VerificationNoticeDispatchResult {
  const VerificationNoticeDispatchResult({required this.hasPeerTarget});

  final bool hasPeerTarget;
}

/// Dispatches an encoded `CPCTV001` kind-3 verification notice to the peer's
/// live devices and optionally this account's own other live devices in one
/// outbox batch (§5.3, §5.7).
abstract interface class VerificationNoticeDispatchPort implements Port {
  Future<Result<VerificationNoticeDispatchResult>> sendNotice({
    required String operationId,
    required String eventId,
    required String peerUserId,
    required Uint8List noticeBytes,
    required bool includeOwnDevices,
  });
}

/// Told when this account has just verified a peer out of band, after the
/// verified trust record is written (ADR-093 D16).
///
/// Best effort, and never a trust decision: whatever it starts runs the whole
/// peer verification again before it opens anything.
abstract interface class PeerVerificationObserver implements Port {
  Future<void> peerVerified(String userId);
}

/// Claims consumable prekeys only for the explicitly missing/repairing sessions.
/// The full live device list and device log are still authenticated before claim.
abstract interface class SelectivePeerPrekeyClaimPort implements Port {
  Future<Result<AuthenticatedPeer>> refreshPeerForDevices({
    required String userId,
    required List<String> deviceIds,
  });
}

/// Authenticates and returns the complete live device set without consuming keys.
abstract interface class VerifiedLiveDeviceResolverPort implements Port {
  Future<Result<AuthenticatedPeer>> resolveLiveDevices({
    required String userId,
  });

  /// [resolveLiveDevices] for each of [userIds], from one read of all of them.
  ///
  /// A failure belongs to the read itself, and nobody was verified. Otherwise
  /// every user has a result of its own, keyed as it was asked, reached in the
  /// order asked by the same checks [resolveLiveDevices] applies.
  Future<Result<Map<String, Result<AuthenticatedPeer>>>>
  resolveLiveDevicesForUsers({required List<String> userIds});
}

final class VerifiedDeviceLogRecord {
  VerifiedDeviceLogRecord({
    required this.sequence,
    required Uint8List blob,
    required Uint8List hash,
  }) : blob = Uint8List.fromList(blob),
       hash = Uint8List.fromList(hash);

  final int sequence;
  final Uint8List blob;
  final Uint8List hash;
}

abstract interface class ProfileProtectionPort implements Port {
  bool get isProductionReady;

  Future<Result<(ProfileCiphertext, ProfileKeyMaterial, Uint8List)>> seal({
    required ProfileDraft profile,
    required String authorUserId,
    required String authorDeviceId,
    required int revision,
    Uint8List? previousHash,
  });

  Future<Result<OpenedProfile>> open({
    required ProfileCiphertext ciphertext,
    required String ownerUserId,
    required List<ProfileSigner> liveSigners,
    required ProfileKeyMaterial key,
  });
}

abstract interface class ProfileKeyDistributionPort implements Port {
  bool get isProductionReady;

  Future<Result<void>> publish({
    required String ownerUserId,
    required int profileVersion,
    required ProfileKeyMaterial key,
    required ProfileDraft draft,
    required Uint8List recordHash,
  });

  Future<Result<ProfileKeyMaterial?>> receive({
    required String ownerUserId,
    required int profileVersion,
  });
}

abstract interface class ProfileRotationStatePort implements Port {
  Future<Result<void>> markPendingRotation({int? targetVersion});

  Future<Result<void>> clearPendingRotation();

  Future<Result<bool>> hasPendingRotation();

  Future<Result<void>> grantCurrentKeyToPeerIfEligible(String peerUserId);

  Future<Result<void>> reconcileGrants();
}
