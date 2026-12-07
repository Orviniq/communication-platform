import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:communication_platform/app/app.dart';
import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/attachment_providers.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/message_alerts.dart';
import 'package:communication_platform/app/dependencies/message_delivery.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/app/dependencies/voice_call_service_providers.dart';
import 'package:communication_platform/app/dependencies/voice_room_providers.dart';
import 'package:communication_platform/app/dependencies/voice_screen_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/application/authentication_use_cases.dart';
import 'package:communication_platform/features/authentication/application/ports/authentication_ports.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';
import 'package:communication_platform/features/authentication/infrastructure/coordinated_authentication_session.dart';
import 'package:communication_platform/features/authentication/infrastructure/dio_account_authentication_repository.dart';
import 'package:communication_platform/features/authentication/infrastructure/secure_session_token_adapter.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/messaging/application/conversation_timeline.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/networking/infrastructure/api/api_request.dart';
import 'package:communication_platform/features/networking/infrastructure/api/dio_rest_client.dart';
import 'package:communication_platform/features/networking/infrastructure/auth/dio_token_endpoints.dart';
import 'package:communication_platform/features/networking/infrastructure/auth/token_coordinator.dart';
import 'package:communication_platform/features/notifications/application/ports/message_alert_ports.dart';
import 'package:communication_platform/features/notifications/domain/message_alert_model.dart';
import 'package:communication_platform/features/server_config/domain/server_config_model.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/voice/application/room_use_cases.dart';
import 'package:communication_platform/features/voice/application/voice_call_controller.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../support/authentication_harness.dart';
import '../support/voice_screen_harness.dart';

// Wide enough that the confirmation wraps to a height the test view can hold:
// the test font is far wider than the real one.
const _size = Size(800, 1000);

