import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:communication_platform/app/app.dart';
import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/application_runtime.dart';
import 'package:communication_platform/app/dependencies/authentication_assembly.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/deferred_delivery_catch_up.dart';
import 'package:communication_platform/app/dependencies/linked_device_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/message_alerts.dart';
import 'package:communication_platform/app/dependencies/message_delivery.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_providers.dart';
import 'package:communication_platform/app/dependencies/settings.dart';
import 'package:communication_platform/app/dependencies/sustained_delivery.dart';
import 'package:communication_platform/app/dependencies/sync_providers.dart';
import 'package:communication_platform/core/application/ports/crypto_core_port.dart';
import 'package:communication_platform/core/application/ports/pairwise_crypto_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/crypto_core_model.dart';
import 'package:communication_platform/core/protocol/pairwise_crypto_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/bootstrap/domain/bootstrap_model.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/groups/domain/group_model.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/networking/infrastructure/api/api_request.dart';
import 'package:communication_platform/features/networking/infrastructure/realtime/socket_connector.dart';
import 'package:communication_platform/features/notifications/application/ports/message_alert_ports.dart';
import 'package:communication_platform/features/notifications/domain/message_alert_model.dart';
import 'package:communication_platform/features/settings/domain/appearance_model.dart';
import 'package:communication_platform/features/synchronization/application/ports/sustained_delivery_ports.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/sustained_delivery_model.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/shared/infrastructure/crypto/unsupported_enrollment_crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _userA = '11111111-1111-4111-8111-111111111111';
const _deviceA = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
const _userB = '22222222-2222-4222-8222-222222222222';
const _deviceB = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1';
const _peerA = '33333333-3333-4333-8333-333333333333';
const _peerB = '44444444-4444-4444-8444-444444444444';
const _groupA = '55555555-5555-4555-8555-555555555555';
const _groupB = '66666666-6666-4666-8666-666666666666';
const _convA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _convB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('production composition account & session isolation', () {
    testWidgets(
      'logout -> B login isolates watchers, DB, alerts, transport, and wipes device prefs while ignoring stale A callbacks',
      (tester) async {
        final env = await _IntegrationEnv.create();
        try {
          await tester.pumpWidget(env.buildApp());
          await env.settle(tester);

          // Sign in as Account A through real LoginAccount + AuthenticationAssembly.
          await env.signInFullScope(
            tester,
            username: 'alice',
            password: 'secret-password-1',
            userId: _userA,
            deviceId: _deviceA,
            token: 'tok-a-1',
          );

          // Seed A: contact, group, direct chat + unalerted message, held data,
          // pending delivery work, and device-wide prefs.
          final dbA =
              (await env.drive(
                        tester,
                        env.runtime.localStorage.open(expectedUserId: _userA),
                        'open dbA',
                      )
                      as Success<LocalDatabase>)
                  .value;
          await _seedAccountData(
            localDb: dbA,
            ownUserId: _userA,
            deviceId: _deviceA,
            peerUserId: _peerA,
            peerUsername: 'alice-peer',
            groupId: _groupA,
            groupName: 'Alice Group',
            conversationId: _convA,
            messageId: 'msg-a-1',
            lastMessageText: 'Secret message from A',
            heldSenderId: _peerA,
            outboxOperationId: 'op-a-1',
          );
          await env.drive(
            tester,
            env
                .appearance(tester)
                .update(
                  const AppearancePreferences(
                    theme: AppThemePreference.dark,
                    language: AppLanguagePreference.persian,
                  ),
                ),
            'update appearance',
          );
          await env.settle(tester);

          // Attach active watchers on A's projections & held data & sync projection.
          final containerA = env.scopeContainer(tester);
          final aContacts = <AsyncValue<List<ContactProjection>>>[];
          final aClaims = <AsyncValue<List<PeerVerificationClaim>>>[];
          final aChats = <AsyncValue<List<ConversationSummary>>>[];
          final aHeld = <AsyncValue<List<HeldSender>>>[];
          final aSync = <AsyncValue<SyncProjection>>[];
          containerA.listen(
            contactListProvider(_userA),
            (_, next) => aContacts.add(next),
            fireImmediately: true,
          );
          containerA.listen(
            peerVerificationClaimsProvider,
            (_, next) => aClaims.add(next),
            fireImmediately: true,
          );
          containerA.listen(
            conversationSummariesProvider(_userA),
            (_, next) => aChats.add(next),
            fireImmediately: true,
          );
          containerA.listen(
            heldSendersProvider,
            (_, next) => aHeld.add(next),
            fireImmediately: true,
          );
          containerA.listen(
            syncProjectionProvider,
            (_, next) => aSync.add(next),
            fireImmediately: true,
          );
          await env.settle(tester);
          await env.drive(
            tester,
            env.alertsController(tester).settled,
            'alerts settled A',
          );

          expect(aContacts.last.asData?.value.map((c) => c.username), [
            'alice-peer',
          ]);
          expect(
            aClaims.last.asData?.value.map(
              (c) => (c.subjectUserId, c.peerUserId),
            ),
            [(_userA, _peerA)],
          );
          expect(aChats.last.asData?.value.map((c) => c.lastMessage), [
            'Secret message from A',
          ]);
          expect(aHeld.last.asData?.value.single.userId, _peerA);
          expect(aSync.last.asData?.value.outboxDepth, 1);
          expect(env.alerts.shown, isNotEmpty);
          final aGroupCount = await dbA.select(dbA.groupStates).get();
          expect(aGroupCount, hasLength(1));

          // Start a delayed HTTP GET and hold socket channel A open so we can deliver
          // stale A callbacks AFTER B has signed in.
          final delayedReply = Completer<ResponseBody>();
          final delayedDispatched = Completer<void>();
          env.http.onGet('/api/v1/health', () {
            if (!delayedDispatched.isCompleted) {
              delayedDispatched.complete();
            }
            return delayedReply.future;
          });
          final staleClientA = env.assembly.restClient.forSession();
          final staleRequestA = staleClientA.send(
            ApiRequest<Object?>(
              method: RestMethod.get,
              path: '/api/v1/health',
              decode: (json) {
                fail(
                  'Delayed A reply must never decode after B session starts',
                );
              },
              acceptedStatusCodes: const {200},
              authentication: AuthenticationRequirement.full,
              limits: ApiContractLimits.smallJson,
            ),
          );
          await env.drive(
            tester,
            delayedDispatched.future,
            'delayedDispatched',
          );
          final channelA = env.sockets.connections.last;

          // Verify StorageTeardownParticipant ordering before key/artifact destruction.
          final order = <String>[];
          env.cleanup.onBeforeErase = () async => order.add('erase_artifacts');
          env.storage.onBeforeDestroy = () => order.add('destroy_key');
          final markerParticipant = StorageTeardownCallback((_) async {
            order.add('participant_stop');
          });
          env.runtime.localStorage.addTeardownParticipant(markerParticipant);

          // Log out A.
          env.http.enqueueJson(
            RestMethod.post,
            '/api/v1/auth/logout',
            204,
            null,
          );
          await env.drive(tester, env.auth(tester).logout(), 'logout A');
          await env.settle(tester);
          env.runtime.localStorage.removeTeardownParticipant(markerParticipant);

          expect(
            order,
            containsAllInOrder([
              'participant_stop',
              'destroy_key',
              'erase_artifacts',
            ]),
          );
          expect(env.storage.destroys, 1);
          expect(env.cleanup.erases, 1);

          // ADR-057: explicit logout wiped device-wide preferences too.
          expect(
            env.scopeContainer(tester).read(appearancePreferencesProvider),
            AppearancePreferences.followSystem,
          );
          expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);

          // Attach loading-frame & stream watchers under B's fresh scope before B signs in
          // and verify A's last value never appears during B's loading frame!
          final bContacts = <AsyncValue<List<ContactProjection>>>[];
          final bClaims = <AsyncValue<List<PeerVerificationClaim>>>[];
          final bChats = <AsyncValue<List<ConversationSummary>>>[];
          final bHeld = <AsyncValue<List<HeldSender>>>[];

          env.http.enqueueLogin(
            userId: _userB,
            deviceId: _deviceB,
            token: 'tok-b-1',
          );
          final alertsBeforeB = env.alerts.shown.length;
          expect(
            await env.drive(
              tester,
              env
                  .auth(tester)
                  .login(username: 'bob', password: 'secret-password-2'),
              'login B',
            ),
            isTrue,
          );
          if (env.authState(tester).access ==
              AuthenticationRouteAccess.secureSetup) {
            await env.ensureEnrolledIdentity(tester, userId: _userB);
            env.auth(tester).secureSetupCompleted();
          }
          await tester.pump();
          final containerB = env.scopeContainer(tester);
          containerB.listen(
            contactListProvider(_userB),
            (_, next) => bContacts.add(next),
            fireImmediately: true,
          );
          containerB.listen(
            peerVerificationClaimsProvider,
            (_, next) => bClaims.add(next),
            fireImmediately: true,
          );
          containerB.listen(
            conversationSummariesProvider(_userB),
            (_, next) => bChats.add(next),
            fireImmediately: true,
          );
          containerB.listen(
            heldSendersProvider,
            (_, next) => bHeld.add(next),
            fireImmediately: true,
          );
          // No loading frame may ever carry A's previous value!
          for (final entry in bContacts) {
            expect(
              entry.value?.any((c) => c.username == 'alice-peer') ?? false,
              isFalse,
            );
          }
          for (final entry in bClaims) {
            expect(
              entry.value?.any((c) => c.subjectUserId == _userA) ?? false,
              isFalse,
            );
          }
          for (final entry in bChats) {
            expect(
              entry.value?.any(
                    (c) => c.lastMessage == 'Secret message from A',
                  ) ??
                  false,
              isFalse,
            );
          }

          await env.settle(tester);
          await env.waitForWorkers(tester);

          // B opens a fresh DB cleanly with zero A artifacts.
          final dbB =
              (await env.runtime.localStorage.open(expectedUserId: _userB)
                      as Success<LocalDatabase>)
                  .value;
          expect(identical(dbA, dbB), isFalse);
          expect(await dbB.select(dbB.contactEntries).get(), isEmpty);
          expect(await dbB.select(dbB.groupStates).get(), isEmpty);
          expect(await dbB.select(dbB.conversations).get(), isEmpty);
          expect(await dbB.select(dbB.inboxEnvelopes).get(), isEmpty);
          expect(await dbB.select(dbB.outboxOperations).get(), isEmpty);
          expect(await dbB.select(dbB.peerVerificationClaims).get(), isEmpty);
          expect(bContacts.last.asData?.value, isEmpty);
          expect(bClaims.last.asData?.value, isEmpty);
          expect(bChats.last.asData?.value, isEmpty);
          expect(bHeld.last.asData?.value, isEmpty);
          expect(env.alerts.shown.length, alertsBeforeB);

          // Complete stale A HTTP 200 and stale A WebSocket 4003 AFTER B is signed in.
          delayedReply.complete(
            ResponseBody.fromString(
              jsonEncode({'status': 'stale-a'}),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json'],
              },
            ),
          );
          final delayedHttpResult = await env.drive(
            tester,
            staleRequestA,
            'staleRequestA',
          );
          expect(
            (delayedHttpResult as FailureResult<Object?>).failure,
            const CancellationFailure(
              CancellationFailureKind.lifecycleInterrupted,
            ),
          );

          channelA.serverMessage(
            jsonEncode({
              'type': 'envelope',
              'id': 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b',
              'seq': 99,
              'blob': base64.encode(List<int>.filled(1024, 0)),
            }),
          );
          await env.drive(tester, channelA.serverClose(4003), 'serverClose');
          await env.settle(tester);

          // Session B MUST remain signed in as _userB with zero revocation or A data!
          expect(
            env.authState(tester).access,
            AuthenticationRouteAccess.fullScope,
          );
          expect(env.authState(tester).userId, _userB);
          expect(env.sockets.connections.last.sent, isEmpty);

          // B receives its own contact, group, message, and alert cleanly.
          await _seedAccountData(
            localDb: dbB,
            ownUserId: _userB,
            deviceId: _deviceB,
            peerUserId: _peerB,
            peerUsername: 'bob-peer',
            groupId: _groupB,
            groupName: 'Bob Group',
            conversationId: _convB,
            messageId: 'msg-b-1',
            lastMessageText: 'Fresh message for B',
          );
          await env.settle(tester);
          await env.drive(
            tester,
            env.alertsController(tester).settled,
            'alerts settled B',
          );

          expect(bContacts.last.asData?.value.single.username, 'bob-peer');
          expect(
            bChats.last.asData?.value.single.lastMessage,
            'Fresh message for B',
          );
          expect(await dbB.select(dbB.groupStates).get(), hasLength(1));
          expect(env.alerts.shown.length, greaterThan(alertsBeforeB));
        } finally {
          await env.disposeWithTester(tester);
        }
      },
    );

    testWidgets(
      'expiry retains store and deviceWidePreferenceKeys across return to A, then wipes on owner change to B',
      (tester) async {
        final env = await _IntegrationEnv.create();
        try {
          await tester.pumpWidget(env.buildApp());
          await env.settle(tester);

          await env.signInFullScope(
            tester,
            username: 'alice',
            password: 'secret-password-1',
            userId: _userA,
            deviceId: _deviceA,
            token: 'tok-a-1',
          );

          final dbA =
              (await env.drive(
                        tester,
                        env.runtime.localStorage.open(expectedUserId: _userA),
                        'expiry dbA',
                      )
                      as Success<LocalDatabase>)
                  .value;
          await _seedAccountData(
            localDb: dbA,
            ownUserId: _userA,
            deviceId: _deviceA,
            peerUserId: _peerA,
            peerUsername: 'alice-peer',
            groupId: _groupA,
            groupName: 'Alice Group',
            conversationId: _convA,
            messageId: 'msg-a-exp',
            lastMessageText: 'Retained across expiry',
          );
          await env.drive(
            tester,
            env
                .appearance(tester)
                .update(
                  const AppearancePreferences(
                    theme: AppThemePreference.dark,
                    language: AppLanguagePreference.persian,
                  ),
                ),
            'expiry update appearance',
          );
          await env.settle(tester);

          // Expire session A through real TokenCoordinator renewal refusal.
          env.http.enqueueJson(RestMethod.post, '/api/v1/auth/renew', 401, {
            'code': 'invalid_token',
          });
          await env.drive(
            tester,
            env.assembly.networking.tokenCoordinator.accessToken(
              forceRefresh: true,
            ),
            'renew fail A1',
          );
          await env.settle(tester);

          expect(
            env.authState(tester).access,
            AuthenticationRouteAccess.signedOut,
          );
          expect(env.authState(tester).userId, isNull);
          expect(env.storage.destroys, 0);
          expect(env.cleanup.erases, 0);

          // ADR-057 clarification: deviceWidePreferenceKeys remain preserved across expiry!
          await env.drive(
            tester,
            env.appearance(tester).settled,
            'appearance settled signedOut',
          );
          await tester.pump();
          expect(
            env.scopeContainer(tester).read(appearancePreferencesProvider),
            const AppearancePreferences(
              theme: AppThemePreference.dark,
              language: AppLanguagePreference.persian,
            ),
          );
          // Account DB provider must fail closed while signed out.
          await expectLater(
            env.drive(
              tester,
              env.scopeContainer(tester).read(localDatabaseProvider.future),
              'closed db read',
            ),
            throwsA(isA<LocalStorageProjectionException>()),
          );

          // Return to A: A retains chats, contact, group, and device-wide prefs.
          await env.signInFullScope(
            tester,
            username: 'alice',
            password: 'secret-password-1',
            userId: _userA,
            deviceId: _deviceA,
            token: 'tok-a-2',
          );
          final dbReturnedA =
              (await env.drive(
                        tester,
                        env.runtime.localStorage.open(expectedUserId: _userA),
                        'expiry dbReturnedA',
                      )
                      as Success<LocalDatabase>)
                  .value;
          expect(
            await dbReturnedA.select(dbReturnedA.conversations).get(),
            hasLength(1),
          );
          expect(
            await dbReturnedA.select(dbReturnedA.groupStates).get(),
            hasLength(1),
          );
          expect(env.storage.destroys, 0);

          // Expire A again, then log in as B -> owner change triggers full wipe!
          env.http.enqueueJson(RestMethod.post, '/api/v1/auth/renew', 401, {
            'code': 'invalid_token',
          });
          await env.drive(
            tester,
            env.assembly.networking.tokenCoordinator.accessToken(
              forceRefresh: true,
            ),
            'renew fail A2',
          );
          await env.settle(tester);

          await env.signInFullScope(
            tester,
            username: 'bob',
            password: 'secret-password-2',
            userId: _userB,
            deviceId: _deviceB,
            token: 'tok-b-2',
          );

          expect(env.storage.destroys, 1);
          expect(env.cleanup.erases, 1);
          expect(
            env.scopeContainer(tester).read(appearancePreferencesProvider),
            AppearancePreferences.followSystem,
          );
          final dbB =
              (await env.runtime.localStorage.open(expectedUserId: _userB)
                      as Success<LocalDatabase>)
                  .value;
          expect(await dbB.select(dbB.conversations).get(), isEmpty);
          expect(await dbB.select(dbB.groupStates).get(), isEmpty);
        } finally {
          await env.disposeWithTester(tester);
        }
      },
    );

    testWidgets(
      'reentrant 401 token_revoked inside active delivery callback terminates without deadlock and self-revocation / failed wipe keeps retry visible',
      (tester) async {
        final env = await _IntegrationEnv.create();
        try {
          await tester.pumpWidget(env.buildApp());
          await env.settle(tester);

          // 1. Sign in A and trigger a drain tick whose HTTP response returns 401 token_revoked
          // inside active synchronize() -> handleRevocation -> onBeforeStorageTeardown reentrantly!
          await env.signInFullScope(
            tester,
            username: 'alice',
            password: 'secret-password-1',
            userId: _userA,
            deviceId: _deviceA,
            token: 'tok-a-rev',
          );

          env.http.enqueueJson(RestMethod.get, '/api/v1/me/envelopes', 401, {
            'code': 'token_revoked',
          });
          env.deliveryPorts.last.pollingPort.triggerForegroundTick();
          await env.settle(tester);

          expect(
            env.authState(tester).access,
            AuthenticationRouteAccess.signedOut,
          );
          expect(env.authState(tester).userId, isNull);
          expect(env.storage.destroys, 1);
          expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);

          // 2. Sign in B and simulate storage wipe failure during self-revocation:
          // SessionProviderHost must NOT wedge on blank SizedBox.expand(), blocks protected
          // access across failed wipe, shows localized retry, and recovers safely.
          await env.signInFullScope(
            tester,
            username: 'bob',
            password: 'secret-password-2',
            userId: _userB,
            deviceId: _deviceB,
            token: 'tok-b-self',
          );

          env.cleanup.failNextErase = true;
          await env.drive(
            tester,
            env
                .scopeContainer(tester)
                .read(selfRevocationCleanupProvider)
                .cleanupAfterSelfRevocation(),
            'selfRevocationCleanup',
          );
          await env.settle(tester);

          expect(
            env.authState(tester).access,
            AuthenticationRouteAccess.signedOut,
          );
          expect(env.authState(tester).localCleanupFailed, isTrue);
          expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
          expect(
            find.byKey(const ValueKey('login-retry-cleanup')),
            findsOneWidget,
          );

          // Storage stays blocked across restart until retry succeeds.
          expect(
            await env.runtime.localStorage.open(),
            isA<FailureResult<LocalDatabase>>(),
          );

          await env.drive(
            tester,
            env.auth(tester).retryLocalCleanup(),
            'retryLocalCleanup',
          );
          await env.settle(tester);
          expect(env.authState(tester).localCleanupFailed, isFalse);

          env.http.enqueueLogin(
            userId: _userA,
            deviceId: _deviceA,
            token: 'tok-a-3',
          );
          expect(
            await env.drive(
              tester,
              env
                  .auth(tester)
                  .login(username: 'alice', password: 'secret-password-1'),
              'reentrant login A3',
            ),
            isTrue,
          );
          await env.settle(tester);
          expect(env.authState(tester).userId, _userA);
        } finally {
          await env.disposeWithTester(tester);
        }
      },
    );

    test(
      'stale deferred catch-up and sustained worker completion after B starts cannot write or alert under B',
      () async {
        final env = await _IntegrationEnv.create();
        addTearDown(env.dispose);

        env.http.enqueueLogin(
          userId: _userA,
          deviceId: _deviceA,
          token: 'tok-a-worker',
        );
        final acceptA = await env.assembly.useCases.login(
          username: 'alice',
          password: 'secret-password-1',
        );
        expect(acceptA, isA<Success<Object?>>());
        final genA = env.runtime.localStorage.generation;

        final workerStarted = Completer<void>();
        final releaseWorker = Completer<void>();
        final staleWrites = <String>[];
        final staleAlerts = <String>[];

        final headlessContainer = env.runtime.container(
          standDown: _GenerationStandDown(
            runtime: env.runtime.localStorage,
            expectedGeneration: genA,
          ),
        );
        addTearDown(headlessContainer.dispose);
        expect(
          await env.runtime.restoreDeliverySession(headlessContainer),
          isA<Success<Object?>>(),
        );

        final workerFuture = () async {
          final db = await headlessContainer.read(localDatabaseProvider.future);
          workerStarted.complete();
          await releaseWorker.future;
          if (env.runtime.localStorage.generation != genA) {
            return DeferredCatchUpOutcome.displaced;
          }
          staleWrites.add(db.toString());
          staleAlerts.add('alert-a');
          return DeferredCatchUpOutcome.delivered;
        }();
        await workerStarted.future;

        env.http.enqueueJson(RestMethod.post, '/api/v1/auth/logout', 204, null);
        await env.assembly.useCases.logout();
        env.http.enqueueLogin(
          userId: _userB,
          deviceId: _deviceB,
          token: 'tok-b-worker',
        );
        final acceptB = await env.assembly.useCases.login(
          username: 'bob',
          password: 'secret-password-2',
        );
        expect(acceptB, isA<Success<Object?>>());

        // Headless container's localDatabaseProvider MUST fail closed once revoked.
        await expectLater(
          headlessContainer.read(localDatabaseProvider.future),
          throwsA(isA<LocalStorageProjectionException>()),
        );

        releaseWorker.complete();
        expect(await workerFuture, DeferredCatchUpOutcome.displaced);
        expect(staleWrites, isEmpty);
        expect(staleAlerts, isEmpty);
      },
    );
  });
}

