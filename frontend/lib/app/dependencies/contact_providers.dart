import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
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
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/networking/infrastructure/api/dio_rest_client.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/pairwise/infrastructure/pairwise_verification_notice_dispatcher.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_envelope_adapters.dart';
import 'package:communication_platform/features/synchronization/infrastructure/sync_platform_adapters.dart';
import 'package:communication_platform/shared/infrastructure/crypto/crypto_core_runtime.dart';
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

typedef ContactOwnershipContext = ({
  String? ownerUserId,
  bool isUnavailable,
  ContactStoreOwnershipGuard? guard,
});

ContactOwnershipContext resolveContactOwnershipContext(Ref ref) {
  final runtime = ref.watch(localStorageRuntimeProvider);
  final generation = ref.watch(storageGenerationProvider);
  AuthenticationViewState? auth;
  try {
    auth = ref.watch(authenticationControllerProvider);
  } on Object {
    auth = null;
  }

  final authUserId = auth?.userId?.toLowerCase();
  final authTearingDown = auth?.isTearingDown ?? false;
  final runtimeOwner = runtime.currentOwner?.userId.toLowerCase();
  final expectedOwner = authUserId ?? runtimeOwner;

  if (authTearingDown || (auth != null && authUserId == null)) {
    return (
      ownerUserId: null,
      isUnavailable: true,
      guard: ContactStoreOwnershipGuard(
        expectedOwnerUserId: '__unavailable__',
        isActive: () => false,
      ),
    );
  }
  if (authUserId != null &&
      runtimeOwner != null &&
      authUserId != runtimeOwner) {
    return (
      ownerUserId: null,
      isUnavailable: true,
      guard: ContactStoreOwnershipGuard(
        expectedOwnerUserId: '__conflicting_owner__',
        isActive: () => false,
      ),
    );
  }
  if (expectedOwner != null) {
    final normalizedOwner = normalizeCanonicalContactUuid(expectedOwner);
    if (normalizedOwner == null) {
      return (
        ownerUserId: null,
        isUnavailable: true,
        guard: ContactStoreOwnershipGuard(
          expectedOwnerUserId: '__invalid_owner__',
          isActive: () => false,
        ),
      );
    }
    return (
      ownerUserId: normalizedOwner,
      isUnavailable: false,
      guard: ContactStoreOwnershipGuard(
        expectedOwnerUserId: normalizedOwner,
        isActive: () {
          if (runtime.generation != generation) return false;
          final currentRuntimeOwner = runtime.currentOwner?.userId
              .toLowerCase();
          if (currentRuntimeOwner != null &&
              currentRuntimeOwner != normalizedOwner) {
            return false;
          }
          if (auth != null) {
            try {
              final currentAuth = ref.read(authenticationControllerProvider);
              if (currentAuth.isTearingDown ||
                  currentAuth.userId?.toLowerCase() != normalizedOwner) {
                return false;
              }
            } on Object {
              return false;
            }
          }
          return true;
        },
        invalidationStream: runtime.lifecycleEvents,
      ),
    );
  }
  return (ownerUserId: null, isUnavailable: false, guard: null);
}

ContactStoreOwnershipGuard resolveContactOwnershipGuardForScope(
  Ref ref,
  String scopeUserId,
) {
  final normalizedScope = normalizeCanonicalContactUuid(scopeUserId);
  if (normalizedScope == null) {
    return ContactStoreOwnershipGuard(
      expectedOwnerUserId: '__invalid_scope__',
      isActive: () => false,
    );
  }
  final runtime = ref.watch(localStorageRuntimeProvider);
  final generation = ref.watch(storageGenerationProvider);
  AuthenticationViewState? auth;
  try {
    auth = ref.watch(authenticationControllerProvider);
  } on Object {
    auth = null;
  }
  return ContactStoreOwnershipGuard(
    expectedOwnerUserId: normalizedScope,
    isActive: () {
      if (runtime.generation != generation) return false;
      final runtimeOwner = runtime.currentOwner?.userId.toLowerCase();
      if (runtimeOwner != null && runtimeOwner != normalizedScope) {
        return false;
      }
      if (auth != null) {
        try {
          final currentAuth = ref.read(authenticationControllerProvider);
          if (currentAuth.isTearingDown ||
              currentAuth.userId?.toLowerCase() != normalizedScope) {
            return false;
          }
        } on Object {
          return false;
        }
      }
      return true;
    },
    invalidationStream: runtime.lifecycleEvents,
  );
}