/// Log out through the real router.
///
/// The confirmation dialog is pushed on the root navigator, and Settings sits
/// on the navigator of its tab. A button that closed the dialog with a bare
/// `Navigator.pop` popped the tab instead, the dialog never answered, and
/// logging out did nothing. `settings_surfaces_test.dart` mounts the page
/// alone, with one navigator, so it could not see that.
void main() {
  testWidgets('Cancel closes the dialog and Settings stays', (tester) async {
    final (:container, :harness) = await _pumpApp(
      tester,
      size: _size,
      initialLocation: '/settings',
    );

    await _openConfirmation(tester);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);

    expect(find.text('Log out of this device?'), findsNothing);
    expect(find.byKey(const ValueKey('settings-log-out')), findsOneWidget);
    expect(harness.session.logouts, 0);
    expect(
      container.read(authenticationControllerProvider).access,
      isNot(AuthenticationRouteAccess.signedOut),
    );
  });

  testWidgets('confirming closes the dialog and logs the session out', (
    tester,
  ) async {
    final (:container, :harness) = await _pumpApp(
      tester,
      size: _size,
      initialLocation: '/settings',
    );

    await _openConfirmation(tester);
    await tester.tap(find.text('Log out and erase'));
    await _settle(tester);

    expect(find.text('Log out of this device?'), findsNothing);
    expect(harness.session.logouts, 1);
    expect(
      container.read(authenticationControllerProvider).access,
      AuthenticationRouteAccess.signedOut,
    );
    // The application's route guard is not composed in this harness, so
    // whether it then leaves Settings is not asked here: what is asked is that
    // the answer of the dialog reaches the log out at all.
  });

  group('real router and terminal account erasure', () {
    testWidgets(
      'password refusal and throttle leave the session and form active',
      (tester) async {
        var response = _eraseError(401, 'invalid_credentials');
        final env = await _pumpRealLogoutApp(
          tester,
          eraseHandler: (_, _, _) async => response,
        );
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester);
        await _openErase(tester);

        await _submitErase(tester);
        expect(find.textContaining('1 of 5 tries used'), findsOneWidget);
        expect(
          find.textContaining('locked for fifteen minutes'),
          findsOneWidget,
        );
        _expectRequestCounts(env.adapter, deletes: 1);

        response = _eraseError(429, 'throttled', retryAfter: '61');
        await _submitErase(tester);
        expect(find.textContaining('2 minutes'), findsOneWidget);
        expect(
          env.container.read(authenticationControllerProvider).access,
          AuthenticationRouteAccess.fullScope,
        );
        expect(
          find.byKey(const ValueKey('erase-account-password')),
          findsOneWidget,
        );
        _expectRequestCounts(env.adapter, deletes: 2);
        expect(env.cleanup.erases, 0);
      },
    );

    for (final afterLostResponse in [false, true]) {
      testWidgets(
        'revoked erasure with prior lost response = $afterLostResponse',
        (tester) async {
          var first = true;
          final env = await _pumpRealLogoutApp(
            tester,
            eraseHandler: (options, request, _) async {
              await request!.drain<void>();
              if (first && afterLostResponse) {
                first = false;
                throw DioException(
                  requestOptions: options,
                  type: DioExceptionType.connectionError,
                );
              }
              return _eraseError(401, 'token_revoked');
            },
          );
          await _signInViaUi(
            tester,
            env,
            username: 'account_a',
            userId: _userA,
          );
          await _openSettingsTab(tester);
          await _openErase(tester);
          await _submitErase(tester);

          if (afterLostResponse) {
            expect(
              find.textContaining('We did not receive an answer'),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('erase-account-password')),
              findsOneWidget,
            );
            _expectRequestCounts(env.adapter, deletes: 1);
            expect(env.cleanup.erases, 0);
            await _submitErase(tester);
          }

          expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
          expect(find.byKey(const ValueKey('settings-screen')), findsNothing);
          final state = env.container.read(authenticationControllerProvider);
          expect(
            state.erasureStatus,
            afterLostResponse
                ? AccountErasureStatus.inferredFromRetry
                : AccountErasureStatus.unknownAfterRevocation,
          );
          expect(
            find.textContaining(
              afterLostResponse
                  ? 'appears to have been erased'
                  : 'could not determine whether your account was erased',
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('login-retry-cleanup')),
            findsNothing,
          );
          _expectRequestCounts(env.adapter, deletes: afterLostResponse ? 2 : 1);
          expect(env.storage.destroys, 1);
          expect(env.cleanup.erases, 1);
        },
      );
    }

    testWidgets('account B cannot use account A response-loss provenance', (
      tester,
    ) async {
      var first = true;
      final env = await _pumpRealLogoutApp(
        tester,
        eraseHandler: (options, request, _) async {
          await request!.drain<void>();
          if (first) {
            first = false;
            expect(
              options.headers['authorization'],
              'Bearer token-for-account_a',
            );
            throw DioException(
              requestOptions: options,
              type: DioExceptionType.connectionError,
            );
          }
          expect(
            options.headers['authorization'],
            'Bearer token-for-account_b',
          );
          return _eraseError(401, 'token_revoked');
        },
      );
      await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
      await _openSettingsTab(tester);
      await _openErase(tester);
      await _submitErase(tester);
      expect(
        find.textContaining('We did not receive an answer'),
        findsOneWidget,
      );
      _expectRequestCounts(env.adapter, deletes: 1);

      await env.coordinator.handleRevocation();
      await _settle(tester);
      await _seedEnrolledIdentity(
        env.runtime,
        userId: _userB,
        deviceId: _deviceB,
      );
      await _signInViaUi(tester, env, username: 'account_b', userId: _userB);
      await _openSettingsTab(tester);
      await _openErase(tester);
      await _submitErase(tester);

      expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
      expect(
        find.textContaining(
          'could not determine whether your account was erased',
        ),
        findsOneWidget,
      );
      expect(
        env.container.read(authenticationControllerProvider).erasureStatus,
        AccountErasureStatus.unknownAfterRevocation,
      );
      expect(env.terminations, [
        AuthenticationTermination.revoked,
        AuthenticationTermination.revoked,
      ]);
      _expectRequestCounts(env.adapter, deletes: 2);
    });

    testWidgets(
      'duplicate submission sends one DELETE and 204 immediately blocks protected routes',
      (tester) async {
        final response = Completer<ResponseBody>();
        final wipe = Completer<void>();
        final cleanup = _FakeCleanup()..beforeErase = () => wipe.future;
        final env = await _pumpRealLogoutApp(
          tester,
          cleanup: cleanup,
          eraseHandler: (_, _, _) => response.future,
        );
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester);
        final router = GoRouter.of(
          tester.element(find.byKey(const ValueKey('settings-screen'))),
        );
        await _openErase(tester);
        await _enterErasePassword(tester);

        final confirm = find.byKey(const ValueKey('erase-account-confirm'));
        await tester.tap(confirm);
        await tester.tap(confirm);
        await _settle(tester);
        expect(tester.widget<AppButton>(confirm).onPressed, isNull);
        _expectRequestCounts(env.adapter, deletes: 1);

        response.complete(ResponseBody.fromString('', 204));
        await _settle(tester);
        expect(find.text('The server erased your account.'), findsOneWidget);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('erase-account-password')),
          findsNothing,
        );
        expect(
          tester
              .widget<AppButton>(find.byKey(const ValueKey('login-submit')))
              .onPressed,
          isNull,
        );
        router.go('/settings/security');
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('security-settings-screen')),
          findsNothing,
        );

        wipe.complete();
        await _settle(tester);
        expect(find.text('The server erased your account.'), findsOneWidget);
        expect(
          tester
              .widget<AppField>(find.byKey(const ValueKey('login-username')))
              .enabled,
          isTrue,
        );
        _expectRequestCounts(env.adapter, deletes: 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '204 survives failed wipe and restart with a local-only cleanup retry',
      (tester) async {
        final directory = Directory.systemTemp.createTempSync(
          'erasure-routing-test-',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final journalPath = '${directory.path}/erasure';
        final cleanup = _FakeCleanup()
          ..beforeErase = () async => throw StateError('fixture wipe failure');
        final env = await _pumpRealLogoutApp(
          tester,
          cleanup: cleanup,
          erasureJournal: _FileErasureJournal(File(journalPath)),
        );
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester);
        await _openErase(tester);
        await _submitErase(tester);

        expect(
          find.text(
            'The server erased your account. Retry cleanup on this device before signing in again.',
          ),
          findsOneWidget,
        );
        expect(File(journalPath).readAsStringSync(), 'confirmed');
        expect(await env.coordinator.store.read(), isNull);
        _expectRequestCounts(env.adapter, deletes: 1);
        await tester.pumpWidget(const SizedBox.shrink());

        final restarted = await _pumpRealLogoutApp(
          tester,
          transport: env.adapter,
          locale: const Locale('fa'),
          erasureJournal: _FileErasureJournal(File(journalPath)),
          initialLocation: '/settings/security',
        );
        expect(
          find.byKey(const ValueKey('security-settings-screen')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
        expect(
          find.text(
            'سرور حساب شما را پاک کرد. پیش از ورود دوباره، پاک‌سازی این دستگاه را دوباره امتحان کنید.',
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<AppField>(find.byKey(const ValueKey('login-username')))
              .enabled,
          isFalse,
        );
        final retry = find.byKey(const ValueKey('login-retry-cleanup'));
        expect(tester.widget<AppButton>(retry).onPressed, isNotNull);

        await tester.tap(retry);
        await _settle(tester);

        _expectRequestCounts(restarted.adapter, deletes: 1);
        expect(restarted.cleanup.erases, 1);
        expect(File(journalPath).existsSync(), isFalse);
        expect(find.text('سرور حساب شما را پاک کرد.'), findsOneWidget);
        expect(retry, findsNothing);
        expect(
          tester
              .widget<AppField>(find.byKey(const ValueKey('login-username')))
              .enabled,
          isTrue,
        );

        await _seedEnrolledIdentity(
          restarted.runtime,
          userId: _userB,
          deviceId: _deviceB,
        );
        await _signInViaUi(
          tester,
          restarted,
          username: 'account_b',
          userId: _userB,
        );
        expect(find.byKey(const ValueKey('chats-list-screen')), findsOneWidget);
        expect(restarted.cleanup.erases, 1);
        _expectRequestCounts(restarted.adapter, deletes: 1);
      },
    );
  });

  group('real router and shared HTTP logout composition', () {
    testWidgets(
      'cancel keeps Settings mounted and performs no logout request or wipe',
      (tester) async {
        final env = await _pumpRealLogoutApp(tester);
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester);

        await _openConfirmation(tester);
        await tester.tap(find.text('Cancel'));
        await _settle(tester);

        expect(find.byKey(const ValueKey('settings-screen')), findsOneWidget);
        expect(env.adapter.logoutCalls, 0);
        expect(env.storage.destroys, 0);
        expect(env.cleanup.erases, 0);
        expect(
          env.container.read(authenticationControllerProvider).access,
          AuthenticationRouteAccess.fullScope,
        );
      },
    );

    testWidgets(
      'logout from Settings clears protected navigator stacks and lands account B on Chats',
      (tester) async {
        final env = await _pumpRealLogoutApp(tester);
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);

        // Account A navigates across chats, voice rooms, and settings sub-routes.
        final router = GoRouter.of(
          tester.element(find.byKey(const ValueKey('chats-list-screen'))),
        );
        router.go('/chats/conversation/conv-a?peer=alice-peer');
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('direct-chat-screen')),
          findsOneWidget,
        );

        router.go('/voice-rooms/$voiceRoomId');
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('voice-room-info-screen')),
          findsOneWidget,
        );

        router.go('/settings/security');
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('security-settings-screen')),
          findsOneWidget,
        );

        expect(await tester.binding.handlePopRoute(), isTrue);
        await _settle(tester);
        expect(find.byKey(const ValueKey('settings-screen')), findsOneWidget);
        expect(find.textContaining('account_a'), findsOneWidget);

        await _openConfirmation(tester);
        await tester.tap(find.text('Log out and erase'));
        await _settle(tester);

        expect(env.adapter.logoutCalls, 1);
        expect(env.adapter.renewCalls, 0);
        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(env.terminations, [AuthenticationTermination.logout]);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
        expect(
          env.container.read(authenticationControllerProvider).access,
          AuthenticationRouteAccess.signedOut,
        );

        // System Back on /login must not return to A's Settings or chat.
        expect(await tester.binding.handlePopRoute(), isFalse);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);

        // Account B logs in and must land on /chats, not A's outgoing screen.
        await _seedEnrolledIdentity(
          env.runtime,
          userId: _userB,
          deviceId: _deviceB,
        );
        await _signInViaUi(tester, env, username: 'account_b', userId: _userB);
        expect(find.byKey(const ValueKey('chats-list-screen')), findsOneWidget);
        expect(find.byKey(const ValueKey('direct-chat-screen')), findsNothing);
        expect(find.byKey(const ValueKey('settings-screen')), findsNothing);

        // System Back on /chats must not return to /login or A's routes.
        expect(await tester.binding.handlePopRoute(), isFalse);
        expect(find.byKey(const ValueKey('chats-list-screen')), findsOneWidget);

        // Other shell tabs must open at their roots with no leftover A stacks.
        await _tapDestination(tester, 'Voice Rooms');
        expect(
          find.byKey(const ValueKey('voice-rooms-screen')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('voice-room-info-screen')),
          findsNothing,
        );

        await _tapDestination(tester, 'Settings');
        expect(find.byKey(const ValueKey('settings-screen')), findsOneWidget);
        expect(find.textContaining('account_b'), findsOneWidget);
        expect(find.textContaining('account_a'), findsNothing);
        expect(
          find.byKey(const ValueKey('security-settings-screen')),
          findsNothing,
        );
      },
    );

    testWidgets(
      '401 token_revoked response to logout POST completes within timeout without renewal loop',
      (tester) async {
        final env = await _pumpRealLogoutApp(
          tester,
          logoutHandler: (options, requestStream, cancelFuture) async =>
              ResponseBody.fromString(
                jsonEncode({'code': 'token_revoked', 'detail': 'already dead'}),
                401,
                headers: {
                  'content-type': ['application/json'],
                },
              ),
        );
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester);

        await _openConfirmation(tester);
        await tester.tap(find.text('Log out and erase'));
        await _settle(tester);

        expect(env.adapter.logoutCalls, 1);
        expect(env.adapter.renewCalls, 0);
        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(env.terminations, [AuthenticationTermination.logout]);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
        final view = env.container.read(authenticationControllerProvider);
        expect(view.access, AuthenticationRouteAccess.signedOut);
        expect(view.isBusy, isFalse);
        expect(view.message, isNull);
      },
      timeout: const Timeout(Duration(seconds: 5)),
    );

    testWidgets(
      'network timeout on logout POST bounds remote wait, wipes once, and redirects to login',
      (tester) async {
        final env = await _pumpRealLogoutApp(
          tester,
          logoutTimeouts: const NetworkTimeouts(
            connect: Duration(milliseconds: 50),
            send: Duration(milliseconds: 50),
            receive: Duration(milliseconds: 50),
            overall: Duration(milliseconds: 50),
          ),
          logoutHandler: (options, requestStream, cancelFuture) =>
              Completer<ResponseBody>().future,
        );
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester);

        await _openConfirmation(tester);
        await tester.tap(find.text('Log out and erase'));
        await tester.pump(const Duration(milliseconds: 60));
        await _settle(tester);

        expect(env.adapter.logoutCalls, 1);
        expect(env.adapter.renewCalls, 0);
        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(env.terminations, [AuthenticationTermination.logout]);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
        expect(
          env.container.read(authenticationControllerProvider).isBusy,
          isFalse,
        );
      },
    );

    testWidgets(
      'storage failure during logout ends busy state, blocks protected routes, shows localized retry, and recovers safely',
      (tester) async {
        final env = await _pumpRealLogoutApp(
          tester,
          locale: const Locale('fa'),
        );
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester, label: 'تنظیمات');

        env.storage.failDestroy = true;
        await _openConfirmation(
          tester,
          confirmTitle: 'از این دستگاه خارج می‌شوید؟',
        );
        await tester.tap(find.text('خروج و پاک‌سازی'));
        await _settle(tester);

        // Local cleanup attempted all steps and emitted a single terminal outcome.
        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(env.terminations, [AuthenticationTermination.logout]);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);

        final failedState = env.container.read(
          authenticationControllerProvider,
        );
        expect(failedState.access, AuthenticationRouteAccess.signedOut);
        expect(failedState.isBusy, isFalse);
        expect(failedState.localCleanupFailed, isTrue);
        expect(failedState.message, AuthenticationMessage.localCleanupFailed);
        expect(
          find.byKey(const ValueKey('login-retry-cleanup')),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            'داده‌های محلی روی این دستگاه به‌طور کامل پاک نشدند',
          ),
          findsOneWidget,
        );

        // Protected routes remain inaccessible while cleanup failed.
        final router = GoRouter.of(
          tester.element(find.byKey(const ValueKey('login-screen'))),
        );
        router.go('/chats');
        await _settle(tester);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
        expect(find.byKey(const ValueKey('chats-list-screen')), findsNothing);

        // Login submit stays disabled until cleanup succeeds.
        expect(
          tester
              .widget<AppButton>(find.byKey(const ValueKey('login-submit')))
              .onPressed,
          isNull,
        );

        // Fix storage fault and tap Retry cleanup.
        env.storage.failDestroy = false;
        await tester.tap(find.byKey(const ValueKey('login-retry-cleanup')));
        await _settle(tester);

        expect(env.adapter.logoutCalls, 1, reason: 'retry skips remote POST');
        expect(env.terminations, [
          AuthenticationTermination.logout,
        ], reason: 'single terminal outcome published');
        expect(env.storage.destroys, 2);
        expect(env.cleanup.erases, 2);
        expect(
          env.container
              .read(authenticationControllerProvider)
              .localCleanupFailed,
          isFalse,
        );
        expect(find.byKey(const ValueKey('login-retry-cleanup')), findsNothing);

        // Now account B can sign in and reach Chats cleanly.
        await _seedEnrolledIdentity(
          env.runtime,
          userId: _userB,
          deviceId: _deviceB,
        );
        await _signInViaUi(tester, env, username: 'account_b', userId: _userB);
        expect(find.byKey(const ValueKey('chats-list-screen')), findsOneWidget);
      },
    );

    testWidgets(
      'concurrent socket revocation and logout trigger one local teardown and redirect to login',
      (tester) async {
        final logoutGate = Completer<ResponseBody>();
        final env = await _pumpRealLogoutApp(
          tester,
          logoutHandler: (options, requestStream, cancelFuture) =>
              logoutGate.future,
        );
        await _signInViaUi(tester, env, username: 'account_a', userId: _userA);
        await _openSettingsTab(tester);

        await _openConfirmation(tester);
        await tester.tap(find.text('Log out and erase'));
        await tester.pump();

        // Simultaneous 4003 socket revocation arrives while logout POST is out.
        final concurrentRevocation = env.coordinator.handleRevocation();
        await _settle(tester);

        expect(env.adapter.logoutCalls, 1);
        expect(env.storage.destroys, 0);
        expect(env.cleanup.erases, 0);
        expect(env.terminations, isEmpty);

        logoutGate.complete(ResponseBody.fromString('', 204));
        await _settle(tester);
        await concurrentRevocation.timeout(const Duration(seconds: 2));

        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(env.terminations, [AuthenticationTermination.logout]);
        expect(find.byKey(const ValueKey('login-screen')), findsOneWidget);
      },
    );
  });
}