final class _IntegrationEnv {
  _IntegrationEnv._({
    required this.root,
    required this.storage,
    required this.cleanup,
    required this.http,
    required this.sockets,
    required this.alerts,
    required this.sustained,
    required this.deliveryPorts,
    required this.assembly,
    required this.runtime,
  });

  final Directory root;
  final _MemoryProtectedStorage storage;
  final _DiskCleanup cleanup;
  final _FakeBackend http;
  final _FakeSocketConnector sockets;
  final _RecordingAlertPresenter alerts;
  final _FakeSustainedPlatform sustained;
  final List<_FakeDeliveryPlatformPorts> deliveryPorts;
  final AuthenticationAssembly assembly;
  final ApplicationRuntime runtime;

  static Future<_IntegrationEnv> create() async {
    final root = Directory.systemTemp.createTempSync(
      'account_session_isolation_test_',
    );
    final dbFile = File('${root.path}/protected.db');
    final attachmentDir = Directory('${root.path}/secure_attachment_cache')
      ..createSync(recursive: true);
    final wipeFile = File('${root.path}/pending_wipe_v1');
    final storage = _MemoryProtectedStorage();
    final cleanup = _DiskCleanup(dbFile: dbFile, attachmentDir: attachmentDir);
    final localStorage = SecureLocalStorageRuntime(
      protectedStorage: storage,
      cleanup: cleanup,
      wipeJournal: _FileWipeJournal(wipeFile),
      serverOrigin: Uri.parse('https://chat.example.test'),
      executorFactory: (_) => NativeDatabase(dbFile),
    );
    final http = _FakeBackend();
    final sockets = _FakeSocketConnector();
    final alerts = _RecordingAlertPresenter();
    final sustained = _FakeSustainedPlatform();
    final deliveryPorts = <_FakeDeliveryPlatformPorts>[];
    final clock = _FixedTimeSource(DateTime.utc(2026, 12, 1, 12));
    final assembly = AuthenticationAssembly.create(
      serverOrigin: Uri.parse('https://chat.example.test'),
      localStorage: localStorage,
      timeSource: clock,
      enrollmentCrypto: const UnsupportedEnrollmentCrypto(),
      dio: Dio()..httpClientAdapter = http,
      socketConnector: sockets,
    );
    final cryptoCore = _FakeCore();
    final runtime = ApplicationRuntime.forTest(
      environment: AppEnvironment.development,
      platform: BootstrapPlatform.android,
      configuration: ConfigurationLoaded(
        ProvisionedBootstrapConfiguration(
          serverOrigin: ServerOrigin.parse('https://chat.example.test')!,
          trustMaterial: WebTrustMaterial(privateCaSha256: '00' * 32),
        ),
      ),
      localStorage: localStorage,
      authentication: assembly,
      cryptoCore: cryptoCore,
      providerRetry: _noRetry,
      extraOverrides: [
        timeSourceProvider.overrideWithValue(clock),
        deliveryPlatformPortsProvider.overrideWithValue(() async {
          final ports = _FakeDeliveryPlatformPorts();
          deliveryPorts.add(ports);
          return ports;
        }),
        messageAlertPresenterProvider.overrideWithValue(alerts),
        sustainedDeliveryPlatformProvider.overrideWithValue(sustained),
      ],
    );
    return _IntegrationEnv._(
      root: root,
      storage: storage,
      cleanup: cleanup,
      http: http,
      sockets: sockets,
      alerts: alerts,
      sustained: sustained,
      deliveryPorts: deliveryPorts,
      assembly: assembly,
      runtime: runtime,
    );
  }

