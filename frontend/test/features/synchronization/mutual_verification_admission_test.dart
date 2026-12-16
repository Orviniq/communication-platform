import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/application_runtime.dart';
import 'package:communication_platform/app/dependencies/authentication_assembly.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/deferred_delivery_catch_up.dart';
import 'package:communication_platform/app/dependencies/message_alerts.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/app/dependencies/sustained_delivery_run.dart';
import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/device_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/application/ports/pairwise_session_crypto_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/pairwise_crypto_model.dart'
    hide PairwiseSessionDisposition;
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/infrastructure/secure_session_token_adapter.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/bootstrap/domain/bootstrap_model.dart';
import 'package:communication_platform/features/contacts/application/client_authentication_service.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/devices/infrastructure/drift_linked_device_repository.dart';
import 'package:communication_platform/features/groups/application/group_inbound_coordinator.dart';
import 'package:communication_platform/features/groups/application/ports/group_ports.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide
        BlockedPeers,
        CarriedOverConfirmations,
        ContactEntries,
        UnsupportedApplicationEvent;
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/messaging/application/ports/conversation_ports.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_conversation_resolver.dart';
import 'package:communication_platform/features/messaging/infrastructure/pairwise_send_preparation_adapter.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';
import 'package:communication_platform/features/networking/infrastructure/api/dio_rest_client.dart';
import 'package:communication_platform/features/notifications/domain/message_alert_model.dart';
import 'package:communication_platform/features/notifications/infrastructure/drift_message_alert_store.dart';
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';
import 'package:communication_platform/features/pairwise/application/ports/pairwise_orchestration_ports.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart';
import 'package:communication_platform/features/pairwise/infrastructure/contact_selective_pairwise_claim_adapter.dart';
import 'package:communication_platform/features/pairwise/infrastructure/native_pairwise_outbound_preparation.dart';
import 'package:communication_platform/features/pairwise/infrastructure/pairwise_verification_notice_dispatcher.dart';
import 'package:communication_platform/features/server_config/application/server_config_snapshot.dart';
import 'package:communication_platform/features/synchronization/application/durable_sync_engine.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/application/sync_lifecycle_supervisor.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sustained_delivery_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_envelope_adapters.dart';
import 'package:communication_platform/features/synchronization/infrastructure/pairwise_opaque_envelope_inspector.dart';
import 'package:communication_platform/features/synchronization/infrastructure/platform_deferred_delivery_scheduler.dart';
import 'package:communication_platform/features/synchronization/infrastructure/sustained_delivery_handshake.dart';
import 'package:communication_platform/features/voice/application/ports/room_ports.dart';
import 'package:communication_platform/features/voice/application/room_inbound_coordinator.dart';
import 'package:communication_platform/shared/infrastructure/crypto/crypto_core_runtime.dart';
import 'package:communication_platform/shared/infrastructure/crypto/unsupported_enrollment_crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride, listEquals;
import 'package:flutter/services.dart'
    show MethodChannel, StandardMethodCodec, MethodCall;
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderContainer;
import 'package:flutter_test/flutter_test.dart';

import '../../app/dependencies/message_alert_composition_test.dart'
    show RecordingAlertPresenter;
import '../../app/dependencies/message_delivery_composition_test.dart'
    as delivery;
