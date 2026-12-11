import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/pairwise_crypto_port.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';
import 'package:communication_platform/features/authentication/infrastructure/coordinated_authentication_session.dart';
import 'package:communication_platform/features/authentication/infrastructure/secure_session_token_adapter.dart';
import 'package:communication_platform/features/bootstrap/domain/bootstrap_model.dart';
import 'package:communication_platform/features/devices/infrastructure/drift_prekey_maintenance_store.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/local_storage/infrastructure/protected_storage_bootstrap_adapter.dart';
import 'package:communication_platform/features/local_storage/infrastructure/store_ownership.dart';
import 'package:communication_platform/features/networking/application/ports/token_ports.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

const _userA = '11111111-1111-4111-8111-111111111111';
const _userB = '22222222-2222-4222-8222-222222222222';
const _deviceA1 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
const _deviceA2 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';
const _deviceB1 = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1';

void main() {
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  group('account isolation and store ownership', () {
    final version2 = Uint8List.fromList([...ascii.encode('CPDVV002'), 12, 34]);
    final ownerBytes = _uuidBytes(_userA);
    Future<DeviceOwnerInspection> inspect(Uint8List bytes) async =>
        listEquals(bytes, version2)
        ? ValidDeviceOwner(ownerBytes)
        : const InvalidDeviceState();

    Future<Result<LocalDatabase>> prepare(SecureLocalStorageRuntime runtime) =>
        runtime.prepareForSession(
          userId: _userA,
          deviceId: _deviceA1,
          isRegisterScope: false,
          replacedKnownDevice: false,
        );

    for (final duringLogin in [false, true]) {
      test(
        'interrupted unexpected wipe keeps its specific code (login=$duringLogin)',
        () async {
          final env = await _createDiskEnv(
            serverOrigin: Uri.parse('https://chat.example.test'),
          );
          addTearDown(env.dispose);
          const code =
              UnexpectedStorageWipeCode.ambiguousCorruptOwnershipRecord;
          final db = LocalDatabase(NativeDatabase(env.dbFile));
          await db
              .into(db.localPreferences)
              .insert(
                LocalPreferencesCompanion.insert(
                  preferenceKey: storeOwnershipPreferenceKey,
                  valueCiphertext: Uint8List.fromList(utf8.encode('invalid')),
                  valueVersion: 1,
                ),
              );
          await db.close();
          env.storage.onBeforeDestroy = () {
            expect(env.wipeFile.readAsStringSync(), 'ambiguousOwnership');
            expect(
              env.unexpectedWipeJournal.file.readAsStringSync(),
              code.name,
            );
          };
          env.cleanup.onBeforeErase = () async =>
              throw StateError('Interrupted artifact deletion');

          final runtime = env.createRuntime();
          if (duringLogin) {
            expect(await prepare(runtime), isA<FailureResult<LocalDatabase>>());
          } else {
            expect(
              await runtime.inspectAndOpenForBootstrap(),
              isA<BootstrapStorageUnavailable>(),
            );
          }
          expect(await runtime.hasPendingWipe(), isTrue);
          expect(env.storage.destroys, 1);

          final restarted = env.createRuntime();
          expect(await restarted.readLastUnexpectedWipe(), code);
          env.cleanup.onBeforeErase = null;
          final ready =
              await restarted.inspectAndOpenForBootstrap()
                  as BootstrapStorageReady;
          expect(ready.retiredAmbiguousStore, isFalse);
          expect(await restarted.hasPendingWipe(), isFalse);
          expect(await prepare(restarted), isA<Success<LocalDatabase>>());
          expect(restarted.currentOwner?.userId, _userA);
          expect(await restarted.readLastUnexpectedWipe(), code);
        },
      );
    }

    for (final reason in [
      LocalWipeReason.logout,
      LocalWipeReason.selfRevocation,
      LocalWipeReason.remoteRevocation,
    ]) {
      test('intentional ${reason.name} clears the diagnostic', () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);
        await env.unexpectedWipeJournal.write(
          UnexpectedStorageWipeCode.wrappingKeyLoss,
        );

        await env.createRuntime().wipe(reason);

        expect(
          await env.createRuntime().readLastUnexpectedWipe(),
          UnexpectedStorageWipeCode.none,
        );
      });
    }

    for (final entry in ['bootstrap', 'login', 'explicit recovery']) {
      test('resumed intentional wipe clears the diagnostic via $entry', () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);
        await env.unexpectedWipeJournal.write(
          UnexpectedStorageWipeCode.serverMismatch,
        );
        final restarted = env.createRuntime();
        if (entry == 'login') {
          // Recovery must discard the closed handle before preparing a session.
          expect(await restarted.open(), isA<Success<LocalDatabase>>());
        }
        await env.wipeJournal.write(LocalWipeReason.ownerChange.name);

        switch (entry) {
          case 'bootstrap':
            expect(
              await restarted.inspectAndOpenForBootstrap(),
              isA<BootstrapStorageReady>(),
            );
          case 'login':
            expect(await prepare(restarted), isA<Success<LocalDatabase>>());
          case 'explicit recovery':
            await restarted.completePendingWipe();
        }

        expect(await restarted.hasPendingWipe(), isFalse);
        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(
          await restarted.readLastUnexpectedWipe(),
          UnexpectedStorageWipeCode.none,
        );
      });
    }

    test('diagnostic read and write failures do not block a wipe', () async {
      final env = await _createDiskEnv(
        serverOrigin: Uri.parse('https://chat.example.test'),
      );
      addTearDown(env.dispose);
      env.unexpectedWipeJournal
        ..failRead = true
        ..failWrite = true;
      env.storage.nextStatus = PlatformStorageKeyStatus.wrappingKeyLost;
      final runtime = env.createRuntime();

      expect(await runtime.open(), isA<FailureResult<LocalDatabase>>());
      expect(env.storage.destroys, 1);
      expect(env.cleanup.erases, 1);
      expect(await runtime.hasPendingWipe(), isFalse);
      expect(
        await runtime.readLastUnexpectedWipe(),
        UnexpectedStorageWipeCode.unknown,
      );
    });

    test(
      'diagnostic clear failure does not block pending wipe recovery',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);
        await env.unexpectedWipeJournal.write(
          UnexpectedStorageWipeCode.serverMismatch,
        );
        env.unexpectedWipeJournal.failClear = true;
        await env.wipeJournal.write(LocalWipeReason.logout.name);
        final runtime = env.createRuntime();

        await runtime.completePendingWipe();

        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(await runtime.hasPendingWipe(), isFalse);
      },
    );

    for (final bound in [true, false]) {
      test(
        'cold bootstrap preserves a committed maintenance write (bound=$bound)',
        () async {
          final env = await _createDiskEnv(
            serverOrigin: Uri.parse('https://chat.example.test'),
          );
          addTearDown(env.dispose);
          final db = LocalDatabase(NativeDatabase(env.dbFile));
          await _seedVersion2Store(db, version2, bound: bound);
          final direct = await inspectStoreOwnership(
            db,
            inspectDeviceOwner: inspect,
          );
          final record = bound
              ? (direct as StoreOwnershipOwned).record
              : (direct as StoreOwnershipLegacyAdoptable).record;
          expect(record.userId, _userA);
          expect(record.deviceId, _deviceA1);
          await db.close();

          final runtime = env.createRuntime(inspector: inspect);
          final ready =
              await runtime.inspectAndOpenForBootstrap()
                  as BootstrapStorageReady;
          expect(ready.retiredAmbiguousStore, isFalse);
          expect(
            await runtime.readLastUnexpectedWipe(),
            UnexpectedStorageWipeCode.none,
          );
          expect(ready.owner?.userId, _userA);
          expect(ready.owner?.deviceId, _deviceA1);
          final session = await ready.database
              .select(ready.database.accountSessions)
              .getSingle();
          expect(utf8.decode(session.userIdCiphertext), _userA);
          expect(utf8.decode(session.deviceIdCiphertext!), _deviceA1);
          final stored =
              await (ready.database.select(ready.database.secureSecrets)..where(
                    (s) => s.secretId.equals('current-device-key-state-v1'),
                  ))
                  .getSingle();
          expect(stored.wrappedCiphertextOrOpaqueHandle, version2);
          expect(stored.stateRevision, 2);
          expect(
            (await ready.database.select(ready.database.messages).getSingle())
                .messageId,
            'preserved',
          );
          await runtime.close();
          final adapter = ProtectedStorageBootstrapAdapter(
            env.createRuntime(inspector: inspect),
          );
          final state =
              (await adapter.discoverLocalState() as LocalStateDiscovered)
                  .localState;
          expect(state.session, LocalSessionState.valid);
          expect(state.identity, LocalIdentityState.usable);
          expect(env.storage.destroys, 0);
          expect(env.cleanup.erases, 0);
        },
      );
    }

    test(
      'unavailable and interrupted validation preserve the store for retry',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);
        final db = LocalDatabase(NativeDatabase(env.dbFile));
        await _seedVersion2Store(db, version2);
        await db.close();
        var attempt = 0;
        final runtime = env.createRuntime(
          inspector: (bytes) async {
            attempt++;
            if (attempt == 1) return const DeviceOwnerUnavailable();
            if (attempt == 2) throw StateError('interrupted');
            return inspect(bytes);
          },
        );
        expect(
          await runtime.inspectAndOpenForBootstrap(),
          isA<BootstrapStorageUnavailable>(),
        );
        expect(runtime.openedDatabase, isNull);
        expect(
          await runtime.prepareForSession(
            userId: _userA,
            deviceId: _deviceA1,
            isRegisterScope: false,
            replacedKnownDevice: false,
          ),
          isA<FailureResult<LocalDatabase>>().having(
            (r) => r.failure,
            'failure',
            isA<StorageFailure>(),
          ),
        );
        expect(runtime.openedDatabase, isNull);
        final restored =
            await runtime.inspectAndOpenForBootstrap() as BootstrapStorageReady;
        expect(restored.owner?.userId, _userA);
        expect(
          (await restored.database
                  .select(restored.database.messages)
                  .getSingle())
              .messageId,
          'preserved',
        );
        expect(env.storage.destroys, 0);
        expect(env.cleanup.erases, 0);
      },
    );

    test(
      'revoked bootstrap discards an invalid verdict from the old generation',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);
        final db = LocalDatabase(NativeDatabase(env.dbFile));
        await _seedVersion2Store(db, version2);
        await db.close();
        final entered = Completer<void>();
        final verdict = Completer<DeviceOwnerInspection>();
        final runtime = env.createRuntime(
          inspector: (_) {
            entered.complete();
            return verdict.future;
          },
        );
        final opening = runtime.inspectAndOpenForBootstrap();
        await entered.future;
        final closing = runtime.close();
        verdict.complete(const InvalidDeviceState());
        expect(await opening, isA<BootstrapStorageUnavailable>());
        await closing;
        expect(runtime.openedDatabase, isNull);
        final retry =
            await env
                    .createRuntime(inspector: inspect)
                    .inspectAndOpenForBootstrap()
                as BootstrapStorageReady;
        expect(retry.owner?.userId, _userA);
        expect(env.storage.destroys, 0);
        expect(env.cleanup.erases, 0);
      },
    );

    for (final scenario in [
      'foreign owner',
      'zero owner',
      'truncated',
      'tampered',
      'wrong version',
      'unknown version',
      'v1 magic at version 2',
      'unknown magic',
      'oversized',
    ]) {
      test('invalid device state retires the store ($scenario)', () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);
        final db = LocalDatabase(NativeDatabase(env.dbFile));
        await _seedVersion2Store(db, version2);
        final bytes = switch (scenario) {
          'v1 magic at version 2' => Uint8List.fromList(
            ascii.encode('CPDVV001'),
          ),
          'truncated' => version2.sublist(0, version2.length - 1),
          'tampered' => Uint8List.fromList(version2)..last ^= 1,
          'unknown magic' => Uint8List.fromList(version2)..first = 0,
          'oversized' => Uint8List(1048577)..setAll(0, version2),
          _ => version2,
        };
        await (db.update(db.secureSecrets)
              ..where((s) => s.secretId.equals('current-device-key-state-v1')))
            .write(
              SecureSecretsCompanion(
                wrappedCiphertextOrOpaqueHandle: Value(bytes),
                formatVersion: Value(switch (scenario) {
                  'wrong version' => 1,
                  'unknown version' => 3,
                  _ => 2,
                }),
              ),
            );
        var calls = 0;
        Future<DeviceOwnerInspection> inspectCase(Uint8List state) async {
          calls++;
          if (scenario == 'foreign owner') {
            return ValidDeviceOwner(_uuidBytes(_userB));
          }
          if (scenario == 'zero owner') return ValidDeviceOwner(Uint8List(16));
          return inspect(state);
        }

        expect(
          await inspectStoreOwnership(db, inspectDeviceOwner: inspectCase),
          isA<StoreOwnershipAmbiguous>(),
        );
        await db.close();
        final ready =
            await env
                    .createRuntime(inspector: inspectCase)
                    .inspectAndOpenForBootstrap()
                as BootstrapStorageReady;
        expect(ready.retiredAmbiguousStore, isTrue);
        expect(ready.owner, isNull);
        expect(
          await ready.database.select(ready.database.messages).get(),
          isEmpty,
        );
        expect(
          calls,
          [
                'foreign owner',
                'zero owner',
                'truncated',
                'tampered',
              ].contains(scenario)
              ? 2
              : 0,
        );
        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(
          await env.createRuntime().readLastUnexpectedWipe(),
          UnexpectedStorageWipeCode.ambiguousInconsistentBoundState,
        );
      });
    }

    test(
      'same-owner restore after token expiration preserves identity and history',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat-a.example.test'),
        );
        addTearDown(env.dispose);

        final runtime = env.createRuntime();
        final tokens = SecureSessionTokenAdapter(runtime);
        final coordinator = _ControllableTokenCoordinator(tokens);
        final session = CoordinatedAuthenticationSession(
          tokens: tokens,
          coordinator: coordinator,
          runtime: runtime,
        );

        final initialGrant = AccountSessionGrant(
          accessToken: 'expired-token-a',
          accessExpiresAt: DateTime.utc(2020, 1, 1),
          accessLifetime: const Duration(days: 30),
          userId: _userA,
          deviceId: _deviceA1,
          scope: AccountSessionScope.full,
        );
        expect(
          await session.acceptLogin(
            username: 'alice',
            grant: initialGrant,
            replacedKnownDevice: false,
          ),
          isA<Success<AccountSessionBoundary>>(),
        );
        await _seedIdentityAndHistory(
          runtime,
          userId: _userA,
          deviceId: _deviceA1,
          conversationId: 'conv-a-1',
          messageId: 'msg-a-1',
        );
        await runtime.close();

        // Cold restart after session expiration: accessToken() renews the token
        // for the same owner without wiping protected data.
        final restarted = env.createRuntime();
        final restartedTokens = SecureSessionTokenAdapter(restarted);
        final restartedCoordinator = _ControllableTokenCoordinator(
          restartedTokens,
          onAccessToken: () async {
            final refreshed = SessionTokens(
              accessToken: AccessToken(
                value: 'fresh-token-a',
                expiresAt: DateTime.utc(2027, 1, 1),
                scope: SessionScope.full,
                lifetime: const Duration(days: 30),
              ),
              userId: _userA,
              deviceId: _deviceA1,
              username: 'alice',
            );
            await restartedTokens.replace(refreshed);
            return Result.success(refreshed.accessToken);
          },
        );
        final restartedSession = CoordinatedAuthenticationSession(
          tokens: restartedTokens,
          coordinator: restartedCoordinator,
          runtime: restarted,
        );

        final restored = await restartedSession.restore();
        expect(restored, isA<Success<AccountSessionBoundary>>());
        final boundary = (restored as Success<AccountSessionBoundary>).value;
        expect(boundary.userId, _userA);
        expect(boundary.deviceId, _deviceA1);
        expect(boundary.offline, isFalse);
        expect(boundary.securitySetupComplete, isTrue);

        final db = (await restarted.open() as Success<LocalDatabase>).value;
        final messages = await db.select(db.messages).get();
        expect(messages.map((row) => row.messageId), ['msg-a-1']);
        expect(env.storage.destroys, 0);
        expect(env.cleanup.erases, 0);
      },
    );

    test(
      'account A then account B without logout wipes A store, attachments, and caches cleanly',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat-a.example.test'),
        );
        addTearDown(env.dispose);

        final runtime = env.createRuntime();
        final events = <StorageLifecycleEvent>[];
        final sub = runtime.lifecycleEvents.listen(events.add);
        addTearDown(sub.cancel);

        final tokens = SecureSessionTokenAdapter(runtime);
        final session = CoordinatedAuthenticationSession(
          tokens: tokens,
          coordinator: _ControllableTokenCoordinator(tokens),
          runtime: runtime,
        );

        expect(
          await session.acceptLogin(
            username: 'alice',
            grant: AccountSessionGrant(
              accessToken: 'token-a',
              accessExpiresAt: DateTime.utc(2027, 1, 1),
              accessLifetime: const Duration(days: 30),
              userId: _userA,
              deviceId: _deviceA1,
              scope: AccountSessionScope.full,
            ),
            replacedKnownDevice: false,
          ),
          isA<Success<AccountSessionBoundary>>(),
        );
        await _seedIdentityAndHistory(
          runtime,
          userId: _userA,
          deviceId: _deviceA1,
          conversationId: 'conv-a',
          messageId: 'msg-a',
        );
        final attachmentFile = File('${env.attachmentDir.path}/att-a.bin')
          ..writeAsBytesSync([1, 2, 3, 4]);
        expect(attachmentFile.existsSync(), isTrue);
        await env.unexpectedWipeJournal.write(
          UnexpectedStorageWipeCode.wrappingKeyLoss,
        );

        // Account B signs in without logging out account A first.
        final loginB = await session.acceptLogin(
          username: 'bob',
          grant: AccountSessionGrant(
            accessToken: 'token-b',
            accessExpiresAt: DateTime.utc(2027, 1, 1),
            accessLifetime: const Duration(days: 30),
            userId: _userB,
            deviceId: _deviceB1,
            scope: AccountSessionScope.full,
          ),
          replacedKnownDevice: false,
        );
        expect(loginB, isA<Success<AccountSessionBoundary>>());
        final boundaryB = (loginB as Success<AccountSessionBoundary>).value;
        expect(boundaryB.userId, _userB);
        expect(boundaryB.deviceId, _deviceB1);
        expect(boundaryB.securitySetupComplete, isFalse);

        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(attachmentFile.existsSync(), isFalse);
        expect(
          await env.createRuntime().readLastUnexpectedWipe(),
          UnexpectedStorageWipeCode.none,
        );
        expect(
          events.whereType<StorageWipeCompleted>().map((e) => e.reason),
          contains(LocalWipeReason.ownerChange),
        );

        expect(runtime.currentOwner?.userId, _userB);
        expect(runtime.currentOwner?.deviceId, _deviceB1);
        expect((await tokens.read())?.userId, _userB);
        expect((await tokens.readLoginHint()).username, 'bob');
        expect(await tokens.hasUsableIdentity(expectedUserId: _userB), isFalse);

        final db = (await runtime.open() as Success<LocalDatabase>).value;
        expect(await db.select(db.messages).get(), isEmpty);
        expect(await db.select(db.accountIdentities).get(), isEmpty);
        expect(await db.select(db.secureSecrets).get(), isEmpty);
      },
    );

    test(
      'server origin mismatch retires old store before exposing new origin',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://server-one.example.test'),
        );
        addTearDown(env.dispose);

        final runtimeOne = env.createRuntime();
        await _seedIdentityAndHistory(
          runtimeOne,
          userId: _userA,
          deviceId: _deviceA1,
          conversationId: 'conv-one',
          messageId: 'msg-one',
        );
        await runtimeOne.close();

        // Point app configuration at a different server origin against the same
        // local storage files.
        final runtimeTwo = env.createRuntime(
          serverOrigin: Uri.parse('https://server-two.example.test'),
        );
        final events = <StorageLifecycleEvent>[];
        final sub = runtimeTwo.lifecycleEvents.listen(events.add);
        addTearDown(sub.cancel);

        final bootstrap = ProtectedStorageBootstrapAdapter(runtimeTwo);
        final discovery = await bootstrap.discoverLocalState();
        expect(discovery, isA<LocalStateDiscovered>());
        final discovered = (discovery as LocalStateDiscovered).localState;
        expect(discovered.identity, LocalIdentityState.absent);
        expect(discovered.session, LocalSessionState.absent);
        expect(env.storage.destroys, 1);
        expect(env.cleanup.erases, 1);
        expect(
          events.whereType<StorageWipeCompleted>().map((e) => e.reason),
          contains(LocalWipeReason.serverMismatch),
        );
        expect(
          await env.createRuntime().readLastUnexpectedWipe(),
          UnexpectedStorageWipeCode.serverMismatch,
        );

        final db = (await runtimeTwo.open() as Success<LocalDatabase>).value;
        expect(await db.select(db.messages).get(), isEmpty);
      },
    );

    test(
      'replacement device wipes old device state across register-scope, flag, and new deviceId logins',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);

        // Case 1: same user logs in with register scope when store was bound to
        // a prior device (even without replacedKnownDevice flag or matching hint).
        final runtime = env.createRuntime();
        final tokens = SecureSessionTokenAdapter(runtime);
        final session = CoordinatedAuthenticationSession(
          tokens: tokens,
          coordinator: _ControllableTokenCoordinator(tokens),
          runtime: runtime,
        );
        await _seedIdentityAndHistory(
          runtime,
          userId: _userA,
          deviceId: _deviceA1,
          conversationId: 'conv-old-device',
          messageId: 'msg-old-device',
        );
        final regResult = await session.acceptLogin(
          username: 'renamed_alice',
          grant: AccountSessionGrant(
            accessToken: 'reg-token',
            accessExpiresAt: DateTime.utc(2027, 1, 1),
            accessLifetime: const Duration(days: 1),
            userId: _userA,
            deviceId: null,
            scope: AccountSessionScope.register,
          ),
          replacedKnownDevice: false,
        );
        expect(regResult, isA<Success<AccountSessionBoundary>>());
        expect(env.storage.destroys, 1);
        expect(runtime.currentOwner?.userId, _userA);
        expect(runtime.currentOwner?.deviceId, isNull);
        final afterRegDb =
            (await runtime.open() as Success<LocalDatabase>).value;
        expect(await afterRegDb.select(afterRegDb.messages).get(), isEmpty);

        // Bind a full session on device A1 again, then replace via different
        // deviceId A2 without explicit flag.
        await _seedIdentityAndHistory(
          runtime,
          userId: _userA,
          deviceId: _deviceA1,
          conversationId: 'conv-a1',
          messageId: 'msg-a1',
        );
        final replaceById = await session.acceptLogin(
          username: 'alice',
          grant: AccountSessionGrant(
            accessToken: 'token-a2',
            accessExpiresAt: DateTime.utc(2027, 1, 1),
            accessLifetime: const Duration(days: 30),
            userId: _userA,
            deviceId: _deviceA2,
            scope: AccountSessionScope.full,
          ),
          replacedKnownDevice: false,
        );
        expect(replaceById, isA<Success<AccountSessionBoundary>>());
        expect(env.storage.destroys, 2);
        expect(runtime.currentOwner?.deviceId, _deviceA2);
        final afterA2Db =
            (await runtime.open() as Success<LocalDatabase>).value;
        expect(await afterA2Db.select(afterA2Db.messages).get(), isEmpty);

        // Explicit replacedKnownDevice flag also wipes same-device leftovers.
        await _seedIdentityAndHistory(
          runtime,
          userId: _userA,
          deviceId: _deviceA2,
          conversationId: 'conv-a2',
          messageId: 'msg-a2',
        );
        final replaceByFlag = await session.acceptLogin(
          username: 'alice',
          grant: AccountSessionGrant(
            accessToken: 'token-a2-reinstall',
            accessExpiresAt: DateTime.utc(2027, 1, 1),
            accessLifetime: const Duration(days: 30),
            userId: _userA,
            deviceId: _deviceA2,
            scope: AccountSessionScope.full,
          ),
          replacedKnownDevice: true,
        );
        expect(replaceByFlag, isA<Success<AccountSessionBoundary>>());
        expect(env.storage.destroys, 3);
        final afterFlagDb =
            (await runtime.open() as Success<LocalDatabase>).value;
        expect(await afterFlagDb.select(afterFlagDb.messages).get(), isEmpty);
      },
    );

    test(
      'distinguishes pre-auth device-wide prefs, ambiguous legacy stores, and validly adoptable legacy stores',
      () async {
        // 1. Pre-auth device-wide prefs only -> StoreOwnershipEmpty.
        final emptyEnv = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(emptyEnv.dispose);
        {
          final rawDb = LocalDatabase(NativeDatabase(emptyEnv.dbFile));
          addTearDown(rawDb.close);
          for (final key in deviceWidePreferenceKeys) {
            await rawDb
                .into(rawDb.localPreferences)
                .insertOnConflictUpdate(
                  LocalPreferencesCompanion.insert(
                    preferenceKey: key,
                    valueCiphertext: Uint8List.fromList(utf8.encode('1')),
                    valueVersion: 1,
                  ),
                );
          }
          expect(
            await inspectStoreOwnership(
              rawDb,
              expectedServerOrigin: Uri.parse('https://chat.example.test'),
            ),
            isA<StoreOwnershipEmpty>(),
          );
          await rawDb.close();
        }
        final runtimeEmpty = emptyEnv.createRuntime();
        final openEmpty = await runtimeEmpty.open();
        expect(openEmpty, isA<Success<LocalDatabase>>());
        expect(emptyEnv.storage.destroys, 0);
        final openedEmptyDb = (openEmpty as Success<LocalDatabase>).value;
        final prefs = await openedEmptyDb
            .select(openedEmptyDb.localPreferences)
            .get();
        expect(
          prefs.map((row) => row.preferenceKey).toSet(),
          deviceWidePreferenceKeys,
        );

        // 2. Populated legacy store with identity + matching login_hint only:
        // mutable login_hint must NEVER prove ownership.
        final hintOnlyEnv = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(hintOnlyEnv.dispose);
        {
          final rawDb = LocalDatabase(NativeDatabase(hintOnlyEnv.dbFile));
          addTearDown(rawDb.close);
          await _writeUnboundLegacyAccountIdentity(rawDb);
          await _writeUnboundLoginHint(
            rawDb,
            username: 'alice',
            deviceId: _deviceA1,
          );
          await _writeUnboundMessage(rawDb, 'conv-ambig', 'msg-ambig');
          expect(
            await inspectStoreOwnership(
              rawDb,
              expectedServerOrigin: Uri.parse('https://chat.example.test'),
            ),
            isA<StoreOwnershipAmbiguous>(),
          );
          await rawDb.close();
        }
        final runtimeHintOnly = hintOnlyEnv.createRuntime();
        final bootstrapHintOnly = ProtectedStorageBootstrapAdapter(
          runtimeHintOnly,
        );
        final discoveryHintOnly = await bootstrapHintOnly.discoverLocalState();
        expect(discoveryHintOnly, isA<LocalStateDiscovered>());
        expect(
          (discoveryHintOnly as LocalStateDiscovered).localState.identity,
          LocalIdentityState.absent,
        );
        expect(hintOnlyEnv.storage.destroys, 1);
        expect(
          await hintOnlyEnv.createRuntime().readLastUnexpectedWipe(),
          UnexpectedStorageWipeCode.ambiguousLegacyEvidence,
        );

        // 3. Conflicting legacy store (session says userA, IdentityKeyPackage says userB).
        final conflictEnv = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(conflictEnv.dispose);
        {
          final rawDb = LocalDatabase(NativeDatabase(conflictEnv.dbFile));
          addTearDown(rawDb.close);
          await _writeUnboundSession(
            rawDb,
            userId: _userA,
            deviceId: _deviceA1,
          );
          await _writeUnboundIdentitySecret(rawDb, userId: _userB);
          expect(
            await inspectStoreOwnership(
              rawDb,
              expectedServerOrigin: Uri.parse('https://chat.example.test'),
            ),
            isA<StoreOwnershipAmbiguous>(),
          );
          await rawDb.close();
        }
        final runtimeConflict = conflictEnv.createRuntime();
        final conflictOpen = await runtimeConflict.open();
        expect(conflictOpen, isA<FailureResult<LocalDatabase>>());
        expect(conflictEnv.storage.destroys, 1);

        // 4. Consistent cryptographic + session legacy evidence -> safely adopted.
        final validLegacyEnv = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(validLegacyEnv.dispose);
        {
          final rawDb = LocalDatabase(NativeDatabase(validLegacyEnv.dbFile));
          addTearDown(rawDb.close);
          await _writeUnboundLegacyAccountIdentity(rawDb);
          await _writeUnboundSession(
            rawDb,
            userId: _userA,
            deviceId: _deviceA1,
          );
          await _writeUnboundIdentitySecret(rawDb, userId: _userA);
          await _writeUnboundMessage(rawDb, 'conv-legacy', 'msg-legacy');
          final inspection = await inspectStoreOwnership(
            rawDb,
            expectedServerOrigin: Uri.parse('https://chat.example.test'),
          );
          expect(inspection, isA<StoreOwnershipLegacyAdoptable>());
          final record = (inspection as StoreOwnershipLegacyAdoptable).record;
          expect(record.userId, _userA);
          expect(record.deviceId, _deviceA1);
          await rawDb.close();
        }
        final runtimeValid = validLegacyEnv.createRuntime();
        final openValid = await runtimeValid.open();
        expect(openValid, isA<Success<LocalDatabase>>());
        expect(validLegacyEnv.storage.destroys, 0);
        expect(runtimeValid.currentOwner?.userId, _userA);
        expect(runtimeValid.currentOwner?.deviceId, _deviceA1);
        final adoptedDb = (openValid as Success<LocalDatabase>).value;
        expect(
          (await adoptedDb.select(adoptedDb.messages).get()).map(
            (m) => m.messageId,
          ),
          ['msg-legacy'],
        );
      },
    );

    test(
      'offline restore succeeds only for verified owner and fails closed for ambiguous legacy store',
      () async {
        final verifiedEnv = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(verifiedEnv.dispose);
        final runtime = verifiedEnv.createRuntime();
        await _seedIdentityAndHistory(
          runtime,
          userId: _userA,
          deviceId: _deviceA1,
          conversationId: 'conv-offline',
          messageId: 'msg-offline',
        );
        final tokens = SecureSessionTokenAdapter(runtime);
        await tokens.replace(
          SessionTokens(
            accessToken: AccessToken(
              value: 'token-a',
              expiresAt: DateTime.utc(2027, 1, 1),
              scope: SessionScope.full,
              lifetime: const Duration(days: 30),
            ),
            userId: _userA,
            deviceId: _deviceA1,
            username: 'alice',
          ),
        );
        await runtime.close();

        final restarted = verifiedEnv.createRuntime();
        final restartedTokens = SecureSessionTokenAdapter(restarted);
        final offlineSession = CoordinatedAuthenticationSession(
          tokens: restartedTokens,
          coordinator: _ControllableTokenCoordinator(
            restartedTokens,
            onAccessToken: () async => const Result.failure(
              TransportFailure(TransportFailureKind.offline),
            ),
          ),
          runtime: restarted,
        );
        final ok = await offlineSession.restore();
        expect(ok, isA<Success<AccountSessionBoundary>>());
        final boundary = (ok as Success<AccountSessionBoundary>).value;
        expect(boundary.userId, _userA);
        expect(boundary.offline, isTrue);
        expect(boundary.securitySetupComplete, isTrue);

        // Conflicting legacy store must NEVER be granted offline access.
        final ambigEnv = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(ambigEnv.dispose);
        {
          final rawDb = LocalDatabase(NativeDatabase(ambigEnv.dbFile));
          addTearDown(rawDb.close);
          await _writeUnboundLegacyAccountIdentity(rawDb);
          await _writeUnboundSession(
            rawDb,
            userId: _userA,
            deviceId: _deviceA1,
          );
          await _writeUnboundIdentitySecret(rawDb, userId: _userB);
          await rawDb.close();
        }
        final ambigRuntime = ambigEnv.createRuntime();
        final ambigTokens = SecureSessionTokenAdapter(ambigRuntime);
        final ambigSession = CoordinatedAuthenticationSession(
          tokens: ambigTokens,
          coordinator: _ControllableTokenCoordinator(
            ambigTokens,
            onAccessToken: () async => const Result.failure(
              TransportFailure(TransportFailureKind.offline),
            ),
          ),
          runtime: ambigRuntime,
        );
        final rejected = await ambigSession.restore();
        expect(rejected, isA<FailureResult<AccountSessionBoundary>>());
        expect(
          (rejected as FailureResult<AccountSessionBoundary>).failure,
          const AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
        );
        expect(ambigEnv.storage.destroys, 1);
      },
    );

    test(
      'interrupted migration fails closed without publishing handle and preserves pre-upgrade schema version',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);

        // Create a real schema DB, then downgrade user_version to 24 and plant
        // an ABORT trigger on the schema-25 inbox_envelopes update step so
        // onUpgrade fails mid-migration and rolls back the transaction.
        final seedDb = LocalDatabase(NativeDatabase(env.dbFile));
        await seedDb.customSelect('SELECT 1').getSingle();
        await seedDb.close();

        final raw = sqlite.sqlite3.open(env.dbFile.path);
        try {
          raw.execute(
            'INSERT INTO inbox_envelopes (envelope_id, sequence, '
            'envelope_ciphertext, processing_state) '
            "VALUES ('env-1', 1, X'01', 5);",
          );
          raw.execute(
            'CREATE TRIGGER abort_migration_25 '
            'BEFORE UPDATE ON inbox_envelopes '
            'BEGIN '
            "SELECT RAISE(ABORT, 'simulated crash mid-migration'); "
            'END;',
          );
          raw.execute('PRAGMA user_version = 24;');
        } finally {
          raw.close();
        }

        final failingRuntime = env.createRuntime();

        final openResult = await failingRuntime.open();
        expect(openResult, isA<FailureResult<LocalDatabase>>());
        expect(
          (openResult as FailureResult<LocalDatabase>).failure,
          const StorageFailure(StorageFailureKind.migrationBlocked),
        );
        expect(failingRuntime.openedDatabase, isNull);
        expect(failingRuntime.currentOwner, isNull);

        final verify = sqlite.sqlite3.open(env.dbFile.path);
        final version = verify
            .select('PRAGMA user_version;')
            .single
            .values
            .single;
        verify.close();
        expect(version, 24);
      },
    );

    test(
      'in-flight open paused on key load or SQLite never publishes handle after generation change or wipe, and key loss wipes without deadlock',
      () async {
        // Part A: paused on loadOrCreateStorageKey while wipe() revokes generation.
        final keyGate = Completer<void>();
        final envKey = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(envKey.dispose);
        envKey.storage.beforeLoad = () => keyGate.future;

        final runtimeKey = envKey.createRuntime();
        final publishedKey = <StorageLifecycleEvent>[];
        final subKey = runtimeKey.lifecycleEvents.listen(publishedKey.add);
        addTearDown(subKey.cancel);

        final inflightKeyOpen = runtimeKey.open();
        await Future<void>.delayed(Duration.zero);

        final wipeFuture = runtimeKey.wipe(LocalWipeReason.logout);
        keyGate.complete();

        final keyOpenResult = await inflightKeyOpen;
        await wipeFuture;
        expect(keyOpenResult, isA<FailureResult<LocalDatabase>>());
        expect(
          (keyOpenResult as FailureResult<LocalDatabase>).failure,
          const CancellationFailure(
            CancellationFailureKind.lifecycleInterrupted,
          ),
        );
        expect(runtimeKey.openedDatabase, isNull);
        expect(publishedKey.whereType<StorageHandlePublished>(), isEmpty);

        // Part B: paused after SQLite opened (inside customSelect / inspection)
        // when generation advances -> final generation/owner check closes handle
        // and refuses to publish it.
        final sqliteGate = Completer<void>();
        final sqliteReached = Completer<void>();
        var interceptOnce = true;
        final runtimeSql = SecureLocalStorageRuntime(
          protectedStorage: _MemoryProtectedStorage(),
          cleanup: _MemoryCleanup(),
          executorFactory: (_) => NativeDatabase.memory().interceptWith(
            _CallbackQueryInterceptor(
              onSelect: (statement) async {
                if (interceptOnce && statement == 'SELECT 1') {
                  interceptOnce = false;
                  if (!sqliteReached.isCompleted) {
                    sqliteReached.complete();
                  }
                  await sqliteGate.future;
                }
              },
            ),
          ),
        );
        addTearDown(runtimeSql.close);
        final sqlEvents = <StorageLifecycleEvent>[];
        final subSql = runtimeSql.lifecycleEvents.listen(sqlEvents.add);
        addTearDown(subSql.cancel);

        final inflightSqlOpen = runtimeSql.open();
        await sqliteReached.future;
        final concurrentWipe = runtimeSql.wipe(LocalWipeReason.ownerChange);
        sqliteGate.complete();

        final sqlOpenResult = await inflightSqlOpen;
        await concurrentWipe;
        expect(sqlOpenResult, isA<FailureResult<LocalDatabase>>());
        expect(
          (sqlOpenResult as FailureResult<LocalDatabase>).failure,
          const CancellationFailure(
            CancellationFailureKind.lifecycleInterrupted,
          ),
        );
        expect(runtimeSql.openedDatabase, isNull);
        expect(
          sqlEvents.whereType<StorageHandlePublished>(),
          isEmpty,
          reason:
              'stale in-flight open must never publish handle after revocation',
        );

        // Part C: wrapping key loss & integrity failure inside open() wipe
        // safely without deadlocking on the serialized mutex.
        for (final failureCase in [
          PlatformStorageKeyStatus.wrappingKeyLost,
          PlatformStorageKeyStatus.integrityFailure,
        ]) {
          final faultEnv = await _createDiskEnv(
            serverOrigin: Uri.parse('https://chat.example.test'),
          );
          addTearDown(faultEnv.dispose);
          faultEnv.storage.nextStatus = failureCase;
          final faultRuntime = faultEnv.createRuntime();
          final result = await faultRuntime.open().timeout(
            const Duration(seconds: 3),
          );
          expect(result, isA<FailureResult<LocalDatabase>>());
          expect(
            (result as FailureResult<LocalDatabase>).failure,
            const SecurityFailure(SecurityFailureKind.integrityCheckFailed),
          );
          expect(faultEnv.storage.destroys, 1);
          expect(faultEnv.cleanup.erases, 1);
          expect(
            await faultEnv.createRuntime().readLastUnexpectedWipe(),
            failureCase == PlatformStorageKeyStatus.wrappingKeyLost
                ? UnexpectedStorageWipeCode.wrappingKeyLoss
                : UnexpectedStorageWipeCode.authenticatedStorageTamper,
          );

          // Runtime remains operational after recovery.
          faultEnv.storage.nextStatus = PlatformStorageKeyStatus.ready;
          final recovered = await faultRuntime.open();
          expect(recovered, isA<Success<LocalDatabase>>());
        }

        // Part D: SQLite LocalDatabaseIntegrityException during open() also
        // wipes without deadlocking.
        final integrityEnv = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(integrityEnv.dispose);
        var throwIntegrityOnce = true;
        final integrityRuntime = SecureLocalStorageRuntime(
          protectedStorage: integrityEnv.storage,
          cleanup: integrityEnv.cleanup,
          wipeJournal: integrityEnv.wipeJournal,
          unexpectedWipeJournal: integrityEnv.unexpectedWipeJournal,
          serverOrigin: Uri.parse('https://chat.example.test'),
          executorFactory: (_) =>
              NativeDatabase(integrityEnv.dbFile).interceptWith(
                _CallbackQueryInterceptor(
                  onSelect: (statement) async {
                    if (throwIntegrityOnce && statement == 'SELECT 1') {
                      throwIntegrityOnce = false;
                      throw const LocalDatabaseIntegrityException();
                    }
                  },
                ),
              ),
        );
        addTearDown(integrityRuntime.close);
        final integrityResult = await integrityRuntime.open().timeout(
          const Duration(seconds: 3),
        );
        expect(integrityResult, isA<FailureResult<LocalDatabase>>());
        expect(
          (integrityResult as FailureResult<LocalDatabase>).failure,
          const SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
        expect(integrityEnv.storage.destroys, 1);
        expect(integrityEnv.cleanup.erases, 1);
        expect(
          await integrityEnv.createRuntime().readLastUnexpectedWipe(),
          UnexpectedStorageWipeCode.authenticatedStorageTamper,
        );
        expect(await integrityRuntime.open(), isA<Success<LocalDatabase>>());
      },
    );

    test(
      'partial teardown leaves external pending-wipe marker, runs participant shutdown first, blocks access across restart, and completes on retry',
      () async {
        final env = await _createDiskEnv(
          serverOrigin: Uri.parse('https://chat.example.test'),
        );
        addTearDown(env.dispose);

        final callOrder = <String>[];
        final runtime = env.createRuntime();
        final participant = _RecordingTeardownParticipant(callOrder);
        runtime.addTeardownParticipant(participant);
        env.cleanup.onBeforeClear = () =>
            callOrder.add('clearVolatilePlaintext');
        env.storage.onBeforeDestroy = () => callOrder.add('destroyWrappingKey');
        env.cleanup.onBeforeErase = () {
          callOrder.add('erasePersistentArtifacts');
          throw const FileSystemException(
            'simulated crash during artifact erase',
          );
        };

        await _seedIdentityAndHistory(
          runtime,
          userId: _userA,
          deviceId: _deviceA1,
          conversationId: 'conv-teardown',
          messageId: 'msg-teardown',
        );

        await expectLater(
          runtime.wipe(LocalWipeReason.ownerChange),
          throwsA(isA<FileSystemException>()),
        );
        expect(callOrder, [
          'teardownParticipant:ownerChange',
          'clearVolatilePlaintext',
          'destroyWrappingKey',
          'erasePersistentArtifacts',
        ]);
        expect(runtime.isCleanupIncomplete, isTrue);
        expect(await runtime.hasPendingWipe(), isTrue);
        expect(await env.wipeJournal.read(), LocalWipeReason.ownerChange.name);
        expect(
          await runtime.open(),
          isA<FailureResult<LocalDatabase>>().having(
            (r) => r.failure,
            'failure',
            const StorageFailure(StorageFailureKind.unavailable),
          ),
        );

        // Simulated process restart with the same external pending-wipe marker.
        env.cleanup.onBeforeErase = null;
        final restarted = env.createRuntime();
        expect(await restarted.hasPendingWipe(), isTrue);
        expect(
          await restarted.open(),
          isA<FailureResult<LocalDatabase>>().having(
            (r) => r.failure,
            'failure',
            const StorageFailure(StorageFailureKind.unavailable),
          ),
        );

        final tokens = SecureSessionTokenAdapter(restarted);
        final session = CoordinatedAuthenticationSession(
          tokens: tokens,
          coordinator: _ControllableTokenCoordinator(tokens),
          runtime: restarted,
        );
        final restoreResult = await session.restore();
        expect(
          restoreResult,
          isA<FailureResult<AccountSessionBoundary>>().having(
            (r) => r.failure,
            'failure',
            const AuthenticationFailure(
              AuthenticationFailureKind.sessionExpired,
            ),
          ),
        );
        expect(await restarted.hasPendingWipe(), isFalse);
        expect(await env.wipeJournal.read(), isNull);
        expect(restarted.isCleanupIncomplete, isFalse);
        expect(env.cleanup.erases, 2);

        // Subsequent sign-in succeeds cleanly on the cleared store.
        expect(
          await session.acceptLogin(
            username: 'bob',
            grant: AccountSessionGrant(
              accessToken: 'token-bob',
              accessExpiresAt: DateTime.utc(2027, 1, 1),
              accessLifetime: const Duration(days: 30),
              userId: _userB,
              deviceId: _deviceB1,
              scope: AccountSessionScope.full,
            ),
            replacedKnownDevice: false,
          ),
          isA<Success<AccountSessionBoundary>>(),
        );
      },
    );
  });
}