  Widget buildApp() => runtime.scope(
    child: const CommunicationPlatformApp(
      environment: AppEnvironment.development,
      initialLocation: '/login',
      authenticationEnabled: true,
    ),
  );

  ProviderContainer scopeContainer(WidgetTester tester) =>
      ProviderScope.containerOf(
        tester.element(find.byType(CommunicationPlatformApp)),
        listen: false,
      );

  AuthenticationController auth(WidgetTester tester) =>
      scopeContainer(tester).read(authenticationControllerProvider.notifier);

  AuthenticationViewState authState(WidgetTester tester) =>
      scopeContainer(tester).read(authenticationControllerProvider);

  AppearanceController appearance(WidgetTester tester) =>
      scopeContainer(tester).read(appearancePreferencesProvider.notifier);

  MessageDeliveryController deliveryController(WidgetTester tester) =>
      scopeContainer(tester).read(messageDeliveryControllerProvider.notifier);

  MessageAlertController alertsController(WidgetTester tester) =>
      scopeContainer(tester).read(messageAlertControllerProvider.notifier);

  ServerConfigController configController(WidgetTester tester) =>
      scopeContainer(tester).read(serverConfigControllerProvider.notifier);

  SustainedDeliveryController sustainedController(WidgetTester tester) =>
      scopeContainer(tester).read(sustainedDeliveryControllerProvider.notifier);