const _userA = '11111111-1111-4111-8111-111111111111';
const _userB = '22222222-2222-4222-8222-222222222222';
const _deviceA = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _deviceB = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

typedef _AdapterHandler =
    Future<ResponseBody> Function(
      RequestOptions options,
      Stream<Uint8List>? requestStream,
      Future<void>? cancelFuture,
    );

final class _RealLogoutTestEnv {
  _RealLogoutTestEnv({
    required this.container,
    required this.adapter,
    required this.storage,
    required this.cleanup,
    required this.runtime,
    required this.coordinator,
    required this.terminations,
  });

  final ProviderContainer container;
  final _FakeAuthTransportAdapter adapter;
  final _FakeProtectedStorage storage;
  final _FakeCleanup cleanup;
  final SecureLocalStorageRuntime runtime;
  final TokenCoordinator coordinator;
  final List<AuthenticationTermination> terminations;
}

Future<_RealLogoutTestEnv> _pumpRealLogoutApp(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  _AdapterHandler? logoutHandler,
  _AdapterHandler? eraseHandler,
  _FakeAuthTransportAdapter? transport,
  _FakeCleanup? cleanup,
  ErasureCleanupJournal? erasureJournal,
  String initialLocation = '/login',
  NetworkTimeouts logoutTimeouts = DioLogoutTokenExchange.defaultTimeouts,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final storage = _FakeProtectedStorage();
  final artifacts = cleanup ?? _FakeCleanup();
  final runtime = SecureLocalStorageRuntime(
    protectedStorage: storage,
    cleanup: artifacts,
    executorFactory: (_) => NativeDatabase.memory(),
    erasureCleanupJournal: erasureJournal,
  );
  await _seedEnrolledIdentity(runtime, userId: _userA, deviceId: _deviceA);

  final adapter =
      transport ??
      _FakeAuthTransportAdapter(
        logoutHandler: logoutHandler,
        eraseHandler: eraseHandler,
      );
  final dio = Dio()..httpClientAdapter = adapter;
  final restClient = DioRestClient(
    serverOrigin: Uri.parse('https://chat.example.test'),
    dio: dio,
  );
  final lifecycle = AuthenticationLifecycleBus();
  final terminations = <AuthenticationTermination>[];
  final sub = lifecycle.terminations.listen(terminations.add);
  addTearDown(() async {
    await sub.cancel();
    await lifecycle.close();
    await runtime.close();
  });

  final tokenStore = SecureSessionTokenAdapter(runtime);
  final clock = _FixedClock(DateTime.utc(2026, 12, 1, 12));
  final coordinator = TokenCoordinator(
    store: tokenStore,
    renewExchange: DioRenewTokenExchange(restClient),
    logoutExchange: DioLogoutTokenExchange(
      restClient,
      timeouts: logoutTimeouts,
    ),
    terminationHandler: LocalAuthenticationTerminationHandler(
      runtime: runtime,
      lifecycle: lifecycle,
    ),
    timeSource: clock,
  );
  restClient.bindTokenCoordinator(coordinator);

  final session = CoordinatedAuthenticationSession(
    tokens: tokenStore,
    coordinator: coordinator,
    runtime: runtime,
    lifecycle: lifecycle,
  );
  final repository = DioAccountAuthenticationRepository(restClient);
  final useCases = AuthenticationUseCases(
    register: RegisterAccount(repository),
    login: LoginAccount(repository, session),
    restore: RestoreAccountSession(session),
    logout: LogoutAccount(session),
    erase: EraseAccount(repository, session),
    lifecycle: lifecycle,
    retryLocalCleanup: RetryLocalCleanup(session),
  );

  final container = ProviderContainer(
    overrides: [
      appEnvironmentProvider.overrideWithValue(AppEnvironment.production),
      timeSourceProvider.overrideWithValue(clock),
      authenticationUseCasesProvider.overrideWithValue(useCases),
      authenticatedRestClientProvider.overrideWithValue(restClient),
      localStorageRuntimeProvider.overrideWithValue(runtime),
      localDatabaseProvider.overrideWith(
        (ref) => Completer<LocalDatabase>().future,
      ),
      deliveryPlatformPortsProvider.overrideWithValue(
        () async => _NoopDeliveryPlatformPorts(),
      ),
      messageAlertPresenterProvider.overrideWithValue(
        const _NoopAlertPresenter(),
      ),
      publishedLimitsProvider.overrideWithValue(ServerConfig.fallback),
      conversationSummariesProvider.overrideWith(
        (ref, userId) => Stream.value(const []),
      ),
      conversationMessagesProvider.overrideWith(
        (ref, request) => Stream.value(
          const ConversationTimelineState(
            page: ConversationMessagePage.empty,
            loadingBefore: false,
            olderLoadFailed: false,
          ),
        ),
      ),
      contactListProvider.overrideWith((ref, userId) => Stream.value(const [])),
      contactProvider.overrideWith(
        (ref, userId) => Stream.value(
          ContactProjection(
            userId: userId,
            username: userId,
            trustState: ContactTrustState.verified,
            directTrustState: DirectConversationTrustState.mutual,
          ),
        ),
      ),
      voiceRoomsProvider.overrideWith((ref) => Stream.value(const [])),
      attachmentCacheRootProvider.overrideWith(
        (ref) => Future.value(Directory.systemTemp),
      ),
      voiceScopeProvider.overrideWith(
        (ref) => (userId: voiceSelf, deviceId: voiceSelfDevice),
      ),
      voiceRoomProvider.overrideWith(
        (ref, roomId) =>
            Stream.value(roomId == voiceRoomId ? voiceRoom() : null),
      ),
      voiceRosterContactsProvider.overrideWith(
        (ref, roomId) => Stream.value(const <ContactProjection>[]),
      ),
      roomUseCasesProvider.overrideWith(
        (ref) => Completer<RoomUseCases>().future,
      ),
      voiceCallControllerProvider.overrideWith(
        (ref, scope) => Completer<VoiceCallController>().future,
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: CommunicationPlatformApp(
        environment: AppEnvironment.production,
        locale: locale,
        themeMode: ThemeMode.light,
        initialLocation: initialLocation,
        authenticationEnabled: true,
      ),
    ),
  );
  await _settle(tester);

  return _RealLogoutTestEnv(
    container: container,
    adapter: adapter,
    storage: storage,
    cleanup: artifacts,
    runtime: runtime,
    coordinator: coordinator,
    terminations: terminations,
  );
}

Future<void> _seedEnrolledIdentity(
  SecureLocalStorageRuntime runtime, {
  required String userId,
  required String deviceId,
}) async {
  final result = await runtime.runOwnedWrite<void>(
    userId: userId,
    deviceId: deviceId,
    bindIfEmpty: true,
    allowDeviceBindingUpdate: true,
    operation: (db) => db
        .into(db.accountIdentities)
        .insertOnConflictUpdate(
          AccountIdentitiesCompanion.insert(
            singletonId: const Value(1),
            verifiedPublicStateCiphertext: Uint8List.fromList([1, 2, 3]),
            recoveryStatus: 4,
          ),
        ),
  );
  expect(result, isA<Success<void>>());
}

Future<void> _signInViaUi(
  WidgetTester tester,
  _RealLogoutTestEnv env, {
  required String username,
  required String userId,
}) async {
  env.adapter.nextLoginUser = (
    userId: userId,
    deviceId: userId == _userA ? _deviceA : _deviceB,
    token: 'token-for-$username',
  );
  await tester.enterText(
    find.byKey(const ValueKey('login-username')),
    username,
  );
  await tester.enterText(
    find.byKey(const ValueKey('login-password')),
    'correct horse battery staple',
  );
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('login-submit')));
  await _settle(tester);
  final view = env.container.read(authenticationControllerProvider);
  expect(
    view.access,
    AuthenticationRouteAccess.fullScope,
    reason: 'op=${view.operation} msg=${view.message}',
  );
}

