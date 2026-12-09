import 'dart:typed_data';

import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/domain/contact_search.dart';

/// Stages the control record in the same transaction as its local mutation.
abstract interface class ContactSyncWritePort {
  Future<Result<void>> write(
    Future<Result<ContactControlPayload?>> Function() mutation, {
    bool Function()? isSessionActive,
  });
}

final class ContactManagementService {
  const ContactManagementService({
    required this.local,
    required this.sync,
    required this.userId,
    required this.deviceId,
    this.onAudienceRevoked,
    this.onPeerEligible,
    this.isSessionActive,
  });

  final ContactLocalPort local;
  final ContactSyncWritePort sync;
  final String userId;
  final String deviceId;
  final Future<Result<void>> Function()? onAudienceRevoked;
  final Future<Result<void>> Function(String userId)? onPeerEligible;
  final bool Function()? isSessionActive;

  static const _ineligible = SecurityFailure(SecurityFailureKind.policyBlocked);

  /// Confirms a locally known identity, then saves it using the same register
  /// and own-device sync as an exact lookup result.
  Future<Result<void>> addMutualContact({
    required String userId,
    required Future<bool> Function() confirm,
  }) async {
    final peer = userId.toLowerCase();
    final sessionActive = isSessionActive;
    if (sessionActive == null || !sessionActive()) {
      return const Result.failure(_ineligible);
    }
    final intended = await _mutualIdentity(peer);
    if (intended == null || !sessionActive()) {
      return const Result.failure(_ineligible);
    }
    if (!await confirm()) return const Result.success(null);

    var added = false;
    final saved = await sync.write(() async {
      final current = await _mutualIdentity(peer);
      if (current == null ||
          !_sameKey(current.ownerMaster, intended.ownerMaster) ||
          !_sameKey(current.peerMaster, intended.peerMaster)) {
        return const Result.failure(_ineligible);
      }
      if ((await local.readContactEntry(peer))?.present ?? false) {
        return const Result.success(null);
      }
      final username = await local.readKnownContactUsername(peer);
      final result = await local.saveLocalContact(
        userId: peer,
        username: username,
        ownUserId: this.userId,
        localDeviceId: deviceId,
      );
      return result.fold(
        onSuccess: (record) {
          added = true;
          return Result.success(ContactEntries([record]));
        },
        onFailure: Result.failure,
      );
    }, isSessionActive: sessionActive);
    if (saved is Success<void> && added && sessionActive()) {
      await _bestEffortGrantPeer(peer);
    }
    return saved;
  }

  Future<({Uint8List ownerMaster, Uint8List peerMaster})?> _mutualIdentity(
    String peer,
  ) async {
    if (peer == userId.toLowerCase()) return null;
    final owner = await local.readLocalIdentity();
    if (owner is! Success<LocalAccountIdentity> ||
        owner.value.userId.toLowerCase() != userId.toLowerCase() ||
        owner.value.deviceId.toLowerCase() != deviceId.toLowerCase()) {
      return null;
    }
    final trust = await local.readTrust(peer);
    final peerMaster = trust is Success<ContactTrustRecord?>
        ? trust.value?.identity?.masterPublic
        : null;
    // The derived state reads the current block record, verified identity,
    // own attestation and authenticated claim (or carried-over confirmation).
    if (peerMaster == null ||
        await local.readDirectConversationTrustState(peer) !=
            DirectConversationTrustState.mutual) {
      return null;
    }
    return (
      ownerMaster: Uint8List.fromList(owner.value.identityPackage.masterPub),
      peerMaster: Uint8List.fromList(peerMaster),
    );
  }

  static bool _sameKey(Uint8List left, Uint8List right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }

  Future<Result<void>> addContact({
    required String userId,
    required String? username,
  }) async {
    final saved = await sync.write(
      () async =>
          (await local.saveLocalContact(
            userId: userId,
            username: username,
            ownUserId: this.userId,
            localDeviceId: deviceId,
          )).fold(
            onSuccess: (record) => Result.success(ContactEntries([record])),
            onFailure: Result.failure,
          ),
    );
    if (saved is Success<void>) {
      await _bestEffortGrantPeer(userId);
    }
    return saved;
  }

