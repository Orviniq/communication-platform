import 'dart:async';

import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/application/ports/authentication_ports.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';
import 'package:communication_platform/features/authentication/infrastructure/secure_session_token_adapter.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/networking/application/ports/token_ports.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';

final class AuthenticationLifecycleBus implements AuthenticationLifecyclePort {
  final StreamController<AuthenticationTermination> _controller =
      StreamController<AuthenticationTermination>.broadcast(sync: true);
  final StreamController<AuthenticationTerminationEvent> _eventsController =
      StreamController<AuthenticationTerminationEvent>.broadcast(sync: true);

  @override
  Stream<AuthenticationTermination> get terminations => _controller.stream;

  @override
  Stream<AuthenticationTerminationEvent> get terminationEvents =>
      _eventsController.stream;

  void emit(
    AuthenticationTermination termination, {
    bool localCleanupFailed = false,
  }) {
    if (!_controller.isClosed) {
      _controller.add(termination);
    }
    if (!_eventsController.isClosed) {
      _eventsController.add(
        AuthenticationTerminationEvent(
          termination: termination,
          localCleanupFailed: localCleanupFailed,
        ),
      );
    }
  }

  Future<void> close() =>
      Future.wait([_controller.close(), _eventsController.close()]);
}

final class LocalAuthenticationTerminationHandler
    implements SessionCleanupFailureAwareTerminationHandler {
  const LocalAuthenticationTerminationHandler({
    required this.runtime,
    required this.lifecycle,
  });

  final SecureLocalStorageRuntime runtime;
  final AuthenticationLifecycleBus lifecycle;

  @override
  Future<void> terminate(SessionTerminationReason reason) =>
      terminateWithStatus(reason, localCleanupFailed: false);

  @override
  Future<void> terminateWithStatus(
    SessionTerminationReason reason, {
    required bool localCleanupFailed,
  }) async {
    var wipeFailed = false;
    switch (reason) {
      case SessionTerminationReason.logout:
        try {
          await runtime.wipeForLogout();
        } on Object {
          wipeFailed = true;
        }
        lifecycle.emit(
          AuthenticationTermination.logout,
          localCleanupFailed: localCleanupFailed || wipeFailed,
        );
      case SessionTerminationReason.revoked:
        try {
          await runtime.wipeForRemoteRevocation();
        } on Object {
          wipeFailed = true;
        }
        lifecycle.emit(
          AuthenticationTermination.revoked,
          localCleanupFailed: localCleanupFailed || wipeFailed,
        );
      case SessionTerminationReason.expired:
        try {
          await runtime.close();
        } on Object {
          wipeFailed = true;
        }
        lifecycle.emit(
          AuthenticationTermination.expired,
          localCleanupFailed: localCleanupFailed || wipeFailed,
        );
    }
  }
}