import '../../support/application_event_harness.dart';
import '../../support/device_projection_fixtures.dart';
import '../../support/local_send_harness.dart';
import '../../support/volatile_pairwise_harness.dart';
import 'durable_sync_engine_test.dart' show MaximumJitter;
import 'sync_lifecycle_supervisor_test.dart' as lifecycle;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Mutual verification inbound probe, allowlist, drops & gates', () {
    late VolatileDevice device;
    late DriftSyncStore sync;
    late DriftContactRepository contacts;
    late _ControlCodec controlCrypto;
    late _ApplicationProtocol protocol;
    late _DeviceControlCodec deviceControl;
    late _PeerRemote remote;
    late _MutableClock clock;
    late _InitiatingFakeCrypto crypto;
    late _InboxRemote syncRemote;
    late _InboundResolver senders;
    late ClientAuthenticationService authService;
    late PairwiseFanoutCoordinator fanout;
    late PairwiseOpaqueEnvelopeInspector inspector;
    late DurableSyncEngine engine;
    late Set<String> authorizedGroups;
    Directory? restartDirectory;

    final ownMaster = _fill(0xa1, 32);
    final ownSigning = _fill(0xa2, 32);
    final peerMaster = _fill(0xb1, 32);
    final peerSigning = _fill(0xb2, 32);
    final groupConvBytes = _fill(0x77, 32);
    final groupConvHex = protocolBytesToHex(groupConvBytes);

    late Uint8List peerDirectConvBytes;
    var nextSequence = 1;
    var nextMsgNumber = 1;

    PairwiseOpaqueEnvelopeInspector buildInspector({
      required VolatileDevice target,
      required DriftContactRepository repository,
      required DriftSyncStore syncStore,
      required PairwiseLiveDeviceResolverPort liveDevices,
      required ClientAuthenticationService authentication,
    }) => PairwiseOpaqueEnvelopeInspector(
      localDeviceId: target.deviceId,
      store: target.store,
      liveDevices: liveDevices,
      crypto: crypto,
      applicationProtocol: protocol,
      deviceControlCrypto: deviceControl,
      contactControlCrypto: controlCrypto,
      isBlocked: (id) async =>
          (await repository.readBlockedPeer(id))?.blocked ?? false,
      contacts: repository,
      identityCrypto: repository.crypto,
      peerIdentityRemote: remote,
      ownDeviceVerification: authentication,
      isAuthorizedGroupContext:
          ({
            required String conversationId,
            required String senderUserId,
          }) async => authorizedGroups.contains(conversationId),
      conversationResolver: DriftApplicationConversationResolver(
        database: target.database,
        protocol: protocol,
        groupMembership: _GroupMembership(authorizedGroups),
      ),
      currentUserId: target.userId,
      clock: clock,
      groupInbound: GroupInboundCoordinator(
        repository: const _UnusedGroups(),
        crypto: const _UnusedGroups(),
        liveDevices: const _UnusedGroups(),
        clock: clock,
        localUserId: target.userId,
      ),
      roomInbound: RoomInboundCoordinator(
        repository: const _UnusedRooms(),
        crypto: const _UnusedRooms(),
        liveDevices: const _UnusedRooms(),
        clock: clock,
        localUserId: target.userId,
      ),
      heldSessions: syncStore,
    );

    void configureInbox(
      PairwiseLiveDeviceResolverPort liveDevices, {
      _ReceiveBarrier? barrier,
    }) {
      inspector = buildInspector(
        target: device,
        repository: contacts,
        syncStore: sync,
        liveDevices: liveDevices,
        authentication: authService,
      );
      engine = DurableSyncEngine(
        store: sync,
        remote: syncRemote,
        inspector: barrier == null
            ? inspector
            : (barrier..delegate = inspector),
        staleDeviceRefresh: const _NoopStaleRefresh(),
        clock: clock,
        jitter: const _ZeroJitter(),
        heldSenderTrust: ContactHeldSenderTrust(contacts),
        postInboxCommitWork: _PostWork(authService, sync),
      );
    }

    void configureAuthentication({VerificationNoticeDispatchPort? dispatch}) {
      authService = ClientAuthenticationService(
        remote: remote,
        local: contacts,
        crypto: const _IdentityCrypto(),
        controlCrypto: controlCrypto,
        applicationProtocol: protocol,
        noticeDispatch:
            dispatch ??
            PairwiseVerificationNoticeDispatcher(
              coordinator: () async => fanout,
              local: contacts,
            ),
        clock: clock,
      );
      fanout = PairwiseFanoutCoordinator(
        store: device.store,
        liveDevices: ContactPairwiseLiveDeviceResolverAdapter(
          delegate: authService,
          currentUserId: localUserId,
        ),
        claims: ContactSelectivePairwiseClaimAdapter(
          delegate: authService,
          currentUserId: localUserId,
        ),
        crypto: NativePairwiseOutboundPreparation(crypto),
        clock: clock,
        isDirectMutual: (id) async =>
            (await contacts.readDirectConversationTrustState(id)) ==
            DirectConversationTrustState.mutual,
      );
    }

    Future<void> useComposedNoticeDispatcher() async {
      final coordinator = pairwiseFanoutCoordinatorProvider((
        userId: localUserId,
        deviceId: localDeviceId,
      ));
      final container = ProviderContainer(
        overrides: [
          contactLocalProvider.overrideWith((ref) => contacts),
          cryptoCoreFactoryProvider.overrideWithValue(
            () => const UnsupportedCryptoCore(),
          ),
          authenticatedRestClientProvider.overrideWithValue(
            DioRestClient(serverOrigin: Uri.parse('https://chat.example.test')),
          ),
          serverConfigSnapshotProvider.overrideWithValue(
            const FixedServerConfig.fallback(),
          ),
          // Preserve delivery's dependency on authentication while using the
          // fixture's peer directory and ratchets for the outbox transaction.
          coordinator.overrideWith((ref) async {
            await ref.watch(peerAuthenticationServiceProvider.future);
            return fanout;
          }),
        ],
      );
      addTearDown(container.dispose);
      final service = await container.read(
        peerAuthenticationServiceProvider.future,
      );
      configureAuthentication(dispatch: service.noticeDispatch!);
      configureInbox(senders);
      await container.read(coordinator.future);
    }

    SyncLifecycleSupervisor makeSupervisor(
      lifecycle.ManualDelay delay, {
      lifecycle.FakeRealtimeSyncPort? realtime,
    }) => SyncLifecycleSupervisor(
      engine: engine,
      store: sync,
      realtime: realtime ?? lifecycle.FakeRealtimeSyncPort(),
      network: lifecycle.FakeNetworkPort(NetworkAvailability.available),
      lifecycle: lifecycle.FakeLifecyclePort(
        ApplicationExecutionState.foreground,
      ),
      polling: lifecycle.FakePollingPort(),
      clock: clock,
      jitter: const _ZeroJitter(),
      delay: delay,
    );

    setUp(() async {
      nextSequence = 1;
      nextMsgNumber = 1;
      authorizedGroups = {groupConvHex};
      device = await VolatileDevice.open(
        userId: localUserId,
        deviceId: localDeviceId,
      );
      clock = _MutableClock(DateTime.utc(2026, 6, 10, 12));
      contacts = DriftContactRepository(
        device.database,
        crypto: const _IdentityCrypto(),
        clock: clock.now,
      );
      sync = DriftSyncStore(
        device.database,
        identityCrypto: const _IdentityCrypto(),
        clock: clock,
      );
      controlCrypto = _ControlCodec();
      protocol = _ApplicationProtocol();
      deviceControl = _DeviceControlCodec();
      crypto = _InitiatingFakeCrypto();
      syncRemote = _InboxRemote();
      await _seedIdentity(
        device.database,
        master: ownMaster,
        signing: ownSigning,
      );
      peerDirectConvBytes =
          (await protocol.deriveDirectConversationId(
                    firstUserId: protocolUuidBytes(localUserId),
                    secondUserId: protocolUuidBytes(peerUserId),
                  )
                  as Success<Uint8List>)
              .value;

      remote = _PeerRemote(
        identities: {
          peerUserId: PeerIdentityPublic(
            masterPublic: peerMaster,
            selfSigningPublic: _fill(0x21, 32),
            userSigningPublic: peerSigning,
            masterSignature: _fill(0x22, 64),
            version: 1,
          ),
          localUserId: PeerIdentityPublic(
            masterPublic: ownMaster,
            selfSigningPublic: _fill(0xa3, 32),
            userSigningPublic: ownSigning,
            masterSignature: _fill(0xa4, 64),
            version: 1,
          ),
        },
        devicesByUser: {
          peerUserId: [
            _signedDevice(peerDeviceId, identity: 0x25),
            _signedDevice(secondPeerDeviceId, identity: 0x26),
          ],
          localUserId: [
            _signedDevice(localDeviceId, identity: 0x15),
            _signedDevice(secondLocalDeviceId, identity: 0x16),
          ],
        },
      );

      configureAuthentication();
      senders = _InboundResolver(
        localDeviceId: localDeviceId,
        ownMaster: ownMaster,
        ownSigning: ownSigning,
        peerMaster: peerMaster,
        peerSigning: peerSigning,
      );
      configureInbox(senders);
    });

    tearDown(() async {
      await device.close();
      await restartDirectory?.delete(recursive: true);
      restartDirectory = null;
    });

    Future<Uint8List> encodeKind3Notice({
      required String signerId,
      required Uint8List signerSigning,
      required String subjectId,
      required Uint8List subjectMaster,
      required bool replyRequested,
      bool badSignature = false,
    }) async {
      final sig = _sig(
        protocolUuidBytes(signerId),
        signerSigning,
        protocolUuidBytes(subjectId),
        subjectMaster,
      );
      if (badSignature) {
        sig[0] ^= 0xff;
      }
      final res = await controlCrypto.encodeContactControl(
        MasterVerificationNoticeRecord(
          signerUserId: protocolUuidBytes(signerId),
          subjectUserId: protocolUuidBytes(subjectId),
          subjectMasterPublic: subjectMaster,
          signature: sig,
          replyRequested: replyRequested,
        ),
      );
      return (res as Success<Uint8List>).value;
    }

    Uint8List initialFromPeer(
      Uint8List inner, {
      String senderUser = peerUserId,
      String senderDevice = peerDeviceId,
      int identityFill = 0x25,
      int otp = 41,
      Uint8List? sessionId,
    }) => FakeRatchetCrypto.initialEnvelope(
      sessionId: sessionId ?? _fill(0x5a, 16),
      senderUserId: senderUser,
      senderDeviceId: senderDevice,
      senderIdentityPublic: _fill(identityFill, 64),
      recipientDeviceId: localDeviceId,
      inner: inner,
      oneTimePrekeyId: otp,
    );

    Future<Uint8List> encodeDmMessage(
      int index, {
      String senderUser = peerUserId,
      String senderDevice = peerDeviceId,
    }) async {
      final eventId = sequentialId(index);
      final record = ApplicationEventRecord(
        version: ApplicationMessageProtocolV1.version,
        eventId: eventId,
        conversationId: peerDirectConvBytes,
        kindValue: ApplicationEventKind.messageCreate.wireValue,
        senderUserId: protocolUuidBytes(senderUser),
        senderDeviceId: protocolUuidBytes(senderDevice),
        senderCounter: index,
        createdMs: 1000 + index,
        references: const [],
        body: MessageCreateBody(messageId: eventId, text: 'hello $index'),
      );
      return (await protocol.encode(record) as Success<Uint8List>).value;
    }

    Future<void> seedVerifiedPeer({
      ContactTrustState state = ContactTrustState.verified,
    }) async {
      final trust = ContactTrustRecord(
        userId: peerUserId,
        state: state,
        identity: remote.identities[peerUserId]!,
        confirmedMasterPublic: peerMaster,
        attestation: UserSigningAttestation(
          _sig(
            protocolUuidBytes(localUserId),
            ownSigning,
            protocolUuidBytes(peerUserId),
            peerMaster,
          ),
        ),
        etag: '"etag-peer"',
        logHeadSequence: 0,
        logHeadHash: _fill(0x23, 32),
      );
      await contacts.writeTrust(trust);
      await contacts.replaceDevices(
        peerUserId,
        remote.devicesByUser[peerUserId]!,
      );
      senders.verifiedUsers.add(peerUserId);
    }

    Future<PairwiseSession> advanceSender({required bool durable}) async {
      final before = (await device.sessionWith(peerDeviceId))!;
      final context = await device.store.readInboundContext(
        localDeviceId: localDeviceId,
        sessionId: before.sessionId,
      );
      final current =
          (context as Success<PairwiseInboundPreparationContext>).value;
      final payload = Uint8List(16);
      final encrypted = await crypto.encrypt(
        deviceState: current.deviceState.opaqueState,
        unixDay:
            clock.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerDay,
        recipientDeviceId: protocolUuidBytes(peerDeviceId),
        session: PairwiseSessionState(
          sessionId: before.sessionId!,
          opaqueState: before.opaqueCryptoStateHandle,
          skippedKeyCount: before.skippedKeyCount,
        ),
        innerPayload: payload,
        otherSessionsSkippedKeys: current.otherSessionsSkippedKeyCount,
      );
      final prepared = (encrypted as Success<PreparedPairwiseEnvelope>).value;
      final transition = PairwiseSessionTransition(
        localDeviceId: localDeviceId,
        remoteUserId: peerUserId,
        remoteDeviceId: peerDeviceId,
        sessionId: before.sessionId!,
        nextOpaqueState: prepared.nextSession.opaqueState,
        expectedStateVersion: before.stateVersion,
        nextStateVersion: before.stateVersion + 1,
        nextSkippedKeyCount: before.skippedKeyCount,
        disposition: PairwiseSessionDisposition.primaryBidirectional,
        repairState: PairwiseRepairState.ready,
      );
      final result = durable
          ? await device.store.commitPreparedSend(
              PairwiseSendCommit(
                operationId: 'send-${before.stateVersion}',
                eventId: 'event-${before.stateVersion}',
                currentDeviceId: localDeviceId,
                expectedDeviceStateVersion: current.deviceState.stateVersion,
                openedLocalPayload: payload,
                targets: [
                  PreparedPairwiseSendTarget(
                    recipientUserId: peerUserId,
                    recipientDeviceId: peerDeviceId,
                    exactCiphertext: prepared.ciphertext,
                    sessionTransition: transition,
                  ),
                ],
              ),
            )
          : await device.store.commitVolatileSeal(
              PairwiseVolatileSealCommit(
                currentDeviceId: localDeviceId,
                expectedDeviceStateVersion: current.deviceState.stateVersion,
                transitions: [transition],
              ),
            );
      expect(result is Success<void>, isTrue);
      final winner = (await device.sessionWith(peerDeviceId))!;
      expect(winner.stateVersion, before.stateVersion + 1);
      return winner;
    }

    for (final scenario in ['off', 'locked service', 'locked deferred']) {
      final locked = scenario != 'off';
      test('headless startup with receiving $scenario', () async {
        final origin = Uri.parse('https://chat.example.test');
        final storage = SecureLocalStorageRuntime(
          protectedStorage: _Storage(locked: locked),
          cleanup: _Storage(),
          serverOrigin: origin,
          executorFactory: (_) => NativeDatabase.memory(),
        );
        final http = delivery.FakeBackend();
        final assembly = AuthenticationAssembly.create(
          serverOrigin: origin,
          localStorage: storage,
          timeSource: clock,
          enrollmentCrypto: const UnsupportedEnrollmentCrypto(),
          dio: Dio()..httpClientAdapter = http,
        );
        var touchedSession = false;
        final runtime = ApplicationRuntime.forTest(
          environment: AppEnvironment.development,
          platform: BootstrapPlatform.android,
          configuration: const ConfigurationNotProvisioned(
            ConfigurationFailureKind.missingProvisioning,
          ),
          localStorage: storage,
          authentication: assembly,
          providerRetry: (_, _) => null,
          extraOverrides: [
            authenticationControllerProvider.overrideWith(() {
              touchedSession = true;
              return AuthenticationController();
            }),
          ],
        );
        if (scenario == 'locked deferred') {
          expect(
            await runDeferredDeliveryCatchUpWithRuntime(
              runtime,
              DeferredCatchUpHandshake(),
            ),
            DeferredCatchUpOutcome.storageUnavailable,
          );
        } else {
          expect(
            await runSustainedDeliveryWithRuntime(
              runtime,
              SustainedDeliveryHandshake(),
            ),
            locked
                ? SustainedRunOutcome.storageUnavailable
                : SustainedRunOutcome.notChosen,
          );
          expect(touchedSession, isFalse);
        }
        expect(http.requests, isEmpty);
      });
    }

    for (final sustained in [false, true]) {
      for (final initial in [false, true]) {
        test(
          'headless ${sustained ? "sustained" : "deferred"} delivers ${initial ? "initial" : "regular"} once',
          () async {
            final root = restartDirectory = await Directory.systemTemp
                .createTemp('delivery_');
            final file = File('${root.path}/client.db');
            final origin = Uri.parse('https://chat.example.test');
            final storage = SecureLocalStorageRuntime(
              protectedStorage: _Storage(),
              cleanup: _Storage(),
              serverOrigin: origin,
              executorFactory: (_) => NativeDatabase(file),
            );
            final opened = await storage.prepareForSession(
              userId: localUserId,
              deviceId: localDeviceId,
              isRegisterScope: false,
              replacedKnownDevice: false,
            );
            final db = (opened as Success<LocalDatabase>).value;
            await device.close();
            device = await VolatileDevice.open(
              userId: localUserId,
              deviceId: localDeviceId,
              existingDatabase: db,
            );
            await _seedIdentity(db, master: ownMaster, signing: ownSigning);
            await db
                .into(db.accountIdentities)
                .insert(
                  AccountIdentitiesCompanion.insert(
                    verifiedPublicStateCiphertext: Uint8List(1),
                    recoveryStatus: 4,
                  ),
                );
            await SecureSessionTokenAdapter(storage).replace(
              SessionTokens(
                accessToken: AccessToken(
                  value: 'fixture',
                  expiresAt: clock.now().add(const Duration(days: 20)),
                  scope: SessionScope.full,
                ),
                userId: localUserId,
                deviceId: localDeviceId,
                username: 'alice',
              ),
            );
            contacts = DriftContactRepository(
              db,
              crypto: const _IdentityCrypto(),
            );
            await seedVerifiedPeer();
            final sessionId = _fill(0x5a, 16);
            if (initial) {
              await contacts.storeCarriedOverConfirmations([
                CarriedOverConfirmation(
                  peerUserId: peerUserId,
                  peerMasterPublic: peerMaster,
                  ownMasterPublic: ownMaster,
                ),
              ]);
            } else {
              await device.holdSession(
                peerUserId: peerUserId,
                peerDeviceId: peerDeviceId,
                sessionId: sessionId,
              );
              final raw = await encodeKind3Notice(
                signerId: peerUserId,
                signerSigning: peerSigning,
                subjectId: localUserId,
                subjectMaster: ownMaster,
                replyRequested: false,
              );
              final notice = tryParseKind3VerificationNoticeBytes(raw)!;
              await contacts.storeVerificationClaim(
                PeerVerificationClaim(
                  peerUserId: peerUserId,
                  signerUserId: peerUserId,
                  subjectUserId: localUserId,
                  subjectMasterPublic: ownMaster,
                  signature: notice.signature,
                  rawNoticeBytes: raw,
                  replyRequested: false,
                  receivedAtMs: clock.now().millisecondsSinceEpoch,
                  fromSnapshot: false,
                ),
              );
            }
            expect(
              await contacts.readDirectConversationTrustState(peerUserId),
              DirectConversationTrustState.mutual,
            );
            for (final key in [
              'contacts.directory_migrated.v1',
              'contacts.mutual_trust_migrated.v1',
            ]) {
              await db
                  .into(db.localPreferences)
                  .insert(
                    LocalPreferencesCompanion.insert(
                      preferenceKey: key,
                      valueCiphertext: Uint8List.fromList([1]),
                      valueVersion: 1,
                    ),
                  );
            }
            final chosen = sustained || initial;
            await DriftSustainedDeliveryStore(db).writeEnabled(enabled: chosen);
            final messenger = TestDefaultBinaryMessengerBinding
                .instance
                .defaultBinaryMessenger;
            const service = MethodChannel(
              'communication_platform/sustained_delivery',
            );
            final previousPlatform = debugDefaultTargetPlatformOverride;
            debugDefaultTargetPlatformOverride = TargetPlatform.android;
            final controls = <String>[];
            messenger.setMockMethodCallHandler(service, (call) async {
              controls.add(call.method);
              return {
                'running': call.method == 'start',
                'exempt': true,
                'alertsEnabled': true,
              };
            });
            addTearDown(() {
              debugDefaultTargetPlatformOverride = previousPlatform;
              messenger.setMockMethodCallHandler(service, null);
            });
            final http = delivery.FakeBackend();
            final sockets = delivery.FakeSocketConnector();
            final alerts = RecordingAlertPresenter();
            final assembly = AuthenticationAssembly.create(
              serverOrigin: origin,
              localStorage: storage,
              timeSource: clock,
              enrollmentCrypto: const UnsupportedEnrollmentCrypto(),
              dio: Dio()..httpClientAdapter = http,
              socketConnector: sockets,
            );
            final runtime = ApplicationRuntime.forTest(
              environment: AppEnvironment.development,
              platform: BootstrapPlatform.android,
              configuration: const ConfigurationNotProvisioned(
                ConfigurationFailureKind.missingProvisioning,
              ),
              localStorage: storage,
              authentication: assembly,
              providerRetry: (_, _) => null,
              extraOverrides: [
                peerIdentityRemoteProvider.overrideWithValue(remote),
                timeSourceProvider.overrideWithValue(clock),
                applicationProtocolProvider.overrideWithValue(protocol),
                contactControlCryptoProvider.overrideWithValue(controlCrypto),
                deviceControlCryptoProvider.overrideWithValue(deviceControl),
                identityCryptoProvider.overrideWithValue(
                  const _IdentityCrypto(),
                ),
                pairwiseSessionCryptoProvider.overrideWithValue(crypto),
                messageAlertPresenterProvider.overrideWithValue(alerts),
              ],
            );
            final inner = await encodeDmMessage(1);
            final blob = initial
                ? initialFromPeer(inner)
                : FakeRatchetCrypto.regularEnvelope(
                    sessionId: sessionId,
                    messageNumber: 1,
                    recipientDeviceId: localDeviceId,
                    inner: inner,
                  );
            final id = protocolUuidString(sequentialId(1));
            void queue() =>
                http.enqueueDrain([(id: id, sequence: 1, blob: blob)]);
            if (!sustained) queue();
            final atAck = <int>[];
            http.beforeAck = () async =>
                atAck.add((await db.select(db.messages).get()).length);
            if (sustained) {
              final channel = SustainedDeliveryHandshake()..listen();
              final network = delivery.FakeNetworkPort();
              final run = runSustainedDeliveryWithRuntime(
                runtime,
                channel,
                network: network,
              );
              for (
                var i = 0;
                i < 500 && http.pathsFor(delivery.RestMethodProbe.get).isEmpty;
                i++
              ) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              expect(
                http.pathsFor(delivery.RestMethodProbe.get),
                contains('/api/v1/me/envelopes'),
              );
              Future<void> tick() => messenger.handlePlatformMessage(
                PlatformDeferredDeliveryScheduler.channelName,
                const StandardMethodCodec().encodeMethodCall(
                  const MethodCall('runCatchUp'),
                ),
                (_) {},
              );
              final acknowledging = Completer<void>();
              final release = Completer<void>();
              http.beforeAck = () async {
                atAck.add((await db.select(db.messages).get()).length);
                acknowledging.complete();
                await release.future;
              };
              queue();
              var done = false;
              final drain = tick().whenComplete(() => done = true);
              await acknowledging.future.timeout(const Duration(seconds: 10));
              expect(done, isFalse);
              release.complete();
              await drain;
              expect(done, isTrue);
              // Redelivery on another scheduled tick while the socket stays silent.
              queue();
              await tick();
              for (var i = 0; i < 200 && alerts.shown.isEmpty; i++) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              await TestDefaultBinaryMessengerBinding
                  .instance
                  .defaultBinaryMessenger
                  .handlePlatformMessage(
                    'communication_platform/sustained_delivery',
                    const StandardMethodCodec().encodeMethodCall(
                      const MethodCall('standDown'),
                    ),
                    (_) {},
                  );
              expect(await run, SustainedRunOutcome.held);
              channel.release();
              await network.dispose();
              expect(sockets.connections, hasLength(1));
            } else {
              expect(
                await runDeferredDeliveryCatchUpWithRuntime(
                  runtime,
                  DeferredCatchUpHandshake(),
                ),
                DeferredCatchUpOutcome.delivered,
              );
            }
            expect(
              controls,
              sustained
                  ? isEmpty
                  : equals(['platformState', if (chosen) 'start']),
            );
            expect(atAck, [1]);
            expect(http.acknowledgedIds, [id]);
            expect(alerts.shown, [MessageAlertBody.oneMessage]);
            expect(
              http.sends.expand((batch) => batch.deviceIds),
              contains(peerDeviceId),
            );
            expect(
              protocol.events.values
                  .whereType<SupportedApplicationEvent>()
                  .where(
                    (item) =>
                        item.event.kind ==
                        ApplicationEventKind.receiptDelivered,
                  ),
              hasLength(1),
            );
            final reopened = LocalDatabase(NativeDatabase(file));
            try {
              expect(
                await reopened.select(reopened.messages).get(),
                hasLength(1),
              );
              expect(
                (await reopened.select(reopened.conversations).getSingle())
                    .unreadCount,
                1,
              );
            } finally {
              await reopened.close();
            }
          },
        );
      }
    }

    Future<void> seedMutual() async {
      await seedVerifiedPeer();
      await contacts.storeCarriedOverConfirmations([
        CarriedOverConfirmation(
          peerUserId: peerUserId,
          peerMasterPublic: peerMaster,
          ownMasterPublic: ownMaster,
        ),
      ]);
      expect(
        await contacts.readDirectConversationTrustState(peerUserId),
        DirectConversationTrustState.mutual,
      );
    }

    Future<void> reopenInbox() async {
      final temp = await Directory.systemTemp.createTemp('inbox-restart');
      restartDirectory = temp;
      final file = File('${temp.path}/protected.sqlite');
      await device.database.customStatement('VACUUM INTO ?', [file.path]);
      await device.close();
      device = await VolatileDevice.open(
        userId: localUserId,
        deviceId: localDeviceId,
        existingDatabase: LocalDatabase(NativeDatabase(file)),
      );
      contacts = DriftContactRepository(
        device.database,
        crypto: const _IdentityCrypto(),
        clock: clock.now,
      );
      sync = DriftSyncStore(
        device.database,
        identityCrypto: const _IdentityCrypto(),
        clock: clock,
      );
      configureAuthentication();
      configureInbox(senders);
    }

    test(
      'deferred first DM survives duplicate pages, another session, restart and a lost ack',
      () async {
        await seedMutual();
        senders.unavailable = true;
        String id(int i) => protocolUuidString(sequentialId(i));
        final session = _fill(0x5a, 16);
        final other = _fill(0x69, 16);
        await device.holdSession(
          peerUserId: peerUserId,
          peerDeviceId: secondPeerDeviceId,
          sessionId: other,
        );
        final first = SyncEnvelope(
          id: id(1),
          sequence: 1,
          exactCiphertext: initialFromPeer(await encodeDmMessage(1)),
        );
        Future<SyncEnvelope> regular(int i, {bool independent = false}) async =>
            SyncEnvelope(
              id: id(i),
              sequence: i,
              exactCiphertext: FakeRatchetCrypto.regularEnvelope(
                sessionId: independent ? other : session,
                messageNumber: independent ? 0 : i - 1,
                recipientDeviceId: localDeviceId,
                inner: await encodeDmMessage(
                  i,
                  senderDevice: independent ? secondPeerDeviceId : peerDeviceId,
                ),
              ),
            );
        final second = await regular(2);
        final third = await regular(3);
        syncRemote.drainQueue.addAll([
          first,
          second,
          third,
          await regular(4, independent: true),
        ]);
        await engine.synchronize();
        expect(syncRemote.acked, [id(4)]);
        syncRemote.drainQueue.addAll([first, second, third, await regular(5)]);
        await engine.synchronize();
        expect(syncRemote.acked, [id(4)]);
        await reopenInbox();
        final db = device.database;
        final pending = (await db.select(db.inboxEnvelopes).get()).where(
          (r) => r.sequence != 4,
        );
        expect(pending, hasLength(4));
        expect(
          pending.every(
            (r) =>
                r.inspectionFailures == 0 &&
                r.heldAt == null &&
                !r.readyToAcknowledge,
          ),
          isTrue,
        );
        expect(await db.select(db.quarantineRecords).get(), isEmpty);
        expect(await db.select(db.messages).get(), hasLength(1));
        expect(await device.sessionWith(peerDeviceId), isNull);
        senders.unavailable = false;
        syncRemote.loseAck = true;
        clock.current = clock.current.add(const Duration(seconds: 2));
        await engine.synchronize();
        final expected = [
          for (var i = 1; i <= 5; i++) protocolBytesToHex(sequentialId(i)),
        ];
        final alerts = DriftMessageAlertStore(db);
        final work =
            (await alerts.readPending(limit: 10)
                    as Success<List<PendingMessageAlert>>)
                .value;
        expect(work.map((r) => r.messageId), unorderedEquals(expected));
        expect(work.every((r) => !r.alerted), isTrue);
        await alerts.markAlerted(expected);
        syncRemote.loseAck = false;
        syncRemote.drainQueue.addAll([first, second, third]);
        clock.current = clock.current.add(const Duration(seconds: 2));
        await engine.synchronize();
        expect(syncRemote.acked, [id(4), id(1), id(2), id(3), id(5)]);
        expect(
          (await db.select(db.messages).get()).map((r) => r.messageId),
          unorderedEquals(expected),
        );
        expect((await db.select(db.conversations).getSingle()).unreadCount, 5);
        expect(
          (await db.select(db.pendingApplicationReceipts).get()).map(
            (r) => r.messageId,
          ),
          unorderedEquals(expected),
        );
        expect(
          (await alerts.readPending(limit: 10)
                  as Success<List<PendingMessageAlert>>)
              .value
              .every((r) => r.alerted),
          isTrue,
        );
        expect((await device.sessionWith(peerDeviceId))!.stateVersion, 4);
        expect(await db.select(db.pairwiseReplayMarkers).get(), hasLength(5));
        expect(await db.select(db.pairwiseConsumedPrekeys).get(), hasLength(1));
        expect(await db.select(db.inboxEnvelopes).get(), isEmpty);
        expect(
          (await db.select(db.syncCheckpoints).getSingle())
              .highestContiguousAckedSequence,
          5,
        );
      },
    );

    for (final initial in [true, false]) {
      for (final fault in ['identity', 'verification']) {
        test(
          'unavailable $fault preserves ${initial ? "initial" : "regular"} DM until retry',
          () async {
            final db = device.database;
            await seedMutual();
            final session = _fill(0x5a, 16);
            if (!initial) {
              await device.holdSession(
                peerUserId: peerUserId,
                peerDeviceId: peerDeviceId,
                sessionId: session,
              );
            }
            final before = await device.sessionWith(peerDeviceId);
            final inner = await encodeDmMessage(1);
            final envelope = SyncEnvelope(
              id: protocolUuidString(sequentialId(1)),
              sequence: 1,
              exactCiphertext: initial
                  ? initialFromPeer(inner)
                  : FakeRatchetCrypto.regularEnvelope(
                      sessionId: session,
                      messageNumber: 1,
                      recipientDeviceId: localDeviceId,
                      inner: inner,
                    ),
            );
            syncRemote.drainQueue.add(envelope);
            var unavailable = true;
            if (fault == 'identity') {
              await (db.delete(db.secureSecrets)..where(
                    (r) => r.secretId.equals('account-cross-signing-state-v1'),
                  ))
                  .go();
            } else {
              contacts = DriftContactRepository(
                db,
                crypto: _IdentityCrypto(unavailable: () => unavailable),
                clock: clock.now,
              );
              configureInbox(senders);
            }
            await engine.synchronize();
            expect(syncRemote.acked, isEmpty);
            final pending = await db.select(db.inboxEnvelopes).getSingle();
            expect(pending.inspectionFailures, 0);
            expect(pending.nextAttemptAt, isNotNull);
            expect(
              (await device.sessionWith(peerDeviceId))?.stateVersion,
              before?.stateVersion,
            );
            expect(await db.select(db.pairwiseConsumedPrekeys).get(), isEmpty);
            expect(await db.select(db.messages).get(), isEmpty);
            expect(syncRemote.sentBatches, isEmpty);
            unavailable = false;
            if (fault == 'identity') {
              await _seedIdentity(db, master: ownMaster, signing: ownSigning);
            }
            await engine.synchronize();
            expect(syncRemote.acked, isEmpty);
            clock.current = clock.current.add(const Duration(seconds: 2));
            await engine.synchronize();
            expect(syncRemote.acked, [envelope.id]);
            expect(await db.select(db.messages).get(), hasLength(1));
          },
        );
      }
    }

    for (final encrypted in [false, true]) {
      test(
        'unavailable verification retains ${encrypted ? "ciphertext" : "preparation"}',
        () async {
          await seedMutual();
          final db = device.database;
          final echo = localMessageCommit(seed: 7, counter: 1);
          final sealed = sealedSendFor(echo, targets: 2);
          expect(
            await device.store.commitLocalEcho(
              operationId: sealed.operationId,
              eventId: sealed.eventId,
              currentUserId: localUserId,
              currentDeviceId: localDeviceId,
              peerUserId: peerUserId,
              openedLocalPayload: echo.canonicalBytes,
              applicationEvent: echo,
            ),
            isA<Success<void>>(),
          );
          if (encrypted) {
            expect(
              await device.store.commitPreparedSend(sealed),
              isA<Success<void>>(),
            );
            final first = await sync.beginNextOutboxBatch(now: clock.now());
            final batch = (first as Success<OutboxBatch?>).value!;
            await sync.recordOutboxAcceptance(
              batch: batch,
              acceptance: OutboxAcceptance(
                accepted: 1,
                staleDeviceIds: const {},
                fullDeviceIds: {batch.targets.last.recipientDeviceId},
              ),
              now: clock.now(),
              retryFullAt: clock.now(),
            );
          }
          var unavailable = true;
          final verifier = _IdentityCrypto(unavailable: () => unavailable);
          contacts = DriftContactRepository(db, crypto: verifier);
          sync = DriftSyncStore(db, identityCrypto: verifier, clock: clock);
          final worker = DurableSyncEngine(
            store: sync,
            remote: syncRemote,
            inspector: inspector,
            staleDeviceRefresh: const _NoopStaleRefresh(),
            clock: clock,
            jitter: const _ZeroJitter(),
            sendPreparation: PairwiseSendPreparationAdapter(
              fanout,
              isDirectMutual: (id) async =>
                  await contacts.readDirectConversationTrustState(id) ==
                  DirectConversationTrustState.mutual,
            ),
          );
          await worker.synchronize();
          expect(syncRemote.sentBatches, isEmpty);
          final next = (await sync.readProjection() as Success<SyncProjection>)
              .value
              .nextRetryAt;
          expect(next, isNotNull);
          expect(next!.isAfter(clock.now()), isTrue);
          unavailable = false;
          await worker.synchronize();
          expect(syncRemote.sentBatches, isEmpty);
          clock.current = next;
          await worker.synchronize();
          final sent = syncRemote.sentBatches.single;
          expect(sent.operationId, sealed.operationId);
          if (encrypted) {
            expect(
              sent.targets.single.recipientDeviceId,
              sealed.targets.last.recipientDeviceId,
            );
            expect(
              sent.targets.single.exactCiphertext,
              sealed.targets.last.exactCiphertext,
            );
          }
        },
      );
    }

    test('unavailable trust cannot remove a direct profile route', () async {
      await seedMutual();
      await contacts.saveLocalContact(
        userId: peerUserId,
        username: 'bob',
        localDeviceId: localDeviceId,
        ownUserId: localUserId,
      );
      var unavailable = true;
      final repository = DriftContactRepository(
        device.database,
        crypto: _IdentityCrypto(unavailable: () => unavailable),
      );
      final result = await device.store.computeEligibleAudience(
        localUserId,
        contacts: repository,
      );
      expect(result, isA<FailureResult<Map<String, String?>>>());
      unavailable = false;
      final retry = await device.store.computeEligibleAudience(
        localUserId,
        contacts: repository,
      );
      expect((retry as Success<Map<String, String?>>).value, {
        peerUserId: null,
      });
    });

    test(
      'own-device verification retries when attestation is unavailable',
      () async {
        await seedVerifiedPeer();
        var unavailable = true;
        final authentication = ClientAuthenticationService(
          local: contacts,
          remote: remote,
          clock: clock,
          crypto: _IdentityCrypto(unavailable: () => unavailable),
        );
        final bytes = await encodeKind3Notice(
          signerId: localUserId,
          signerSigning: ownSigning,
          subjectId: peerUserId,
          subjectMaster: peerMaster,
          replyRequested: false,
        );
        final record =
            (await controlCrypto.decodeContactControl(bytes)
                        as Success<ContactControlPayload>)
                    .value
                as MasterVerificationNoticeRecord;
        final failed = await authentication.prepareOwnDeviceVerification(
          record: record,
        );
        expect(
          failed,
          isA<FailureResult<Object?>>().having(
            (result) => result.failure,
            'failure',
            isA<StorageFailure>(),
          ),
        );
        unavailable = false;
        expect(
          await authentication.prepareOwnDeviceVerification(record: record),
          isA<Success<Object?>>(),
        );
      },
    );

    for (final kind in ['edit', 'receipt', 'unsupported', 'notice']) {
      test('temporary verification leaves a direct $kind pending', () async {
        await seedMutual();
        final db = device.database;
        final session = _fill(0x5a, 16);
        await device.holdSession(
          peerUserId: peerUserId,
          peerDeviceId: peerDeviceId,
          sessionId: session,
        );
        final before = await device.sessionWith(peerDeviceId);
        final target = sequentialId(9);
        final edit = kind == 'edit';
        if (edit || kind == 'receipt') {
          await applyCommit(
            db,
            applicationCommit(
              eventId: target,
              conversationId: peerDirectConvBytes,
              kind: ApplicationEventKind.messageCreate,
              senderUser: edit ? peerUserId : localUserId,
              senderDevice: edit ? peerDeviceId : localDeviceId,
              counter: 1,
              body: MessageCreateBody(messageId: target, text: 'fixture'),
              localOrigin: !edit,
            ),
          );
        }
        final Uint8List inner;
        if (kind == 'notice') {
          inner = await encodeKind3Notice(
            signerId: peerUserId,
            signerSigning: peerSigning,
            subjectId: localUserId,
            subjectMaster: ownMaster,
            replyRequested: false,
          );
        } else if (kind == 'unsupported') {
          inner = protocol.registerUnsupported(
            senderUserId: protocolUuidBytes(peerUserId),
            senderDeviceId: protocolUuidBytes(peerDeviceId),
            eventId: sequentialId(10),
            conversationId: peerDirectConvBytes,
            senderCounter: 2,
          );
        } else {
          final event = applicationCommit(
            eventId: sequentialId(10),
            conversationId: peerDirectConvBytes,
            kind: edit
                ? ApplicationEventKind.messageEdit
                : ApplicationEventKind.receiptDelivered,
            senderUser: peerUserId,
            senderDevice: peerDeviceId,
            counter: 2,
            body: edit
                ? MessageEditBody(
                    targetMessageId: target,
                    replacementText: 'edited',
                    revision: 1,
                  )
                : ReceiptBody(messageIds: [target]),
          );
          inner =
              (await protocol.encode(event.event) as Success<Uint8List>).value;
        }
        final id = protocolUuidString(sequentialId(1));
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: id,
            sequence: 1,
            exactCiphertext: FakeRatchetCrypto.regularEnvelope(
              sessionId: session,
              messageNumber: 1,
              recipientDeviceId: localDeviceId,
              inner: inner,
            ),
          ),
        );
        var unavailable = true;
        contacts = DriftContactRepository(
          db,
          crypto: _IdentityCrypto(unavailable: () => unavailable),
          clock: clock.now,
        );
        configureInbox(senders);
        await engine.synchronize();
        expect(syncRemote.acked, isEmpty);
        expect(await db.select(db.pairwiseReplayMarkers).get(), isEmpty);
        expect(
          (await device.sessionWith(peerDeviceId))?.stateVersion,
          before?.stateVersion,
        );
        final waiting = await db.select(db.inboxEnvelopes).getSingle();
        expect(waiting.inspectionFailures, 0);
        unavailable = false;
        clock.current = waiting.nextAttemptAt!.toUtc();
        await engine.synchronize();
        expect(syncRemote.acked, [id]);
        expect(await db.select(db.pairwiseReplayMarkers).get(), hasLength(1));
        if (kind == 'notice') {
          expect(await contacts.readVerificationClaim(peerUserId), isNotNull);
        }
      });
    }

    test('released signed notice survives a concurrent durable send', () async {
      final db = device.database;
      final session = _fill(0x5a, 16);
      final target = protocolUuidString(sequentialId(2));
      final notice = await encodeKind3Notice(
        signerId: peerUserId,
        signerSigning: peerSigning,
        subjectId: localUserId,
        subjectMaster: ownMaster,
        replyRequested: false,
      );
      syncRemote.drainQueue.addAll([
        SyncEnvelope(
          id: protocolUuidString(sequentialId(1)),
          sequence: 1,
          exactCiphertext: initialFromPeer(await encodeDmMessage(1)),
        ),
        SyncEnvelope(
          id: target,
          sequence: 2,
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: session,
            messageNumber: 1,
            recipientDeviceId: localDeviceId,
            inner: notice,
          ),
        ),
      ]);
      Future<InboxEnvelope> row() => (db.select(
        db.inboxEnvelopes,
      )..where((r) => r.envelopeId.equals(target))).getSingle();
      final held = (await engine.synchronize() as Success<SyncRunReport>).value;
      expect(held.heldEnvelopes, 2);
      expect(syncRemote.acked.length, 2);
      final original = await row();
      expect(original.processingState, InboxProcessingState.held.index);
      await seedVerifiedPeer();
      await sync.releaseHeldEnvelopes(
        senderUserId: peerUserId,
        dueAt: clock.now(),
      );

      late PairwiseSession winner;
      final barrier = _ReceiveBarrier(target, (attempt) async {
        if (attempt == 1) winner = await advanceSender(durable: true);
      });
      configureInbox(senders, barrier: barrier);
      final stale =
          (await engine.synchronize() as Success<SyncRunReport>).value;
      expect(barrier.calls, 1);
      expect(stale.quarantinedEnvelopes, 0);
      expect(stale.failedInspections, 1);
      expect(syncRemote.acked.length, 2);
      final waiting = await row();
      expect(waiting.processingState, InboxProcessingState.received.index);
      expect(waiting.readyToAcknowledge, isFalse);
      expect(waiting.inspectionFailures, original.inspectionFailures);
      expect(waiting.heldAt == original.heldAt, isTrue);
      expect(waiting.heldSenderUserId == original.heldSenderUserId, isTrue);
      expect(waiting.heldInitial, isFalse);
      expect(listEquals(waiting.heldSessionId, original.heldSessionId), isTrue);
      expect(
        listEquals(waiting.envelopeCiphertext, original.envelopeCiphertext),
        isTrue,
      );
      expect(waiting.nextAttemptAt!.isAfter(clock.now()), isTrue);
      expect(await device.sessionWith(peerDeviceId) == winner, isTrue);
      expect(await contacts.readVerificationClaim(peerUserId) == null, isTrue);
      expect((await db.select(db.pairwiseConsumedPrekeys).get()).length, 1);
      expect((await db.select(db.pairwiseReplayMarkers).get()).length, 1);
      expect((await db.select(db.inboxEventDeduplications).get()).length, 1);

      clock.current = waiting.nextAttemptAt!.toUtc();
      final retry =
          (await engine.synchronize() as Success<SyncRunReport>).value;
      expect(barrier.calls, 2);
      expect(retry.inspectedEnvelopes, 1);
      expect(
        (await row()).processingState,
        InboxProcessingState.acknowledged.index,
      );
      expect((await row()).heldSenderUserId == null, isTrue);
      expect(
        await contacts.readDirectConversationTrustState(peerUserId),
        DirectConversationTrustState.mutual,
      );
      expect((await db.select(db.pairwiseReplayMarkers).get()).length, 2);
      expect((await db.select(db.inboxEventDeduplications).get()).length, 2);
      expect((await db.select(db.pairwiseConsumedPrekeys).get()).length, 1);
      expect(
        (await device.sessionWith(peerDeviceId))!.stateVersion,
        winner.stateVersion + 1,
      );
      expect(syncRemote.acked.length, 2);
    });

    for (final kind in [
      ApplicationEventKind.messageCreate,
      ApplicationEventKind.receiptDelivered,
      ApplicationEventKind.receiptRead,
    ]) {
      test('reinspects ${kind.name} after repeated volatile sends', () async {
        final db = device.database;
        await seedVerifiedPeer();
        final session = _fill(0x5a, 16);
        final notice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: false,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(1)),
            sequence: 1,
            exactCiphertext: initialFromPeer(notice),
          ),
        );
        await engine.synchronize();
        expect(
          await contacts.readDirectConversationTrustState(peerUserId),
          DirectConversationTrustState.mutual,
        );

        final text = kind == ApplicationEventKind.messageCreate;
        final messageId = sequentialId(10);
        if (!text) {
          await applyCommit(
            db,
            applicationCommit(
              eventId: messageId,
              conversationId: peerDirectConvBytes,
              kind: ApplicationEventKind.messageCreate,
              senderUser: localUserId,
              senderDevice: localDeviceId,
              counter: 1,
              body: MessageCreateBody(messageId: messageId, text: 'local'),
              localOrigin: true,
            ),
          );
        }
        final event = applicationCommit(
          eventId: sequentialId(11),
          conversationId: peerDirectConvBytes,
          kind: kind,
          senderUser: peerUserId,
          senderDevice: peerDeviceId,
          counter: 2,
          body: text
              ? MessageCreateBody(messageId: sequentialId(11), text: 'inbound')
              : ReceiptBody(messageIds: [messageId]),
        );
        final target = protocolUuidString(sequentialId(2));
        final frame = FakeRatchetCrypto.regularEnvelope(
          sessionId: session,
          messageNumber: 1,
          recipientDeviceId: localDeviceId,
          inner:
              (await protocol.encode(event.event) as Success<Uint8List>).value,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(id: target, sequence: 2, exactCiphertext: frame),
        );

        const conflicts = 9;
        late PairwiseSession winner;
        final barrier = _ReceiveBarrier(target, (attempt) async {
          if (attempt <= conflicts) {
            winner = await advanceSender(durable: false);
          }
        });
        configureInbox(senders, barrier: barrier);
        for (var attempt = 1; attempt <= conflicts; attempt++) {
          final run =
              (await engine.synchronize() as Success<SyncRunReport>).value;
          expect(run.failedInspections, 1);
          expect(run.quarantinedEnvelopes, 0);
          expect(barrier.calls, attempt);
          expect(await device.sessionWith(peerDeviceId) == winner, isTrue);
          final waiting = await (db.select(
            db.inboxEnvelopes,
          )..where((r) => r.envelopeId.equals(target))).getSingle();
          expect(listEquals(waiting.envelopeCiphertext, frame), isTrue);
          expect(waiting.inspectionFailures, 0);
          expect(waiting.readyToAcknowledge, isFalse);
          expect(
            waiting.nextAttemptAt!.difference(clock.now()),
            const Duration(seconds: 1),
          );
          expect(syncRemote.acked.contains(target), isFalse);
          expect((await db.select(db.receipts).get()).length, 0);
          expect((await db.select(db.pairwiseConsumedPrekeys).get()).length, 1);
          if (attempt == 1) {
            expect((await db.select(db.pairwiseReplayMarkers).get()).length, 1);
            expect(
              (await db.select(db.inboxEventDeduplications).get()).length,
              1,
            );
            expect((await db.select(db.messages).get()).length, text ? 0 : 1);
            expect(
              (await db.select(db.storedApplicationEvents).get()).length,
              text ? 0 : 1,
            );

            // The deferred head must not block another due session.
            final other = _fill(0x62, 16);
            await device.holdSession(
              peerUserId: peerUserId,
              peerDeviceId: secondPeerDeviceId,
              sessionId: other,
            );
            final otherId = protocolUuidString(sequentialId(3));
            syncRemote.drainQueue.add(
              SyncEnvelope(
                id: otherId,
                sequence: 3,
                exactCiphertext: FakeRatchetCrypto.regularEnvelope(
                  sessionId: other,
                  messageNumber: 0,
                  recipientDeviceId: localDeviceId,
                  inner: await encodeDmMessage(
                    12,
                    senderDevice: secondPeerDeviceId,
                  ),
                ),
              ),
            );
            final otherRun =
                (await engine.synchronize() as Success<SyncRunReport>).value;
            expect(otherRun.inspectedEnvelopes, 1);
            expect(syncRemote.acked.contains(otherId), isTrue);
            expect(barrier.calls, 1);
          }
          clock.current = waiting.nextAttemptAt!.toUtc();
        }
        final success =
            (await engine.synchronize() as Success<SyncRunReport>).value;
        expect(success.inspectedEnvelopes, 1);
        expect(success.acknowledgedEnvelopes, 1);
        await engine.synchronize();
        expect(barrier.calls, conflicts + 1);
        expect(syncRemote.acked.where((id) => id == target).length, 1);
        expect((await db.select(db.quarantineRecords).get()).length, 0);
        expect((await db.select(db.pairwiseReplayMarkers).get()).length, 3);
        expect((await db.select(db.inboxEventDeduplications).get()).length, 3);
        expect((await db.select(db.messages).get()).length, 2);
        final received = (await device.sessionWith(peerDeviceId))!;
        expect(received.stateVersion, winner.stateVersion + 1);
        expect(
          listEquals(
            received.opaqueCryptoStateHandle,
            FakeRatchetCrypto.sessionState(
              remoteDeviceId: peerDeviceId,
              sendCount: conflicts,
              receiveCount: 2,
            ),
          ),
          isTrue,
        );
        if (!text) {
          final receipt = await db.select(db.receipts).getSingle();
          expect(
            receipt.receiptState,
            kind == ApplicationEventKind.receiptRead
                ? MessageReceiptState.read.index
                : MessageReceiptState.delivered.index,
          );
        }
      });
    }

    test(
      'a temporary notice verification failure cannot lose the following DM on an established session',
      () async {
        await seedVerifiedPeer();
        final session = _fill(0x58, 16);
        await device.holdSession(
          peerUserId: peerUserId,
          peerDeviceId: peerDeviceId,
          sessionId: session,
        );
        var unavailable = true;
        contacts = DriftContactRepository(
          device.database,
          crypto: _IdentityCrypto(
            unavailable: () {
              final failed = unavailable;
              unavailable = false;
              return failed;
            },
          ),
          clock: clock.now,
        );
        configureInbox(senders);
        final notice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: false,
        );
        final dm = await encodeDmMessage(2);
        for (final (n, bytes) in [notice, dm].indexed) {
          syncRemote.drainQueue.add(
            SyncEnvelope(
              id: protocolUuidString(sequentialId(n + 1)),
              sequence: n + 1,
              exactCiphertext: FakeRatchetCrypto.regularEnvelope(
                sessionId: session,
                messageNumber: n,
                recipientDeviceId: localDeviceId,
                inner: bytes,
              ),
            ),
          );
        }
        await engine.synchronize();
        expect(syncRemote.acked, isEmpty);
        unavailable = false;
        clock.current = clock.current.add(const Duration(seconds: 2));
        await engine.synchronize();
        expect(syncRemote.acked, hasLength(2));
        final db = device.database;
        expect(await db.select(db.messages).get(), hasLength(1));
        expect(await db.select(db.pairwiseReplayMarkers).get(), hasLength(2));
      },
    );

    test('a regular notice with an invalid signature stays terminal', () async {
      await seedVerifiedPeer();
      final session = _fill(0x5a, 16);
      await device.holdSession(
        peerUserId: peerUserId,
        peerDeviceId: peerDeviceId,
        sessionId: session,
      );
      final before = await device.sessionWith(peerDeviceId);
      final notice = await encodeKind3Notice(
        signerId: peerUserId,
        signerSigning: peerSigning,
        subjectId: localUserId,
        subjectMaster: ownMaster,
        replyRequested: false,
        badSignature: true,
      );
      syncRemote.drainQueue.add(
        SyncEnvelope(
          id: protocolUuidString(sequentialId(1)),
          sequence: 1,
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: session,
            messageNumber: 0,
            recipientDeviceId: localDeviceId,
            inner: notice,
          ),
        ),
      );
      final report =
          (await engine.synchronize() as Success<SyncRunReport>).value;
      expect(report.quarantinedEnvelopes, 1);
      expect(report.acknowledgedEnvelopes, 1);
      expect(report.failedInspections, 0);
      expect(await device.sessionWith(peerDeviceId) == before, isTrue);
      expect(await contacts.readVerificationClaim(peerUserId) == null, isTrue);
    });

    test(
      'retries a verification notice and unlocks the watched chat',
      () async {
        await seedVerifiedPeer();
        configureInbox(
          ContactPairwiseLiveDeviceResolverAdapter(
            delegate: authService,
            currentUserId: localUserId,
          ),
        );

        final observed = <DirectConversationTrustState>[];
        final firstProjection = Completer<ContactProjection?>();
        final mutual = Completer<void>();
        final subscription = contacts.watchContact(peerUserId).listen((
          contact,
        ) {
          if (!firstProjection.isCompleted) firstProjection.complete(contact);
          if (contact == null) return;
          observed.add(contact.directTrustState);
          if (contact.isMutual && !mutual.isCompleted) mutual.complete();
        });
        addTearDown(subscription.cancel);
        final first = (await firstProjection.future)!;
        expect(
          first.directTrustState,
          DirectConversationTrustState.awaitingPeer,
        );
        expect(first.isMutual, isFalse);

        final dueAt = clock.now().add(const Duration(seconds: 1));
        clock.current = clock.now().add(const Duration(milliseconds: 950));
        const retryAfter = Duration(seconds: 1);
        remote.nextIdentityFailure = const BackendFailure(
          BackendFailureCode.throttled,
          retryAfter: retryAfter,
        );
        final envelopeId = protocolUuidString(sequentialId(1));
        final notice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: false,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: envelopeId,
            sequence: nextSequence++,
            exactCiphertext: initialFromPeer(notice),
          ),
        );

        final delay = lifecycle.ManualDelay();
        final supervisor = SyncLifecycleSupervisor(
          engine: engine,
          store: sync,
          realtime: lifecycle.FakeRealtimeSyncPort(),
          network: lifecycle.FakeNetworkPort(NetworkAvailability.available),
          lifecycle: lifecycle.FakeLifecyclePort(
            ApplicationExecutionState.foreground,
          ),
          polling: lifecycle.FakePollingPort(),
          clock: clock,
          jitter: const _ZeroJitter(),
          delay: delay,
        );
        addTearDown(supervisor.dispose);
        final projected = supervisor.projections.firstWhere(
          (p) => p.nextRetryAt != null,
        );
        await supervisor.start();
        final inbox = device.database.select(device.database.inboxEnvelopes);
        final waiting = await inbox.getSingle();
        expect(waiting.envelopeId, envelopeId);
        expect(waiting.processingState, InboxProcessingState.received.index);
        expect(waiting.attemptCount, 1);
        expect(waiting.inspectionFailures, 0);
        expect(waiting.nextAttemptAt?.toUtc(), dueAt);
        final projection =
            await sync.readProjection() as Success<SyncProjection>;
        expect(projection.value.nextRetryAt?.toUtc(), dueAt);
        expect(syncRemote.acked, isEmpty);
        expect(await contacts.readVerificationClaim(peerUserId), isNull);
        expect(
          await contacts.readDirectConversationTrustState(peerUserId),
          DirectConversationTrustState.awaitingPeer,
        );

        clock.current = dueAt;
        expect((await projected).nextRetryAt?.toUtc(), dueAt);
        delay.elapse(const Duration(seconds: 1));
        await Future.any([
          mutual.future,
          Future<void>.delayed(const Duration(seconds: 2)),
        ]);
        expect(observed.last, DirectConversationTrustState.mutual);
        await supervisor.waitForActiveCycle();
        expect(syncRemote.acked, [envelopeId]);
        final claim = (await contacts.readVerificationClaim(peerUserId))!;
        expect(claim.subjectMasterPublic, orderedEquals(ownMaster));
        expect(claim.fromSnapshot, isFalse);
        expect(syncRemote.sentBatches, isEmpty);

        expect(
          observed,
          everyElement(
            isIn([
              DirectConversationTrustState.awaitingPeer,
              DirectConversationTrustState.mutual,
            ]),
          ),
        );
      },
    );

    for (final includeOwn in [true, false]) {
      test(
        'verification notice after linked listing, includeOwnDevices=$includeOwn',
        () async {
          await seedVerifiedPeer();
          final linked = DriftLinkedDeviceRepository(device.database);
          expect(
            await linked.replaceOwnDevices(
              userId: localUserId,
              etag: '"own"',
              devices: [
                listedDevice(localDeviceId, current: true),
                listedDevice(secondLocalDeviceId),
              ],
            ),
            isA<Success<void>>(),
          );
          final notice = await encodeKind3Notice(
            signerId: localUserId,
            signerSigning: ownSigning,
            subjectId: peerUserId,
            subjectMaster: peerMaster,
            replyRequested: true,
          );
          final eventId = protocolBytesToHex(sequentialId(18));
          final batch = await fanout.prepareVerificationNoticeBatch(
            operationId: 'verify-notice:$eventId',
            eventId: eventId,
            currentUserId: localUserId,
            currentDeviceId: localDeviceId,
            peerUserId: peerUserId,
            openedOpaquePayload: notice,
            includeOwnDevices: includeOwn,
          );
          expect(batch, isA<Success<DurablePairwiseOperation>>());
          expect(
            (batch as Success<DurablePairwiseOperation>).value.targets.map(
              (t) => t.recipientDeviceId,
            ),
            unorderedEquals([
              peerDeviceId,
              secondPeerDeviceId,
              if (includeOwn) secondLocalDeviceId,
            ]),
          );
          expect(
            (await linked.watchOwnDevices(localUserId).first).map(
              (d) => (d.deviceId, d.thisDevice, d.label),
            ),
            unorderedEquals([
              (localDeviceId, true, 'Phone'),
              (secondLocalDeviceId, false, 'Tablet'),
            ]),
          );
        },
      );
    }

    test(
      '§5.3 non-committing probe on unverified initial stores non-snapshot claim cleanly with zero state mutation',
      () async {
        final notice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: true,
        );
        final envId = sequentialId(1);
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(envId),
            sequence: nextSequence++,
            exactCiphertext: initialFromPeer(notice, otp: 99),
          ),
        );

        final deviceBefore =
            await (device.database.select(device.database.secureSecrets)..where(
                  (r) => r.secretId.equals('current-device-key-state-v1'),
                ))
                .getSingle();

        final run = await engine.synchronize();
        expect(run, isA<Success<SyncRunReport>>());

        // Held row present, unauthenticated claim recorded with fromSnapshot=false.
        final heldRows = await device.database
            .select(device.database.inboxEnvelopes)
            .get();
        expect(heldRows, hasLength(1));
        expect(
          heldRows.single.processingState,
          InboxProcessingState.held.index,
        );

        final claim = await contacts.readVerificationClaim(peerUserId);
        expect(claim, isNotNull);
        expect(claim!.fromSnapshot, isFalse);
        expect(claim.replyRequested, isTrue);

        // Zero OTPKs consumed, zero sessions, zero replay markers, device state untouched, zero verified trust, zero outbox.
        expect(
          await device.database.select(device.database.pairwiseSessions).get(),
          isEmpty,
        );
        expect(
          await device.database
              .select(device.database.pairwiseConsumedPrekeys)
              .get(),
          isEmpty,
        );
        expect(
          await device.database
              .select(device.database.pairwiseReplayMarkers)
              .get(),
          isEmpty,
        );
        final deviceAfter =
            await (device.database.select(device.database.secureSecrets)..where(
                  (r) => r.secretId.equals('current-device-key-state-v1'),
                ))
                .getSingle();
        expect(deviceAfter.stateRevision, deviceBefore.stateRevision);
        expect(
          (await contacts.readTrust(peerUserId) as Success<ContactTrustRecord?>)
              .value,
          isNull,
        );
        expect(
          await device.database.select(device.database.outboxOperations).get(),
          isEmpty,
        );
        expect(crypto.unverifiedNoticeProbeCalls, 1);
      },
    );

    for (final verifyDuringAck in [true, false]) {
      test(
        'hold acknowledgement after verification=$verifyDuringAck',
        () async {
          // Keep outbound notice fan-out out of this inbound ordering fixture.
          final verifier = ClientAuthenticationService(
            remote: remote,
            local: contacts,
            crypto: const _IdentityCrypto(),
            clock: clock,
            verificationObserver: SyncHeldEnvelopeRelease(
              store: () async => sync,
              clock: clock,
            ),
          );
          configureInbox(
            ContactPairwiseLiveDeviceResolverAdapter(
              delegate: verifier,
              currentUserId: localUserId,
            ),
          );
          final sessionId = _fill(0x5a, 16);
          final notice = await encodeKind3Notice(
            signerId: peerUserId,
            signerSigning: peerSigning,
            subjectId: localUserId,
            subjectMaster: ownMaster,
            replyRequested: false,
          );
          final ids = [
            for (final i in [1, 2]) protocolUuidString(sequentialId(i)),
          ];
          syncRemote.drainQueue.addAll([
            SyncEnvelope(
              id: ids.first,
              sequence: 1,
              exactCiphertext: initialFromPeer(notice, sessionId: sessionId),
            ),
            SyncEnvelope(
              id: ids.last,
              sequence: 2,
              exactCiphertext: FakeRatchetCrypto.regularEnvelope(
                sessionId: sessionId,
                messageNumber: 1,
                recipientDeviceId: localDeviceId,
                inner: await encodeDmMessage(2),
              ),
            ),
          ]);
          final started = Completer<void>();
          final resume = Completer<void>();
          syncRemote.beforeAck = () {
            started.complete();
            return resume.future;
          };
          final run = engine.synchronize();
          await started.future;
          try {
            expect((await sync.watchHeldSenders().first).single.count, 2);
            expect(await contacts.readVerificationClaim(peerUserId), isNotNull);
            expect(
              await device.database
                  .select(device.database.pairwiseSessions)
                  .get(),
              isEmpty,
            );
            expect(
              await device.database
                  .select(device.database.pairwiseConsumedPrekeys)
                  .get(),
              isEmpty,
            );
            if (verifyDuringAck) {
              expect(
                await verifier.confirmOutOfBand(
                  userId: peerUserId,
                  exactMasterPublic: peerMaster,
                ),
                isA<Success<ContactTrustRecord>>(),
              );
              expect((await sync.watchHeldSenders().first).single.count, 2);
            }
          } finally {
            resume.complete();
          }
          expect(await run, isA<Success<SyncRunReport>>());
          expect(syncRemote.acked, ids);
          final held = await sync.watchHeldSenders().first;
          if (verifyDuringAck) {
            expect(held, isEmpty);
            expect(
              await device.database.select(device.database.messages).get(),
              hasLength(1),
            );
            expect(
              await device.database
                  .select(device.database.pairwiseConsumedPrekeys)
                  .get(),
              hasLength(1),
            );
          } else {
            expect(held.single.count, 2);
            expect(
              await device.database
                  .select(device.database.pairwiseConsumedPrekeys)
                  .get(),
              isEmpty,
            );
          }
        },
      );
    }

    test(
      '§5.3 blocked unverified sender skips op-22 probe; stale master drops silently',
      () async {
        await contacts.setLocalBlock(
          userId: peerUserId,
          blocked: true,
          localDeviceId: localDeviceId,
          ownUserId: localUserId,
        );
        final validNotice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: true,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(1)),
            sequence: nextSequence++,
            exactCiphertext: initialFromPeer(
              validNotice,
              sessionId: _fill(0x5b, 16),
            ),
          ),
        );
        await engine.synchronize();
        expect(crypto.unverifiedNoticeProbeCalls, 0);
        expect(await contacts.readVerificationClaim(peerUserId), isNull);

        await contacts.setLocalBlock(
          userId: peerUserId,
          blocked: false,
          localDeviceId: localDeviceId,
          ownUserId: localUserId,
        );
        final staleNotice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: _fill(0xee, 32),
          replyRequested: true,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(2)),
            sequence: nextSequence++,
            exactCiphertext: initialFromPeer(
              staleNotice,
              sessionId: _fill(0x5c, 16),
            ),
          ),
        );
        await engine.synchronize();
        expect(crypto.unverifiedNoticeProbeCalls, 1);
        expect(await contacts.readVerificationClaim(peerUserId), isNull);
      },
    );

    test(
      '§5.6 non-MUTUAL initial and regular DM events drop via DroppedEnvelopeOutcome while committing ratchet and admitting kind-3 to MUTUAL',
      () async {
        await seedVerifiedPeer(state: ContactTrustState.verified);
        expect(
          await contacts.readDirectConversationTrustState(peerUserId),
          DirectConversationTrustState.awaitingPeer,
        );

        // 1) Initial DM message arrives while AWAITING_PEER -> dropped cleanly, session established!
        final sessionId = _fill(0x61, 16);
        final env1Id = protocolUuidString(sequentialId(1));
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: env1Id,
            sequence: nextSequence++,
            exactCiphertext: initialFromPeer(
              await encodeDmMessage(1),
              sessionId: sessionId,
              otp: 12,
            ),
          ),
        );
        final run1 = await engine.synchronize();
        final report1 = (run1 as Success<SyncRunReport>).value;
        expect(report1.inspectedEnvelopes, 1);
        expect(report1.quarantinedEnvelopes, 0);
        expect(report1.acknowledgedEnvelopes, 1);
        expect(syncRemote.acked, contains(env1Id));
        expect(
          await device.database.select(device.database.messages).get(),
          isEmpty,
        );
        expect(
          await device.database.select(device.database.pairwiseSessions).get(),
          hasLength(1),
        );
        expect(
          await device.database
              .select(device.database.pairwiseConsumedPrekeys)
              .get(),
          hasLength(1),
        );

        // 2) Regular UnsupportedApplicationEvent (DM, no group context) -> dropped on same session!
        final unsupported = protocol.registerUnsupported(
          senderUserId: protocolUuidBytes(peerUserId),
          senderDeviceId: protocolUuidBytes(peerDeviceId),
          eventId: sequentialId(2),
          conversationId: peerDirectConvBytes,
          senderCounter: 2,
        );
        final env2Id = protocolUuidString(sequentialId(2));
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: env2Id,
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.regularEnvelope(
              sessionId: sessionId,
              messageNumber: nextMsgNumber++,
              recipientDeviceId: localDeviceId,
              inner: unsupported,
            ),
          ),
        );
        final run2 = await engine.synchronize();
        expect((run2 as Success<SyncRunReport>).value.quarantinedEnvelopes, 0);
        expect(syncRemote.acked, contains(env2Id));
        expect(
          await device.database
              .select(device.database.unsupportedApplicationEvents)
              .get(),
          isEmpty,
        );

        // 3) Peer sends CPCTV001 kind 3 -> admitted, promotes AWAITING_PEER -> MUTUAL, auto-replies once!
        final notice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: true,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(3)),
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.regularEnvelope(
              sessionId: sessionId,
              messageNumber: nextMsgNumber++,
              recipientDeviceId: localDeviceId,
              inner: notice,
            ),
          ),
        );
        await engine.synchronize();
        expect(
          await contacts.readDirectConversationTrustState(peerUserId),
          DirectConversationTrustState.mutual,
        );
        expect(syncRemote.sentBatches, hasLength(1));
        expect(
          syncRemote.sentBatches.single.targets.map((t) => t.recipientDeviceId),
          unorderedEquals([peerDeviceId, secondPeerDeviceId]),
        );

        // 4) Subsequent DM message on the already-advanced ratchet decrypts and projects cleanly!
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(4)),
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.regularEnvelope(
              sessionId: sessionId,
              messageNumber: nextMsgNumber++,
              recipientDeviceId: localDeviceId,
              inner: await encodeDmMessage(4),
            ),
          ),
        );
        await engine.synchronize();
        final msgs = await device.database
            .select(device.database.messages)
            .get();
        expect(msgs, hasLength(1));
        expect(msgs.single.messageId, protocolBytesToHex(sequentialId(4)));
      },
    );

    test(
      '§5.6 quarantines peer kind 7, accepts own kind 7 no-op, and admits authorized group unsupported & own DM copies before MUTUAL',
      () async {
        await seedVerifiedPeer(state: ContactTrustState.verified);
        final peerSession = _fill(0x71, 16);
        final ownSession = _fill(0x72, 16);
        await device.holdSession(
          peerUserId: peerUserId,
          peerDeviceId: peerDeviceId,
          sessionId: peerSession,
        );
        await device.holdSession(
          peerUserId: localUserId,
          peerDeviceId: secondLocalDeviceId,
          sessionId: ownSession,
        );

        final privacyBytes =
            (await controlCrypto.encodeContactControl(
                      PrivacySettingsRecord(
                        revision: 1,
                        authorDeviceId: protocolUuidBytes(secondLocalDeviceId),
                        presenceAudience: 1,
                        readReceipts: true,
                      ),
                    )
                    as Success<Uint8List>)
                .value;

        // Peer-sent kind 7 is refused & quarantined.
        final peerPrivacyOutcome = await inspector.inspect(
          envelopeId: protocolUuidString(sequentialId(1)),
          exactCiphertext: FakeRatchetCrypto.regularEnvelope(
            sessionId: peerSession,
            messageNumber: 1,
            recipientDeviceId: localDeviceId,
            inner: privacyBytes,
          ),
        );
        expect(
          (peerPrivacyOutcome as FailureResult<OpaqueEnvelopeOutcome>).failure,
          const SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );

        // Own-device kind 7 is accepted as a silent no-op and committed cleanly.
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(2)),
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.regularEnvelope(
              sessionId: ownSession,
              messageNumber: 1,
              recipientDeviceId: localDeviceId,
              inner: privacyBytes,
            ),
          ),
        );
        final ownRun = await engine.synchronize();
        expect(
          (ownRun as Success<SyncRunReport>).value.quarantinedEnvelopes,
          0,
        );
        expect(ownRun.value.inspectedEnvelopes, 1);

        // Authorized group UnsupportedApplicationEvent before MUTUAL is retained.
        final groupUnsupported = protocol.registerUnsupported(
          senderUserId: protocolUuidBytes(peerUserId),
          senderDeviceId: protocolUuidBytes(peerDeviceId),
          eventId: sequentialId(3),
          conversationId: groupConvBytes,
          senderCounter: 1,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(3)),
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.regularEnvelope(
              sessionId: peerSession,
              messageNumber: 1,
              recipientDeviceId: localDeviceId,
              inner: groupUnsupported,
            ),
          ),
        );
        // Own-device DM copy before MUTUAL is still admitted when the peer is in contacts.
        await contacts.saveLocalContact(
          userId: peerUserId,
          username: 'bob',
          localDeviceId: localDeviceId,
          ownUserId: localUserId,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(4)),
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.regularEnvelope(
              sessionId: ownSession,
              messageNumber: 2,
              recipientDeviceId: localDeviceId,
              inner: await encodeDmMessage(
                4,
                senderUser: localUserId,
                senderDevice: secondLocalDeviceId,
              ),
            ),
          ),
        );
        await engine.synchronize();
        expect(
          await device.database
              .select(device.database.unsupportedApplicationEvents)
              .get(),
          hasLength(1),
        );
        expect(
          await device.database.select(device.database.messages).get(),
          hasLength(1),
        );
      },
    );

    void singleDevicePeers() {
      remote.devicesByUser[localUserId]!.removeLast();
      remote.devicesByUser[peerUserId]!.removeLast();
    }

    Future<void> queueDm(
      VolatileDevice from,
      PairwiseFanoutCoordinator coordinator,
      int i,
    ) async {
      final to = from.userId == localUserId ? peerUserId : localUserId;
      final id = sequentialId(i);
      final hex = protocolBytesToHex(id);
      final event = applicationCommit(
        eventId: id,
        conversationId: peerDirectConvBytes,
        kind: ApplicationEventKind.messageCreate,
        senderUser: from.userId,
        senderDevice: from.deviceId,
        counter: i,
        createdMs: 1000 + i,
        body: MessageCreateBody(messageId: id, text: 'hello $i'),
        currentUser: from.userId,
        currentDevice: from.deviceId,
        conversationKind: ConversationKind.direct,
        peer: to,
        localOrigin: true,
      );
      expect(
        await coordinator.commitLocalEcho(
          operationId: 'application:$hex',
          eventId: hex,
          currentUserId: from.userId,
          currentDeviceId: from.deviceId,
          peerUserId: to,
          openedOpaquePayload:
              (await protocol.encode(event.event) as Success<Uint8List>).value,
          applicationEvent: event,
        ),
        isA<Success<void>>(),
      );
    }

    DurableSyncEngine senderEngine() => DurableSyncEngine(
      store: sync,
      remote: syncRemote,
      inspector: inspector,
      staleDeviceRefresh: const _NoopStaleRefresh(),
      clock: clock,
      jitter: const MaximumJitter(),
      heldSenderTrust: ContactHeldSenderTrust(contacts),
      postInboxCommitWork: _PostWork(authService, sync),
      sendPreparation: PairwiseSendPreparationAdapter(fanout),
    );

    test(
      'a competing initial during claim wins without a second outgoing chain',
      () async {
        singleDevicePeers();
        await seedMutual();
        await queueDm(device, fanout, 31);
        final winner = _fill(6, 16);
        remote.beforeClaim = () async {
          remote.beforeClaim = null;
          await device.holdSession(
            peerUserId: peerUserId,
            peerDeviceId: peerDeviceId,
            sessionId: winner,
          );
        };
        final worker = senderEngine();
        await worker.synchronize();
        expect(syncRemote.sentBatches, isEmpty);
        expect((await device.sessionWith(peerDeviceId))!.sessionId, winner);
        clock.current = clock.current.add(const Duration(seconds: 2));
        await worker.synchronize();
        expect(syncRemote.sentBatches, hasLength(1));
        expect((await device.sessionWith(peerDeviceId))!.stateVersion, 2);
      },
    );

    test(
      'an outbound ratchet race rolls back and retries the owed DM',
      () async {
        singleDevicePeers();
        await seedMutual();
        await device.holdSession(
          peerUserId: peerUserId,
          peerDeviceId: peerDeviceId,
          sessionId: _fill(5, 16),
        );
        await queueDm(device, fanout, 30);
        crypto.beforeEncrypt = () async {
          crypto.beforeEncrypt = null;
          await advanceSender(durable: false);
        };
        final worker = senderEngine();
        await worker.synchronize();
        expect(syncRemote.sentBatches, isEmpty);
        final db = device.database;
        expect(
          (await db.select(db.pendingSendPreparations).getSingle()).state,
          0,
        );
        clock.current = clock.current.add(const Duration(seconds: 2));
        await worker.synchronize();
        expect(syncRemote.sentBatches, hasLength(1));
        expect((await device.sessionWith(peerDeviceId))!.stateVersion, 3);
        expect(await db.select(db.messages).get(), hasLength(1));
      },
    );

    test(
      'a notice owed during claim prevents committing a DM initial',
      () async {
        singleDevicePeers();
        await seedMutual();
        await queueDm(device, fanout, 40);
        remote.beforeClaim = () async {
          remote.beforeClaim = null;
          final trust =
              (await contacts.readTrust(peerUserId)
                      as Success<ContactTrustRecord?>)
                  .value!;
          expect(
            await contacts.writeVerifiedTrustWithInitialNotice(trust: trust),
            isA<Success<PendingInitialVerificationNotice?>>(),
          );
        };
        await senderEngine().synchronize();
        final db = device.database;
        expect(
          (await db.select(db.pendingSendPreparations).getSingle()).state,
          0,
        );
        expect(
          (await db.select(db.outboxOperations).getSingle()).operationId,
          startsWith('verify-notice:'),
        );
      },
    );

    test(
      'a manual notice queued after an established mutual DM cannot deadlock its initial',
      () async {
        singleDevicePeers();
        await seedMutual();
        await queueDm(device, fanout, 41);
        final owed =
            (await sync.beginNextSendPreparation(now: clock.now())
                    as Success<PendingSendPreparation?>)
                .value!;
        expect(
          await PairwiseSendPreparationAdapter(fanout).prepare(owed),
          isA<Success<void>>(),
        );
        expect(
          await authService.sendManualVerificationNotice(peerUserId),
          isA<Success<void>>(),
        );
        await senderEngine().synchronize();
        expect(syncRemote.sentBatches.map((b) => b.operationId), [
          startsWith('application:'),
          startsWith('manual-notice:'),
        ]);
      },
    );

    test(
      'a terminal initial notice preparation fails the waiting DM',
      () async {
        singleDevicePeers();
        await seedMutual();
        remote.batchedPeerStateFailure = const TransportFailure(
          TransportFailureKind.offline,
        );
        await authService.confirmOutOfBand(
          userId: peerUserId,
          exactMasterPublic: peerMaster,
        );
        await queueDm(device, fanout, 38);
        remote.batchedPeerStateFailure = const ValidationFailure(
          ValidationFailureKind.invalidInput,
        );
        clock.current = clock.current.add(const Duration(seconds: 2));
        await engine.synchronize();
        remote.batchedPeerStateFailure = null;
        await senderEngine().synchronize();
        final db = device.database;
        expect(syncRemote.sentBatches, isEmpty);
        expect(
          (await db.select(db.messages).getSingle()).status,
          MessageTransportState.permanentlyFailed.index,
        );
        expect((await sync.watchProjection().first).outboxDepth, 0);
        expect(await device.sessionWith(peerDeviceId), isNull);
        expect(
          await authService.sendManualVerificationNotice(peerUserId),
          isA<Success<void>>(),
        );
        await senderEngine().synchronize();
        expect(
          syncRemote.sentBatches.single.operationId,
          startsWith('manual-notice:'),
        );
        expect(
          (await db.select(db.messages).getSingle()).status,
          MessageTransportState.permanentlyFailed.index,
        );
        final operation =
            (await db.select(db.pendingSendPreparations).getSingle())
                .operationId;
        expect(
          (await fanout.retryFailedSend(operation) as Success<bool>).value,
          isTrue,
        );
        await senderEngine().synchronize();
        expect(syncRemote.sentBatches.last.operationId, operation);
        expect(
          (await db.select(db.messages).getSingle()).status,
          MessageTransportState.relayAccepted.index,
        );
      },
    );

    for (final sealed in [false, true]) {
      test(
        'blocking cancels a waiting ${sealed ? "outbox target" : "preparation"} even before its deadline',
        () async {
          singleDevicePeers();
          await seedMutual();
          await device.holdSession(
            peerUserId: peerUserId,
            peerDeviceId: peerDeviceId,
            sessionId: _fill(5, 16),
          );
          await queueDm(device, fanout, 42);
          final owed =
              (await sync.beginNextSendPreparation(now: clock.now())
                      as Success<PendingSendPreparation?>)
                  .value!;
          final later = clock.now().add(const Duration(hours: 1));
          if (sealed) {
            expect(
              await PairwiseSendPreparationAdapter(fanout).prepare(owed),
              isA<Success<void>>(),
            );
            final batch =
                (await sync.beginNextOutboxBatch(now: clock.now())
                        as Success<OutboxBatch?>)
                    .value!;
            await sync.recordOutboxRetry(batch: batch, retryAt: later);
          } else {
            await sync.recordSendPreparationRetry(
              preparation: owed,
              retryAt: later,
            );
          }
          await authService.confirmOutOfBand(
            userId: peerUserId,
            exactMasterPublic: peerMaster,
          );
          await contacts.setLocalBlock(
            userId: peerUserId,
            blocked: true,
            localDeviceId: localDeviceId,
            ownUserId: localUserId,
          );
          await senderEngine().synchronize();
          expect(syncRemote.sentBatches, isEmpty);
          expect((await sync.watchProjection().first).outboxDepth, 0);
          final db = device.database;
          expect(
            (await db.select(db.messages).getSingle()).status,
            MessageTransportState.permanentlyFailed.index,
          );
        },
      );
    }

    for (final blocked in [true, false]) {
      test(
        'a queued notice cannot release a DM after ${blocked ? "blocking" : "permanent refusal"}',
        () async {
          singleDevicePeers();
          await seedMutual();
          await device.holdSession(
            peerUserId: peerUserId,
            peerDeviceId: peerDeviceId,
            sessionId: _fill(5, 16),
          );
          await authService.confirmOutOfBand(
            userId: peerUserId,
            exactMasterPublic: peerMaster,
          );
          final db = device.database;
          expect(await db.select(db.outboxOperations).get(), hasLength(1));
          await queueDm(device, fanout, 37);
          if (blocked) {
            await contacts.setLocalBlock(
              userId: peerUserId,
              blocked: true,
              localDeviceId: localDeviceId,
              ownUserId: localUserId,
            );
          } else {
            final notice =
                (await sync.beginNextOutboxBatch(now: clock.now())
                        as Success<OutboxBatch?>)
                    .value!;
            await sync.recordOutboxPermanentFailure(
              batch: notice,
              now: clock.now(),
            );
          }
          await senderEngine().synchronize();
          expect(syncRemote.sentBatches, isEmpty);
          expect((await sync.watchProjection().first).outboxDepth, 0);
          expect(
            (await db.select(db.messages).getSingle()).status,
            MessageTransportState.permanentlyFailed.index,
          );
          if (blocked) {
            await contacts.setLocalBlock(
              userId: peerUserId,
              blocked: false,
              localDeviceId: localDeviceId,
              ownUserId: localUserId,
            );
            final op = (await db.select(db.pendingSendPreparations).getSingle())
                .operationId;
            expect(
              (await fanout.retryFailedSend(op) as Success<bool>).value,
              isTrue,
            );
            await senderEngine().synchronize();
            expect(
              syncRemote.sentBatches,
              isEmpty,
              reason: 'Unblocking does not deliver the cancelled notice.',
            );
            expect(
              await authService.sendManualVerificationNotice(peerUserId),
              isA<Success<void>>(),
            );
            await senderEngine().synchronize();
            expect(
              syncRemote.sentBatches.single.operationId,
              startsWith('manual-notice:'),
            );
            expect(
              (await fanout.retryFailedSend(op) as Success<bool>).value,
              isTrue,
            );
            await senderEngine().synchronize();
            expect(syncRemote.sentBatches.last.operationId, op);
          }
        },
      );
    }

    for (final localFirst in [true, false]) {
      test(
        'both first DMs follow the delayed notice, local verifies first=$localFirst',
        () async {
          singleDevicePeers();
          final other = await VolatileDevice.open(
            userId: peerUserId,
            deviceId: peerDeviceId,
          );
          addTearDown(other.close);
          await _seedIdentity(
            other.database,
            master: peerMaster,
            signing: peerSigning,
            userId: peerUserId,
            deviceId: peerDeviceId,
          );
          final otherContacts = DriftContactRepository(
            other.database,
            crypto: const _IdentityCrypto(),
            clock: clock.now,
          );
          late PairwiseFanoutCoordinator otherFanout;
          final otherAuth = ClientAuthenticationService(
            remote: remote,
            local: otherContacts,
            crypto: const _IdentityCrypto(),
            clock: clock,
            controlCrypto: controlCrypto,
            applicationProtocol: protocol,
            noticeDispatch: PairwiseVerificationNoticeDispatcher(
              coordinator: () async => otherFanout,
              local: otherContacts,
            ),
          );
          final otherResolver = ContactPairwiseLiveDeviceResolverAdapter(
            delegate: otherAuth,
            currentUserId: peerUserId,
          );
          otherFanout = PairwiseFanoutCoordinator(
            store: other.store,
            liveDevices: otherResolver,
            claims: ContactSelectivePairwiseClaimAdapter(
              delegate: otherAuth,
              currentUserId: peerUserId,
            ),
            crypto: NativePairwiseOutboundPreparation(crypto),
            clock: clock,
            isDirectMutual: (id) async =>
                await otherContacts.readDirectConversationTrustState(id) ==
                DirectConversationTrustState.mutual,
          );
          final otherStore = DriftSyncStore(
            other.database,
            identityCrypto: const _IdentityCrypto(),
            clock: clock,
          );
          final otherRemote = _InboxRemote();
          final otherEngine = DurableSyncEngine(
            store: otherStore,
            remote: otherRemote,
            inspector: buildInspector(
              target: other,
              repository: otherContacts,
              syncStore: otherStore,
              liveDevices: otherResolver,
              authentication: otherAuth,
            ),
            staleDeviceRefresh: const _NoopStaleRefresh(),
            clock: clock,
            jitter: const MaximumJitter(),
            heldSenderTrust: ContactHeldSenderTrust(otherContacts),
            postInboxCommitWork: _PostWork(otherAuth, otherStore),
            sendPreparation: PairwiseSendPreparationAdapter(otherFanout),
          );
          configureInbox(
            ContactPairwiseLiveDeviceResolverAdapter(
              delegate: authService,
              currentUserId: localUserId,
            ),
          );
          final localEngine = senderEngine();
          final first = localFirst ? device : other;
          final second = localFirst ? other : device;
          final firstEngine = localFirst ? localEngine : otherEngine;
          final secondEngine = localFirst ? otherEngine : localEngine;
          final firstWire = localFirst ? syncRemote : otherRemote;
          final secondWire = localFirst ? otherRemote : syncRemote;
          final firstAuth = localFirst ? authService : otherAuth;
          final secondAuth = localFirst ? otherAuth : authService;
          final secondRepo = localFirst ? otherContacts : contacts;
          Future<void> verify(
            ClientAuthenticationService auth,
            VolatileDevice target,
          ) async {
            expect(
              await auth.confirmOutOfBand(
                userId: target.userId,
                exactMasterPublic: target == device ? ownMaster : peerMaster,
              ),
              isA<Success<ContactTrustRecord>>(),
            );
          }

          SyncEnvelope deliver(OutboxBatch batch, int n) => SyncEnvelope(
            id: protocolUuidString(sequentialId(n)),
            sequence: n,
            exactCiphertext: batch.targets.single.exactCiphertext,
          );
          await verify(firstAuth, second);
          await firstEngine.synchronize();
          secondWire.drainQueue.add(deliver(firstWire.sentBatches.single, 1));
          await secondEngine.synchronize();
          expect(
            await secondRepo.readDirectConversationTrustState(first.userId),
            DirectConversationTrustState.peerSaysVerified,
          );
          remote.batchedPeerStateFailure = const TransportFailure(
            TransportFailureKind.offline,
          );
          await verify(secondAuth, first);
          final owed = (await secondRepo.readPendingInitialVerificationNotice(
            first.userId,
          ))!;
          remote.batchedPeerStateFailure = null;
          await queueDm(second, localFirst ? otherFanout : fanout, 34);
          await secondEngine.synchronize();
          expect(secondWire.sentBatches, isEmpty);
          expect(
            await second.database
                .select(second.database.pendingSendPreparations)
                .get(),
            hasLength(1),
          );
          clock.current = owed.nextAttemptAt!;
          secondWire.loseSend = true;
          await secondEngine.synchronize();
          final notice = secondWire.sentBatches.single;
          expect(notice.operationId, owed.operationId);
          secondWire.loseSend = false;
          await secondEngine.synchronize();
          expect(secondWire.sentBatches, hasLength(1));
          clock.current = clock.current.add(const Duration(seconds: 2));
          await secondEngine.synchronize();
          expect(secondWire.sentBatches.map((b) => b.operationId), [
            owed.operationId,
            owed.operationId,
            startsWith('application:'),
          ]);
          expect(
            secondWire.sentBatches[1].targets.single.exactCiphertext,
            notice.targets.single.exactCiphertext,
          );
          firstWire.drainQueue.addAll([
            deliver(notice, 1),
            deliver(secondWire.sentBatches.last, 2),
          ]);
          await firstEngine.synchronize();
          expect(
            (await first.database
                    .select(first.database.conversations)
                    .getSingle())
                .unreadCount,
            1,
          );
          await queueDm(first, localFirst ? fanout : otherFanout, 35);
          await firstEngine.synchronize();
          secondWire.drainQueue.add(deliver(firstWire.sentBatches.last, 2));
          await secondEngine.synchronize();
          for (final db in [first.database, second.database]) {
            expect(
              (await db.select(db.messages).get()).map((r) => r.messageId),
              unorderedEquals([
                for (final i in [34, 35]) protocolBytesToHex(sequentialId(i)),
              ]),
            );
            expect(
              (await db.select(db.conversations).getSingle()).unreadCount,
              1,
            );
            expect(await db.select(db.quarantineRecords).get(), isEmpty);
          }
        },
      );
    }

    test(
      'a warm coordinator queues the initial notice and a peer-only manual resend',
      () async {
        await useComposedNoticeDispatcher();
        expect(
          await authService.confirmOutOfBand(
            userId: peerUserId,
            exactMasterPublic: peerMaster,
          ),
          isA<Success<ContactTrustRecord>>(),
        );
        expect(
          await contacts.readPendingInitialVerificationNotice(peerUserId),
          isNull,
        );
        await engine.synchronize();
        expect(
          syncRemote.sentBatches.single.targets.map((t) => t.recipientDeviceId),
          unorderedEquals([
            peerDeviceId,
            secondPeerDeviceId,
            secondLocalDeviceId,
          ]),
        );
        expect(
          await authService.sendManualVerificationNotice(peerUserId),
          isA<Success<void>>(),
        );
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(2));
        expect(
          syncRemote.sentBatches.last.targets.map((t) => t.recipientDeviceId),
          unorderedEquals([peerDeviceId, secondPeerDeviceId]),
        );
        expect(
          (await contacts.readPeerNoticeState(
            peerUserId,
          ))?.lastDailyNoticeUtcDay,
          MutualVerificationPolicy.utcDayOf(clock.now()),
        );
      },
    );

    test(
      'confirmOutOfBand sends notice to peer + own other devices in one OutboxBatch, queued DM settles failed on fallback, and queue gap resends respecting quota',
      () async {
        // confirmOutOfBand fans out to both peer devices AND own second device in ONE HTTP OutboxBatch.
        final confirmed = await authService.confirmOutOfBand(
          userId: peerUserId,
          exactMasterPublic: peerMaster,
        );
        expect(confirmed, isA<Success<ContactTrustRecord>>());
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(1));
        expect(
          syncRemote.sentBatches.single.targets.map((t) => t.recipientDeviceId),
          unorderedEquals([
            peerDeviceId,
            secondPeerDeviceId,
            secondLocalDeviceId,
          ]),
        );

        // Queue gap triggers AWAITING_PEER resend once per UTC day.
        syncRemote.prunedThrough = 5;
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(2));
        expect(
          syncRemote.sentBatches.last.targets.map((t) => t.recipientDeviceId),
          unorderedEquals([peerDeviceId, secondPeerDeviceId]),
        );

        // Second queue gap on same UTC day respects §5.8 quota.
        syncRemote.prunedThrough = 8;
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(2));

        // Next UTC day allows another gap recovery resend.
        clock.current = DateTime.utc(2026, 6, 11, 1);
        syncRemote.prunedThrough = 10;
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(3));

        // Reach MUTUAL, queue a DM, then drop to KEY_CHANGED before send -> settles permanentlyFailed & unsent!
        final existingSession = (await device.sessionWith(peerDeviceId))!;
        final deviceSecret =
            await (device.database.select(device.database.secureSecrets)..where(
                  (r) => r.secretId.equals('current-device-key-state-v1'),
                ))
                .getSingle();
        final claimSig = _sig(
          protocolUuidBytes(peerUserId),
          peerSigning,
          protocolUuidBytes(localUserId),
          ownMaster,
        );
        await contacts.storeVerificationClaim(
          PeerVerificationClaim(
            subjectUserId: localUserId,
            peerUserId: peerUserId,
            signerUserId: peerUserId,
            subjectMasterPublic: ownMaster,
            signature: claimSig,
            rawNoticeBytes: await encodeKind3Notice(
              signerId: peerUserId,
              signerSigning: peerSigning,
              subjectId: localUserId,
              subjectMaster: ownMaster,
              replyRequested: false,
            ),
            replyRequested: false,
            receivedAtMs: 1000,
            fromSnapshot: false,
          ),
        );
        final evId = sequentialId(55);
        final evHex = protocolBytesToHex(evId);
        final dmBytes = await encodeDmMessage(
          55,
          senderUser: localUserId,
          senderDevice: localDeviceId,
        );
        expect(
          await device.store.commitLocalEcho(
            operationId: 'application:$evHex',
            eventId: evHex,
            currentUserId: localUserId,
            currentDeviceId: localDeviceId,
            peerUserId: peerUserId,
            openedLocalPayload: dmBytes,
            applicationEvent: applicationCommit(
              eventId: evId,
              conversationId: peerDirectConvBytes,
              kind: ApplicationEventKind.messageCreate,
              senderUser: localUserId,
              senderDevice: localDeviceId,
              counter: 1,
              createdMs: 5000,
              body: MessageCreateBody(
                messageId: evId,
                text: 'queued while mutual',
              ),
              currentUser: localUserId,
              currentDevice: localDeviceId,
              conversationKind: ConversationKind.direct,
              peer: peerUserId,
              localOrigin: true,
            ),
          ),
          isA<Success<void>>(),
        );
        expect(
          await device.store.commitPreparedSend(
            PairwiseSendCommit(
              operationId: 'application:$evHex',
              eventId: evHex,
              currentDeviceId: localDeviceId,
              expectedDeviceStateVersion: deviceSecret.stateRevision,
              openedLocalPayload: dmBytes,
              targets: [
                PreparedPairwiseSendTarget(
                  recipientUserId: peerUserId,
                  recipientDeviceId: peerDeviceId,
                  exactCiphertext: Uint8List(1024),
                  sessionTransition: PairwiseSessionTransition(
                    localDeviceId: localDeviceId,
                    remoteUserId: peerUserId,
                    remoteDeviceId: peerDeviceId,
                    sessionId: existingSession.sessionId!,
                    nextOpaqueState: FakeRatchetCrypto.sessionState(
                      remoteDeviceId: peerDeviceId,
                      sendCount: 2,
                    ),
                    expectedStateVersion: existingSession.stateVersion,
                    nextStateVersion: existingSession.stateVersion + 1,
                    nextSkippedKeyCount: 0,
                    disposition:
                        PairwiseSessionDisposition.primaryBidirectional,
                    repairState: PairwiseRepairState.ready,
                  ),
                ),
              ],
            ),
          ),
          isA<Success<void>>(),
        );

        // Peer key changes -> KEY_CHANGED before send!
        await contacts.writeTrust(
          ContactTrustRecord(
            userId: peerUserId,
            state: ContactTrustState.masterKeyChanged,
            identity: remote.identities[peerUserId]!,
            confirmedMasterPublic: peerMaster,
          ),
        );

        final sentCountBefore = syncRemote.sentBatches.length;
        await engine.synchronize();
        expect(syncRemote.sentBatches.length, sentCountBefore);
        final row = await (device.database.select(
          device.database.messages,
        )..where((m) => m.messageId.equals(evHex))).getSingle();
        expect(row.status, MessageTransportState.permanentlyFailed.index);
      },
    );

    test(
      'a supervised retry prepares the second verification notice without an inbound hint',
      () async {
        await useComposedNoticeDispatcher();
        final firstDevice = await VolatileDevice.open(
          userId: peerUserId,
          deviceId: peerDeviceId,
        );
        addTearDown(firstDevice.close);
        await _seedIdentity(
          firstDevice.database,
          master: peerMaster,
          signing: peerSigning,
          userId: peerUserId,
          deviceId: peerDeviceId,
        );
        final firstContacts = DriftContactRepository(
          firstDevice.database,
          crypto: const _IdentityCrypto(),
          clock: clock.now,
        );
        final firstAuth = ClientAuthenticationService(
          remote: remote,
          local: firstContacts,
          crypto: const _IdentityCrypto(),
          clock: clock,
        );
        expect(
          await firstAuth.confirmOutOfBand(
            userId: localUserId,
            exactMasterPublic: ownMaster,
          ),
          isA<Success<ContactTrustRecord>>(),
        );
        final firstChatOpen = Completer<void>();
        final firstChatMutual = Completer<void>();
        final firstChat = firstContacts.watchContact(localUserId).listen((
          projection,
        ) {
          switch (projection?.directTrustState) {
            case DirectConversationTrustState.awaitingPeer
                when !firstChatOpen.isCompleted:
              firstChatOpen.complete();
            case DirectConversationTrustState.mutual
                when !firstChatMutual.isCompleted:
              firstChatMutual.complete();
            default:
              break;
          }
        });
        addTearDown(firstChat.cancel);
        await firstChatOpen.future.timeout(const Duration(seconds: 3));
        final firstSync = DriftSyncStore(firstDevice.database, clock: clock);
        final firstRemote = _InboxRemote();
        final firstEngine = DurableSyncEngine(
          store: firstSync,
          remote: firstRemote,
          inspector: buildInspector(
            target: firstDevice,
            repository: firstContacts,
            syncStore: firstSync,
            liveDevices: ContactPairwiseLiveDeviceResolverAdapter(
              delegate: firstAuth,
              currentUserId: peerUserId,
            ),
            authentication: firstAuth,
          ),
          staleDeviceRefresh: const _NoopStaleRefresh(),
          clock: clock,
          jitter: const _ZeroJitter(),
        );

        final additionalDevices = [
          for (var n = 0; n < 10; n++)
            protocolUuidString(sequentialId(120 + n)),
        ];
        remote.devicesByUser[peerUserId]!.addAll([
          for (var n = 0; n < additionalDevices.length; n++)
            _signedDevice(additionalDevices[n], identity: 0x30 + n),
        ]);
        final intendedPeerTargets =
            remote.devicesByUser[peerUserId]!
                .map((device) => device.deviceId)
                .toList()
              ..sort();

        // Peer B requests a reply before Peer A confirms.
        final peerNotice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: true,
        );
        final peerSessionId = _fill(0x55, 16);
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(70)),
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.initialEnvelope(
              senderUserId: peerUserId,
              senderDeviceId: peerDeviceId,
              senderIdentityPublic: _fill(0x25, 64),
              recipientDeviceId: localDeviceId,
              sessionId: peerSessionId,
              inner: peerNotice,
            ),
          ),
        );
        await engine.synchronize();
        expect(
          (await contacts.readVerificationClaim(peerUserId))?.replyRequested,
          isTrue,
        );

        final delay = lifecycle.ManualDelay();
        final supervisor = makeSupervisor(delay);
        addTearDown(supervisor.dispose);
        await supervisor.start();
        final scheduled = supervisor.projections.firstWhere(
          (value) => value.nextRetryAt != null,
        );

        // Interrupt preparation after the local trust write.
        remote.batchedPeerStateFailure = const TransportFailure(
          TransportFailureKind.offline,
        );
        final confirmed = await authService.confirmOutOfBand(
          userId: peerUserId,
          exactMasterPublic: peerMaster,
        );
        expect(confirmed, isA<Success<ContactTrustRecord>>());
        expect(
          await contacts.readDirectConversationTrustState(peerUserId),
          DirectConversationTrustState.mutual,
        );
        expect(
          (await contacts.readVerificationClaim(peerUserId))!.replyRequested,
          isTrue,
        );
        final obligation = (await contacts.readPendingInitialVerificationNotice(
          peerUserId,
        ))!;
        expect(
          await device.database.select(device.database.outboxOperations).get(),
          isEmpty,
        );
        expect(syncRemote.sentBatches, isEmpty);

        final projection =
            await sync.readProjection() as Success<SyncProjection>;
        final dueAt = clock.now().add(const Duration(seconds: 1));
        expect(projection.value.nextRetryAt?.toUtc(), dueAt);
        expect(
          (await scheduled.timeout(const Duration(seconds: 3))).nextRetryAt,
          projection.value.nextRetryAt,
        );
        remote.batchedPeerStateFailure = null;
        clock.current = dueAt;
        delay.elapse(const Duration(seconds: 1));
        await Future<void>.delayed(Duration.zero);
        await supervisor.waitForActiveCycle();

        expect(syncRemote.sentBatches, hasLength(1));
        final batch = syncRemote.sentBatches.single;
        expect(batch.operationId, obligation.operationId);
        expect(batch.eventId, obligation.eventId);
        expect(
          syncRemote.sentBatches.single.targets.map((t) => t.recipientDeviceId),
          unorderedEquals([
            ...intendedPeerTargets.take(
              PairwiseFanoutCoordinator.maximumNoticePeerDevices,
            ),
            secondLocalDeviceId,
          ]),
        );
        expect(
          (await contacts.readVerificationClaim(peerUserId))!.replyRequested,
          isFalse,
        );
        expect(
          await contacts.readPendingInitialVerificationNotice(peerUserId),
          isNull,
        );
        expect(
          (await contacts.readPeerNoticeState(
            peerUserId,
          ))?.lastDailyNoticeUtcDay,
          isNull,
        );

        // Verify Peer B receives A's notice with replyRequested=false and reaches MUTUAL.
        final peerCopy = syncRemote.sentBatches.single.targets.firstWhere(
          (t) => t.recipientDeviceId == peerDeviceId,
        );
        final probeForPeer =
            (await crypto.probeInitial(
                      deviceState: Uint8List(32),
                      unixDay: 1,
                      recipientDeviceId: protocolUuidBytes(peerDeviceId),
                      envelope: peerCopy.exactCiphertext,
                    )
                    as Success<PairwiseInitialSenderProjection>)
                .value;
        final acceptedByPeer =
            (await crypto.acceptVerifiedInitial(
                      deviceState: Uint8List(32),
                      unixDay: 1,
                      recipientDeviceId: protocolUuidBytes(peerDeviceId),
                      envelope: peerCopy.exactCiphertext,
                      probe: probeForPeer,
                      authenticatedSenderDevice: remote
                          .devicesByUser[localUserId]!
                          .firstWhere((d) => d.deviceId == localDeviceId),
                      otherSessionsSkippedKeys: 0,
                    )
                    as Success<AcceptedPairwiseInitial>)
                .value;
        final decodedForPeer =
            (await controlCrypto.decodeContactControl(
                          acceptedByPeer.openedPayload,
                        )
                        as Success<ContactControlPayload>)
                    .value
                as MasterVerificationNoticeRecord;
        expect(decodedForPeer.replyRequested, isFalse);
        expect(protocolUuidString(decodedForPeer.signerUserId), localUserId);
        expect(protocolUuidString(decodedForPeer.subjectUserId), peerUserId);
        expect(decodedForPeer.subjectMasterPublic, orderedEquals(peerMaster));

        // Deliver the persisted fan-out ciphertext through the receiver's inbox.
        final receivedId = protocolUuidString(sequentialId(150));
        firstRemote.drainQueue.add(
          SyncEnvelope(
            id: receivedId,
            sequence: 1,
            exactCiphertext: peerCopy.exactCiphertext,
          ),
        );
        await firstEngine.synchronize();
        expect(firstRemote.acked, [receivedId]);
        await firstChatMutual.future.timeout(const Duration(seconds: 3));
        final persisted = await device.database
            .select(device.database.outboxOperations)
            .get();
        expect(persisted, hasLength(batch.targets.length));
        for (final row in persisted) {
          expect(row.operationId, batch.operationId);
          expect(row.eventId, batch.eventId);
          final copy = batch.targets.singleWhere(
            (target) => target.recipientDeviceId == row.recipientDeviceId,
          );
          expect(
            copy.exactCiphertext,
            orderedEquals(row.exactRecipientCiphertext),
          );
        }
        delay.elapse(const Duration(minutes: 20));
        await supervisor.waitForActiveCycle();
        expect(syncRemote.sentBatches, hasLength(1));
      },
    );

    test(
      'a reopened store wakes a legacy obligation, honors retry-after and ignores early hints',
      () async {
        await seedVerifiedPeer();
        final legacyEvent = protocolBytesToHex(sequentialId(201));
        final legacyOperation = 'verify-notice:$legacyEvent';
        final stored =
            (await contacts.readTrust(peerUserId)
                    as Success<ContactTrustRecord?>)
                .value!;
        expect(
          await contacts.writeVerifiedTrustWithInitialNotice(
            trust: stored,
            operationId: legacyOperation,
            eventId: legacyEvent,
          ),
          isA<Success<PendingInitialVerificationNotice?>>(),
        );

        final temp = await Directory.systemTemp.createTemp(
          'initial-notice-restart',
        );
        restartDirectory = temp;
        final file = File('${temp.path}/protected.sqlite');
        await device.database.customStatement('VACUUM INTO ?', [file.path]);
        final reopened = await VolatileDevice.open(
          userId: localUserId,
          deviceId: localDeviceId,
          existingDatabase: LocalDatabase(NativeDatabase(file)),
        );
        await device.close();
        device = reopened;
        contacts = DriftContactRepository(
          device.database,
          crypto: const _IdentityCrypto(),
          clock: clock.now,
        );
        sync = DriftSyncStore(device.database, clock: clock);
        configureAuthentication();
        configureInbox(senders);
        final legacy = (await contacts.readPendingInitialVerificationNotice(
          peerUserId,
        ))!;
        expect(legacy.operationId, legacyOperation);
        expect(legacy.nextAttemptAt, isNull);
        expect(legacy.attempt, 0);

        // A different active account cannot see or schedule the old obligation.
        await _seedIdentity(
          device.database,
          master: peerMaster,
          signing: peerSigning,
          userId: peerUserId,
          deviceId: peerDeviceId,
        );
        expect(
          await contacts.readPendingInitialVerificationNotice(peerUserId),
          isNull,
        );
        expect((await sync.watchProjection().first).outboxDepth, 0);
        expect(
          (await sync.readProjection() as Success<SyncProjection>)
              .value
              .outboxDepth,
          0,
        );
        await _seedIdentity(
          device.database,
          master: ownMaster,
          signing: ownSigning,
        );
        expect((await sync.watchProjection().first).outboxDepth, 1);

        final delay = lifecycle.ManualDelay();
        final realtime = lifecycle.FakeRealtimeSyncPort();
        final supervisor = makeSupervisor(delay, realtime: realtime);
        addTearDown(supervisor.dispose);
        const wait = Duration(seconds: 9);
        remote.batchedPeerStateFailure = const BackendFailure(
          BackendFailureCode.throttled,
          retryAfter: wait,
        );
        final firstDeadline = clock.now().add(wait);
        final scheduled = supervisor.projections.firstWhere(
          (value) => value.nextRetryAt == firstDeadline,
        );
        await supervisor.start();
        expect(
          (await scheduled.timeout(const Duration(seconds: 3))).outboxDepth,
          1,
        );
        expect(remote.batchedPeerStateReads, 1);
        expect(
          (await sync.readNextRetryAfter(clock.now()) as Success<DateTime?>)
              .value,
          firstDeadline,
        );
        expect(
          (await sync.readNextRetryAfter(firstDeadline) as Success<DateTime?>)
              .value,
          isNull,
        );

        realtime.hint();
        await Future<void>.delayed(Duration.zero);
        await supervisor.waitForActiveCycle();
        expect(remote.batchedPeerStateReads, 1);

        final secondDeadline = firstDeadline.add(wait);
        final rescheduled = supervisor.projections.firstWhere(
          (value) => value.nextRetryAt == secondDeadline,
        );
        clock.current = firstDeadline;
        delay.elapse(wait);
        await rescheduled.timeout(const Duration(seconds: 3));
        final backedOff = (await contacts.readPendingInitialVerificationNotice(
          peerUserId,
        ))!;
        expect(backedOff.attempt, 2);
        expect(backedOff.nextAttemptAt, secondDeadline);
        expect(backedOff.operationId, legacyOperation);
        expect(syncRemote.sentBatches, isEmpty);

        // Blocking suppresses both depth and the wake, even if a hint arrives.
        final blocked = supervisor.projections.firstWhere(
          (value) => value.outboxDepth == 0,
        );
        await device.database.writeTransaction(
          () => contacts.applyBlockedPeerRecordsInsideTransaction([
            BlockedPeerRecord(
              targetUserId: protocolUuidBytes(peerUserId),
              revision: 1,
              authorDeviceId: protocolUuidBytes(localDeviceId),
              blocked: true,
            ),
          ], ownUserId: localUserId),
        );
        expect(
          (await blocked.timeout(const Duration(seconds: 3))).nextRetryAt,
          isNull,
        );
        expect(
          (await sync.readProjection() as Success<SyncProjection>)
              .value
              .nextRetryAt,
          isNull,
        );
        remote.batchedPeerStateFailure = null;
        clock.current = secondDeadline;
        delay.elapse(wait);
        realtime.hint();
        await Future<void>.delayed(Duration.zero);
        await supervisor.waitForActiveCycle();
        expect(remote.batchedPeerStateReads, 2);
        expect(
          await device.database.select(device.database.outboxOperations).get(),
          isEmpty,
        );
      },
    );

    for (final changeKey in [false, true]) {
      test(
        'competing cycle during initial preparation, changed key=$changeKey',
        () async {
          final preparationStarted = Completer<void>();
          final resumePreparation = Completer<void>();
          remote.beforeClaim = () async {
            if (!preparationStarted.isCompleted) preparationStarted.complete();
            await resumePreparation.future;
          };
          final confirmation = authService.confirmOutOfBand(
            userId: peerUserId,
            exactMasterPublic: peerMaster,
          );
          await preparationStarted.future.timeout(const Duration(seconds: 3));
          final pending = (await contacts.readPendingInitialVerificationNotice(
            peerUserId,
          ))!;
          final cycle = engine.synchronize();
          try {
            if (changeKey) {
              await contacts.writeTrust(
                ContactTrustRecord(
                  userId: peerUserId,
                  state: ContactTrustState.masterKeyChanged,
                  identity: remote.identities[peerUserId]!,
                  confirmedMasterPublic: peerMaster,
                ),
              );
            }
          } finally {
            resumePreparation.complete();
          }
          expect(await confirmation, isA<Success<ContactTrustRecord>>());
          await cycle;
          await engine.synchronize();
          final targets = await device.database
              .select(device.database.outboxOperations)
              .get();
          if (changeKey) {
            expect(targets, isEmpty);
            expect(syncRemote.sentBatches, isEmpty);
          } else {
            expect(targets, hasLength(3));
            expect(targets.map((target) => target.operationId).toSet(), {
              pending.operationId,
            });
            expect(targets.map((target) => target.eventId).toSet(), {
              pending.eventId,
            });
            expect(syncRemote.sentBatches, hasLength(1));
          }
          expect(remote.batchedPeerStateReads, 1);
          expect(
            await contacts.readPendingInitialVerificationNotice(peerUserId),
            isNull,
          );
        },
      );
    }

    test(
      'peer-only reply recovery retries after interrupted dispatch without duplicating on subsequent sync',
      () async {
        // Peer A confirms first and initial batch settles cleanly -> AWAITING_PEER.
        expect(
          await authService.confirmOutOfBand(
            userId: peerUserId,
            exactMasterPublic: peerMaster,
          ),
          isA<Success<ContactTrustRecord>>(),
        );
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(1));

        // Peer B verifies A and sends a notice requesting a reply while A's reply dispatch fails.
        final peerNotice = await encodeKind3Notice(
          signerId: peerUserId,
          signerSigning: peerSigning,
          subjectId: localUserId,
          subjectMaster: ownMaster,
          replyRequested: true,
        );
        syncRemote.drainQueue.add(
          SyncEnvelope(
            id: protocolUuidString(sequentialId(71)),
            sequence: nextSequence++,
            exactCiphertext: FakeRatchetCrypto.initialEnvelope(
              senderUserId: peerUserId,
              senderDeviceId: peerDeviceId,
              senderIdentityPublic: _fill(0x25, 64),
              recipientDeviceId: localDeviceId,
              sessionId: _fill(0x56, 16),
              inner: peerNotice,
            ),
          ),
        );
        remote.batchedPeerStateFailure = const TransportFailure(
          TransportFailureKind.offline,
        );
        await engine.synchronize();

        expect(
          await contacts.readDirectConversationTrustState(peerUserId),
          DirectConversationTrustState.mutual,
        );
        expect(
          (await contacts.readVerificationClaim(peerUserId))!.replyRequested,
          isTrue,
        );
        expect(syncRemote.sentBatches, hasLength(1));

        // Restore dispatch and run sync -> peer-only reply sends once and clears replyRequested.
        remote.batchedPeerStateFailure = null;
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(2));
        expect(
          syncRemote.sentBatches.last.targets.map((t) => t.recipientDeviceId),
          unorderedEquals([peerDeviceId, secondPeerDeviceId]),
        );
        expect(
          (await contacts.readVerificationClaim(peerUserId))!.replyRequested,
          isFalse,
        );
        expect(
          (await contacts.readPeerNoticeState(
            peerUserId,
          ))?.lastDailyNoticeUtcDay,
          MutualVerificationPolicy.utcDayOf(clock.now()),
        );

        // Subsequent sync sends nothing else.
        await engine.synchronize();
        expect(syncRemote.sentBatches, hasLength(2));
      },
    );
  });
}

