import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/application/client_authentication_service.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/dio_contact_repository.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_sync.dart';
import 'package:communication_platform/features/contacts/infrastructure/fake_profile_ports.dart';
import 'package:communication_platform/features/contacts/infrastructure/native_profile_protection_adapter.dart';
import 'package:communication_platform/features/contacts/infrastructure/pairwise_profile_key_distribution_adapter.dart';
import 'package:communication_platform/features/networking/infrastructure/api/dio_rest_client.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/pairwise/infrastructure/pairwise_verification_notice_dispatcher.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_envelope_adapters.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final authenticatedRestClientProvider = Provider<DioRestClient>(
  (ref) => throw StateError('Authenticated REST client is not installed.'),
);

final contactRemoteProvider = Provider<DioContactRepository>(
  (ref) => DioContactRepository(
    ref.watch(authenticatedRestClientProvider),
    ref.watch(serverConfigSnapshotProvider),
  ),
);

final contactLocalProvider = FutureProvider<ContactLocalPort>((ref) async {
  final database = await ref.watch(localDatabaseProvider.future);
  return DriftContactRepository(
    database,
    crypto: ref.watch(identityCryptoProvider),
    clock: ref.watch(timeSourceProvider).now,
  );
});

typedef ContactAccountScope = ({String userId, String deviceId});

final contactSyncProvider =
    FutureProvider.family<DriftContactSync, ContactAccountScope>((
      ref,
      scope,
    ) async {
      final database = await ref.watch(localDatabaseProvider.future);
      return DriftContactSync(
        database: database,
        transport: DriftPairwiseTransportStore(
          database,
          config: ref.watch(serverConfigSnapshotProvider),
        ),
        crypto: ref.watch(contactControlCryptoProvider),
        protocol: ref.watch(applicationProtocolProvider),
        userId: scope.userId,
        deviceId: scope.deviceId,
      );
    });

final durableProfileKeyDistributionProvider =
    FutureProvider.family<
      PairwiseProfileKeyDistributionAdapter,
      ContactAccountScope
    >((ref, scope) async {
      final local = await ref.watch(contactLocalProvider.future);
      final sync = await ref.watch(contactSyncProvider(scope).future);
      return PairwiseProfileKeyDistributionAdapter(
        transport: sync.transport,
        contacts: local,
        crypto: ref.watch(profileCryptoProvider),
        protocol: ref.watch(applicationProtocolProvider),
        ownUserId: scope.userId,
        deviceId: scope.deviceId,
      );
    });

final durableProfileServiceProvider =
    FutureProvider.family<ProfileService, ContactAccountScope>((
      ref,
      scope,
    ) async {
      final local = await ref.watch(contactLocalProvider.future);
      final sync = await ref.watch(contactSyncProvider(scope).future);
      final authentication = await ref.watch(
        peerAuthenticationServiceProvider.future,
      );
      final keyDistribution = await ref.watch(
        durableProfileKeyDistributionProvider(scope).future,
      );
      return ProfileService(
        remote: ref.watch(contactRemoteProvider),
        local: local,
        authentication: authentication,
        protection: NativeProfileProtectionAdapter(
          crypto: ref.watch(profileCryptoProvider),
          transport: sync.transport,
          maxDevicesPerUser: ref
              .watch(serverConfigSnapshotProvider)
              .current
              .maxDevicesPerUser,
        ),
        keyDistribution: keyDistribution,
      );
    });

final contactManagementProvider =
    FutureProvider.family<ContactManagementService, ContactAccountScope>((
      ref,
      scope,
    ) async {
      final local = await ref.watch(contactLocalProvider.future);
      final container = ref.container;
      return ContactManagementService(
        local: local,
        sync: await ref.watch(contactSyncProvider(scope).future),
        userId: scope.userId,
        deviceId: scope.deviceId,
        onAudienceRevoked: () async {
          final service = await container.read(
            durableProfileServiceProvider(scope).future,
          );
          return service.rotateOwn();
        },
        onPeerEligible: (peerUserId) async {
          final distribution = await container.read(
            durableProfileKeyDistributionProvider(scope).future,
          );
          return distribution.grantCurrentKeyToPeerIfEligible(peerUserId);
        },
      );
    });

final sessionContactManagementProvider =
    FutureProvider<ContactManagementService>((ref) async {
      final userId = ref.watch(authenticationControllerProvider).userId;
      if (userId == null) throw StateError('Contact session unavailable.');
      final deviceId = await ref.watch(currentMessagingDeviceIdProvider.future);
      return ref.watch(
        contactManagementProvider((userId: userId, deviceId: deviceId)).future,
      );
    });

final blockedPeerIdsProvider = StreamProvider.autoDispose<Set<String>>((
  ref,
) async* {
  final database = await ref.watch(localDatabaseProvider.future);
  yield* (database.select(database.blockedPeers)
        ..where((row) => row.blocked.equals(true)))
      .watch()
      .map((rows) => {for (final row in rows) row.userId})
      .distinct(setEquals);
});

