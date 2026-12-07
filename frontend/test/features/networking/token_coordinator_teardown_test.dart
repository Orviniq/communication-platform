import 'dart:async';

import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/networking/application/ports/token_ports.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';
import 'package:communication_platform/features/networking/infrastructure/auth/token_coordinator.dart';
import 'package:flutter_test/flutter_test.dart';

/// Two teardowns that overlap are one teardown.
///
/// Erasing an account closes each socket of the account with `4003`, which the
/// gateway answers with `handleRevocation()`, and the erase itself then ends in
/// `logout()`. Both wipe the device and both tell the application the session
/// is over, so run together they wiped twice and terminated twice. The first
/// reason is the one the application is told.
void main() {
  late _GatedStore store;
  late _RecordingTermination termination;
  late TokenCoordinator coordinator;

  setUp(() {
    store = _GatedStore();
    termination = _RecordingTermination();
    coordinator = TokenCoordinator(
      store: store,
      renewExchange: const _NoRenewal(),
      terminationHandler: termination,
      timeSource: const _Clock(),
    );
  });

  test(
    'a revocation during a logout wipes once and ends as a logout',
    () async {
      store.gateNextClear();

      final logout = coordinator.logout();
      await store.clearEntered;
      final revocation = coordinator.handleRevocation();
      store.releaseClear();
      await Future.wait([logout, revocation]);

      expect(store.clears, 1);
      expect(termination.reasons, [SessionTerminationReason.logout]);
    },
  );

  test('a logout during a revocation wipes once and ends as revoked', () async {
    store.gateNextClear();

    final revocation = coordinator.handleRevocation();
    await store.clearEntered;
    final logout = coordinator.logout();
    store.releaseClear();
    await Future.wait([revocation, logout]);

    expect(store.clears, 1);
    expect(termination.reasons, [SessionTerminationReason.revoked]);
  });

  test('a teardown after the first has finished runs on its own', () async {
    await coordinator.handleRevocation();
    await coordinator.logout();

    expect(store.clears, 2);
    expect(termination.reasons, [
      SessionTerminationReason.revoked,
      SessionTerminationReason.logout,
    ]);
  });

  test(
    'simultaneous logout, renewal refusal, and revocation wipe once with one outcome',
    () async {
      final localStore = _MutableGatedStore(
        SessionTokens(
          accessToken: AccessToken(
            value: 'old-token',
            expiresAt: DateTime.utc(2026, 10, 17, 12, 1),
            scope: SessionScope.full,
          ),
        ),
      );
      final localTermination = _StatusRecordingTermination();
      final renewal = _ControlledRenewExchange();
      final localCoordinator = TokenCoordinator(
        store: localStore,
        renewExchange: renewal,
        terminationHandler: localTermination,
        timeSource: const _Clock(),
      );

      final access = localCoordinator.accessToken();
      await Future<void>.delayed(Duration.zero);
      localStore.gateNextClear();

      final logout = localCoordinator.logout();
      await localStore.clearEntered;
      final revocation = localCoordinator.handleRevocation();
      renewal.completer.complete(
        const Result.failure(BackendFailure(BackendFailureCode.tokenRevoked)),
      );
      localStore.releaseClear();
      await Future.wait([access, logout, revocation]);

      expect(localStore.clears, 1);
      expect(localStore.current, isNull);
      expect(localTermination.events, [
        (SessionTerminationReason.logout, false),
      ]);
    },
  );

  test(
    'in-flight renewal cannot write a late token after logout starts',
    () async {
      final localStore = _MutableGatedStore(
        SessionTokens(
          accessToken: AccessToken(
            value: 'old-token',
            expiresAt: DateTime.utc(2026, 10, 17, 12, 1),
            scope: SessionScope.full,
          ),
        ),
      );
      final localTermination = _StatusRecordingTermination();
      final renewal = _ControlledRenewExchange();
      final localCoordinator = TokenCoordinator(
        store: localStore,
        renewExchange: renewal,
        terminationHandler: localTermination,
        timeSource: const _Clock(),
      );

      final access = localCoordinator.accessToken();
      await Future<void>.delayed(Duration.zero);

      renewal.completer.complete(
        Result.success(
          SessionTokens(
            accessToken: AccessToken(
              value: 'late-token',
              expiresAt: DateTime.utc(2026, 10, 17, 13),
              scope: SessionScope.full,
            ),
          ),
        ),
      );
      // Gate the identity read inside _performRenewal if needed, and start logout
      // immediately so the write overlaps with logout.
      localStore.gateNextRead();
      final logout = localCoordinator.logout();
      await Future<void>.delayed(Duration.zero);
      localStore.releaseRead();
      final accessResult = await access;
      await logout;

      expect(accessResult, isA<FailureResult<AccessToken>>());
      expect(localStore.replacements, 0);
      expect(localStore.current, isNull);
      expect(localTermination.events, [
        (SessionTerminationReason.logout, false),
      ]);
    },
  );

  test('logout still clears and terminates when token read fails', () async {
    final failingStore = _FailingStore(failRead: true);
    final localTermination = _StatusRecordingTermination();
    final localCoordinator = TokenCoordinator(
      store: failingStore,
      renewExchange: const _NoRenewal(),
      terminationHandler: localTermination,
      timeSource: const _Clock(),
    );

    await localCoordinator.logout();

    expect(failingStore.clears, 1);
    expect(localTermination.events, [(SessionTerminationReason.logout, false)]);
  });

  test(
    'logout still invokes termination handler with failure flag when store clear fails',
    () async {
      final failingStore = _FailingStore(failClear: true);
      final localTermination = _StatusRecordingTermination();
      final localCoordinator = TokenCoordinator(
        store: failingStore,
        renewExchange: const _NoRenewal(),
        terminationHandler: localTermination,
        timeSource: const _Clock(),
      );

      await localCoordinator.logout();

      expect(failingStore.clears, 1);
      expect(localTermination.events, [
        (SessionTerminationReason.logout, true),
      ]);
    },
  );
}