PeerPublicDevice _signedDevice(String deviceId, {required int identity}) =>
    PeerPublicDevice(
      deviceId: deviceId,
      identityPublic: _fill(identity, 64),
      registrationId: 7,
      crossSignature: _fill(0x44, 64),
      bundleVersion: 1,
    );

Uint8List _fill(int byte, int length) =>
    Uint8List.fromList(List<int>.filled(length, byte));

Uint8List _sig(
  Uint8List signerId,
  Uint8List signingPub,
  Uint8List subjectId,
  Uint8List masterPub,
) {
  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    out[i] = signerId[i] ^ subjectId[i];
  }
  for (var i = 0; i < 32; i++) {
    out[16 + i] = signingPub[i] ^ masterPub[i];
  }
  return out;
}

Future<void> _seedIdentity(
  LocalDatabase db, {
  required Uint8List master,
  required Uint8List signing,
  String userId = localUserId,
  String deviceId = localDeviceId,
}) async {
  await db
      .into(db.accountSessions)
      .insertOnConflictUpdate(
        AccountSessionsCompanion.insert(
          singletonId: const Value(1),
          userIdCiphertext: Uint8List.fromList(utf8.encode(userId)),
          deviceIdCiphertext: Value(Uint8List.fromList(utf8.encode(deviceId))),
          scope: 1,
          tokenMetadataCiphertext: Uint8List(0),
          serverProfileCiphertext: Uint8List.fromList(utf8.encode('alice')),
        ),
      );
  final pkg = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(protocolUuidBytes(userId))
    ..add(master)
    ..add(_fill(userId == peerUserId ? 0x21 : 0xa3, 32))
    ..add(signing)
    ..add(_fill(userId == peerUserId ? 0x22 : 0xa4, 64))
    ..add([0, 0, 0, 0, 0, 0])
    ..add(_fill(0xa5, 96));
  await db
      .into(db.secureSecrets)
      .insertOnConflictUpdate(
        SecureSecretsCompanion.insert(
          secretId: 'account-cross-signing-state-v1',
          kind: 1,
          wrappedCiphertextOrOpaqueHandle: pkg.toBytes(),
          formatVersion: 1,
        ),
      );
}