final peerVerificationClaimsProvider =
    StreamProvider.autoDispose<List<PeerVerificationClaim>>((ref) async* {
      final database = await ref.watch(localDatabaseProvider.future);
      yield* DriftContactRepository(
        database,
        crypto: ref.watch(identityCryptoProvider),
        clock: ref.watch(timeSourceProvider).now,
      ).watchAllVerificationClaims();
    });

final directPeerContactsProvider = StreamProvider.autoDispose
    .family<List<ContactProjection>, String>((ref, sortedCsvIds) async* {
      final ids = sortedCsvIds.split(',').where((id) => id.isNotEmpty).toSet();
      if (ids.isEmpty) {
        yield const <ContactProjection>[];
        return;
      }
      final local = await ref.watch(contactLocalProvider.future);
      yield* local.watchMemberContacts(ids);
    });

final profileProtectionProvider = Provider<ProfileProtectionPort>((ref) {
  final environment = ref.watch(appEnvironmentProvider);
  return environment == AppEnvironment.development
      ? DevelopmentFakeProfileProtection()
      : const UnsupportedProfileProtection();
});

final profileKeyDistributionProvider = Provider<ProfileKeyDistributionPort>((
  ref,
) {
  final environment = ref.watch(appEnvironmentProvider);
  return environment == AppEnvironment.development
      ? DevelopmentFakeProfileKeyDistribution()
      : const UnsupportedProfileKeyDistribution();
});

/// What the composed profile ports can actually do in the running build.
enum ProfilePublishing {
  /// Real profile encryption and authenticated key delivery.
  available,

  /// The development stand-in. It round-trips locally and is not cryptography.
  developmentStandIn,

  /// No adapter. Publishing fails closed and nothing a user types is sent.
  notBuilt;

  bool get canPublish => this != ProfilePublishing.notBuilt;
}

/// Read from the adapters this build actually composed, never from the
/// environment.
///
/// A second environment comparison beside the one above is how a screen ends up
/// claiming a capability the composition root did not install - which is the
/// defect ADR-044 found in the group boundary and which ADR-045 keeps out of
/// this one. Today every flavor but development resolves the unsupported
/// adapters, so a production build cannot publish a profile and says so
/// instead of failing with a generic error.
final profilePublishingProvider = Provider<ProfilePublishing>((ref) {
  final protection = ref.watch(profileProtectionProvider);
  final distribution = ref.watch(profileKeyDistributionProvider);
  if (protection is UnsupportedProfileProtection ||
      distribution is UnsupportedProfileKeyDistribution) {
    return ProfilePublishing.notBuilt;
  }
  return protection.isProductionReady && distribution.isProductionReady
      ? ProfilePublishing.available
      : ProfilePublishing.developmentStandIn;
});

final directoryServiceProvider = FutureProvider<DirectoryService>((ref) async {
  final local = await ref.watch(contactLocalProvider.future);
  return DirectoryService(
    remote: ref.watch(contactRemoteProvider),
    local: local,
  );
});

final FutureProvider<ClientAuthenticationService>
peerAuthenticationServiceProvider = FutureProvider<ClientAuthenticationService>(
  (ref) async {
    final local = await ref.watch(contactLocalProvider.future);
    // Read through the container when a verification happens, not watched
    // here: a database this provider never needed is not opened for it.
    final container = ref.container;
    return ClientAuthenticationService(
      remote: ref.watch(contactRemoteProvider),
      local: local,
      crypto: ref.watch(identityCryptoProvider),
      // A verification returns the peer's held first messages to
      // inspection (ADR-093 D16).
      verificationObserver: SyncHeldEnvelopeRelease(
        store: () async => DriftSyncStore(
          await container.read(localDatabaseProvider.future),
          config: container.read(serverConfigSnapshotProvider),
        ),
        clock: ref.watch(timeSourceProvider),
      ),
      onMutualCompleted: (peerUserId) async {
        final identity = await local.readLocalIdentity();
        if (identity case Success(:final value)) {
          final distribution = await container.read(
            durableProfileKeyDistributionProvider((
              userId: value.userId,
              deviceId: value.deviceId,
            )).future,
          );
          await distribution.grantCurrentKeyToPeerIfEligible(peerUserId);
        }
      },
      controlCrypto: ref.watch(contactControlCryptoProvider),
      applicationProtocol: ref.watch(applicationProtocolProvider),
      noticeDispatch: PairwiseVerificationNoticeDispatcher(
        coordinator: () async {
          final identity = await local.readLocalIdentity();
          return switch (identity) {
            Success(:final value) => await container.read(
              pairwiseFanoutCoordinatorProvider((
                userId: value.userId,
                deviceId: value.deviceId,
              )).future,
            ),
            FailureResult(:final failure) => throw StateError(
              'Verification identity unavailable: ${failure.runtimeType}',
            ),
          };
        },
        local: local,
      ),
      clock: ref.watch(timeSourceProvider),
    );
  },
);

