import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/group_providers.dart';
import 'package:communication_platform/app/dependencies/linked_device_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/app/dependencies/voice_room_providers.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/client_authentication_service.dart';
import 'package:communication_platform/features/contacts/application/legacy_directory_migration_service.dart';
import 'package:communication_platform/features/contacts/application/mutual_trust_migration_service.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_sync.dart';
import 'package:communication_platform/features/contacts/infrastructure/pairwise_profile_key_distribution_adapter.dart';
import 'package:communication_platform/features/devices/application/owed_device_log_gossip.dart';
import 'package:communication_platform/features/devices/infrastructure/device_log_gossip_coordinator.dart';
import 'package:communication_platform/features/devices/infrastructure/prekey_maintenance_providers.dart';
import 'package:communication_platform/features/groups/application/group_outbound_dispatcher.dart';
import 'package:communication_platform/features/groups/application/group_state_recovery_service.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_access_adapters.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/messaging/application/conversation_use_cases.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_conversation_resolver.dart';
import 'package:communication_platform/features/messaging/infrastructure/pairwise_send_preparation_adapter.dart';
import 'package:communication_platform/features/messaging/infrastructure/pending_receipt_post_inbox_work.dart';
import 'package:communication_platform/features/pairwise/infrastructure/contact_selective_pairwise_claim_adapter.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/signals/application/ports/presence_ports.dart';
import 'package:communication_platform/features/signals/application/presence_probe_ledger.dart';
import 'package:communication_platform/features/signals/infrastructure/drift_presence_stores.dart';
import 'package:communication_platform/features/synchronization/application/durable_sync_engine.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/dio_sync_remote_port.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_envelope_adapters.dart';
import 'package:communication_platform/features/synchronization/infrastructure/history_transfer_coordinator.dart';
import 'package:communication_platform/features/synchronization/infrastructure/pairwise_opaque_envelope_inspector.dart';
import 'package:communication_platform/features/synchronization/infrastructure/pending_own_device_application_reprocessor.dart';
import 'package:communication_platform/features/synchronization/infrastructure/profile_post_inbox_work.dart';
import 'package:communication_platform/features/synchronization/infrastructure/stale_device_refresh_adapter.dart';
import 'package:communication_platform/features/synchronization/infrastructure/sync_platform_adapters.dart';
import 'package:communication_platform/features/voice/application/room_outbound_dispatcher.dart';
import 'package:communication_platform/features/voice/application/room_session_starter.dart';
import 'package:communication_platform/features/voice/application/room_state_recovery_service.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/pairwise_session_crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final durableSyncStoreProvider = FutureProvider<DurableSyncStore>((ref) async {
  final ownership = resolveContactOwnershipContext(ref);
  final database = await ref.watch(localDatabaseProvider.future);
  return DriftSyncStore(
    database,
    config: ref.watch(serverConfigSnapshotProvider),
    identityCrypto: ref.watch(identityCryptoProvider),
    clock: ref.watch(timeSourceProvider),
    ownershipGuard: ownership.guard,
  );
});

/// Presentation observes this immutable Drift projection only. Socket and REST
/// callbacks are not exposed to widgets.
final syncProjectionProvider = StreamProvider<SyncProjection>((ref) async* {
  final store = await ref.watch(durableSyncStoreProvider.future);
  yield* store.watchProjection();
});

/// The claimed senders with envelopes held for a verification, each with its
/// count, from the encrypted database (ADR-093 D18). Chats draws one row for
/// each; a release, an expiry or an eviction takes the row away.
final heldSendersProvider = StreamProvider<List<HeldSender>>((ref) async* {
  final store = await ref.watch(durableSyncStoreProvider.future);
  yield* store.watchHeldSenders();
});

typedef PairwiseSyncScope = ({String userId, String deviceId});

/// Whether the owner driving the engine has been asked to give delivery up.
///
/// The application root never is: it is the owner everything else gives way to.
/// The Android deferred catch-up overrides this with the handshake the platform
/// speaks to, so that a user opening the application displaces a catch-up
/// between units of work instead of racing it (ADR-050).
final deliveryStandDownProvider = Provider<DeliveryStandDownSignal>(
  (ref) => const NeverStandsDown(),
);