Future<void> _openSettingsTab(
  WidgetTester tester, {
  String label = 'Settings',
}) async {
  await _tapDestination(tester, label);
  expect(find.byKey(const ValueKey('settings-screen')), findsOneWidget);
}

Future<void> _tapDestination(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await _settle(tester);
}

final class _FakeAuthTransportAdapter implements HttpClientAdapter {
  _FakeAuthTransportAdapter({this.logoutHandler, this.eraseHandler});

  final _AdapterHandler? logoutHandler;
  final _AdapterHandler? eraseHandler;
  ({String userId, String deviceId, String token}) nextLoginUser = (
    userId: _userA,
    deviceId: _deviceA,
    token: 'token-for-account_a',
  );
  int logoutCalls = 0;
  int renewCalls = 0;
  int eraseCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    switch (options.path) {
      case '/api/v1/auth/login':
        return ResponseBody.fromString(
          jsonEncode({
            'token': nextLoginUser.token,
            'expires_in': 2592000,
            'user_id': nextLoginUser.userId,
            'device_id': nextLoginUser.deviceId,
            'scope': 'full',
          }),
          200,
          headers: {
            'content-type': ['application/json'],
          },
        );
      case '/api/v1/me' when options.method == 'DELETE':
        eraseCalls += 1;
        if (eraseHandler case final handler?) {
          return handler(options, requestStream, cancelFuture);
        }
        return ResponseBody.fromString('', 204);
      case '/api/v1/auth/logout':
        logoutCalls += 1;
        if (logoutHandler != null) {
          return logoutHandler!(options, requestStream, cancelFuture);
        }
        return ResponseBody.fromString('', 204);
      case '/api/v1/auth/renew':
        renewCalls += 1;
        return ResponseBody.fromString(
          jsonEncode({'token': 'renewed-token', 'expires_in': 2592000}),
          200,
          headers: {
            'content-type': ['application/json'],
          },
        );
      case '/api/v1/config':
        return ResponseBody.fromString(
          jsonEncode({
            'envelope_ttl_days': 7,
            'attachment_ttl_days': 30,
            'attachment_daily_bytes': 1048576,
            'mailbox_max_bytes': 33554432,
            'max_devices_per_user': 10,
            'max_device_log_records': 10000,
            'session_token_days': 30,
            'send_batch_max': 256,
            'ack_max': 256,
            'drain_page_max': 100,
            'claim_max': 100,
            'envelope_buckets': [1024],
            'attachment_buckets': [65536],
            'signal_buckets': [1024],
            'voice_configured': false,
          }),
          200,
          headers: {
            'content-type': ['application/json'],
          },
        );
      case '/api/v1/me/discoverability':
        return ResponseBody.fromString(
          jsonEncode({'discoverable': true}),
          200,
          headers: {
            'content-type': ['application/json'],
          },
        );
      default:
        return ResponseBody.fromString(
          jsonEncode({'code': 'not_found', 'detail': 'not mocked'}),
          404,
          headers: {
            'content-type': ['application/json'],
          },
        );
    }
  }

  @override
  void close({bool force = false}) {}
}

