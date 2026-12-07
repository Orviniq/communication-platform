import 'dart:async';

import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/application/authentication_use_cases.dart';
import 'package:communication_platform/features/authentication/application/ports/authentication_ports.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';

/// One authenticated session, faked, for every screen test that needs the
/// application to be signed in without a server behind it.
///
/// Shared rather than repeated: the settings surfaces and the authentication
/// screens both need a composed `AuthenticationUseCases`, and two harnesses
/// would be two descriptions of the same contract that could drift apart.
final class AuthenticationHarness {
  AuthenticationHarness({
    Result<AccountSessionGrant>? loginResult,
    Result<AccountRegistration>? registrationResult,
    List<Result<void>> eraseResults = const [],
    bool offline = false,
  }) : repository = WidgetAuthenticationRepository(
         eraseResults: eraseResults,
         loginResult:
             loginResult ??
             Result.success(
               AccountSessionGrant(
                 accessToken: 'register-access',
                 accessExpiresAt: DateTime.utc(2026, 7, 28, 12),
                 accessLifetime: const Duration(minutes: 10),
                 userId: userId,
                 scope: AccountSessionScope.register,
               ),
             ),
         registrationResult:
             registrationResult ??
             const Result.success(AccountRegistration(userId: userId)),
       ),
       session = WidgetAuthenticationSession(offline: offline),
       lifecycle = WidgetLifecycle() {
    useCases = AuthenticationUseCases(
      register: RegisterAccount(repository),
      login: LoginAccount(repository, session),
      restore: RestoreAccountSession(session),
      logout: LogoutAccount(session),
      erase: EraseAccount(repository, session),
      lifecycle: lifecycle,
      retryLocalCleanup: RetryLocalCleanup(session),
    );
  }

  final WidgetAuthenticationRepository repository;
  final WidgetAuthenticationSession session;
  final WidgetLifecycle lifecycle;
  late final AuthenticationUseCases useCases;

  Future<void> close() => lifecycle.close();
}

const userId = '6f0c2f5e-8a41-4c9e-9a34-1f3d8f2b7c10';

final class WidgetAuthenticationRepository
    implements AccountAuthenticationRepository {
  WidgetAuthenticationRepository({
    required this.loginResult,
    required this.registrationResult,
    this.eraseResults = const [],
  });

  final Result<AccountSessionGrant> loginResult;
  final Result<AccountRegistration> registrationResult;

  /// The answers `DELETE /api/v1/me` gives, in order, one per call.
  ///
  /// A list rather than one value because the states worth testing are
  /// sequences: a wrong password is only interesting alongside the try after
  /// it. A call past the end answers `204`, so a test that cares about one
  /// refusal states one refusal and nothing else.
  final List<Result<void>> eraseResults;

  int loginCalls = 0;
  int registerCalls = 0;
  String? lastUsername;

  /// Every password this repository was handed, in order.
  ///
  /// Recorded so a test can prove the typed password reached the request body
  /// — and, by being the only place it is recorded, that it reached nothing
  /// else.
  final List<String> erasePasswords = [];

  int get eraseCalls => erasePasswords.length;

  @override
  Future<Result<void>> eraseAccount({
    required String password,
    required String accessToken,
    required void Function() onResponseLost,
  }) async {
    final index = erasePasswords.length;
    erasePasswords.add(password);
    return index < eraseResults.length
        ? eraseResults[index]
        : const Result.success(null);
  }

  @override
  Future<Result<AccountSessionGrant>> login({
    required String username,
    required String password,
    String? deviceId,
  }) async {
    loginCalls += 1;
    lastUsername = username;
    return loginResult;
  }

  @override
  Future<Result<AccountRegistration>> register({
    required String username,
    required String password,
  }) async {
    registerCalls += 1;
    lastUsername = username;
    return registrationResult;
  }
}

final class WidgetAuthenticationSession
    implements AuthenticationSessionPort, LocalCleanupRetryPort {
  WidgetAuthenticationSession({this.offline = false});

  /// Whether the session it accepts opened without the server, as one that
  /// starts offline does (`AuthenticationRouteAccess.offlineFullScope`).
  final bool offline;

  @override
  Future<Result<AccountSessionBoundary>> acceptLogin({
    required String username,
    required AccountSessionGrant grant,
    required bool replacedKnownDevice,
  }) async => Result.success(
    AccountSessionBoundary(
      userId: grant.userId,
      deviceId: grant.deviceId,
      scope: grant.scope,
      offline: offline,
    ),
  );

  @override
  Future<LoginHint> readLoginHint() async => const LoginHint();

  @override
  Future<Result<AccountSessionBoundary>> restore() async =>
      const Result.failure(
        AuthenticationFailure(AuthenticationFailureKind.sessionExpired),
      );

  @override
  Future<void> logout() async {
    logouts += 1;
  }

  /// How many times the session was asked to end.
  int logouts = 0;

  @override
  Future<AccountErasureSession?> captureErasureSession() async =>
      AccountErasureSession(identity: this, accessToken: 'fixture-token');

  @override
  bool isCurrentErasureSession(AccountErasureSession session) =>
      identical(session.identity, this);

  @override
  Future<Result<void>> finishErasure(AccountErasureStatus status) async {
    erasureStatus = status;
    return const Result.success(null);
  }

  AccountErasureStatus? erasureStatus;
  bool get forgotErasedAccount =>
      erasureStatus == AccountErasureStatus.confirmed;

  @override
  Future<Result<void>> retryLocalCleanup() async => const Result.success(null);
}

final class WidgetLifecycle implements AuthenticationLifecyclePort {
  final StreamController<AuthenticationTermination> _controller =
      StreamController<AuthenticationTermination>.broadcast();
  final StreamController<AuthenticationTerminationEvent> _eventsController =
      StreamController<AuthenticationTerminationEvent>.broadcast(sync: true);

  @override
  Stream<AuthenticationTermination> get terminations => _controller.stream;

  @override
  Stream<AuthenticationTerminationEvent> get terminationEvents =>
      _eventsController.stream;

  Future<void> close() =>
      Future.wait([_controller.close(), _eventsController.close()]);
}