/// Pause between full inspection and commit so the send wins deterministically.
final class _ReceiveBarrier implements OpaqueEnvelopeInspector {
  _ReceiveBarrier(this.target, this.beforeCommit);

  final String target;
  final Future<void> Function(int) beforeCommit;
  late final OpaqueEnvelopeInspector delegate;
  int calls = 0;

  @override
  Future<Result<OpaqueEnvelopeOutcome>> inspect({
    required String envelopeId,
    required Uint8List exactCiphertext,
  }) async {
    final result = await delegate.inspect(
      envelopeId: envelopeId,
      exactCiphertext: exactCiphertext,
    );
    if (envelopeId == target &&
        result is Success<OpaqueEnvelopeOutcome> &&
        result.value is OpaqueEnvelopeInspection) {
      await beforeCommit(++calls);
    }
    return result;
  }
}

final class _MutableClock implements TimeSource {
  _MutableClock(this.current);
  DateTime current;

  @override
  DateTime now() => current;
}

final class _ZeroJitter implements JitterSource {
  const _ZeroJitter();

  @override
  int nextInt(int upperBoundExclusive) => 0;
}

final class _NoopStaleRefresh implements StaleDeviceRefreshPort {
  const _NoopStaleRefresh();

  @override
  Future<Result<void>> refreshUserDevices(String userId) async =>
      const Result.success(null);
}

