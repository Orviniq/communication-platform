import 'dart:async';

import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/application/authentication_use_cases.dart';
import 'package:communication_platform/features/authentication/application/ports/authentication_ports.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum AuthenticationRouteAccess {
  dormant,
  signedOut,
  pendingActivation,
  registerScope,
  secureSetup,
  fullScope,
  offlineFullScope,
}

enum AuthenticationOperation { idle, restoring, login, register, logout, erase }

enum AuthenticationMessage {
  invalidCredentials,
  accountInactive,
  usernameTaken,
  rateLimited,
  offline,
  malformedResponse,
  invalidInput,
  sessionExpired,
  revoked,
  storageUnavailable,
  localCleanupFailed,
  erasureConfirmed,
  erasureInferred,
  erasureUnknown,
  erasureConfirmedCleanupFailed,
  erasureInferredCleanupFailed,
  erasureUnknownCleanupFailed,
  generic,
}

final class AuthenticationViewState {
  const AuthenticationViewState({
    required this.access,
    required this.operation,
    this.username,
    this.userId,
    this.deviceId,
    this.message,
    this.localCleanupFailed = false,
    this.erasureStatus,
  });

  const AuthenticationViewState.dormant()
    : access = AuthenticationRouteAccess.dormant,
      operation = AuthenticationOperation.idle,
      username = null,
      userId = null,
      deviceId = null,
      message = null,
      localCleanupFailed = false,
      erasureStatus = null;

  final AuthenticationRouteAccess access;
  final AuthenticationOperation operation;
  final String? username;
  final String? userId;
  final String? deviceId;
  final AuthenticationMessage? message;
  final bool localCleanupFailed;
  final AccountErasureStatus? erasureStatus;

  bool get isBusy => operation != AuthenticationOperation.idle;

  /// Whether this session is being taken down *now*, before the termination
  /// that announces it has been emitted.
  ///
  /// Both teardowns wipe protected storage and close the database ahead of that
  /// termination, so everything holding the database open has to stop on the
  /// intent rather than on the completion. They are one predicate rather than
  /// two comparisons at each call site, so a third teardown cannot be added
  /// and reach those guards without this answering for it.
  bool get isTearingDown =>
      operation == AuthenticationOperation.logout ||
      operation == AuthenticationOperation.erase;

  AuthenticationViewState copyWith({
    AuthenticationRouteAccess? access,
    AuthenticationOperation? operation,
    String? username,
    bool clearUsername = false,
    String? userId,
    bool clearUserId = false,
    AuthenticationMessage? message,
    bool clearMessage = false,
    bool? localCleanupFailed,
  }) => AuthenticationViewState(
    access: access ?? this.access,
    operation: operation ?? this.operation,
    username: clearUsername ? null : username ?? this.username,
    userId: clearUserId ? null : userId ?? this.userId,
    deviceId: clearUserId ? null : deviceId,
    message: clearMessage ? null : message ?? this.message,
    localCleanupFailed: localCleanupFailed ?? this.localCleanupFailed,
    erasureStatus: erasureStatus,
  );
}

final authenticationUseCasesProvider = Provider<AuthenticationUseCases>(
  (ref) => throw StateError('Authentication dependencies are not installed.'),
);

final authenticationControllerProvider =
    NotifierProvider<AuthenticationController, AuthenticationViewState>(
      AuthenticationController.new,
    );

/// An account scope follows the application-owned authentication controller.
final class SessionAuthenticationController extends AuthenticationController {
  SessionAuthenticationController(this.authority);
  final ProviderContainer authority;

  AuthenticationController get _controller =>
      authority.read(authenticationControllerProvider.notifier);

  @override
  AuthenticationViewState build() {
    final subscription = authority.listen(
      authenticationControllerProvider,
      (_, next) => state = next,
    );
    ref.onDispose(subscription.close);
    return subscription.read();
  }

  @override
  Future<void> enterSignedOut({String? rememberedUsername}) =>
      _controller.enterSignedOut(rememberedUsername: rememberedUsername);
  @override
  Future<void> restore() => _controller.restore();
  @override
  Future<Result<AccountSessionBoundary>> restoreSession() =>
      _controller.restoreSession();
  @override
  Future<bool> register({required String username, required String password}) =>
      _controller.register(username: username, password: password);
  @override
  Future<bool> login({required String username, required String password}) =>
      _controller.login(username: username, password: password);
  @override
  void returnToLogin() => _controller.returnToLogin();
  @override
  Future<void> logout() => _controller.logout();
  @override
  Future<void> retryLocalCleanup() => _controller.retryLocalCleanup();
  @override
  Future<AccountErasureOutcome?> erase({required String password}) =>
      _controller.erase(password: password);
  @override
  void secureSetupCompleted() => _controller.secureSetupCompleted();
}