/// Fully composed Android v1 durable sync engine. Envelope bytes reach the
/// native pairwise inspector before the Drift commit; unknown protocols fail
/// closed in the inspector.
final durableSyncEngineProvider =
    FutureProvider.family<DurableSyncEngine, PairwiseSyncScope>((
      ref,
      scope,
    ) async {
      final database = await ref.watch(localDatabaseProvider.future);
      final authentication = await ref.watch(
        peerAuthenticationServiceProvider.future,
      );
      final contacts = await ref.watch(contactLocalProvider.future);
      final contactSync = await ref.watch(contactSyncProvider(scope).future);
      final migration = LegacyDirectoryMigrationService(
        migrate: () => DriftContactRepository(database).migrateLegacyDirectory(
          ownUserId: scope.userId,
          localDeviceId: scope.deviceId,
        ),
        stageAtomically: contactSync.stageBatch,
      );
      final mutualMigrationStore = DriftMutualTrustMigrationStore(
        database: database,
        transport: DriftPairwiseTransportStore(
          database,
          config: ref.watch(serverConfigSnapshotProvider),
        ),
        userId: scope.userId,
        deviceId: scope.deviceId,
      );
      final mutualMigration = MutualTrustMigrationService(
        runDirectoryMigration: migration.run,
        local: contacts,
        crypto: ref.watch(identityCryptoProvider),
        applicationProtocol: ref.watch(applicationProtocolProvider),
        controlCrypto: ref.watch(contactControlCryptoProvider),
        ownUserId: scope.userId,
        isMigrated: mutualMigrationStore.isMigrated,
        hasPeerAuthoredDirectEvent:
            mutualMigrationStore.hasPeerAuthoredDirectEvent,
        commitAtomically: mutualMigrationStore.commitAtomically,
      );
      // Foreground and headless authenticated owners both pass this boundary.
      // A startup interruption rolls back the marker with the owed sends.
      await mutualMigration.run();
      final profileKeys = PairwiseProfileKeyDistributionAdapter(
        transport: contactSync.transport,
        contacts: contacts,
        crypto: ref.watch(profileCryptoProvider),
        protocol: ref.watch(applicationProtocolProvider),
        ownUserId: scope.userId,
        deviceId: scope.deviceId,
      );
      final grants = profileKeys.watchGrants().listen((_) {});
      ref.onDispose(grants.cancel);
      final profileService = await ref.watch(
        durableProfileServiceProvider(scope).future,
      );
      final ownershipGuard = resolveContactOwnershipGuardForScope(
        ref,
        scope.userId,
      );
      final store = DriftSyncStore(
        database,
        mayDeliverProfileKey: profileKeys.mayDeliver,
        config: ref.watch(serverConfigSnapshotProvider),
        identityCrypto: ref.watch(identityCryptoProvider),
        contactControlCrypto: ref.watch(contactControlCryptoProvider),
        applicationProtocol: ref.watch(applicationProtocolProvider),
        clock: ref.watch(timeSourceProvider),
        verificationObserver: authentication.verificationObserver,
        ownershipGuard: ownershipGuard,
      );
      final sender = await ref.watch(
        sendConversationEventsProvider((
          userId: scope.userId,
          deviceId: scope.deviceId,
        )).future,
      );
      final groupScope = (userId: scope.userId, deviceId: scope.deviceId);
      final groups = DriftGroupRepository(database);
      final historyTransfer = HistoryTransferCoordinator(
        database: database,
        applicationProtocol: ref.watch(applicationProtocolProvider),
        controlCrypto: ref.watch(deviceControlCryptoProvider),
        contactCrypto: ref.watch(contactControlCryptoProvider),
        identityCrypto: ref.watch(identityCryptoProvider),
        profileCrypto: ref.watch(profileCryptoProvider),
        fanout: await ref.watch(
          pairwiseFanoutCoordinatorProvider((
            userId: scope.userId,
            deviceId: scope.deviceId,
          )).future,
        ),
        local: await ref.watch(linkedDeviceLocalProvider.future),
        currentUserId: scope.userId,
        currentDeviceId: scope.deviceId,
        ownershipGuard: ownershipGuard,
      );
      final conversationResolver = DriftApplicationConversationResolver(
        database: database,
        protocol: ref.watch(applicationProtocolProvider),
        groupMembership: DriftGroupConversationMembership(groups),
        identityCrypto: ref.watch(identityCryptoProvider),
        ownershipGuard: ownershipGuard,
      );
      final inspector = PairwiseOpaqueEnvelopeInspector(
        localDeviceId: scope.deviceId,
        store: DriftPairwiseTransportStore(
          database,
          config: ref.watch(serverConfigSnapshotProvider),
          identityCrypto: ref.watch(identityCryptoProvider),
          contactControlCrypto: ref.watch(contactControlCryptoProvider),
          applicationProtocol: ref.watch(applicationProtocolProvider),
          clock: ref.watch(timeSourceProvider),
          ownershipGuard: ownershipGuard,
        ),
        liveDevices: ContactPairwiseLiveDeviceResolverAdapter(
          delegate: authentication,
          currentUserId: scope.userId,
        ),
        crypto: NativePairwiseSessionCrypto(ref.watch(pairwiseCryptoProvider)),
        applicationProtocol: ref.watch(applicationProtocolProvider),
        deviceControlCrypto: ref.watch(deviceControlCryptoProvider),
        contactControlCrypto: ref.watch(contactControlCryptoProvider),
        profileCrypto: ref.watch(profileCryptoProvider),
        isBlocked: (userId) async =>
            (await contacts.readBlockedPeer(userId))?.blocked ?? false,
        contacts: contacts,
        identityCrypto: ref.watch(identityCryptoProvider),
        peerIdentityRemote: ref.watch(contactRemoteProvider),
        ownDeviceVerification: authentication,
        isAuthorizedGroupContext:
            ({
              required String conversationId,
              required String senderUserId,
            }) async {
              final membership = DriftGroupConversationMembership(groups);
              final authorized = await membership.authorizeGroupEvent(
                groupId: conversationId,
                senderUserId: senderUserId,
                currentUserId: scope.userId,
              );
              return authorized is Success<void>;
            },
        conversationResolver: conversationResolver,
        currentUserId: scope.userId,
        clock: ref.watch(timeSourceProvider),
        groupInbound: await ref.watch(
          groupInboundCoordinatorProvider(groupScope).future,
        ),
        roomInbound: await ref.watch(
          roomInboundCoordinatorProvider(groupScope).future,
        ),
        heldSessions: store,
      );
      final gossip = await ref.watch(
        deviceLogGossipCoordinatorProvider((
          userId: scope.userId,
          deviceId: scope.deviceId,
        )).future,
      );
      // What the cycle owes its peers, kept apart from what it owes this
      // device's own messages. A preparation records a debt here and returns;
      // the debt is paid below, after the outbox pass that carried the message.
      final owedGossip = OwedDeviceLogGossip(
        advertise: gossip.queueForUser,
        clock: ref.watch(timeSourceProvider),
      );
      final generation = ref.watch(storageGenerationProvider);
      final runtime = ref.watch(localStorageRuntimeProvider);
      final downstreamStandDown = ref.watch(deliveryStandDownProvider);
      return DurableSyncEngine(
        store: store,
        remote: DioSyncRemotePort(
          ref.watch(authenticatedRestClientProvider),
          ref.watch(serverConfigSnapshotProvider),
        ),
        inspector: inspector,
        staleDeviceRefresh: ContactStaleDeviceRefreshAdapter(authentication),
        clock: ref.watch(timeSourceProvider),
        jitter: FullJitterSource(),
        standDown: _SessionStandDownSignal(
          downstream: downstreamStandDown,
          runtime: runtime,
          generation: generation,
        ),
        heldSenderTrust: ContactHeldSenderTrust(
          await ref.watch(contactLocalProvider.future),
        ),
        // Every owner that drives this engine runs maintenance in its cycle:
        // the foreground session, the deferred catch-up and the sustained run
        // (ADR-095).
        deviceMaintenance: PrekeyMaintenanceCycleWork(
          ref.watch(
            scheduledPrekeyMaintenanceProvider((
              userId: scope.userId,
              deviceId: scope.deviceId,
            )),
          ),
        ),
        sendPreparation: PairwiseSendPreparationAdapter(
          await ref.watch(
            pairwiseFanoutCoordinatorProvider((
              userId: scope.userId,
              deviceId: scope.deviceId,
            )).future,
          ),
          prepareProfileKey: profileKeys.prepare,
          isBlocked: (userId) async =>
              (await contacts.readBlockedPeer(userId))?.blocked ?? false,
          isDirectMutual: (userId) async =>
              (await contacts.readDirectConversationTrustState(userId)) ==
              DirectConversationTrustState.mutual,
          audience: DriftGroupSendAudienceResolver(
            database: database,
            groups: groups,
          ),
          onPreparedForPeer: owedGossip.owe,
        ),
        postInboxCommitWork: _CompositePostInboxWork([
          _LegacyDirectoryMigrationWork(migration),
          _MutualTrustMigrationWork(mutualMigration),
          _ContactNoticePostInboxWork(authentication, store),
          HistoryTransferPostInboxWork(historyTransfer),
          PendingOwnDeviceApplicationPostInboxWork(
            PendingOwnDeviceApplicationReprocessor(
              database: database,
              applicationProtocol: ref.watch(applicationProtocolProvider),
              conversationResolver: conversationResolver,
              currentUserId: scope.userId,
              currentDeviceId: scope.deviceId,
              clock: ref.watch(timeSourceProvider),
            ),
          ),
          _GroupStateRecoveryPostInboxWork(
            await ref.watch(
              groupStateRecoveryServiceProvider(groupScope).future,
            ),
          ),
          _GroupOutboundPostInboxWork(
            await ref.watch(groupOutboundDispatcherProvider(groupScope).future),
            currentUserId: scope.userId,
            currentDeviceId: scope.deviceId,
          ),
          // A room's requests are queued before the dispatch, as a group's
          // are, so that what this drain found reaches the outbox in it.
          _RoomStateRecoveryPostInboxWork(
            await ref.watch(
              roomStateRecoveryServiceProvider(groupScope).future,
            ),
          ),
          _RoomSessionStartPostInboxWork(
            await ref.watch(roomSessionStarterProvider(groupScope).future),
          ),
          _RoomOutboundPostInboxWork(
            await ref.watch(roomOutboundDispatcherProvider(groupScope).future),
            currentUserId: scope.userId,
            currentDeviceId: scope.deviceId,
          ),
          PendingReceiptPostInboxWork(
            FlushPendingDeliveredReceipts(
              repository: await ref.watch(
                conversationRepositoryProvider.future,
              ),
              sender: sender,
              currentUserId: scope.userId,
            ),
          ),
          ProfilePostInboxWork(
            store: store,
            profileService: profileService,
            rotationState: profileKeys,
            clock: ref.watch(timeSourceProvider),
          ),
          // Last, so that nothing this device owes somebody else can stand in
          // front of work it owes itself.
          DeviceLogGossipPostInboxWork(owedGossip),
        ]),
        committedSenders: _PresenceLedgerHearing(database),
      );
    });