final profileServiceProvider = FutureProvider<ProfileService>((ref) async {
  final local = await ref.watch(contactLocalProvider.future);
  final authentication = await ref.watch(
    peerAuthenticationServiceProvider.future,
  );
  return ProfileService(
    remote: ref.watch(contactRemoteProvider),
    local: local,
    authentication: authentication,
    protection: ref.watch(profileProtectionProvider),
    keyDistribution: ref.watch(profileKeyDistributionProvider),
  );
});

final contactListProvider = StreamProvider.autoDispose
    .family<List<ContactProjection>, String>((ref, ownUserId) async* {
      final local = await ref.watch(contactLocalProvider.future);
      yield* local.watchContacts(ownUserId: ownUserId);
    });

final contactProvider = StreamProvider.autoDispose
    .family<ContactProjection?, String>((ref, userId) async* {
      final local = await ref.watch(contactLocalProvider.future);
      yield* local.watchContact(userId);
    });

final discoverabilityRemoteProvider =
    Provider<AccountDiscoverabilityRemotePort>(
      (ref) => ref.watch(contactRemoteProvider),
    );

final discoverabilityServiceProvider = Provider<AccountDiscoverabilityService>(
  (ref) => AccountDiscoverabilityService(
    remote: ref.watch(discoverabilityRemoteProvider),
  ),
);

enum DiscoverabilityLoadStatus { unconfigured, loading, failed, ready }

final class DiscoverabilityViewState {
  const DiscoverabilityViewState._({
    required this.status,
    this.discoverable,
    this.saving = false,
    this.failure,
  });

  const DiscoverabilityViewState.unconfigured()
    : this._(status: DiscoverabilityLoadStatus.unconfigured);

  const DiscoverabilityViewState.loading()
    : this._(status: DiscoverabilityLoadStatus.loading);

  const DiscoverabilityViewState.failed(Failure failure)
    : this._(status: DiscoverabilityLoadStatus.failed, failure: failure);

  const DiscoverabilityViewState.ready({
    required bool discoverable,
    bool saving = false,
  }) : this._(
         status: DiscoverabilityLoadStatus.ready,
         discoverable: discoverable,
         saving: saving,
       );

  final DiscoverabilityLoadStatus status;
  final bool? discoverable;
  final bool saving;
  final Failure? failure;
}

final discoverabilityControllerProvider =
    NotifierProvider.autoDispose<
      DiscoverabilityController,
      DiscoverabilityViewState
    >(DiscoverabilityController.new);

base class DiscoverabilityController
    extends Notifier<DiscoverabilityViewState> {
  var _closed = false;
  Future<void> _settled = Future<void>.value();

  @visibleForTesting
  Future<void> get settled => _settled;

  @override
  DiscoverabilityViewState build() {
    _closed = false;
    ref.onDispose(() => _closed = true);
    AccountDiscoverabilityService service;
    try {
      service = ref.watch(discoverabilityServiceProvider);
    } on Object {
      _settled = Future<void>.value();
      return const DiscoverabilityViewState.unconfigured();
    }
    _settled = _load(service);
    return const DiscoverabilityViewState.loading();
  }

  Future<void> _load(AccountDiscoverabilityService service) async {
    final result = await service.fetchDiscoverability();
    if (_closed) {
      return;
    }
    state = result.fold(
      onSuccess: (discoverable) =>
          DiscoverabilityViewState.ready(discoverable: discoverable),
      onFailure: DiscoverabilityViewState.failed,
    );
  }

  Future<void> retry() async {
    if (_closed) {
      return;
    }
    AccountDiscoverabilityService service;
    try {
      service = ref.read(discoverabilityServiceProvider);
    } on Object {
      state = const DiscoverabilityViewState.unconfigured();
      return;
    }
    state = const DiscoverabilityViewState.loading();
    _settled = _load(service);
    await _settled;
  }

  Future<Result<bool>> setDiscoverable(bool next) async {
    final current = state;
    if (_closed ||
        current.status != DiscoverabilityLoadStatus.ready ||
        current.saving ||
        current.discoverable == null) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final previous = current.discoverable!;
    final service = ref.read(discoverabilityServiceProvider);
    state = DiscoverabilityViewState.ready(discoverable: next, saving: true);
    final result = await service.updateDiscoverability(discoverable: next);
    if (_closed) {
      return result;
    }
    state = result.fold(
      onSuccess: (confirmed) =>
          DiscoverabilityViewState.ready(discoverable: confirmed),
      onFailure: (_) => DiscoverabilityViewState.ready(discoverable: previous),
    );
    return result;
  }
}