final class _FakeProtectedStorage implements PlatformProtectedStoragePort {
  int destroys = 0;
  bool failDestroy = false;

  @override
  Future<void> destroyWrappingKey() async {
    destroys += 1;
    if (failDestroy) {
      throw StateError('keystore failure');
    }
  }

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<PlatformStorageUnlock> loadOrCreateStorageKey() async =>
      PlatformStorageUnlock(
        status: PlatformStorageKeyStatus.ready,
        protection: PlatformStorageProtection.software,
        databaseKey: Uint8List(32),
      );
}

final class _FakeCleanup implements LocalArtifactCleanupPort {
  Future<void> Function()? beforeErase;
  int erases = 0;

  @override
  Future<CleanupReport> cleanupBounded({required int maximumEntries}) async =>
      const CleanupReport(removedEntries: 0, hasMore: false);

  @override
  Future<void> clearVolatilePlaintext() async {}

  @override
  Future<void> erasePersistentArtifacts() async {
    erases += 1;
    await beforeErase?.call();
  }
}

final class _FileErasureJournal implements ErasureCleanupJournal {
  _FileErasureJournal(this.file);

  final File file;

  @override
  Future<String?> read() async =>
      file.existsSync() ? file.readAsStringSync() : null;

  @override
  Future<void> write(String status) async => file.writeAsStringSync(status);