Future<void> _seedIdentityAndHistory(
  SecureLocalStorageRuntime runtime, {
  required String userId,
  required String deviceId,
  required String conversationId,
  required String messageId,
}) async {
  final result = await runtime.runOwnedWrite<void>(
    userId: userId,
    deviceId: deviceId,
    bindIfEmpty: true,
    allowDeviceBindingUpdate: true,
    operation: (db) async {
      await _writeUnboundLegacyAccountIdentity(db);
      await _writeUnboundIdentitySecret(db, userId: userId);
      await _writeUnboundMessage(db, conversationId, messageId);
    },
  );
  expect(result, isA<Success<void>>());
}

Future<void> _writeUnboundLegacyAccountIdentity(LocalDatabase db) => db
    .into(db.accountIdentities)
    .insertOnConflictUpdate(
      AccountIdentitiesCompanion.insert(
        singletonId: const Value(1),
        verifiedPublicStateCiphertext: Uint8List.fromList([1, 2, 3]),
        recoveryStatus: 4,
      ),
    );

Future<void> _writeUnboundSession(
  LocalDatabase db, {
  required String userId,
  required String deviceId,
}) => db
    .into(db.accountSessions)
    .insertOnConflictUpdate(
      AccountSessionsCompanion.insert(
        singletonId: const Value(1),
        userIdCiphertext: Uint8List.fromList(utf8.encode(userId)),
        deviceIdCiphertext: Value(Uint8List.fromList(utf8.encode(deviceId))),
        scope: SessionScope.full.index,
        tokenMetadataCiphertext: Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'version': 1,
              'token': 'legacy-token',
              'lifetime': 2592000,
            }),
          ),
        ),
        serverProfileCiphertext: Uint8List.fromList(utf8.encode('alice')),
        expiresAt: Value(DateTime.utc(2027, 1, 1)),
      ),
    );

