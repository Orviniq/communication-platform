import 'package:communication_platform/core/application/use_case.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/application/ports/authentication_ports.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';

final class AuthenticationUseCases {
  const AuthenticationUseCases({
    required this.register,
    required this.login,
    required this.restore,
    required this.logout,
    required this.erase,
    required this.lifecycle,
    this.retryLocalCleanup,
  });

  final RegisterAccount register;
  final LoginAccount login;
  final RestoreAccountSession restore;
  final LogoutAccount logout;
  final EraseAccount erase;
  final AuthenticationLifecyclePort lifecycle;
  final RetryLocalCleanup? retryLocalCleanup;
}

final class RegisterAccountInput {
  const RegisterAccountInput({required this.username, required this.password});

  final String username;
  final String password;
}

final class LoginAccountInput {
  const LoginAccountInput({required this.username, required this.password});

  final String username;
  final String password;
}

final class EraseAccountInput {
  const EraseAccountInput({required this.password});

  final String password;
}

final class RegisterAccount
    implements UseCase<AccountRegistration, RegisterAccountInput> {
  const RegisterAccount(this.repository, {this.enrollmentMarker});

  final AccountAuthenticationRepository repository;
  final NewAccountEnrollmentMarkerPort? enrollmentMarker;

  Future<Result<AccountRegistration>> call({
    required String username,
    required String password,
  }) => execute(RegisterAccountInput(username: username, password: password));

  @override
  Future<Result<AccountRegistration>> execute(
    RegisterAccountInput input,
  ) async {
    final username = input.username;
    final password = input.password;
    final normalized = AuthenticationInputPolicy.normalizeUsername(username);
    if (!AuthenticationInputPolicy.isUsernameValid(normalized) ||
        !AuthenticationInputPolicy.isPasswordValid(password)) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final result = await repository.register(
      username: normalized,
      password: password,
    );
    if (result case Success(value: final registration)) {
      final marker = enrollmentMarker;
      if (marker != null) {
        final marked = await marker.markNewAccount(userId: registration.userId);
        if (marked case FailureResult(failure: final failure)) {
          return Result.failure(failure);
        }
      }
    }
    return result;
  }
}

final class LoginAccount
    implements UseCase<AccountSessionBoundary, LoginAccountInput> {
  const LoginAccount(this.repository, this.session);

  final AccountAuthenticationRepository repository;
  final AuthenticationSessionPort session;

  Future<Result<AccountSessionBoundary>> call({
    required String username,
    required String password,
  }) => execute(LoginAccountInput(username: username, password: password));

  @override
  Future<Result<AccountSessionBoundary>> execute(
    LoginAccountInput input,
  ) async {
    final username = input.username;
    final password = input.password;
    final normalized = AuthenticationInputPolicy.normalizeUsername(username);
    if (!AuthenticationInputPolicy.isUsernameValid(normalized) ||
        !AuthenticationInputPolicy.isPasswordValid(password)) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }

    final hint = await session.readLoginHint();
    final deviceId = hint.appliesTo(normalized) ? hint.deviceId : null;
    final result = await repository.login(
      username: normalized,
      password: password,
      deviceId: deviceId,
    );
    switch (result) {
      case FailureResult(failure: final failure):
        return Result.failure(failure);
      case Success(value: final grant):
        return session.acceptLogin(
          username: normalized,
          grant: grant,
          replacedKnownDevice:
              deviceId != null && grant.scope == AccountSessionScope.register,
        );
    }
  }
}

final class RestoreAccountSession
    implements UseCase<AccountSessionBoundary, NoInput> {
  const RestoreAccountSession(this.session);

  final AuthenticationSessionPort session;

  Future<Result<AccountSessionBoundary>> call() => session.restore();

  Future<AccountErasureStatus?> pendingErasureCleanup() async {
    final current = session;
    if (current is ErasureCleanupStatePort) {
      return (current as ErasureCleanupStatePort).pendingErasureCleanup();
    }
    return null;
  }

  @override
  Future<Result<AccountSessionBoundary>> execute(NoInput input) => call();
}

