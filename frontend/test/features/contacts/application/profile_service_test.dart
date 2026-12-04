import 'dart:typed_data';

import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/fake_profile_ports.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/own_live_set_fakes.dart'
    show ownIdentityPackage, ownUserId, currentDeviceId;

void main() {
  test(
    'a newer blob without a key preserves the last authenticated profile',
    () async {
      const prior = AuthenticatedProfile(
        displayName: 'Previously verified',
        avatarSeed: 2,
        version: 1,
        authorDeviceId: '10000000-0000-0000-0000-000000000001',
      );
      final local = _ProfileLocal()..storedAuthenticated = prior;
      final service = ProfileService(
        remote: _ProfileRemote()..version = 2,
        authentication: _VerifiedAuthentication(),
        local: local,
        protection: _SubstitutedProfileProtection(),
        keyDistribution: DevelopmentFakeProfileKeyDistribution(),
      );
      final result = await service.refreshPeer('peer');
      expect(
        identical((result as Success<AuthenticatedProfile?>).value, prior),
        isTrue,
      );
      expect(identical(local.storedAuthenticated, prior), isTrue);
    },
  );
  for (final conflicts in [3, 4]) {
    test(
      'publish retries three stale versions with $conflicts conflicts',
      () async {
        final remote = _ProfileRemote()..conflicts = conflicts;
        final service = ProfileService(
          remote: remote,
          authentication: _VerifiedAuthentication(),
          local: _ProfileLocal(),
          protection: DevelopmentFakeProfileProtection(),
          keyDistribution: DevelopmentFakeProfileKeyDistribution(),
        );
        final result = await service.publishOwn(
          const ProfileDraft(displayName: 'Test', avatarSeed: 1),
        );
        expect(remote.attempts, [1, 2, 3, 4]);
        expect(result is Success<AuthenticatedProfile>, conflicts == 3);
      },
    );
  }

  test(
    'profile author substitution is cached only as unauthenticated ciphertext',
    () async {
      final local = _ProfileLocal();
      final service = ProfileService(
        remote: _ProfileRemote(),
        local: local,
        authentication: _VerifiedAuthentication(),
        protection: _SubstitutedProfileProtection(),
        keyDistribution: _ProfileKeys(),
      );

      final result = await service.refreshPeer('peer');

      expect(result, isA<FailureResult<AuthenticatedProfile?>>());
      expect(local.storedCiphertext, isNotNull);
      expect(local.storedAuthenticated, isNull);
    },
  );

  test(
    'an unverified peer blocks before profile ciphertext is fetched',
    () async {
      final remote = _ProfileRemote();
      final service = ProfileService(
        remote: remote,
        local: _ProfileLocal(),
        authentication: _UnverifiedAuthentication(),
        protection: _SubstitutedProfileProtection(),
        keyDistribution: _ProfileKeys(),
      );

      final result = await service.refreshPeer('peer');

      expect(result, isA<FailureResult<AuthenticatedProfile?>>());
      expect(remote.fetchCalls, 0);
    },
  );
}

Uint8List _bytes(int length, int value) =>
    Uint8List.fromList(List<int>.filled(length, value));

final class _ProfileRemote implements ProfileRemotePort {
  var fetchCalls = 0;
  int version = 1;
  int conflicts = 0;
  final attempts = <int>[];
  @override
  Future<Result<ProfileCiphertext?>> fetchOwnProfile() async => Result.success(
    attempts.isEmpty
        ? null
        : ProfileCiphertext(blob: Uint8List(1024), version: attempts.last),
  );
  @override
  Future<Result<void>> publishOwnProfile(ProfileCiphertext profile) async {
    attempts.add(profile.version);
    if (attempts.length <= conflicts) {
      return const Result.failure(
        BackendFailure(BackendFailureCode.staleVersion),
      );
    }
    return const Result.success(null);
  }

  @override
  Future<Result<ProfileCiphertext?>> fetchProfile({
    required String userId,
  }) async {
    fetchCalls += 1;
    return Result.success(
      ProfileCiphertext(blob: Uint8List(1024), version: version),
    );
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _ProfileLocal implements ContactLocalPort {
  @override
  Future<Result<LocalAccountIdentity>> readLocalIdentity() async =>
      Result.success(
        LocalAccountIdentity(
          userId: ownUserId,
          deviceId: currentDeviceId,
          username: 'test',
          identityPackage: ownIdentityPackage(),
        ),
      );

  @override
  Future<Result<AuthenticatedProfile?>> retainLiveProfile(
    String userId,
    Set<String> liveDeviceIds,
  ) async {
    if (!liveDeviceIds.contains(storedAuthenticated?.authorDeviceId)) {
      storedAuthenticated = null;
    }
    return Result.success(storedAuthenticated);
  }

  ProfileCiphertext? storedCiphertext;
  AuthenticatedProfile? storedAuthenticated;

  @override
  Future<Result<void>> writeProfile(
    String userId,
    ProfileCiphertext ciphertext,
    AuthenticatedProfile? authenticated,
  ) async {
    storedCiphertext = ciphertext;
    storedAuthenticated = authenticated;
    return const Result.success(null);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

class _VerifiedAuthentication implements PeerAuthenticationService {
  @override
  Future<Result<AuthenticatedPeer>> refreshPeer({
    required String userId,
    required bool requirePrekeys,
  }) async => Result.success(
    AuthenticatedPeer(
      trust: ContactTrustRecord(
        userId: userId,
        state: ContactTrustState.verified,
      ),
      devices: [
        PeerPublicDevice(
          deviceId: '10000000-0000-0000-0000-000000000001',
          identityPublic: _bytes(64, 1),
          registrationId: 1,
          crossSignature: _bytes(64, 2),
          bundleVersion: 1,
        ),
      ],
      claimedBundles: const [],
    ),
  );

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnverifiedAuthentication extends _VerifiedAuthentication {
  @override
  Future<Result<AuthenticatedPeer>> refreshPeer({
    required String userId,
    required bool requirePrekeys,
  }) async {
    final verified = await super.refreshPeer(
      userId: userId,
      requirePrekeys: requirePrekeys,
    );
    final peer = (verified as Success<AuthenticatedPeer>).value;
    return Result.success(
      AuthenticatedPeer(
        trust: ContactTrustRecord(
          userId: userId,
          state: ContactTrustState.unverified,
        ),
        devices: peer.devices,
        claimedBundles: const [],
      ),
    );
  }
}

final class _SubstitutedProfileProtection implements ProfileProtectionPort {
  @override
  bool get isProductionReady => false;

  @override
  Future<Result<OpenedProfile>> open({
    required ProfileCiphertext ciphertext,
    required String ownerUserId,
    required List<ProfileSigner> liveSigners,
    required ProfileKeyMaterial key,
  }) async => const Result.success(
    OpenedProfile(
      draft: ProfileDraft(displayName: 'Mallory', avatarSeed: 4),
      authorUserId: 'attacker',
      authorDeviceId: '10000000-0000-0000-0000-000000000001',
      revision: 1,
    ),
  );

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _ProfileKeys implements ProfileKeyDistributionPort {
  @override
  bool get isProductionReady => false;

  @override
  Future<Result<ProfileKeyMaterial?>> receive({
    required String ownerUserId,
    required int profileVersion,
  }) async => Result.success(ProfileKeyMaterial(_bytes(32, 3)));

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}