  Future<Result<void>> removeContact({required String userId}) async {
    final removed = await sync.write(
      () async =>
          (await local.removeLocalContact(
            userId: userId,
            ownUserId: this.userId,
            localDeviceId: deviceId,
          )).fold(
            onSuccess: (record) => Result.success(ContactEntries([record])),
            onFailure: Result.failure,
          ),
    );
    if (removed is Success<void>) {
      // Transient/offline failures durably record `pendingRotation` inside
      // OwnProfileStates so local removal still succeeds offline (§7.4).
      await _bestEffortRotate();
    }
    return removed;
  }

  Future<Result<void>> setBlocked({
    required String userId,
    required bool blocked,
  }) async {
    final updated = await sync.write(
      () async =>
          (await local.setLocalBlock(
            userId: userId,
            blocked: blocked,
            ownUserId: this.userId,
            localDeviceId: deviceId,
          )).fold(
            onSuccess: (record) => Result.success(BlockedPeers([record])),
            onFailure: Result.failure,
          ),
    );
    if (updated is Success<void>) {
      if (blocked) {
        await _bestEffortRotate();
      } else {
        await _bestEffortGrantPeer(userId);
      }
    }
    return updated;
  }

  Future<void> _bestEffortRotate() async {
    try {
      await onAudienceRevoked?.call();
    } on Object {
      // Rotation state remains durable via pendingRotation when available.
    }
  }

  Future<void> _bestEffortGrantPeer(String peerUserId) async {
    try {
      await onPeerEligible?.call(peerUserId);
    } on Object {
      // Periodic reconciliation retries eligible grants without version bump.
    }
  }
}

final class DirectoryService {
  const DirectoryService({required this.remote, required this.local});

  static const maximumPageSize = 50;

  final UserLookupRemotePort remote;
  final ContactLocalPort local;

  /// Looks up one exact username on explicit user request.
  ///
  /// A lookup result is only a claim of the server until the user verifies
  /// the peer's safety number out of band (`CLIENT_CONTRACT.md` §P).
  Future<Result<DirectoryUser>> lookupByUsername(String username) async {
    final normalized = ContactUsernamePolicy.normalize(username);
    if (!ContactUsernamePolicy.isValid(normalized)) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    return remote.lookupUsername(normalized);
  }

  Stream<DirectoryPage> watch({
    required String ownUserId,
    required String query,
    required int pageSize,
  }) {
    final bounded = pageSize.clamp(1, maximumPageSize);
    final normalized = query.trim().toLowerCase();
    return local.watchContacts(ownUserId: ownUserId).map((contacts) {
      final matching = normalized.isEmpty
          ? contacts
          : contacts
                .where((contact) => contactMatchesSearch(contact, normalized))
                .toList(growable: false);
      return DirectoryPage(
        contacts: matching.take(bounded).toList(growable: false),
        offset: 0,
        hasMore: matching.length > bounded,
        offline: false,
      );
    });
  }

  DirectoryPage page({
    required List<ContactProjection> contacts,
    required int offset,
    required int pageSize,
    required bool offline,
  }) {
    final bounded = pageSize.clamp(1, maximumPageSize);
    final start = offset.clamp(0, contacts.length);
    final end = (start + bounded).clamp(start, contacts.length);
    return DirectoryPage(
      contacts: contacts.sublist(0, end),
      offset: end,
      hasMore: end < contacts.length,
      offline: offline,
    );
  }
}

final class ProfileService {
  const ProfileService({
    required this.remote,
    required this.local,
    required this.authentication,
    required this.protection,
    required this.keyDistribution,
  });

  final ProfileRemotePort remote;
  final ContactLocalPort local;
  final PeerAuthenticationService authentication;
  final ProfileProtectionPort protection;
  final ProfileKeyDistributionPort keyDistribution;