final class _GatedStore implements SessionTokenStore {
  int clears = 0;
  Completer<void> _release = Completer<void>();
  Completer<void> _entered = Completer<void>();
  bool _gateNext = false;

  Future<void> get clearEntered => _entered.future;

  void gateNextClear() {
    _release = Completer<void>();
    _entered = Completer<void>();
    _gateNext = true;
  }

  void releaseClear() => _release.complete();

  @override
  Future<SessionTokens?> read() async => SessionTokens(
    accessToken: AccessToken(
      value: 'access-token-value',
      expiresAt: DateTime.utc(2100),
      scope: SessionScope.full,
    ),
  );

  @override
  Future<void> replace(SessionTokens tokens) async {}

  @override
  Future<void> clear() async {
    clears += 1;
    if (_gateNext) {
      _gateNext = false;
      _entered.complete();
      await _release.future;
    }
  }
}

final class _RecordingTermination implements SessionTerminationHandler {
  final List<SessionTerminationReason> reasons = [];

  @override
  Future<void> terminate(SessionTerminationReason reason) async =>
      reasons.add(reason);
}

final class _NoRenewal implements RenewTokenExchange {
  const _NoRenewal();

  @override
  Future<Result<SessionTokens>> renew() => throw StateError('no renewal here');
}

final class _Clock implements TimeSource {
  const _Clock();

  @override
  DateTime now() => DateTime.utc(2026, 10, 17, 12);
}

final class _StatusRecordingTermination
    implements SessionCleanupFailureAwareTerminationHandler {
  final List<(SessionTerminationReason, bool)> events = [];

  @override
  Future<void> terminate(SessionTerminationReason reason) =>
      terminateWithStatus(reason, localCleanupFailed: false);

  @override
  Future<void> terminateWithStatus(
    SessionTerminationReason reason, {
    required bool localCleanupFailed,
  }) async {
    events.add((reason, localCleanupFailed));
  }
}

final class _ControlledRenewExchange implements RenewTokenExchange {
  final Completer<Result<SessionTokens>> completer = Completer();

  @override
  Future<Result<SessionTokens>> renew() => completer.future;
}

final class _MutableGatedStore implements SessionTokenStore {
  _MutableGatedStore(this.current);

  SessionTokens? current;
  int clears = 0;
  int replacements = 0;
  Completer<void> _clearRelease = Completer<void>();
  Completer<void> _clearEntered = Completer<void>();
  bool _gateClear = false;
  Completer<void> _readRelease = Completer<void>();
  bool _gateRead = false;

  Future<void> get clearEntered => _clearEntered.future;

  void gateNextClear() {
    _clearRelease = Completer<void>();
    _clearEntered = Completer<void>();
    _gateClear = true;
  }

  void releaseClear() => _clearRelease.complete();

  void gateNextRead() {
    _readRelease = Completer<void>();
    _gateRead = true;
  }

  void releaseRead() {
    if (!_readRelease.isCompleted) {
      _readRelease.complete();
    }
  }

  @override
  Future<SessionTokens?> read() async {
    if (_gateRead) {
      _gateRead = false;
      await _readRelease.future;
    }
    return current;
  }

  @override
  Future<void> replace(SessionTokens tokens) async {
    current = tokens;
    replacements += 1;
  }

  @override
  Future<void> clear() async {
    clears += 1;
    current = null;
    if (_gateClear) {
      _gateClear = false;
      _clearEntered.complete();
      await _clearRelease.future;
    }
  }
}

final class _FailingStore implements SessionTokenStore {
  _FailingStore({this.failRead = false, this.failClear = false});

  final bool failRead;
  final bool failClear;
  int clears = 0;

  @override
  Future<SessionTokens?> read() async {
    if (failRead) {
      throw StateError('read failed');
    }
    return SessionTokens(
      accessToken: AccessToken(
        value: 'token',
        expiresAt: DateTime.utc(2100),
        scope: SessionScope.full,
      ),
    );
  }

  @override
  Future<void> replace(SessionTokens tokens) async {}

  @override
  Future<void> clear() async {
    clears += 1;
    if (failClear) {
      throw StateError('clear failed');
    }
  }
}