final class _SessionStandDownSignal implements DeliveryStandDownSignal {
  const _SessionStandDownSignal({
    required this.downstream,
    required this.runtime,
    required this.generation,
  });

  final DeliveryStandDownSignal downstream;
  final SecureLocalStorageRuntime runtime;
  final int generation;

  @override
  bool get standDownRequested =>
      downstream.standDownRequested || runtime.generation != generation;
}

final class _LegacyDirectoryMigrationWork implements PostInboxCommitWorkPort {
  const _LegacyDirectoryMigrationWork(this.migration);

  final LegacyDirectoryMigrationService migration;

  @override
  Future<void> run() async {
    // When startup could not stage the migration, retry after the queue drains.
    await migration.run();
  }
}

final class _MutualTrustMigrationWork implements PostInboxCommitWorkPort {
  const _MutualTrustMigrationWork(this.migration);

  final MutualTrustMigrationService migration;

  @override
  Future<void> run() async {
    // When startup could not stage the migration, retry after the queue drains.
    await migration.run();
  }
}

final class _ContactNoticePostInboxWork implements PostInboxCommitWorkPort {
  const _ContactNoticePostInboxWork(this.authentication, this.store);

  final ClientAuthenticationService authentication;
  final DriftSyncStore store;

  @override
  Future<void> run() async {
    final gapPending = await store.hasPendingQueueGapNotice();
    final handled = await authentication.processPostInboxNotices(
      queueGapPending: gapPending,
    );
    if (gapPending && handled) {
      await store.clearPendingQueueGapNotice();
    }
  }
}