  Future<T> drive<T>(
    WidgetTester tester,
    Future<T> future, [
    String label = 'future',
  ]) async {
    var done = false;
    late T value;
    Object? error;
    StackTrace? trace;
    unawaited(
      future.then(
        (result) {
          value = result;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          trace = st;
          done = true;
        },
      ),
    );
    var guard = 0;
    while (!done && guard < 500) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 10));
      await Future<void>.value();
      guard += 1;
    }
    if (!done) {
      throw StateError('Timed out pumping $label inside testWidgets.');
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, trace!);
    }
    return value;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i += 1) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await Future<void>.value();
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> ensureEnrolledIdentity(
    WidgetTester tester, {
    required String userId,
  }) async {
    final openResult = await drive(
      tester,
      runtime.localStorage.open(expectedUserId: userId),
      'open for identity $userId',
    );
    final db = (openResult as Success<LocalDatabase>).value;
    await db.writeTransaction(() async {
      await db
          .into(db.accountIdentities)
          .insertOnConflictUpdate(
            AccountIdentitiesCompanion.insert(
              singletonId: const Value(1),
              verifiedPublicStateCiphertext: Uint8List.fromList([1, 2, 3]),
              recoveryStatus: 4,
            ),
          );
      await db
          .into(db.secureSecrets)
          .insertOnConflictUpdate(
            SecureSecretsCompanion.insert(
              secretId: 'account-cross-signing-state-v1',
              kind: 1,
              wrappedCiphertextOrOpaqueHandle: _buildTestIdentityPackage(
                userId,
              ),
              formatVersion: 1,
            ),
          );
    });
  }

  Future<void> signInFullScope(
    WidgetTester tester, {
    required String username,
    required String password,
    required String userId,
    required String deviceId,
    required String token,
  }) async {
    http.enqueueLogin(userId: userId, deviceId: deviceId, token: token);
    expect(
      await drive(
        tester,
        auth(tester).login(username: username, password: password),
        'login $username',
      ),
      isTrue,
    );
    if (authState(tester).access == AuthenticationRouteAccess.secureSetup) {
      await ensureEnrolledIdentity(tester, userId: userId);
      auth(tester).secureSetupCompleted();
    }
    await settle(tester);
    await waitForWorkers(tester);
  }

  Future<void> waitForWorkers(WidgetTester tester) async {
    await drive(tester, deliveryController(tester).settled, 'delivery.settled');
    await drive(tester, alertsController(tester).settled, 'alerts.settled');
    await drive(tester, configController(tester).settled, 'config.settled');
    await drive(
      tester,
      sustainedController(tester).settled,
      'sustained.settled',
    );
    await drive(tester, appearance(tester).settled, 'appearance.settled');
    await settle(tester);
  }

  Future<void> disposeWithTester(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
    await drive(tester, dispose(), 'dispose');
    await tester.pump(const Duration(milliseconds: 20));
  }

  Future<void> dispose() async {
    for (final ports in deliveryPorts) {
      await ports.dispose();
    }
    for (var i = 0; i < 16; i += 1) {
      await Future<void>.value();
    }
    await runtime.close();
    try {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    } on Object {
      // Windows SQLite file handles can release slightly after close in tests.
    }
  }
}