final class _PostWork implements PostInboxCommitWorkPort {
  const _PostWork(this.auth, this.sync);
  final ClientAuthenticationService auth;
  final DriftSyncStore sync;

  @override
  Future<void> run() async {
    final pending = await sync.hasPendingQueueGapNotice();
    final handled = await auth.processPostInboxNotices(
      queueGapPending: pending,
    );
    if (pending && handled) {
      await sync.clearPendingQueueGapNotice();
    }
  }
}

final class _InboxRemote implements SyncRemotePort {
  bool loseSend = false;
  bool loseAck = false;
  Future<void> Function()? beforeAck;
  final drainQueue = <SyncEnvelope>[];
  final acked = <String>[];
  final sentBatches = <OutboxBatch>[];
  var prunedThrough = 0;

  @override
  Future<Result<DrainPage>> drain({required int limit}) async {
    final envelopes = List<SyncEnvelope>.of(drainQueue);
    drainQueue.clear();
    return Result.success(
      DrainPage(
        envelopes: envelopes,
        hasMore: false,
        prunedThrough: prunedThrough,
      ),
    );
  }

  @override
  Future<Result<int>> acknowledge(List<String> envelopeIds) async {
    await beforeAck?.call();
    if (loseAck) {
      return const Result.failure(
        TransportFailure(TransportFailureKind.timeout),
      );
    }
    acked.addAll(envelopeIds);
    return Result.success(envelopeIds.length);
  }