final class CoordinatedAuthenticationSession
    implements
        AuthenticationSessionPort,
        LocalCleanupRetryPort,
        ErasureCleanupStatePort {
  CoordinatedAuthenticationSession({
    required this.tokens,
    required this.coordinator,
    required this.runtime,
    this.lifecycle,
  });

  final SecureSessionTokenAdapter tokens;
  final AccessTokenCoordinator coordinator;
  final SecureLocalStorageRuntime runtime;
  final AuthenticationLifecycleBus? lifecycle;
  Object _sessionIdentity = Object();
  bool _acceptingLogin = false;
  bool _discardingLocalState = false;
  AccountErasureStatus? _pendingErasure;

  bool get isAcceptingOrDiscarding => _acceptingLogin || _discardingLocalState;

  @override
  Future<LoginHint> readLoginHint() async {
    if (await pendingErasureCleanup() != null) {
      return const LoginHint();
    }
    return tokens.readLoginHint();
  }

  @override
  Future<Result<AccountSessionBoundary>> acceptLogin({
    required String username,
    required AccountSessionGrant grant,
    required bool replacedKnownDevice,
  }) async {
    if (_acceptingLogin) {
      return const Result.failure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    }
    _acceptingLogin = true;
    try {
      if (await pendingErasureCleanup() != null) {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
      _sessionIdentity = Object();
      tokens.clearMemory();
      final prepared = await runtime.prepareForSession(
        userId: grant.userId,
        deviceId: grant.deviceId,
        isRegisterScope: grant.scope == AccountSessionScope.register,
        replacedKnownDevice: replacedKnownDevice,
        pendingNewAccountUserId: runtime.takePendingRegistrationUserId(
          grant.userId,
        ),
      );
      if (prepared case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final sessionTokens = SessionTokens(
        accessToken: AccessToken(
          value: grant.accessToken,
          expiresAt: grant.accessExpiresAt,
          scope: _networkScope(grant.scope),
          lifetime: grant.accessLifetime,
        ),
        userId: grant.userId,
        deviceId: grant.deviceId,
        username: username,
      );
      await tokens.replace(sessionTokens);
      if (grant.scope == AccountSessionScope.register) {
        await tokens.writeLoginHint(LoginHint(username: username));
      }
      return Result.success(
        AccountSessionBoundary(
          userId: grant.userId,
          deviceId: grant.deviceId,
          username: username,
          scope: grant.scope,
          offline: false,
          securitySetupComplete:
              grant.scope == AccountSessionScope.full &&
              await tokens.hasCompletedSecureSetup(
                expectedUserId: grant.userId,
              ),
        ),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    } finally {
      _acceptingLogin = false;
    }
  }

  @override
  Future<Result<AccountSessionBoundary>> restore() async {
    try {
      return await _restore();
    } on Object {
      // The restore screen has no button and no timeout, so a throw escaping
      // this method does not surface as an error: the caller starts it with
      // `unawaited`, the controller stays in `restoring` forever, and the
      // router holds the spinner over an application that is otherwise
      // reachable. Reporting the failure sends the user to sign-in, which they
      // can act on. `acceptLogin` above already fails closed the same way.
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<Result<AccountSessionBoundary>> _restore() async {
    if (await pendingErasureCleanup() != null) {
      tokens.blockForErasure();
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
    if (await runtime.hasPendingWipe()) {
      try {
        await runtime.completePendingWipe();
      } on Object {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
      tokens.clearMemory();
      return const Result.failure(
        AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
      );
    }
    final openResult = await runtime.open();
    if (openResult case FailureResult(failure: final failure)) {
      tokens.clearMemory();
      if (failure is SecurityFailure && !runtime.isCleanupIncomplete) {
        return const Result.failure(
          AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
        );
      }
      return Result.failure(
        failure is StorageFailure
            ? failure
            : const StorageFailure(StorageFailureKind.unavailable),
      );
    }
    final owner = runtime.currentOwner;
    final openGeneration = runtime.generation;
    final before = await tokens.read();
    if (owner == null ||
        before == null ||
        before.accessToken.scope != SessionScope.full ||
        before.userId == null ||
        before.deviceId == null ||
        !owner.matchesUser(before.userId!) ||
        (owner.deviceId != null && !owner.matchesDevice(before.deviceId))) {
      return const Result.failure(
        AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
      );
    }
    final result = await coordinator.accessToken();
    switch (result) {
      case Success():
        if (runtime.generation != openGeneration ||
            runtime.currentOwner == null ||
            !runtime.currentOwner!.matchesUser(before.userId!)) {
          return const Result.failure(
            AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
          );
        }
        final current = await tokens.read();
        if (current?.userId == null ||
            current?.deviceId == null ||
            !runtime.currentOwner!.matchesUser(current!.userId!)) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.malformedServerResponse),
          );
        }
        return Result.success(
          AccountSessionBoundary(
            userId: current.userId!,
            deviceId: current.deviceId,
            username: current.username,
            scope: AccountSessionScope.full,
            offline: false,
            securitySetupComplete: await tokens.hasCompletedSecureSetup(
              expectedUserId: current.userId,
            ),
          ),
        );
      case FailureResult(failure: final failure):
        if (failure is TransportFailure &&
            runtime.generation == openGeneration &&
            runtime.currentOwner != null &&
            runtime.currentOwner!.matchesUser(before.userId!) &&
            await tokens.hasUsableIdentity(expectedUserId: before.userId)) {
          return Result.success(
            AccountSessionBoundary(
              userId: before.userId!,
              deviceId: before.deviceId,
              username: before.username,
              scope: AccountSessionScope.full,
              offline: true,
              securitySetupComplete: await tokens.hasCompletedSecureSetup(
                expectedUserId: before.userId,
              ),
            ),
          );
        }
        return Result.failure(failure);
    }
  }

  @override
  Future<void> logout() {
    _sessionIdentity = Object();
    return coordinator.logout();
  }

  @override
  Future<AccountErasureSession?> captureErasureSession() async {
    final identity = _sessionIdentity;
    final current = await tokens.read();
    if (_acceptingLogin ||
        current == null ||
        current.accessToken.scope != SessionScope.full ||
        current.userId == null ||
        current.deviceId == null ||
        !identical(identity, _sessionIdentity)) {
      return null;
    }
    return AccountErasureSession(
      identity: (identity, current.userId, current.deviceId),
      accessToken: current.accessToken.value,
    );
  }

  @override
  bool isCurrentErasureSession(AccountErasureSession session) =>
      switch (session.identity) {
        (final Object epoch, String _, String _) =>
          !_acceptingLogin && identical(epoch, _sessionIdentity),
        _ => false,
      };

  @override
  Future<AccountErasureStatus?> pendingErasureCleanup() async {
    final pending = _pendingErasure;
    if (pending != null) {
      return pending;
    }
    final stored = await runtime.erasureCleanupJournal.read();
    return stored == null ? null : AccountErasureStatus.values.byName(stored);
  }

  @override
  Future<Result<void>> finishErasure(AccountErasureStatus status) async {
    _sessionIdentity = Object();
    _pendingErasure = status;
    tokens.blockForErasure();
    final result = await _finishLocalErasure(status, dropDurableToken: true);
    lifecycle?.emit(
      status == AccountErasureStatus.unknownAfterRevocation
          ? AuthenticationTermination.revoked
          : AuthenticationTermination.logout,
      localCleanupFailed: result is FailureResult<void>,
    );
    return result;
  }

  Future<Result<void>> _finishLocalErasure(
    AccountErasureStatus status, {
    required bool dropDurableToken,
  }) async {
    _discardingLocalState = true;
    try {
      final journal = runtime.erasureCleanupJournal;
      var recorded = false;
      try {
        // Record the obligation before waiting for any pending token write.
        // Sign-in and restoration check the journal before accepting a session.
        await journal.write(status.name);
        recorded = true;
      } on Object {
        // Continue destroying credentials even if recording the status fails.
      }

      Future<void> clean() async {
        if (dropDurableToken) {
          try {
            await tokens.clear();
          } on Object {
            // The key and database wipe below also removes the durable token.
          }
        }
        try {
          if (status == AccountErasureStatus.unknownAfterRevocation) {
            await runtime.wipeForRemoteRevocation();
          } else {
            await runtime.wipeForLogout();
          }
        } on Object {
          if (!recorded) {
            await journal.write(status.name);
          }
          rethrow;
        }
        await journal.clear();
      }

      try {
        final current = coordinator;
        if (current is LocalSessionDiscardCoordinator) {
          await (current as LocalSessionDiscardCoordinator)
              .discardSessionLocally(clean);
        } else {
          await clean();
        }
        _pendingErasure = null;
        tokens.allowAfterErasure();
        return const Result.success(null);
      } on Object {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
    } finally {
      _discardingLocalState = false;
    }
  }

  /// Terminates the local session after device self-revocation so memory
  /// tokens, transport generation, protected storage, and UI state tear down
  /// together.
  Future<void> cleanupAfterSelfRevocation() async {
    _sessionIdentity = Object();
    tokens.clearMemory();
    _discardingLocalState = true;
    try {
      Future<void> clean() async {
        var failed = false;
        try {
          await tokens.clear();
        } on Object {
          failed = true;
        }
        try {
          await runtime.wipeForSelfRevocation();
        } on Object {
          failed = true;
        }
        lifecycle?.emit(
          AuthenticationTermination.revoked,
          localCleanupFailed: failed,
        );
      }

      final current = coordinator;
      if (current is LocalSessionDiscardCoordinator) {
        await (current as LocalSessionDiscardCoordinator).discardSessionLocally(
          clean,
        );
      } else {
        await clean();
      }
    } finally {
      _discardingLocalState = false;
    }
  }

  @override
  Future<Result<void>> retryLocalCleanup() async {
    _discardingLocalState = true;
    try {
      try {
        if (await pendingErasureCleanup() case final status?) {
          _pendingErasure = status;
          tokens.blockForErasure();
          return _finishLocalErasure(status, dropDurableToken: false);
        }
      } on Object {
        return const Result.failure(
          StorageFailure(StorageFailureKind.unavailable),
        );
      }
      tokens.clearMemory();
      var failed = false;
      try {
        await tokens.clear();
      } on Object {
        failed = true;
      }
      try {
        await runtime.wipeForLogout();
      } on Object {
        failed = true;
      }
      return failed
          ? const Result.failure(StorageFailure(StorageFailureKind.unavailable))
          : const Result.success(null);
    } finally {
      _discardingLocalState = false;
    }
  }

  SessionScope _networkScope(AccountSessionScope scope) => switch (scope) {
    AccountSessionScope.register => SessionScope.register,
    AccountSessionScope.full => SessionScope.full,
  };
}