Future<void> _writeUnboundLoginHint(
  LocalDatabase db, {
  required String username,
  required String deviceId,
}) => db
    .into(db.localPreferences)
    .insertOnConflictUpdate(
      LocalPreferencesCompanion.insert(
        preferenceKey: loginHintPreferenceKey,
        valueCiphertext: Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'username': username,
              'device_id': deviceId,
            }),
          ),
        ),
        valueVersion: 1,
      ),
    );

Future<void> _writeUnboundIdentitySecret(
  LocalDatabase db, {
  required String userId,
}) => db
    .into(db.secureSecrets)
    .insertOnConflictUpdate(
      SecureSecretsCompanion.insert(
        secretId: 'account-cross-signing-state-v1',
        kind: 1,
        wrappedCiphertextOrOpaqueHandle: _buildIdentityPackageBytes(userId),
        formatVersion: 1,
      ),
    );

Future<void> _writeUnboundMessage(
  LocalDatabase db,
  String conversationId,
  String messageId,
) async {
  await db
      .into(db.conversations)
      .insertOnConflictUpdate(
        ConversationsCompanion.insert(
          conversationId: conversationId,
          kind: 0,
          listProjectionCiphertext: Uint8List.fromList([7, 8]),
          sortKey: 1,
        ),
      );
  await db
      .into(db.messages)
      .insertOnConflictUpdate(
        MessagesCompanion.insert(
          messageId: messageId,
          conversationId: conversationId,
          currentEventId: 'evt-$messageId',
          projectionCiphertext: Uint8List.fromList([9, 10]),
          status: 1,
          revision: 1,
          createdAt: DateTime.utc(2026, 12, 1),
        ),
      );
}