final class _GroupStateRecoveryPostInboxWork
    implements PostInboxCommitWorkPort {
  const _GroupStateRecoveryPostInboxWork(this.recovery);

  final GroupStateRecoveryService recovery;

  @override
  Future<void> run() async {
    // Runs before outbound dispatch, so that a state request queued here
    // reaches the pairwise outbox in the same drain that found the gap.
    await recovery.requestDueStates();
  }
}

final class _GroupOutboundPostInboxWork implements PostInboxCommitWorkPort {
  const _GroupOutboundPostInboxWork(
    this.dispatcher, {
    required this.currentUserId,
    required this.currentDeviceId,
  });

  final GroupOutboundDispatcher dispatcher;
  final String currentUserId;
  final String currentDeviceId;

  @override
  Future<void> run() async {
    // Work remains durable when authentication, crypto, or storage is
    // temporarily unavailable; the next sync run retries the exact payload.
    await dispatcher.dispatchPending(
      currentUserId: currentUserId,
      currentDeviceId: currentDeviceId,
    );
  }
}

final class _RoomStateRecoveryPostInboxWork implements PostInboxCommitWorkPort {
  const _RoomStateRecoveryPostInboxWork(this.recovery);

  final RoomStateRecoveryService recovery;

  @override
  Future<void> run() async {
    await recovery.requestDueStates();
  }
}