  @override
  Future<void> clear() async {
    if (file.existsSync()) {
      file.deleteSync();
    }
  }
}

void _expectRequestCounts(
  _FakeAuthTransportAdapter adapter, {
  required int deletes,
}) {
  expect(
    adapter.eraseCalls,
    deletes,
    reason: 'DELETE /api/v1/me request count',
  );
  expect(
    adapter.renewCalls,
    0,
    reason: 'POST /api/v1/auth/renew request count',
  );
  expect(
    adapter.logoutCalls,
    0,
    reason: 'POST /api/v1/auth/logout request count',
  );
}

ResponseBody _eraseError(int status, String code, {String? retryAfter}) =>
    ResponseBody.fromString(
      jsonEncode({'code': code, 'detail': 'fixture'}),
      status,
      headers: {
        'content-type': ['application/json'],
        if (retryAfter != null) 'retry-after': [retryAfter],
      },
    );

Future<void> _openErase(WidgetTester tester) async {
  final action = find.byKey(const ValueKey('settings-erase-account'));
  await tester.scrollUntilVisible(action, 350);
  await tester.tap(action);
  await _settle(tester);
}

Future<void> _enterErasePassword(WidgetTester tester) async {
  await tester.enterText(
    find.byKey(const ValueKey('erase-account-password')),
    'fixture-password',
  );
  await tester.ensureVisible(
    find.byKey(const ValueKey('erase-account-confirm')),
  );
  await _settle(tester);
}