/// Makes one explicit erasure request with the current session's credential.
final class EraseAccount
    implements UseCase<AccountErasureOutcome, EraseAccountInput> {
  EraseAccount(this.repository, this.session);

  static const int attemptAllowance = 5;

  final AccountAuthenticationRepository repository;
  final AuthenticationSessionPort session;
  Object? _countingSession;
  Object? _lostResponseSession;
  int _wrongPasswords = 0;
  bool _submitting = false;

  Future<Result<AccountErasureOutcome>> call({
    required String password,
    void Function(AccountErasureStatus)? onEnding,
  }) async {
    if (password.isEmpty ||
        password.length > AuthenticationInputPolicy.maximumPasswordLength) {
      // Account passwords can predate the current password creation policy.
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    if (_submitting) {
      return const Result.failure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    }
    _submitting = true;
    try {
      return await _submit(password, onEnding);
    } finally {
      _submitting = false;
    }
  }

  @override
  Future<Result<AccountErasureOutcome>> execute(EraseAccountInput input) =>
      call(password: input.password);

  Future<Result<AccountErasureOutcome>> _submit(
    String password,
    void Function(AccountErasureStatus)? onEnding,
  ) async {
    final AccountErasureSession? captured;
    try {
      captured = await session.captureErasureSession();
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
    if (captured == null || !session.isCurrentErasureSession(captured)) {
      _resetAttempts();
      _countingSession = null;
      return const Result.failure(
        AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
      );
    }
    if (_countingSession != captured.identity) {
      _resetAttempts();
      _countingSession = captured.identity;
    }
    final explicitRetry = _lostResponseSession == captured.identity;
    var responseLost = false;
    final result = await repository.eraseAccount(
      password: password,
      accessToken: captured.accessToken,
      onResponseLost: () => responseLost = true,
    );
    if (!session.isCurrentErasureSession(captured)) {
      _resetAttempts();
      _countingSession = null;
      return const Result.failure(
        AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
      );
    }
    if (result case FailureResult(failure: TransportFailure())) {
      if (responseLost) {
        _lostResponseSession = captured.identity;
      }
      return Result.success(
        AccountErasureTransportFailed(responseLost: responseLost),
      );
    }
    _lostResponseSession = null;
    switch (result) {
      case Success():
        return _finish(AccountErasureStatus.confirmed, onEnding);
      case FailureResult(
        failure: BackendFailure(code: BackendFailureCode.tokenRevoked),
      ):
        return _finish(
          explicitRetry
              ? AccountErasureStatus.inferredFromRetry
              : AccountErasureStatus.unknownAfterRevocation,
          onEnding,
        );
      case FailureResult(
        failure: BackendFailure(code: BackendFailureCode.invalidCredentials),
      ):
        _wrongPasswords += 1;
        return Result.success(
          AccountErasurePasswordRejected(
            attemptsUsed: _wrongPasswords,
            attemptsAllowed: attemptAllowance,
          ),
        );
      case FailureResult(
        failure: BackendFailure(
          code: BackendFailureCode.throttled,
          retryAfter: final retryAfter,
        ),
      ):
        _wrongPasswords = 0;
        return Result.success(AccountErasureLocked(retryAfter: retryAfter));
      case FailureResult(failure: final failure):
        return Result.failure(failure);
    }
  }

  void _resetAttempts() {
    _lostResponseSession = null;
    _wrongPasswords = 0;
  }

  Future<Result<AccountErasureOutcome>> _finish(
    AccountErasureStatus status,
    void Function(AccountErasureStatus)? onEnding,
  ) async {
    _resetAttempts();
    var cleanupFailed = true;
    try {
      onEnding?.call(status);
    } finally {
      try {
        cleanupFailed =
            await session.finishErasure(status) is FailureResult<void>;
      } on Object {
        // The server outcome still stands if the local boundary throws.
      }
    }
    return Result.success(
      AccountErasureEnded(status, localCleanupFailed: cleanupFailed),
    );
  }
}

final class LogoutAccount implements UseCase<void, NoInput> {
  const LogoutAccount(this.session);

  final AuthenticationSessionPort session;

  Future<void> call() => session.logout();

  @override
  Future<Result<void>> execute(NoInput input) async {
    await call();
    return const Result.success(null);
  }
}

final class RetryLocalCleanup implements UseCase<void, NoInput> {
  const RetryLocalCleanup(this.session);

  final AuthenticationSessionPort session;

  Future<Result<void>> call({bool localOnly = false}) {
    if (session case final LocalCleanupRetryPort retryPort) {
      return retryPort.retryLocalCleanup();
    }
    if (localOnly) {
      return Future.value(
        const Result.failure(StorageFailure(StorageFailureKind.unavailable)),
      );
    }
    return _fallback();
  }

  Future<Result<void>> _fallback() async {
    try {
      await session.logout();
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> execute(NoInput input) => call();
}