Future<void> _seedVersion2Store(
  LocalDatabase db,
  Uint8List nextState, {
  bool bound = true,
}) async {
  await _writeUnboundSession(db, userId: _userA, deviceId: _deviceA1);
  await _writeUnboundIdentitySecret(db, userId: _userA);
  await _writeUnboundLegacyAccountIdentity(db);
  await _writeUnboundMessage(db, 'chat', 'preserved');
  if (bound) {
    await writeStoreOwnership(
      db,
      const StoreOwnershipRecord(
        userId: _userA,
        deviceId: _deviceA1,
        serverOrigin: 'https://chat.example.test',
      ),
    );
  }
  await db.ensureUserAnchor(_userA);
  await db
      .into(db.devices)
      .insert(
        DevicesCompanion.insert(
          userId: _userA,
          deviceId: _deviceA1,
          publicBundle: Value(Uint8List(1)),
          revocationState: 0,
          bundleVersion: const Value(1),
        ),
      );
  await db
      .into(db.secureSecrets)
      .insert(
        SecureSecretsCompanion.insert(
          secretId: 'current-device-key-state-v1',
          kind: 0,
          wrappedCiphertextOrOpaqueHandle: Uint8List.fromList(
            ascii.encode('CPDVV001'),
          ),
          formatVersion: 1,
        ),
      );
  expect(
    await DriftPrekeyMaintenanceStore(db).persistNativeSummary(
      deviceId: _deviceA1,
      expectedStateRevision: 1,
      nextDeviceState: nextState,
      stateChanged: true,
      bundleVersion: 1,
      currentSignedPrekeyCreatedUnixDay: 123,
      erasedSignedPrekeys: const [],
    ),
    isA<Success<void>>(),
  );
}