Future<void> _submitErase(WidgetTester tester) async {
  await _enterErasePassword(tester);
  await tester.tap(find.byKey(const ValueKey('erase-account-confirm')));
  await _settle(tester);
}

final class _FixedClock implements TimeSource {
  const _FixedClock(this.value);

  final DateTime value;

  @override
  DateTime now() => value;
}

final class _NoopDeliveryPlatformPorts implements DeliveryPlatformPorts {
  final _network = _OfflineNetworkMonitor();
  final _lifecycle = _ForegroundLifecycle();
  final _polling = _NoopPolling();

  @override
  DelayPort get delay => const _NoopDelay();

  @override
  Future<void> dispose() async {}

  @override
  ApplicationLifecyclePort get lifecycle => _lifecycle;

  @override
  NetworkAvailabilityPort get network => _network;

  @override
  BestEffortPollingPort get polling => _polling;
}

final class _OfflineNetworkMonitor implements NetworkAvailabilityPort {
  @override
  NetworkAvailability get current => NetworkAvailability.unavailable;

  @override
  Stream<NetworkAvailability> get changes => const Stream.empty();
}

final class _ForegroundLifecycle implements ApplicationLifecyclePort {
  @override
  ApplicationExecutionState get current => ApplicationExecutionState.foreground;