final contactLocalProvider = FutureProvider<ContactLocalPort>((ref) async {
  final ownership = resolveContactOwnershipContext(ref);
  final database = await ref.watch(localDatabaseProvider.future);
  return DriftContactRepository(
    database,
    crypto: ref.watch(identityCryptoProvider),
    clock: ref.watch(timeSourceProvider).now,
    ownershipGuard: ownership.guard,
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
      final runtime = ref.watch(localStorageRuntimeProvider);
      final generation = ref.watch(storageGenerationProvider);
      final local = await ref.watch(contactLocalProvider.future);
      bool isSessionActive() {
        if (!ref.mounted || generation != runtime.generation) return false;
        final auth = ref.read(authenticationControllerProvider);
        final owner = scope.userId.toLowerCase();
        final storageOwner = runtime.currentOwner?.userId.toLowerCase();
        return !auth.isTearingDown &&
            auth.userId?.toLowerCase() == owner &&
            (storageOwner == null || storageOwner == owner);
      }

      void requireSession() {
        if (!ref.mounted || generation != runtime.generation) {
          throw StateError('Contact session ended.');
        }
      }

      return ContactManagementService(
        local: local,
        sync: await ref.watch(contactSyncProvider(scope).future),
        userId: scope.userId,
        deviceId: scope.deviceId,
        isSessionActive: isSessionActive,
        onAudienceRevoked: () async {
          requireSession();
          final service = await ref.read(
            durableProfileServiceProvider(scope).future,
          );
          requireSession();
          return service.rotateOwn();
        },
        onPeerEligible: (peerUserId) async {
          requireSession();
          final distribution = await ref.read(
            durableProfileKeyDistributionProvider(scope).future,
          );
          requireSession();
          return distribution.grantCurrentKeyToPeerIfEligible(peerUserId);
        },
      );
    });

final sessionContactManagementProvider =
    FutureProvider<ContactManagementService>((ref) async {
      final userId = ref.watch(
        authenticationControllerProvider.select(
          (view) => view.isTearingDown ? null : view.userId,
        ),
      );
      if (userId == null) throw StateError('Contact session unavailable.');
      final deviceId = await ref.watch(currentMessagingDeviceIdProvider.future);
      return ref.watch(
        contactManagementProvider((userId: userId, deviceId: deviceId)).future,
      );
    });

final blockedPeerIdsProvider = StreamProvider.autoDispose<Set<String>>((
  ref,
) async* {
  final ownership = resolveContactOwnershipContext(ref);
  if (ownership.isUnavailable) {
    yield const <String>{};
    return;
  }
  final database = await ref.watch(localDatabaseProvider.future);
  final guard = ownership.guard;
  yield* (database.select(database.blockedPeers)
        ..where((row) => row.blocked.equals(true)))
      .watch()
      .map(
        (rows) => guard != null && !guard.isActive()
            ? const <String>{}
            : {for (final row in rows) row.userId},
      )
      .distinct(setEquals);
});

final peerVerificationClaimsProvider =
    StreamProvider.autoDispose<List<PeerVerificationClaim>>((ref) async* {
      final ownership = resolveContactOwnershipContext(ref);
      if (ownership.isUnavailable) {
        yield const <PeerVerificationClaim>[];
        return;
      }
      final local = await ref.watch(contactLocalProvider.future);
      yield* local.watchAllVerificationClaims();
    });

final directPeerContactsProvider = StreamProvider.autoDispose
    .family<List<ContactProjection>, String>((ref, sortedCsvIds) async* {
      final ownership = resolveContactOwnershipContext(ref);
      if (ownership.isUnavailable) {
        yield const <ContactProjection>[];
        return;
      }
      final ids = sortedCsvIds.split(',').where((id) => id.isNotEmpty).toSet();
      if (ids.isEmpty) {
        yield const <ContactProjection>[];
        return;
      }
      final local = await ref.watch(contactLocalProvider.future);
      yield* local.watchMemberContacts(ids);
    });

final profileProtectionProvider = FutureProvider<ProfileProtectionPort>((
  ref,
) async {
  final crypto = ref.watch(profileCryptoProvider);
  if (crypto is UnsupportedCryptoCore) {
    return const UnsupportedProfileProtection();
  }
  final LocalDatabase database;
  try {
    database = await ref.watch(localDatabaseProvider.future);
  } on Object {
    return const UnsupportedProfileProtection();
  }
  return NativeProfileProtectionAdapter(
    crypto: crypto,
    transport: DriftPairwiseTransportStore(
      database,
      config: ref.watch(serverConfigSnapshotProvider),
    ),
    maxDevicesPerUser: ref
        .watch(serverConfigSnapshotProvider)
        .current
        .maxDevicesPerUser,
  );
});

final profileKeyDistributionProvider =
    FutureProvider<ProfileKeyDistributionPort>((ref) async {
      final crypto = ref.watch(profileCryptoProvider);
      final protocol = ref.watch(applicationProtocolProvider);
      if (crypto is UnsupportedCryptoCore ||
          protocol is UnsupportedCryptoCore) {
        return const UnsupportedProfileKeyDistribution();
      }
      try {
        ref.watch(
          authenticationControllerProvider.select((state) => state.userId),
        );
      } on Object {
        // Isolated tests without authenticationUseCasesProvider fall back to
        // the persisted local identity.
      }
      try {
        final local = await ref.watch(contactLocalProvider.future);
        final identity = await local.readLocalIdentity();
        if (identity case Success(:final value)) {
          return await ref.watch(
            durableProfileKeyDistributionProvider((
              userId: value.userId,
              deviceId: value.deviceId,
            )).future,
          );
        }
      } on Object {
        // Fail closed when local storage or account identity is unavailable.
      }
      return const UnsupportedProfileKeyDistribution();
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

  static ProfilePublishing fromPorts(
    ProfileProtectionPort protection,
    ProfileKeyDistributionPort distribution,
  ) {
    if (protection is UnsupportedProfileProtection ||
        distribution is UnsupportedProfileKeyDistribution) {
      return ProfilePublishing.notBuilt;
    }
    if (protection.isProductionReady && distribution.isProductionReady) {
      return ProfilePublishing.available;
    }
    if (protection is DevelopmentFakeProfileProtection &&
        distribution is DevelopmentFakeProfileKeyDistribution) {
      return ProfilePublishing.developmentStandIn;
    }
    return ProfilePublishing.notBuilt;
  }
}

/// Read from the adapters this build actually composed, never from the
/// environment.
///
/// A second environment comparison beside the one above is how a screen ends up
/// claiming a capability the composition root did not install - which is the
/// defect ADR-044 found in the group boundary and which ADR-045 keeps out of
/// this one. When native profile crypto and local identity storage are
/// available, both production and development compose the real adapters;
/// otherwise they fail closed to unsupported ports.
final profilePublishingProvider = Provider<ProfilePublishing>((ref) {
  final protection = ref.watch(profileProtectionProvider).value;
  final distribution = ref.watch(profileKeyDistributionProvider).value;
  if (protection == null || distribution == null) {
    return ProfilePublishing.notBuilt;
  }
  return ProfilePublishing.fromPorts(protection, distribution);
});

final ownAuthenticatedProfileProvider =
    StreamProvider.autoDispose<AuthenticatedProfile?>((ref) async* {
      final ownership = resolveContactOwnershipContext(ref);
      if (ownership.isUnavailable) {
        yield null;
        return;
      }
      var userId = ownership.ownerUserId;
      final database = await ref.watch(localDatabaseProvider.future);
      final repository = DriftContactRepository(
        database,
        crypto: ref.watch(identityCryptoProvider),
        clock: ref.watch(timeSourceProvider).now,
        ownershipGuard: ownership.guard,
      );
      if (userId == null) {
        final identity = await repository.readLocalIdentity();
        if (identity case Success(:final value)) {
          userId = value.userId;
        }
      }
      if (userId == null) {
        yield null;
        return;
      }
      yield* repository.watchOwnProfile(userId);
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
    final runtime = ref.watch(localStorageRuntimeProvider);
    final generation = ref.watch(storageGenerationProvider);
    void requireSession() {
      if (!ref.mounted || generation != runtime.generation) {
        throw StateError('Verification session ended.');
      }
    }

    return ClientAuthenticationService(
      remote: ref.watch(contactRemoteProvider),
      local: local,
      crypto: ref.watch(identityCryptoProvider),
      // A verification returns the peer's held first messages to
      // inspection (ADR-093 D16).
      verificationObserver: SyncHeldEnvelopeRelease(
        store: () async {
          requireSession();
          final database = await ref.read(localDatabaseProvider.future);
          requireSession();
          return DriftSyncStore(
            database,
            config: ref.read(serverConfigSnapshotProvider),
          );
        },
        clock: ref.watch(timeSourceProvider),
      ),
      onMutualCompleted: (peerUserId) async {
        requireSession();
        final identity = await local.readLocalIdentity();
        requireSession();
        if (identity case Success(:final value)) {
          final distribution = await ref.read(
            durableProfileKeyDistributionProvider((
              userId: value.userId,
              deviceId: value.deviceId,
            )).future,
          );
          requireSession();
          await distribution.grantCurrentKeyToPeerIfEligible(peerUserId);
        }
      },
      controlCrypto: ref.watch(contactControlCryptoProvider),
      applicationProtocol: ref.watch(applicationProtocolProvider),
      noticeDispatch: PairwiseVerificationNoticeDispatcher(
        coordinator: () async {
          final identity = await local.readLocalIdentity();
          requireSession();
          // Fanout watches this service. Resolve it from the same scope at
          // dispatch time without making this provider depend on its consumer.
          final coordinator = switch (identity) {
            Success(:final value) => await ref.container.read(
              pairwiseFanoutCoordinatorProvider((
                userId: value.userId,
                deviceId: value.deviceId,
              )).future,
            ),
            FailureResult(:final failure) => throw StateError(
              'Verification identity unavailable: ${failure.runtimeType}',
            ),
          };
          requireSession();
          return coordinator;
        },
        local: local,
      ),
      clock: ref.watch(timeSourceProvider),
      noticeRetryJitter: FullJitterSource(),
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
    protection: await ref.watch(profileProtectionProvider.future),
    keyDistribution: await ref.watch(profileKeyDistributionProvider.future),
  );
});

final contactListProvider = StreamProvider.autoDispose
    .family<List<ContactProjection>, String>((ref, ownUserId) async* {
      final ownership = resolveContactOwnershipContext(ref);
      if (ownership.isUnavailable ||
          (ownership.ownerUserId != null &&
              ownership.ownerUserId != ownUserId.toLowerCase())) {
        yield const <ContactProjection>[];
        return;
      }
      final local = await ref.watch(contactLocalProvider.future);
      yield* local.watchContacts(ownUserId: ownUserId);
    });

final contactProvider = StreamProvider.autoDispose
    .family<ContactProjection?, String>((ref, userId) async* {
      final ownership = resolveContactOwnershipContext(ref);
      if (ownership.isUnavailable) {
        yield null;
        return;
      }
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