Uint8List _buildTestIdentityPackage(String userId) {
  final hex = userId.replaceAll('-', '').toLowerCase();
  final userBytes = Uint8List.fromList([
    for (var i = 0; i < 32; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
  final bytes = Uint8List(287);
  bytes.setRange(0, 8, const [67, 80, 73, 68, 86, 48, 48, 49]);
  bytes[8] = 0;
  bytes.setRange(9, 25, userBytes);
  return bytes;
}

Future<void> _seedAccountData({
  required LocalDatabase localDb,
  required String ownUserId,
  required String deviceId,
  required String peerUserId,
  required String peerUsername,
  required String groupId,
  required String groupName,
  required String conversationId,
  required String messageId,
  required String lastMessageText,
  String? heldSenderId,
  String? outboxOperationId,
}) async {
  await localDb.writeTransaction(() async {
    await localDb
        .into(localDb.accountIdentities)
        .insertOnConflictUpdate(
          AccountIdentitiesCompanion.insert(
            singletonId: const Value(1),
            verifiedPublicStateCiphertext: Uint8List.fromList([1, 2, 3]),
            recoveryStatus: 4,
          ),
        );
    await localDb
        .into(localDb.users)
        .insertOnConflictUpdate(
          UsersCompanion.insert(
            userId: peerUserId.toLowerCase(),
            activated: true,
            directoryEntryCiphertext: Uint8List(0),
            localState: 0,
          ),
        );
    await localDb
        .into(localDb.contactEntries)
        .insertOnConflictUpdate(
          ContactEntriesCompanion.insert(
            userId: peerUserId.toLowerCase(),
            revision: 1,
            authorDeviceId: deviceId.toLowerCase(),
            state: 1,
            username: Value(peerUsername),
          ),
        );
    await localDb
        .into(localDb.groupStates)
        .insertOnConflictUpdate(
          GroupStatesCompanion.insert(
            groupId: groupId,
            stateVersion: 1,
            controlProjectionCiphertext: Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'group_id': groupId,
                  'metadata': {'name': groupName, 'description': ''},
                  'invite': 0,
                  'history': 0,
                  'members': [
                    {'user_id': ownUserId, 'role': 0, 'membership': 0},
                  ],
                  'revision': 1,
                  'hash': '00' * 32,
                  'lifecycle': GroupLifecycle.active.index,
                }),
              ),
            ),
            controlRevision: 1,
            controlStateHash: Uint8List(32),
            lifecycle: GroupLifecycle.active.index,
          ),
        );
    await localDb
        .into(localDb.conversations)
        .insertOnConflictUpdate(
          ConversationsCompanion.insert(
            conversationId: conversationId,
            kind: 0,
            listProjectionCiphertext: Uint8List.fromList(
              utf8.encode(lastMessageText),
            ),
            sortKey: 100,
            peerUserId: Value(peerUserId.toLowerCase()),
            unreadCount: const Value(1),
          ),
        );
    await localDb
        .into(localDb.messages)
        .insertOnConflictUpdate(
          MessagesCompanion.insert(
            messageId: messageId,
            conversationId: conversationId,
            currentEventId: 'evt-$messageId',
            projectionCiphertext: Uint8List.fromList(
              utf8.encode(lastMessageText),
            ),
            status: 1,
            revision: 1,
            createdAt: DateTime.utc(2026, 12, 1),
            senderUserId: Value(peerUserId.toLowerCase()),
            senderDeviceId: Value(deviceId.toLowerCase()),
            unread: const Value(true),
            alerted: const Value(false),
          ),
        );
    final claimSig = Uint8List(64)..[0] = 0x51;
    final masterPub = Uint8List(32);
    await localDb
        .into(localDb.peerVerificationClaims)
        .insertOnConflictUpdate(
          PeerVerificationClaimsCompanion.insert(
            subjectUserId: ownUserId.toLowerCase(),
            peerUserId: peerUserId.toLowerCase(),
            signerUserId: peerUserId.toLowerCase(),
            subjectMasterPublic: masterPub,
            signature: claimSig,
            rawNoticeBytes: encodeKind3VerificationNoticeBytes(
              MasterVerificationNoticeRecord(
                signerUserId: protocolUuidBytes(peerUserId.toLowerCase()),
                subjectUserId: protocolUuidBytes(ownUserId.toLowerCase()),
                subjectMasterPublic: masterPub,
                signature: claimSig,
                replyRequested: false,
              ),
            ),
            replyRequested: false,
            receivedAtMs: DateTime.utc(2026, 12, 1).millisecondsSinceEpoch,
            fromSnapshot: const Value(false),
          ),
        );
    if (heldSenderId != null) {
      await localDb
          .into(localDb.inboxEnvelopes)
          .insertOnConflictUpdate(
            InboxEnvelopesCompanion.insert(
              envelopeId: 'env-held-$ownUserId',
              sequence: 1,
              envelopeCiphertext: Uint8List.fromList([1, 2, 3]),
              processingState: 2,
              heldSenderUserId: Value(heldSenderId.toLowerCase()),
              heldSessionId: Value(Uint8List(16)),
              heldInitial: const Value(true),
              heldAt: Value(DateTime.utc(2026, 12, 1)),
            ),
          );
    }
    if (outboxOperationId != null) {
      await localDb
          .into(localDb.outboxOperations)
          .insertOnConflictUpdate(
            OutboxOperationsCompanion.insert(
              operationId: outboxOperationId,
              eventId: 'evt-$outboxOperationId',
              recipientDeviceId: deviceId.toLowerCase(),
              recipientUserId: Value(peerUserId.toLowerCase()),
              batchIndex: 0,
              exactRecipientCiphertext: Uint8List.fromList(
                List.filled(1024, 7),
              ),
              attemptState: 0,
              nextAttemptAt: Value(DateTime.utc(2026, 12, 1, 13)),
            ),
          );
    }
  });
}