  @override
  Future<Result<OutboxAcceptance>> send(OutboxBatch batch) async {
    sentBatches.add(batch);
    if (loseSend) {
      return const Result.failure(
        TransportFailure(TransportFailureKind.timeout),
      );
    }
    return Result.success(
      OutboxAcceptance(
        accepted: batch.targets.length,
        staleDeviceIds: const <String>{},
        fullDeviceIds: const <String>{},
      ),
    );
  }
}

final class _IdentityCrypto implements IdentityCryptoPort {
  const _IdentityCrypto({this.unavailable});
  final bool Function()? unavailable;

  @override
  Future<Result<void>> verifyIdentity({
    required Uint8List userId,
    required PeerIdentityPublic identity,
  }) async => const Result.success(null);

  @override
  Future<Result<void>> verifyClaimedBundle({
    required Uint8List userId,
    required Uint8List deviceId,
    required Uint8List selfSigningPublic,
    required ClaimedPrekeyBundle bundle,
  }) async => const Result.success(null);

  @override
  Future<Result<PeerDeviceLogInspection>> inspectPeerDeviceLog({
    required Uint8List userId,
    required Uint8List selfSigningPublic,
    required List<PeerPublicDevice> liveDevices,
    required bool requireCurrentLiveSet,
    required Uint8List record,
  }) async => Result.success(
    PeerDeviceLogInspection(
      sequence: record[0],
      previousHash: Uint8List(32),
      recordHash: _fill(0x23, 32),
      liveDeviceSetHash: _fill(0x24, 32),
      identityVersion: record[1],
    ),
  );

