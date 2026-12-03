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
    Future<Result<ContactControlPayload>> Function() mutation,
  );
}

final class ContactManagementService {
  const ContactManagementService({
    required this.local,
    required this.sync,
    required this.userId,
    required this.deviceId,
  });

  final ContactLocalPort local;
  final ContactSyncWritePort sync;
  final String userId;
  final String deviceId;

  Future<Result<void>> addContact({
    required String userId,
    required String? username,
  }) => sync.write(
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

  Future<Result<void>> removeContact({required String userId}) => sync.write(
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

  Future<Result<void>> setBlocked({
    required String userId,
    required bool blocked,
  }) => sync.write(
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
    final authenticated = await authentication.refreshPeer(
      userId: userId,
      requirePrekeys: false,
    );
    if (authenticated case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final peer = (authenticated as Success<AuthenticatedPeer>).value;
    if (!peer.trust.isSensitiveActionAllowed) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    final fetched = await remote.fetchProfile(userId: userId);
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
          !device.isUnsigned && device.deviceId == profile.authorDeviceId,
    );
    if (profile.authorUserId != userId ||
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
    var revision =
        ((current as Success<ProfileCiphertext?>).value?.version ?? 0) + 1;
    for (var attempt = 0; attempt <= 3; attempt += 1) {
      final sealed = await protection.seal(
        profile: draft,
        authorUserId: account.userId,
        authorDeviceId: account.deviceId,
        revision: revision,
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
        final latest = await remote.fetchOwnProfile();
        if (latest case FailureResult(:final failure)) {
          return Result.failure(failure);
        }
        final winner = (latest as Success<ProfileCiphertext?>).value;
        if (winner == null || winner.version < revision) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
        revision = winner.version + 1;
        continue;
      }
      if (published case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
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
    return const Result.failure(
      BackendFailure(BackendFailureCode.staleVersion),
    );
  }
}

final class AccountDiscoverabilityService {
  const AccountDiscoverabilityService({required this.remote});

  final AccountDiscoverabilityRemotePort remote;

  Future<Result<bool>> fetchDiscoverability() => remote.fetchDiscoverability();

  Future<Result<bool>> updateDiscoverability({required bool discoverable}) =>
      remote.updateDiscoverability(discoverable: discoverable);
}