final class _GenerationStandDown implements DeliveryStandDownSignal {
  const _GenerationStandDown({
    required this.runtime,
    required this.expectedGeneration,
  });

  final SecureLocalStorageRuntime runtime;
  final int expectedGeneration;

  @override
  bool get standDownRequested => runtime.generation != expectedGeneration;
}

final class _FixedTimeSource implements TimeSource {
  const _FixedTimeSource(this._now);

  final DateTime _now;

  @override
  DateTime now() => _now;
}

final class _FakeBackend implements HttpClientAdapter {
  final List<({RestMethod method, String path, int status, Object? body})>
  _queued = [];
  final Map<String, Future<ResponseBody> Function()> _getOverrides = {};

  void enqueueLogin({
    required String userId,
    required String deviceId,
    required String token,
  }) {
    enqueueJson(RestMethod.post, '/api/v1/auth/login', 200, {
      'token': token,
      'expires_in': 3600,
      'scope': 'full',
      'user_id': userId,
      'device_id': deviceId,
    });
  }

  void enqueueJson(RestMethod method, String path, int status, Object? body) {
    _queued.add((method: method, path: path, status: status, body: body));
  }

  void onGet(String path, Future<ResponseBody> Function() handler) {
    _getOverrides[path] = handler;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final override = options.method == 'GET'
        ? _getOverrides.remove(options.path)
        : null;
    if (override != null) {
      return override();
    }
    final method = RestMethod.values.firstWhere(
      (m) => m.name.toUpperCase() == options.method,
    );
    final idx = _queued.indexWhere(
      (e) => e.method == method && e.path == options.path,
    );
    if (idx >= 0) {
      final entry = _queued.removeAt(idx);
      return ResponseBody.fromString(
        entry.body == null ? '' : jsonEncode(entry.body),
        entry.status,
        headers: {
          if (entry.body != null)
            Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    if (options.path == '/api/v1/me/envelopes') {
      return ResponseBody.fromString(
        jsonEncode({
          'envelopes': const <Object?>[],
          'has_more': false,
          'pruned_through': 0,
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    if (options.path == '/api/v1/me/envelopes/ack') {
      return ResponseBody.fromString(
        jsonEncode({'deleted': 0}),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    if (options.path == '/api/v1/config') {
      return ResponseBody.fromString(
        jsonEncode({
          'envelope_ttl_days': 30,
          'attachment_ttl_days': 30,
          'attachment_daily_bytes': 104857600,
          'mailbox_max_bytes': 10485760,
          'max_devices_per_user': 5,
          'max_devicelog_records': 100,
          'session_token_days': 30,
          'send_batch_max': 64,
          'ack_max': 64,
          'drain_page_max': 64,
          'claim_max': 32,
          'envelope_buckets': const [1024, 4096],
          'attachment_buckets': const [4096, 65536],
          'signal_buckets': const [256, 1024],
          'voice_configured': false,
        }),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    if (options.path == '/api/v1/envelopes' && options.method == 'POST') {
      return ResponseBody.fromString(
        jsonEncode({
          'accepted': 0,
          'stale_devices': const <Object?>[],
          'full_devices': const <Object?>[],
        }),
        202,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    return ResponseBody.fromString('', 204);
  }

  @override
  void close({bool force = false}) {}
}

final class _FakeSocketConnector implements SocketConnector {
  final List<_FakeSocketConnection> connections = [];

  @override
  Future<SocketConnection> connect({
    required Uri uri,
    required String accessToken,
    required Duration timeout,
    Duration? keepAlive,
  }) async {
    final connection = _FakeSocketConnection();
    connections.add(connection);
    return connection;
  }
}

final class _FakeSocketConnection implements SocketConnection {
  final StreamController<Object?> controller = StreamController<Object?>();
  final List<Object> sent = [];

  @override
  int? closeCode;

  @override
  Stream<Object?> get messages => controller.stream;

  @override
  void add(Object message) => sent.add(message);

  void serverMessage(Object message) {
    if (!controller.isClosed) {
      controller.add(message);
    }
  }

  Future<void> serverClose(int code) async {
    closeCode = code;
    if (!controller.isClosed) {
      await controller.close();
    }
  }

  @override
  Future<void> close([int? code]) async {
    closeCode = code;
    if (!controller.isClosed) {
      await controller.close();
    }
  }
}

final class _RecordingAlertPresenter implements MessageAlertPresenterPort {
  final List<MessageAlertBody> shown = [];
  int hidden = 0;

  @override
  Future<MessageAlertPlatformState?> platformState() async =>
      const MessageAlertPlatformState(
        enabled: true,
        runtimePermission: true,
        rationale: false,
      );

  @override
  Future<MessageAlertPlatformState?> requestPermission() => platformState();

  @override
  Future<void> show(MessageAlertBody body) async => shown.add(body);

  @override
  Future<void> hide() async => hidden += 1;

  @override
  Future<void> openSystemSettings() async {}
}

final class _FakeSustainedPlatform implements SustainedDeliveryPlatformPort {
  bool running = false;

  @override
  Future<SustainedDeliveryPlatformState?> platformState() async =>
      SustainedDeliveryPlatformState(
        supported: true,
        running: running,
        exempt: false,
        alertsEnabled: true,
      );

  @override
  Future<SustainedDeliveryPlatformState?> requestExemption() => platformState();

  @override
  Future<SustainedDeliveryPlatformState?> start() {
    running = true;
    return platformState();
  }

  @override
  Future<SustainedDeliveryPlatformState?> stop() {
    running = false;
    return platformState();
  }

  @override
  Future<void> openVendorSettings() async {}
}

final class _FakeDeliveryPlatformPorts implements DeliveryPlatformPorts {
  final _FakeNetworkPort _network = _FakeNetworkPort();
  final _FakeLifecyclePort _lifecycle = _FakeLifecyclePort();
  final _FakePollingPort pollingPort = _FakePollingPort();
  final _ControlledDelay _delay = _ControlledDelay();

  @override
  NetworkAvailabilityPort get network => _network;

  @override
  ApplicationLifecyclePort get lifecycle => _lifecycle;

  @override
  BestEffortPollingPort get polling => pollingPort;

  @override
  DelayPort get delay => _delay;

  @override
  Future<void> dispose() async {
    _delay.releaseAll();
    await pollingPort.dispose();
    await _network.dispose();
    await _lifecycle.dispose();
  }
}

final class _FakeNetworkPort implements NetworkAvailabilityPort {
  final StreamController<NetworkAvailability> _changes =
      StreamController<NetworkAvailability>.broadcast();

  @override
  NetworkAvailability get current => NetworkAvailability.available;

  @override
  Stream<NetworkAvailability> get changes => _changes.stream;

  Future<void> dispose() => _changes.close();
}

final class _FakeLifecyclePort implements ApplicationLifecyclePort {
  final StreamController<ApplicationExecutionState> _changes =
      StreamController<ApplicationExecutionState>.broadcast();

  @override
  ApplicationExecutionState get current => ApplicationExecutionState.foreground;

  @override
  Stream<ApplicationExecutionState> get changes => _changes.stream;

  Future<void> dispose() => _changes.close();
}

final class _FakePollingPort implements BestEffortPollingPort {
  final StreamController<BestEffortDeliveryTick> _triggers =
      StreamController<BestEffortDeliveryTick>.broadcast();

  void triggerForegroundTick() {
    _triggers.add(BestEffortDeliveryTick(onComplete: () {}));
  }

  @override
  Stream<BestEffortDeliveryTick> get triggers => _triggers.stream;

  @override
  Future<void> schedule({required Duration minimumInterval}) async {}

  @override
  Future<void> cancel() async {}

  @override
  Future<void> awaitExclusiveOwnership() async {}

  Future<void> dispose() => _triggers.close();
}

final class _ControlledDelay implements DelayPort {
  final List<Completer<void>> _pending = [];

  @override
  Future<void> wait(Duration delay) {
    if (delay <= Duration.zero) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _pending.add(completer);
    return completer.future;
  }

  void releaseAll() {
    for (final completer in _pending) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
    _pending.clear();
  }
}

Duration? _noRetry(int retryCount, Object error) => null;

final class _FakeCore implements CryptoCorePort, PairwiseCryptoPort {
  @override
  Future<Result<PairwiseCryptoResponse>> pairwiseOperation({
    required PairwiseCryptoOperation operation,
    required Uint8List payload,
  }) async => Result.success(
    PairwiseCryptoResponse(
      operation: operation,
      outcome: PairwiseCryptoOutcome.repairRequired,
      body: Uint8List(0),
    ),
  );

  @override
  Future<Result<CryptoCoreCapabilities>> capabilities() async => Result.success(
    CryptoCoreCapabilities(
      abiVersion: 1,
      featureBits: CryptoCoreProtocolV1.knownFeatureBits,
      maxInputBytes: 1048576,
      maxCborDepth: 32,
      maxCborItems: 4096,
    ),
  );

  @override
  Future<void> close() async {}

  @override
  Future<Result<void>> selfTest() async => const Result.success(null);
}

final class _MemoryProtectedStorage implements PlatformProtectedStoragePort {
  int destroys = 0;
  void Function()? onBeforeDestroy;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<PlatformStorageUnlock> loadOrCreateStorageKey() async =>
      PlatformStorageUnlock(
        status: PlatformStorageKeyStatus.ready,
        protection: PlatformStorageProtection.software,
        databaseKey: Uint8List(32),
      );

  @override
  Future<void> destroyWrappingKey() async {
    onBeforeDestroy?.call();
    destroys += 1;
  }
}

final class _DiskCleanup implements LocalArtifactCleanupPort {
  _DiskCleanup({required this.dbFile, required this.attachmentDir});

  final File dbFile;
  final Directory attachmentDir;
  int erases = 0;
  bool failNextErase = false;
  Future<void> Function()? onBeforeErase;

  @override
  Future<CleanupReport> cleanupBounded({required int maximumEntries}) async =>
      const CleanupReport(removedEntries: 0, hasMore: false);

  @override
  Future<void> clearVolatilePlaintext() async {}

  @override
  Future<void> erasePersistentArtifacts() async {
    erases += 1;
    await onBeforeErase?.call();
    if (failNextErase) {
      failNextErase = false;
      throw StateError('injected erase failure');
    }
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final candidate = File('${dbFile.path}$suffix');
      if (candidate.existsSync()) {
        candidate.deleteSync();
      }
    }
    if (attachmentDir.existsSync()) {
      attachmentDir.deleteSync(recursive: true);
      attachmentDir.createSync(recursive: true);
    }
  }
}

final class _FileWipeJournal implements StorageWipeJournal {
  _FileWipeJournal(this.file);

  final File file;

  @override
  Future<void> clear() async {
    if (file.existsSync()) {
      file.deleteSync();
    }
  }

  @override
  Future<String?> read() async =>
      file.existsSync() ? file.readAsStringSync().trim() : null;

  @override
  Future<void> write(String reason) async {
    file.writeAsStringSync(reason, flush: true);
  }
}