  @override
  Future<Result<UserSigningAttestation>> attestPeerMaster({
    required IdentityKeyPackage localIdentity,
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
  }) async => Result.success(
    UserSigningAttestation(
      _sig(
        localIdentity.userId,
        localIdentity.userSigningPub,
        peerUserId,
        peerMasterPublic,
      ),
    ),
  );

  @override
  Future<Result<void>> verifyUserAttestation({
    required Uint8List signerUserId,
    required Uint8List signerUserSigningPublic,
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
    required UserSigningAttestation attestation,
  }) async {
    if (unavailable?.call() ?? false) {
      return const Result.failure(
        CryptoCoreFailure(CryptoCoreFailureCode.resourceExhausted),
      );
    }
    final expected = _sig(
      signerUserId,
      signerUserSigningPublic,
      peerUserId,
      peerMasterPublic,
    );
    for (var i = 0; i < 64; i++) {
      if (attestation.signature[i] != expected[i]) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
      }
    }
    return const Result.success(null);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _Storage
    implements PlatformProtectedStoragePort, LocalArtifactCleanupPort {
  _Storage({this.locked = false});
  final bool locked;
  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<PlatformStorageUnlock> loadOrCreateStorageKey() async =>
      PlatformStorageUnlock(
        status: locked
            ? PlatformStorageKeyStatus.unavailable
            : PlatformStorageKeyStatus.ready,
        protection: PlatformStorageProtection.software,
        databaseKey: Uint8List(32),
      );
  @override
  Future<void> destroyWrappingKey() async {}
  @override
  Future<CleanupReport> cleanupBounded({required int maximumEntries}) async =>
      const CleanupReport(removedEntries: 0, hasMore: false);
  @override
  Future<void> erasePersistentArtifacts() async {}
  @override
  Future<void> clearVolatilePlaintext() async {}
}

final class _ControlCodec implements ContactControlCryptoPort {
  final encodedMap = <String, ContactControlPayload>{};