Uint8List _uuidBytes(String uuid) {
  final hex = uuid.replaceAll('-', '');
  return Uint8List.fromList([
    for (var i = 0; i < 32; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
}

Uint8List _buildIdentityPackageBytes(String uuid) {
  final userBytes = _uuidBytes(uuid);
  final builder = BytesBuilder()
    ..add(utf8.encode('CPIDV001'))
    ..addByte(0) // flags: no recovery or backup payload
    ..add(userBytes)
    ..add(Uint8List(32)) // masterPub
    ..add(Uint8List(32)) // selfSigningPub
    ..add(Uint8List(32)) // userSigningPub
    ..add(Uint8List(64)) // masterSig
    ..add([0, 0]) // recoveryLength u16
    ..add([0, 0, 0, 0]) // backupLength u32
    ..add(Uint8List(96)); // trailing opaque private bytes
  return builder.toBytes();
}

Future<_DiskEnv> _createDiskEnv({required Uri serverOrigin}) async {
  final root = await Directory.systemTemp.createTemp('account_isolation_test_');
  return _DiskEnv(root: root, serverOrigin: serverOrigin);
}

final class _DiskEnv {
  _DiskEnv({required this.root, required this.serverOrigin})
    : dbFile = File('${root.path}/protected.db'),
      attachmentDir = Directory('${root.path}/secure_attachment_cache')
        ..createSync(recursive: true),
      wipeFile = File('${root.path}/pending_wipe_v1');

  final Directory root;
  final Uri serverOrigin;
  final File dbFile;
  final Directory attachmentDir;
  final File wipeFile;
  final _MemoryProtectedStorage storage = _MemoryProtectedStorage();
  late final _DiskCleanup cleanup = _DiskCleanup(
    dbFile: dbFile,
    attachmentDir: attachmentDir,
  );
  late final _FileWipeJournal wipeJournal = _FileWipeJournal(wipeFile);
  late final _FileUnexpectedWipeJournal unexpectedWipeJournal =
      _FileUnexpectedWipeJournal(File('${root.path}/unexpected_wipe_v1'));
  final List<SecureLocalStorageRuntime> _runtimes = [];

  SecureLocalStorageRuntime createRuntime({
    Uri? serverOrigin,
    DeviceOwnerInspector? inspector,
  }) {
    final runtime = SecureLocalStorageRuntime(
      protectedStorage: storage,
      inspectDeviceOwner: inspector,
      cleanup: cleanup,
      wipeJournal: wipeJournal,
      unexpectedWipeJournal: unexpectedWipeJournal,
      serverOrigin: serverOrigin ?? this.serverOrigin,
      executorFactory: (_) => NativeDatabase(dbFile),
    );
    _runtimes.add(runtime);
    return runtime;
  }

  Future<void> dispose() async {
    for (final runtime in _runtimes) {
      await runtime.close();
    }
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  }
}

final class _DiskCleanup implements LocalArtifactCleanupPort {
  _DiskCleanup({required this.dbFile, required this.attachmentDir});

  final File dbFile;
  final Directory attachmentDir;
  int erases = 0;
  void Function()? onBeforeClear;
  Future<void> Function()? onBeforeErase;

  @override
  Future<CleanupReport> cleanupBounded({required int maximumEntries}) async =>
      const CleanupReport(removedEntries: 0, hasMore: false);

  @override
  Future<void> clearVolatilePlaintext() async {
    onBeforeClear?.call();
  }

  @override
  Future<void> erasePersistentArtifacts() async {
    erases += 1;
    await onBeforeErase?.call();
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

final class _FileUnexpectedWipeJournal
    implements UnexpectedWipeDiagnosticJournal {
  _FileUnexpectedWipeJournal(this.file);

  final File file;
  bool failRead = false;
  bool failWrite = false;
  bool failClear = false;

  @override
  Future<UnexpectedStorageWipeCode> read() async {
    if (failRead) throw StateError('Diagnostic read failed');
    if (!file.existsSync()) return UnexpectedStorageWipeCode.none;
    return UnexpectedStorageWipeCode.values.byName(file.readAsStringSync());
  }

  @override
  Future<void> write(UnexpectedStorageWipeCode code) async {
    if (failWrite) throw StateError('Diagnostic write failed');
    file.writeAsStringSync(code.name, flush: true);
  }

  @override
  Future<void> clear() async {
    if (failClear) throw StateError('Diagnostic clear failed');
    if (file.existsSync()) file.deleteSync();
  }
}

final class _MemoryProtectedStorage implements PlatformProtectedStoragePort {
  int destroys = 0;
  PlatformStorageKeyStatus nextStatus = PlatformStorageKeyStatus.ready;
  Future<void> Function()? beforeLoad;
  void Function()? onBeforeDestroy;

  @override
  Future<void> destroyWrappingKey() async {
    onBeforeDestroy?.call();
    destroys += 1;
  }

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<PlatformStorageUnlock> loadOrCreateStorageKey() async {
    await beforeLoad?.call();
    final status = nextStatus;
    return PlatformStorageUnlock(
      status: status,
      protection: PlatformStorageProtection.software,
      databaseKey: status == PlatformStorageKeyStatus.ready
          ? Uint8List(32)
          : null,
    );
  }
}

final class _MemoryCleanup implements LocalArtifactCleanupPort {
  @override
  Future<CleanupReport> cleanupBounded({required int maximumEntries}) async =>
      const CleanupReport(removedEntries: 0, hasMore: false);

  @override
  Future<void> clearVolatilePlaintext() async {}

  @override
  Future<void> erasePersistentArtifacts() async {}
}

final class _RecordingTeardownParticipant
    implements StorageTeardownParticipant {
  _RecordingTeardownParticipant(this.calls);

  final List<String> calls;

  @override
  Future<void> onBeforeStorageTeardown(LocalWipeReason? reason) async {
    calls.add('teardownParticipant:${reason?.name ?? 'close'}');
  }
}

final class _ControllableTokenCoordinator implements AccessTokenCoordinator {
  _ControllableTokenCoordinator(this.tokens, {this.onAccessToken});

  final SessionTokenStore tokens;
  final Future<Result<AccessToken>> Function()? onAccessToken;

  @override
  Future<Result<AccessToken>> accessToken({bool forceRefresh = false}) async {
    if (onAccessToken case final handler?) {
      return handler();
    }
    final current = await tokens.read();
    if (current == null) {
      return const Result.failure(
        AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
      );
    }
    return Result.success(current.accessToken);
  }

  @override
  Future<void> handleRevocation() async {}

  @override
  Future<void> logout() async {
    await tokens.clear();
  }

  @override
  Future<Result<AccessToken>> recoverAfterUnauthorized(String rejectedToken) =>
      accessToken(forceRefresh: true);
}

final class _CallbackQueryInterceptor extends QueryInterceptor {
  _CallbackQueryInterceptor({this.onSelect});

  final Future<void> Function(String statement)? onSelect;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (onSelect != null) {
      await onSelect!(statement);
    }
    return super.runSelect(executor, statement, args);
  }
}