  Future<Result<AuthenticatedProfile?>> refreshPeer(String userId) async {
    var isOwn = false;
    try {
      final localIdentity = await local.readLocalIdentity();
      if (localIdentity case Success(:final value)) {
        isOwn = value.userId.toLowerCase() == userId.toLowerCase();
      }
    } on Object {
      isOwn = false;
    }
    final authenticated = await authentication.refreshPeer(
      userId: userId,
      requirePrekeys: false,
    );
    if (authenticated case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final peer = (authenticated as Success<AuthenticatedPeer>).value;
    final ownIdentityAuthenticated =
        isOwn &&
        peer.trust.identity != null &&
        peer.trust.state == ContactTrustState.unverified;
    if (!peer.trust.isSensitiveActionAllowed && !ownIdentityAuthenticated) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    final fetched = isOwn
        ? await remote.fetchOwnProfile()
        : await remote.fetchProfile(userId: userId);
    if (fetched case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final ciphertext = (fetched as Success<ProfileCiphertext?>).value;
    if (ciphertext == null) {
      return const Result.success(null);
    }
    final keyResult = await keyDistribution.receive(
      ownerUserId: userId,
      profileVersion: ciphertext.version,
    );
    if (keyResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final key = (keyResult as Success<ProfileKeyMaterial?>).value;
    if (key == null) {
      // A newer version may arrive before its key. Keep the authenticated row.
      return local.retainLiveProfile(userId, {
        for (final device in peer.devices)
          if (!device.isUnsigned) device.deviceId,
      });
    }
    final List<ProfileSigner> signers;
    try {
      signers = [
        for (final device in peer.devices)
          if (!device.isUnsigned)
            ProfileSigner(
              deviceId: protocolUuidBytes(device.deviceId),
              signingPublic: device.identityPublic.sublist(0, 32),
            ),
      ];
    } on FormatException {
      await local.writeProfile(userId, ciphertext, null);
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final opened = await protection.open(
      ciphertext: ciphertext,
      key: key,
      ownerUserId: userId,
      liveSigners: signers,
    );
    if (opened case FailureResult(failure: final failure)) {
      await local.writeProfile(userId, ciphertext, null);
      return Result.failure(failure);
    }
    final profile = (opened as Success<OpenedProfile>).value;
    final liveSigner = peer.devices.any(
      (device) =>
          !device.isUnsigned &&
          device.deviceId.toLowerCase() == profile.authorDeviceId.toLowerCase(),
    );
    if (profile.authorUserId.toLowerCase() != userId.toLowerCase() ||
        profile.revision != ciphertext.version ||
        !liveSigner) {
      await local.writeProfile(userId, ciphertext, null);
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final authenticatedProfile = AuthenticatedProfile(
      displayName: profile.draft.displayName,
      avatarSeed: profile.draft.avatarSeed,
      version: profile.revision,
      authorDeviceId: profile.authorDeviceId,
    );
    final stored = await local.writeProfile(
      userId,
      ciphertext,
      authenticatedProfile,
    );
    return stored.fold(
      onSuccess: (_) => Result.success(authenticatedProfile),
      onFailure: Result.failure,
    );
  }

  Future<Result<AuthenticatedProfile>> publishOwn(ProfileDraft draft) async {
    if (!draft.isValid) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final accountResult = await local.readLocalIdentity();
    if (accountResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final account = (accountResult as Success<LocalAccountIdentity>).value;
    var current = await remote.fetchOwnProfile();
    if (current case FailureResult(
      failure: BackendFailure(code: BackendFailureCode.notFound),
    )) {
      current = const Result.success(null);
    }
    if (current case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final latest = (current as Success<ProfileCiphertext?>).value;
    var revision = (latest?.version ?? 0) + 1;
    Uint8List? previousHash;
    if (latest != null) {
      previousHash = await _tryOpenRecordHash(
        account: account,
        ciphertext: latest,
      );
    }
    for (var attempt = 0; attempt <= 3; attempt += 1) {
      final sealed = await protection.seal(
        profile: draft,
        authorUserId: account.userId,
        authorDeviceId: account.deviceId,
        revision: revision,
        previousHash: previousHash,
      );
      if (sealed case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final (
        ciphertext,
        key,
        recordHash,
      ) = (sealed
              as Success<(ProfileCiphertext, ProfileKeyMaterial, Uint8List)>)
          .value;
      final published = await remote.publishOwnProfile(ciphertext);
      if (published case FailureResult(
        failure: BackendFailure(code: BackendFailureCode.staleVersion),
      )) {
        if (attempt == 3) return Result.failure(published.failure);
        final fetched = await remote.fetchOwnProfile();
        if (fetched case FailureResult(:final failure)) {
          return Result.failure(failure);
        }
        final winner = (fetched as Success<ProfileCiphertext?>).value;
        if (winner == null || winner.version < revision) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
        revision = winner.version + 1;
        previousHash = await _tryOpenRecordHash(
          account: account,
          ciphertext: winner,
        );
        continue;
      }
      if (published case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      return _commitPublishedProfile(
        account: account,
        revision: revision,
        ciphertext: ciphertext,
        key: key,
        draft: draft,
        recordHash: recordHash,
      );
    }
    return const Result.failure(
      BackendFailure(BackendFailureCode.staleVersion),
    );
  }

  /// Rotates own profile key on audience revocation (§7.4), preserving the
  /// unchanged draft and chaining `previousHash` from the opened remote head.
  Future<Result<AuthenticatedProfile?>> rotateOwn() async {
    final accountResult = await local.readLocalIdentity();
    if (accountResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final account = (accountResult as Success<LocalAccountIdentity>).value;
    var fetched = await remote.fetchOwnProfile();
    if (fetched case FailureResult(
      failure: BackendFailure(code: BackendFailureCode.notFound),
    )) {
      fetched = const Result.success(null);
    }
    if (fetched case FailureResult(failure: final failure)) {
      await _markPendingRotation();
      return Result.failure(failure);
    }
    var latest = (fetched as Success<ProfileCiphertext?>).value;
    if (latest == null) {
      await _clearPendingRotation();
      return const Result.success(null);
    }

    for (var attempt = 0; attempt <= 3; attempt += 1) {
      final targetVersion = latest!.version + 1;
      final keyResult = await keyDistribution.receive(
        ownerUserId: account.userId,
        profileVersion: latest.version,
      );
      if (keyResult case FailureResult(failure: final failure)) {
        await _markPendingRotation(targetVersion: targetVersion);
        return Result.failure(failure);
      }
      final heldKey = (keyResult as Success<ProfileKeyMaterial?>).value;
      if (heldKey == null) {
        await _markPendingRotation(targetVersion: targetVersion);
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        );
      }
      final openedResult = await _openOwnProfile(
        account: account,
        ciphertext: latest,
        key: heldKey,
      );
      if (openedResult case FailureResult(failure: final failure)) {
        await _markPendingRotation(targetVersion: targetVersion);
        return Result.failure(failure);
      }
      final opened = (openedResult as Success<OpenedProfile>).value;
      final sealed = await protection.seal(
        profile: opened.draft,
        authorUserId: account.userId,
        authorDeviceId: account.deviceId,
        revision: targetVersion,
        previousHash: opened.recordHash,
      );
      if (sealed case FailureResult(failure: final failure)) {
        await _markPendingRotation(targetVersion: targetVersion);
        return Result.failure(failure);
      }
      final (
        ciphertext,
        nextKey,
        recordHash,
      ) = (sealed
              as Success<(ProfileCiphertext, ProfileKeyMaterial, Uint8List)>)
          .value;
      final published = await remote.publishOwnProfile(ciphertext);
      if (published case FailureResult(
        failure: BackendFailure(code: BackendFailureCode.staleVersion),
      )) {
        if (attempt == 3) {
          await _markPendingRotation(targetVersion: targetVersion);
          return Result.failure(published.failure);
        }
        final refetched = await remote.fetchOwnProfile();
        if (refetched case FailureResult(:final failure)) {
          await _markPendingRotation(targetVersion: targetVersion);
          return Result.failure(failure);
        }
        final winner = (refetched as Success<ProfileCiphertext?>).value;
        if (winner == null || winner.version < targetVersion) {
          await _markPendingRotation(targetVersion: targetVersion);
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
        latest = winner;
        continue;
      }
      if (published case FailureResult(failure: final failure)) {
        await _markPendingRotation(targetVersion: targetVersion);
        return Result.failure(failure);
      }
      return _commitPublishedProfile(
        account: account,
        revision: targetVersion,
        ciphertext: ciphertext,
        key: nextKey,
        draft: opened.draft,
        recordHash: recordHash,
      );
    }
    await _markPendingRotation();
    return const Result.failure(
      BackendFailure(BackendFailureCode.staleVersion),
    );
  }

  Future<Uint8List?> _tryOpenRecordHash({
    required LocalAccountIdentity account,
    required ProfileCiphertext ciphertext,
  }) async {
    final keyResult = await keyDistribution.receive(
      ownerUserId: account.userId,
      profileVersion: ciphertext.version,
    );
    if (keyResult case Success(value: final key?)) {
      final opened = await _openOwnProfile(
        account: account,
        ciphertext: ciphertext,
        key: key,
      );
      if (opened case Success(:final value)) {
        return value.recordHash;
      }
    }
    return null;
  }

  Future<Result<OpenedProfile>> _openOwnProfile({
    required LocalAccountIdentity account,
    required ProfileCiphertext ciphertext,
    required ProfileKeyMaterial key,
  }) async {
    final authenticated = await authentication.refreshPeer(
      userId: account.userId,
      requirePrekeys: false,
    );
    if (authenticated case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final ownPeer = (authenticated as Success<AuthenticatedPeer>).value;
    final List<ProfileSigner> signers;
    try {
      signers = [
        for (final device in ownPeer.devices)
          if (!device.isUnsigned)
            ProfileSigner(
              deviceId: protocolUuidBytes(device.deviceId),
              signingPublic: device.identityPublic.sublist(0, 32),
            ),
      ];
    } on FormatException {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    if (signers.isEmpty) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final opened = await protection.open(
      ciphertext: ciphertext,
      ownerUserId: account.userId,
      liveSigners: signers,
      key: key,
    );
    if (opened case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final profile = (opened as Success<OpenedProfile>).value;
    final liveSigner = ownPeer.devices.any(
      (device) =>
          !device.isUnsigned &&
          device.deviceId.toLowerCase() == profile.authorDeviceId.toLowerCase(),
    );
    if (profile.authorUserId.toLowerCase() != account.userId.toLowerCase() ||
        profile.revision != ciphertext.version ||
        !liveSigner) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    return Result.success(profile);
  }

  Future<Result<AuthenticatedProfile>> _commitPublishedProfile({
    required LocalAccountIdentity account,
    required int revision,
    required ProfileCiphertext ciphertext,
    required ProfileKeyMaterial key,
    required ProfileDraft draft,
    required Uint8List recordHash,
  }) async {
    final distributed = await keyDistribution.publish(
      ownerUserId: account.userId,
      profileVersion: revision,
      key: key,
      recordHash: recordHash,
      draft: draft,
    );
    if (distributed case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final profile = AuthenticatedProfile(
      displayName: draft.trimmedName,
      avatarSeed: draft.avatarSeed,
      version: revision,
      authorDeviceId: account.deviceId,
    );
    final stored = await local.writeProfile(
      account.userId,
      ciphertext,
      profile,
    );
    return stored.fold(
      onSuccess: (_) => Result.success(profile),
      onFailure: Result.failure,
    );
  }

  Future<void> _markPendingRotation({int? targetVersion}) async {
    if (keyDistribution case final ProfileRotationStatePort rotation) {
      await rotation.markPendingRotation(targetVersion: targetVersion);
    }
  }

  Future<void> _clearPendingRotation() async {
    if (keyDistribution case final ProfileRotationStatePort rotation) {
      await rotation.clearPendingRotation();
    }
  }
}

final class AccountDiscoverabilityService {
  const AccountDiscoverabilityService({required this.remote});

  final AccountDiscoverabilityRemotePort remote;

  Future<Result<bool>> fetchDiscoverability() => remote.fetchDiscoverability();

  Future<Result<bool>> updateDiscoverability({required bool discoverable}) =>
      remote.updateDiscoverability(discoverable: discoverable);
}