  @override
  Future<Result<Uint8List>> encodeContactControl(
    ContactControlPayload payload,
  ) async {
    final bytes = switch (payload) {
      MasterVerificationNoticeRecord() => Uint8List.fromList([
        ...'CPCTV001'.codeUnits,
        3,
        0,
        1,
        ...payload.signerUserId,
        ...payload.subjectUserId,
        ...payload.subjectMasterPublic,
        ...payload.signature,
        payload.replyRequested ? 1 : 0,
      ]),
      PrivacySettingsRecord() => Uint8List.fromList([
        ...'CPCTV001'.codeUnits,
        7,
        0,
        1,
        ...payload.authorDeviceId,
        encodedMap.length & 0xff,
      ]),
      _ => throw UnimplementedError(),
    };
    encodedMap[protocolBytesToHex(bytes)] = payload;
    return Result.success(bytes);
  }

  @override
  Future<Result<ContactControlPayload>> decodeContactControl(
    Uint8List bytes,
  ) async {
    final decoded = encodedMap[protocolBytesToHex(bytes)];
    if (decoded == null) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    return Result.success(decoded);
  }
}

final class _ApplicationProtocol implements ApplicationProtocolPort {
  final events = <String, DecodedApplicationEvent>{};
  var _nextId = 100;

  @override
  Future<Result<Uint8List>> generateEventId() async =>
      Result.success(sequentialId(_nextId++));

  @override
  Future<Result<Uint8List>> deriveDirectConversationId({
    required Uint8List firstUserId,
    required Uint8List secondUserId,
  }) async {
    final out = Uint8List(32);
    for (var i = 0; i < 16; i++) {
      out[i] = firstUserId[i] ^ secondUserId[i];
      out[16 + i] = out[i];
    }
    return Result.success(out);
  }

  @override
  Future<Result<Uint8List>> deriveSavedConversationId(Uint8List userId) async =>
      Result.success(Uint8List.fromList([...userId, ...userId]));

  @override
  Future<Result<Uint8List>> encode(ApplicationEventRecord event) async {
    final bytes = Uint8List.fromList([
      ...'APEV'.codeUnits,
      ...event.eventId,
      ...event.conversationId,
      event.kindValue,
    ]);
    events[protocolBytesToHex(bytes)] = SupportedApplicationEvent(
      event: event,
      canonicalBytes: bytes,
    );
    return Result.success(bytes);
  }

  Uint8List registerUnsupported({
    required Uint8List senderUserId,
    required Uint8List senderDeviceId,
    required Uint8List eventId,
    required Uint8List conversationId,
    required int senderCounter,
  }) {
    final bytes = Uint8List.fromList([
      ...'UNSP'.codeUnits,
      ...eventId,
      ...conversationId,
    ]);
    events[protocolBytesToHex(bytes)] = UnsupportedApplicationEvent(
      version: 99,
      kindValue: 999,
      header: ApplicationEventRecord(
        version: ApplicationMessageProtocolV1.version,
        eventId: eventId,
        conversationId: conversationId,
        kindValue: ApplicationEventKind.messageCreate.wireValue,
        senderUserId: senderUserId,
        senderDeviceId: senderDeviceId,
        senderCounter: senderCounter,
        createdMs: 2000,
        references: const [],
        body: MessageCreateBody(messageId: eventId, text: ''),
      ),
      retainedBytes: bytes,
    );
    return bytes;
  }

  @override
  Future<Result<DecodedApplicationEvent>> decode(Uint8List bytes) async {
    final decoded = events[protocolBytesToHex(bytes)];
    if (decoded == null) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    return Result.success(decoded);
  }
}

final class _DeviceControlCodec implements DeviceControlCryptoPort {
  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _GroupMembership implements GroupConversationMembershipPort {
  const _GroupMembership(this.groups);
  final Set<String> groups;

  @override
  Future<Result<void>> authorizeGroupEvent({
    required String groupId,
    required String senderUserId,
    required String currentUserId,
  }) async => groups.contains(groupId)
      ? const Result.success(null)
      : const Result.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        );
}

final class _PeerRemote implements PeerIdentityRemotePort {
  _PeerRemote({required this.identities, required this.devicesByUser});

  final Map<String, PeerIdentityPublic> identities;
  final Map<String, List<PeerPublicDevice>> devicesByUser;
  Failure? batchedPeerStateFailure;
  var batchedPeerStateReads = 0;
  Future<void> Function()? beforeClaim;
  Failure? nextIdentityFailure;

  @override
  Future<Result<PeerIdentityRefresh>> fetchIdentity({
    required String userId,
    String? etag,
  }) async {
    if (nextIdentityFailure case final failure?) {
      nextIdentityFailure = null;
      return Result.failure(failure);
    }
    return Result.success(
      PeerIdentityUpdated(identity: identities[userId]!, etag: '"id-1"'),
    );
  }

  @override
  Future<Result<PeerDeviceRefresh>> fetchDevices({
    required String userId,
    String? etag,
  }) async => Result.success(
    PeerDevicesUpdated(
      devices: devicesByUser[userId]!,
      logHeadSequence: 0,
      etag: '"dev-1"',
    ),
  );

  @override
  Future<Result<PeerDeviceLogPage>> fetchDeviceLog({
    required String userId,
    int? after,
  }) async => Result.success(
    PeerDeviceLogPage(
      records: after == null
          ? [
              PeerDeviceLogRecord(
                sequence: 0,
                blob: Uint8List.fromList([0, identities[userId]!.version]),
              ),
            ]
          : const [],
      hasMore: false,
      headSequence: 0,
    ),
  );

  @override
  Future<Result<Map<String, PeerStateRead>>> fetchPeerStates(
    List<PeerStateQuery> peers,
  ) async {
    batchedPeerStateReads++;
    if (batchedPeerStateFailure case final failure?) {
      return Result.failure(failure);
    }
    return Result.success({
      for (final q in peers)
        q.userId: PeerStateUpdated(
          identity: identities[q.userId],
          identityEtag: '"id-1"',
          devices: devicesByUser[q.userId]!,
          logHeadSequence: 0,
          etag: '"state-1"',
        ),
    });
  }

  @override
  Future<Result<List<ClaimedPrekeyBundle>>> claimPrekeyBundles({
    required String userId,
    required List<String> deviceIds,
  }) async {
    await beforeClaim?.call();
    return Result.success([
      for (final id in deviceIds)
        ClaimedPrekeyBundle(
          deviceId: id,
          registrationId: 7,
          identityPublic: devicesByUser[userId]!
              .firstWhere((d) => d.deviceId == id)
              .identityPublic,
          signedPrekeyId: 1,
          signedPrekeyPublic: _fill(0x27, 32),
          signedPrekeySignature: _fill(0x28, 64),
          crossSignature: _fill(0x44, 64),
          bundleVersion: 1,
          pqSignedPrekeyId: 2,
          pqSignedPrekeyPublic: _fill(0x29, 1184),
          pqSignedPrekeySignature: _fill(0x2a, 64),
        ),
    ]);
  }
}

final class _InboundResolver implements PairwiseLiveDeviceResolverPort {
  _InboundResolver({
    required this.localDeviceId,
    required this.ownMaster,
    required this.ownSigning,
    required this.peerMaster,
    required this.peerSigning,
  });

  final String localDeviceId;
  final Uint8List ownMaster;
  final Uint8List ownSigning;
  final Uint8List peerMaster;
  final Uint8List peerSigning;
  final verifiedUsers = <String>{};
  bool unavailable = false;

  @override
  Future<Result<InboundSenderResolution>> resolveInboundSender(
    String userId,
  ) async {
    if (unavailable) {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
    final normalized = userId.toLowerCase();
    if (normalized == localUserId.toLowerCase() ||
        verifiedUsers.contains(normalized)) {
      return Result.success(
        VerifiedInboundSender([
          liveDevice(
            normalized,
            normalized == localUserId.toLowerCase()
                ? secondLocalDeviceId
                : peerDeviceId,
            identity: normalized == localUserId.toLowerCase() ? 0x16 : 0x25,
          ),
        ]),
      );
    }
    return Result.success(
      UnverifiedInboundSender(
        userId: normalized,
        devices: [_signedDevice(peerDeviceId, identity: 0x25)],
        userSigningPublic: peerSigning,
      ),
    );
  }

  @override
  Future<Result<List<VerifiedPairwiseLiveDevice>>> resolveVerifiedLiveDevices(
    String userId,
  ) async {
    final normalized = userId.toLowerCase();
    if (normalized != localUserId.toLowerCase() &&
        !verifiedUsers.contains(normalized)) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    return Result.success([
      liveDevice(
        normalized,
        normalized == localUserId.toLowerCase()
            ? secondLocalDeviceId
            : peerDeviceId,
        identity: normalized == localUserId.toLowerCase() ? 0x16 : 0x25,
      ),
    ]);
  }

  @override
  Future<Result<Map<String, List<VerifiedPairwiseLiveDevice>>>>
  resolveVerifiedLiveDevicesForUsers(List<String> userIds) =>
      throw UnimplementedError();
}

final class _InitiatingFakeCrypto implements PairwiseSessionCryptoPort {
  Future<void> Function()? beforeEncrypt;
  final FakeRatchetCrypto _delegate = FakeRatchetCrypto();
  var _nextSessionByte = 0x90;

  int get unverifiedNoticeProbeCalls => _delegate.unverifiedNoticeProbeCalls;

  @override
  Future<Result<PairwisePublicHeaderInspection>> inspectPublicHeader({
    required Uint8List envelope,
  }) => _delegate.inspectPublicHeader(envelope: envelope);

  @override
  Future<Result<PairwiseInitiationResult>> initiate({
    required Uint8List deviceState,
    required int unixDay,
    required Uint8List senderDeviceId,
    required Uint8List recipientUserId,
    required Uint8List recipientDeviceId,
    required Uint8List recipientSelfSigningPublic,
    required ClaimedPrekeyBundle verifiedBundle,
    required Uint8List innerPayload,
    required int otherSessionsSkippedKeys,
    Uint8List? repairAuthorization,
  }) async {
    final sessionId = _fill(_nextSessionByte++, 16);
    final recipientId = protocolUuidString(recipientDeviceId);
    final own = protocolUuidString(senderDeviceId) == localDeviceId;
    final envelope = FakeRatchetCrypto.initialEnvelope(
      sessionId: sessionId,
      senderUserId: own ? localUserId : peerUserId,
      senderDeviceId: protocolUuidString(senderDeviceId),
      senderIdentityPublic: _fill(own ? 0x15 : 0x25, 64),
      recipientDeviceId: recipientId,
      inner: innerPayload,
    );
    return Result.success(
      PairwiseInitiationResult(
        prepared: PreparedPairwiseEnvelope(
          ciphertext: envelope,
          nextSession: PairwiseSessionState(
            sessionId: sessionId,
            opaqueState: FakeRatchetCrypto.sessionState(
              remoteDeviceId: recipientId,
              sendCount: 1,
            ),
            skippedKeyCount: 0,
          ),
        ),
        priority: SimultaneousInitiationPriority.smallerInitiator,
      ),
    );
  }

  @override
  Future<Result<PairwiseInitialSenderProjection>> probeInitial({
    required Uint8List deviceState,
    required int unixDay,
    required Uint8List recipientDeviceId,
    required Uint8List envelope,
  }) => _delegate.probeInitial(
    deviceState: deviceState,
    unixDay: unixDay,
    recipientDeviceId: recipientDeviceId,
    envelope: envelope,
  );

  @override
  Future<Result<UnverifiedInitialNoticeInspection>>
  inspectUnverifiedInitialNotice({
    required Uint8List deviceState,
    required int unixDay,
    required Uint8List recipientDeviceId,
    required Uint8List recipientUserId,
    required Uint8List envelope,
    required PairwiseInitialSenderProjection probe,
    required Uint8List senderUserId,
    required PeerPublicDevice senderDevice,
    required Uint8List senderUserSigningPublic,
  }) => _delegate.inspectUnverifiedInitialNotice(
    deviceState: deviceState,
    unixDay: unixDay,
    recipientDeviceId: recipientDeviceId,
    recipientUserId: recipientUserId,
    envelope: envelope,
    probe: probe,
    senderUserId: senderUserId,
    senderDevice: senderDevice,
    senderUserSigningPublic: senderUserSigningPublic,
  );

  @override
  Future<Result<AcceptedPairwiseInitial>> acceptVerifiedInitial({
    required Uint8List deviceState,
    required int unixDay,
    required Uint8List recipientDeviceId,
    required Uint8List envelope,
    required PairwiseInitialSenderProjection probe,
    required PeerPublicDevice authenticatedSenderDevice,
    required int otherSessionsSkippedKeys,
    PairwiseSessionState? existingPrimarySession,
    PairwiseSessionState? replacedSession,
  }) => _delegate.acceptVerifiedInitial(
    deviceState: deviceState,
    unixDay: unixDay,
    recipientDeviceId: recipientDeviceId,
    envelope: envelope,
    probe: probe,
    authenticatedSenderDevice: authenticatedSenderDevice,
    otherSessionsSkippedKeys: otherSessionsSkippedKeys,
    existingPrimarySession: existingPrimarySession,
    replacedSession: replacedSession,
  );

  @override
  Future<Result<PreparedPairwiseEnvelope>> encrypt({
    required Uint8List deviceState,
    required int unixDay,
    required Uint8List recipientDeviceId,
    required PairwiseSessionState session,
    required Uint8List innerPayload,
    required int otherSessionsSkippedKeys,
  }) async {
    await beforeEncrypt?.call();
    return _delegate.encrypt(
      deviceState: deviceState,
      unixDay: unixDay,
      recipientDeviceId: recipientDeviceId,
      session: session,
      innerPayload: innerPayload,
      otherSessionsSkippedKeys: otherSessionsSkippedKeys,
    );
  }

  @override
  Future<Result<PairwiseRatchetDecryptResult>> decrypt({
    required Uint8List deviceState,
    required int unixDay,
    required Uint8List recipientDeviceId,
    required PairwiseSessionState session,
    required Uint8List envelope,
    required int otherSessionsSkippedKeys,
  }) => _delegate.decrypt(
    deviceState: deviceState,
    unixDay: unixDay,
    recipientDeviceId: recipientDeviceId,
    session: session,
    envelope: envelope,
    otherSessionsSkippedKeys: otherSessionsSkippedKeys,
  );

  @override
  Future<Result<PreparedPairwiseEnvelope>> createAuthenticatedRepairRequest({
    required Uint8List deviceState,
    required int unixDay,
    required Uint8List recipientDeviceId,
    required PairwiseSessionState session,
    required int otherSessionsSkippedKeys,
  }) => _delegate.createAuthenticatedRepairRequest(
    deviceState: deviceState,
    unixDay: unixDay,
    recipientDeviceId: recipientDeviceId,
    session: session,
    otherSessionsSkippedKeys: otherSessionsSkippedKeys,
  );

  @override
  Future<Result<AuthenticatedRepairAuthorization>>
  consumeAuthenticatedRepairRequest({
    required Uint8List deviceState,
    required int unixDay,
    required PairwiseSessionState session,
  }) => _delegate.consumeAuthenticatedRepairRequest(
    deviceState: deviceState,
    unixDay: unixDay,
    session: session,
  );
}

final class _UnusedGroups
    implements
        GroupRepositoryPort,
        GroupControlCryptoPort,
        GroupLiveDeviceResolverPort {
  const _UnusedGroups();

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _UnusedRooms
    implements
        RoomRepositoryPort,
        RoomControlCryptoPort,
        RoomLiveDeviceResolverPort {
  const _UnusedRooms();

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