final class _RoomSessionStartPostInboxWork implements PostInboxCommitWorkPort {
  const _RoomSessionStartPostInboxWork(this.starter);

  final RoomSessionStarter starter;

  @override
  Future<void> run() async {
    // Missing sessions are started on the durable path before any call needs
    // them (ADR-077, decided B). A check that fails is due again next pass.
    await starter.startDueSessions();
  }
}

final class _RoomOutboundPostInboxWork implements PostInboxCommitWorkPort {
  const _RoomOutboundPostInboxWork(
    this.dispatcher, {
    required this.currentUserId,
    required this.currentDeviceId,
  });

  final RoomOutboundDispatcher dispatcher;
  final String currentUserId;
  final String currentDeviceId;

  @override
  Future<void> run() async {
    // Work remains durable when authentication, crypto, or storage is
    // temporarily unavailable; the next sync run retries the exact payload.
    await dispatcher.dispatchPending(
      currentUserId: currentUserId,
      currentDeviceId: currentDeviceId,
    );
  }
}

final class _CompositePostInboxWork implements PostInboxCommitWorkPort {
  const _CompositePostInboxWork(this.work);

  final List<PostInboxCommitWorkPort> work;

  @override
  Future<void> run() async {
    for (final item in work) {
      await item.run();
    }
  }
}

/// A committed envelope is a frame heard from its sender device, which lifts
/// the silence rule of the presence probe ledger (ADR-098 D6, D8). The
/// ledger writes only when that device has probes outstanding.
final class _PresenceLedgerHearing implements CommittedEnvelopeSenderPort {
  _PresenceLedgerHearing(LocalDatabase database)
    : _ledger = PresenceProbeLedger(DriftPresenceDevices(database));

  final PresenceProbeLedger _ledger;

  @override
  Future<void> committedFrom({
    required String userId,
    required String deviceId,
  }) => _ledger.heard(PresenceDevice(userId: userId, deviceId: deviceId));
}