base class AuthenticationController extends Notifier<AuthenticationViewState> {
  StreamSubscription<AuthenticationTerminationEvent>? _terminationSubscription;
  bool _restorationStarted = false;
  bool _terminatedDuringLogout = false;

  AuthenticationUseCases get _useCases =>
      ref.read(authenticationUseCasesProvider);

  @override
  AuthenticationViewState build() {
    _terminationSubscription = _useCases.lifecycle.terminationEvents.listen(
      _onTerminationEvent,
    );
    ref.onDispose(() => _terminationSubscription?.cancel());
    return const AuthenticationViewState.dormant();
  }

  Future<void> enterSignedOut({String? rememberedUsername}) async {
    if (state.access != AuthenticationRouteAccess.dormant || state.isBusy) {
      return;
    }
    state = AuthenticationViewState(
      access: AuthenticationRouteAccess.signedOut,
      operation: AuthenticationOperation.restoring,
      username: rememberedUsername,
    );
    if (!await _showPendingErasure() && ref.mounted) {
      state = state.copyWith(operation: AuthenticationOperation.idle);
    }
  }

  Future<bool> _showPendingErasure() async {
    try {
      final pending = await _useCases.restore.pendingErasureCleanup();
      if (pending == null) {
        return false;
      }
      if (ref.mounted) {
        _showErasure(pending, cleanupFailed: true);
      }
    } on Object {
      if (ref.mounted) {
        state = const AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
          localCleanupFailed: true,
          message: AuthenticationMessage.storageUnavailable,
        );
      }
    }
    return true;
  }

  Future<void> restore() async {
    await restoreSession();
  }

  /// Return the same result that establishes this container's authority.
  Future<Result<AccountSessionBoundary>> restoreSession() async {
    const interrupted = Result<AccountSessionBoundary>.failure(
      CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
    );
    if (_restorationStarted) return interrupted;
    _restorationStarted = true;
    state = state.copyWith(
      operation: AuthenticationOperation.restoring,
      clearMessage: true,
    );
    if (await _showPendingErasure() || !ref.mounted) {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
    if (state.operation != AuthenticationOperation.restoring) {
      return interrupted;
    }
    final result = await _useCases.restore();
    if (!ref.mounted || state.operation != AuthenticationOperation.restoring) {
      return interrupted;
    }
    switch (result) {
      case Success(value: final boundary):
        _applyBoundary(boundary);
      case FailureResult(failure: final failure):
        state = AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
          username: state.username,
          message: _messageFor(failure),
        );
    }
    return result;
  }

  Future<bool> register({
    required String username,
    required String password,
  }) async {
    if (state.access == AuthenticationRouteAccess.dormant) {
      await enterSignedOut();
    }
    if (!ref.mounted || state.isBusy || state.localCleanupFailed) {
      return false;
    }
    final normalized = AuthenticationInputPolicy.normalizeUsername(username);
    state = AuthenticationViewState(
      access: AuthenticationRouteAccess.signedOut,
      operation: AuthenticationOperation.register,
      username: normalized,
    );
    final result = await _useCases.register(
      username: normalized,
      password: password,
    );
    switch (result) {
      case Success():
        state = AuthenticationViewState(
          access: AuthenticationRouteAccess.pendingActivation,
          operation: AuthenticationOperation.idle,
          username: normalized,
        );
        return true;
      case FailureResult(failure: final failure):
        state = AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
          username: normalized,
          message: _messageFor(failure),
        );
        return false;
    }
  }

  Future<bool> login({
    required String username,
    required String password,
  }) async {
    if (state.access == AuthenticationRouteAccess.dormant) {
      await enterSignedOut();
    }
    if (!ref.mounted || state.isBusy || state.localCleanupFailed) {
      return false;
    }
    final normalized = AuthenticationInputPolicy.normalizeUsername(username);
    state = AuthenticationViewState(
      access: AuthenticationRouteAccess.signedOut,
      operation: AuthenticationOperation.login,
      username: normalized,
    );
    final result = await _useCases.login(
      username: normalized,
      password: password,
    );
    switch (result) {
      case Success(value: final boundary):
        _applyBoundary(boundary);
        return true;
      case FailureResult(failure: final failure):
        if (failure is BackendFailure &&
            failure.code == BackendFailureCode.accountInactive) {
          state = AuthenticationViewState(
            access: AuthenticationRouteAccess.pendingActivation,
            operation: AuthenticationOperation.idle,
            username: normalized,
            message: AuthenticationMessage.accountInactive,
          );
        } else {
          state = AuthenticationViewState(
            access: AuthenticationRouteAccess.signedOut,
            operation: AuthenticationOperation.idle,
            username: normalized,
            message: _messageFor(failure),
          );
        }
        return false;
    }
  }

  void returnToLogin() {
    if (state.isBusy || state.localCleanupFailed) {
      return;
    }
    state = AuthenticationViewState(
      access: AuthenticationRouteAccess.signedOut,
      operation: AuthenticationOperation.idle,
      username: state.username,
    );
  }

  Future<void> logout() async {
    if (state.isBusy) {
      return;
    }
    state = state.copyWith(
      operation: AuthenticationOperation.logout,
      clearMessage: true,
    );
    _terminatedDuringLogout = false;
    try {
      await _useCases.logout();
    } on Object {
      if (!_terminatedDuringLogout) {
        state = const AuthenticationViewState(
          access: AuthenticationRouteAccess.signedOut,
          operation: AuthenticationOperation.idle,
          localCleanupFailed: true,
          message: AuthenticationMessage.localCleanupFailed,
        );
      }
      return;
    }
    if (!_terminatedDuringLogout) {
      state = const AuthenticationViewState(
        access: AuthenticationRouteAccess.signedOut,
        operation: AuthenticationOperation.idle,
      );
    }
  }

  Future<void> retryLocalCleanup() async {
    if (state.isBusy || !state.localCleanupFailed) {
      return;
    }
    final erasure = state.erasureStatus;
    state = state.copyWith(operation: AuthenticationOperation.logout);
    final retry =
        _useCases.retryLocalCleanup ??
        RetryLocalCleanup(_useCases.logout.session);
    var cleanupFailed = true;
    try {
      cleanupFailed =
          await retry(localOnly: erasure != null) is FailureResult<void>;
    } on Object {
      // Keep the retry available if an implementation throws.
    }
    if (!ref.mounted) {
      return;
    }
    if (erasure != null) {
      _showErasure(erasure, cleanupFailed: cleanupFailed);
      return;
    }
    state = AuthenticationViewState(
      access: AuthenticationRouteAccess.signedOut,
      operation: AuthenticationOperation.idle,
      localCleanupFailed: cleanupFailed,
      message: cleanupFailed ? AuthenticationMessage.localCleanupFailed : null,
    );
  }

  Future<AccountErasureOutcome?> erase({required String password}) async {
    if (state.isBusy ||
        (state.access != AuthenticationRouteAccess.fullScope &&
            state.access != AuthenticationRouteAccess.offlineFullScope)) {
      return null;
    }
    state = state.copyWith(
      operation: AuthenticationOperation.erase,
      clearMessage: true,
    );
    try {
      final result = await _useCases.erase(
        password: password,
        onEnding: (status) {
          if (ref.mounted) {
            _showErasure(status, cleaning: true);
          }
        },
      );
      if (!ref.mounted) {
        return null;
      }
      switch (result) {
        case Success(value: final AccountErasureEnded outcome):
          _showErasure(
            outcome.status,
            cleanupFailed: outcome.localCleanupFailed,
          );
          return outcome;
        case Success(value: final outcome):
          return outcome;
        case FailureResult(failure: final failure):
          state = state.copyWith(message: _messageFor(failure));
          return null;
      }
    } on Object {
      if (ref.mounted) {
        if (state.erasureStatus case final status?) {
          _showErasure(status, cleanupFailed: true);
        } else {
          state = state.copyWith(message: AuthenticationMessage.generic);
        }
      }
      return null;
    } finally {
      if (ref.mounted && state.operation == AuthenticationOperation.erase) {
        state = state.copyWith(operation: AuthenticationOperation.idle);
      }
    }
  }

  void _showErasure(
    AccountErasureStatus status, {
    bool cleaning = false,
    bool cleanupFailed = false,
  }) {
    state = AuthenticationViewState(
      access: AuthenticationRouteAccess.signedOut,
      operation: cleaning
          ? AuthenticationOperation.erase
          : AuthenticationOperation.idle,
      erasureStatus: status,
      localCleanupFailed: cleanupFailed,
      message: switch ((status, cleanupFailed)) {
        (AccountErasureStatus.confirmed, false) =>
          AuthenticationMessage.erasureConfirmed,
        (AccountErasureStatus.inferredFromRetry, false) =>
          AuthenticationMessage.erasureInferred,
        (AccountErasureStatus.unknownAfterRevocation, false) =>
          AuthenticationMessage.erasureUnknown,
        (AccountErasureStatus.confirmed, true) =>
          AuthenticationMessage.erasureConfirmedCleanupFailed,
        (AccountErasureStatus.inferredFromRetry, true) =>
          AuthenticationMessage.erasureInferredCleanupFailed,
        (AccountErasureStatus.unknownAfterRevocation, true) =>
          AuthenticationMessage.erasureUnknownCleanupFailed,
      },
    );
  }

  void secureSetupCompleted() {
    if (state.access != AuthenticationRouteAccess.registerScope &&
        state.access != AuthenticationRouteAccess.secureSetup) {
      return;
    }
    state = state.copyWith(
      access: AuthenticationRouteAccess.fullScope,
      operation: AuthenticationOperation.idle,
      clearMessage: true,
    );
  }

  void _applyBoundary(AccountSessionBoundary boundary) {
    state = AuthenticationViewState(
      access: switch (boundary.scope) {
        AccountSessionScope.register => AuthenticationRouteAccess.registerScope,
        AccountSessionScope.full when !boundary.securitySetupComplete =>
          AuthenticationRouteAccess.secureSetup,
        AccountSessionScope.full when boundary.offline =>
          AuthenticationRouteAccess.offlineFullScope,
        AccountSessionScope.full => AuthenticationRouteAccess.fullScope,
      },
      operation: AuthenticationOperation.idle,
      // A restored session has no form behind it: the stored session is the
      // only place the name comes from. After a sign-in the form's name is
      // already here, and the session holds the same one.
      username: boundary.username ?? state.username,
      userId: boundary.userId,
      deviceId: boundary.deviceId,
    );
  }

  void _onTerminationEvent(AuthenticationTerminationEvent event) {
    _terminatedDuringLogout = true;
    if (state.operation == AuthenticationOperation.erase &&
        state.erasureStatus != null) {
      return;
    }
    final cleanupFailed = event.localCleanupFailed;
    state = AuthenticationViewState(
      access: AuthenticationRouteAccess.signedOut,
      operation: state.operation == AuthenticationOperation.erase
          ? AuthenticationOperation.erase
          : AuthenticationOperation.idle,
      username:
          event.termination == AuthenticationTermination.logout || cleanupFailed
          ? null
          : state.username,
      userId: null,
      localCleanupFailed: cleanupFailed,
      message: cleanupFailed
          ? AuthenticationMessage.localCleanupFailed
          : switch (event.termination) {
              AuthenticationTermination.logout => null,
              AuthenticationTermination.revoked =>
                AuthenticationMessage.revoked,
              AuthenticationTermination.expired =>
                AuthenticationMessage.sessionExpired,
            },
    );
  }

  AuthenticationMessage _messageFor(Failure failure) => switch (failure) {
    BackendFailure(code: BackendFailureCode.invalidCredentials) =>
      AuthenticationMessage.invalidCredentials,
    BackendFailure(code: BackendFailureCode.accountInactive) =>
      AuthenticationMessage.accountInactive,
    BackendFailure(code: BackendFailureCode.usernameTaken) =>
      AuthenticationMessage.usernameTaken,
    BackendFailure(code: BackendFailureCode.throttled) =>
      AuthenticationMessage.rateLimited,
    BackendFailure(code: BackendFailureCode.tokenRevoked) =>
      AuthenticationMessage.revoked,
    BackendFailure(code: BackendFailureCode.invalidToken) =>
      AuthenticationMessage.sessionExpired,
    TransportFailure() => AuthenticationMessage.offline,
    SecurityFailure(kind: SecurityFailureKind.malformedServerResponse) =>
      AuthenticationMessage.malformedResponse,
    ValidationFailure() => AuthenticationMessage.invalidInput,
    StorageFailure() => AuthenticationMessage.storageUnavailable,
    AuthenticationFailure() => AuthenticationMessage.sessionExpired,
    _ => AuthenticationMessage.generic,
  };
}