  @override
  Stream<ApplicationExecutionState> get changes => const Stream.empty();
}

final class _NoopPolling implements BestEffortPollingPort {
  @override
  Stream<BestEffortDeliveryTick> get triggers => const Stream.empty();

  @override
  Future<void> awaitExclusiveOwnership() async {}

  @override
  Future<void> cancel() async {}

  @override
  Future<void> schedule({required Duration minimumInterval}) async {}
}

final class _NoopDelay implements DelayPort {
  const _NoopDelay();

  @override
  Future<void> wait(Duration delay) async {}
}

final class _NoopAlertPresenter implements MessageAlertPresenterPort {
  const _NoopAlertPresenter();

  @override
  Future<MessageAlertPlatformState?> platformState() async => null;

  @override
  Future<MessageAlertPlatformState?> requestPermission() async => null;

  @override
  Future<void> hide() async {}

  @override
  Future<void> openSystemSettings() async {}

  @override
  Future<void> show(MessageAlertBody body) async {}
}

/// Brings the Log out row into view and opens its confirmation.
Future<void> _openConfirmation(
  WidgetTester tester, {
  String confirmTitle = 'Log out of this device?',
}) async {
  final row = find.byKey(const ValueKey('settings-log-out'));
  await tester.scrollUntilVisible(
    row,
    120,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(row);
  await _settle(tester);
  await tester.tap(row);
  await _settle(tester);
  expect(find.text(confirmTitle), findsOneWidget);
}

/// Long enough for a route transition and for the projections to answer. A
/// page still loading shows a spinner, which never settles.
Future<void> _settle(WidgetTester tester) async {
  for (var frame = 0; frame < 6; frame += 1) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<({ProviderContainer container, AuthenticationHarness harness})> _pumpApp(
  WidgetTester tester, {
  required Size size,
  String initialLocation = '/chats',
  List<ConversationSummary> summaries = const [],
  bool privateCache = true,
  Locale locale = const Locale('en'),
  List<Override> extra = const [],
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final harness = AuthenticationHarness();
  addTearDown(harness.close);
  final container = ProviderContainer(
    overrides: [
      appEnvironmentProvider.overrideWithValue(AppEnvironment.production),
      authenticationUseCasesProvider.overrideWithValue(harness.useCases),
      localDatabaseProvider.overrideWith(
        (ref) => Completer<LocalDatabase>().future,
      ),
      conversationSummariesProvider.overrideWith(
        (ref, userId) => Stream.value(summaries),
      ),
      conversationMessagesProvider.overrideWith(
        (ref, request) => Stream.value(
          const ConversationTimelineState(
            page: ConversationMessagePage.empty,
            loadingBefore: false,
            olderLoadFailed: false,
          ),
        ),
      ),
      contactListProvider.overrideWith((ref, userId) => Stream.value(const [])),
      // A verified peer, so a direct chat's composer takes text.
      contactProvider.overrideWith(
        (ref, userId) => Stream.value(
          ContactProjection(
            userId: userId,
            username: userId,
            trustState: ContactTrustState.verified,
            directTrustState: DirectConversationTrustState.mutual,
          ),
        ),
      ),
      voiceRoomsProvider.overrideWith((ref) => Stream.value(const [])),
      // A private cache, so a direct chat's paperclip is enabled. Nothing
      // here writes to it.
      attachmentCacheRootProvider.overrideWith(
        (ref) => privateCache
            ? Future.value(Directory.systemTemp)
            : Future.error(StateError('no private cache')),
      ),
      // The test room, as its info page and the banner read it.
      voiceScopeProvider.overrideWith(
        (ref) => (userId: voiceSelf, deviceId: voiceSelfDevice),
      ),
      voiceRoomProvider.overrideWith(
        (ref, roomId) =>
            Stream.value(roomId == voiceRoomId ? voiceRoom() : null),
      ),
      voiceRosterContactsProvider.overrideWith(
        (ref, roomId) => Stream.value(const <ContactProjection>[]),
      ),
      roomUseCasesProvider.overrideWith(
        (ref) => Completer<RoomUseCases>().future,
      ),
      voiceCallControllerProvider.overrideWith(
        (ref, scope) => Completer<VoiceCallController>().future,
      ),
      ...extra,
    ],
  );
  addTearDown(container.dispose);
  final signedIn = await container
      .read(authenticationControllerProvider.notifier)
      .login(username: 'reader', password: 'correct horse battery');
  expect(signedIn, isTrue);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: CommunicationPlatformApp(
        environment: AppEnvironment.production,
        locale: locale,
        themeMode: ThemeMode.light,
        initialLocation: initialLocation,
      ),
    ),
  );
  await _settle(tester);
  return (container: container, harness: harness);
}
