import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';

abstract interface class AccountAuthenticationRepository implements Port {
  Future<Result<AccountRegistration>> register({
    required String username,
    required String password,
  });

  Future<Result<AccountSessionGrant>> login({
    required String username,
    required String password,
    String? deviceId,
  });

  /// `DELETE /api/v1/me`, the one irreversible route this API has.
  ///
  /// The password is an argument because a session token lives thirty days and
  /// nothing detects its theft, so the irreversible act asks for the secret a
  /// stolen token does not carry. It reaches the request body and is retained
  /// nowhere: not stored, not cached, not logged.
  Future<Result<void>> eraseAccount({
    required String password,
    required String accessToken,
    required void Function() onResponseLost,
  });
}

abstract interface class AuthenticationSessionPort implements Port {
  Future<LoginHint> readLoginHint();

  Future<Result<AccountSessionBoundary>> acceptLogin({
    required String username,
    required AccountSessionGrant grant,
    required bool replacedKnownDevice,
  });

  Future<Result<AccountSessionBoundary>> restore();

  Future<void> logout();

  Future<AccountErasureSession?> captureErasureSession();

  bool isCurrentErasureSession(AccountErasureSession session);

  Future<Result<void>> finishErasure(AccountErasureStatus status);
}

enum AuthenticationTermination { logout, revoked, expired }

final class AuthenticationTerminationEvent {
  const AuthenticationTerminationEvent({
    required this.termination,
    this.localCleanupFailed = false,
  });

  final AuthenticationTermination termination;
  final bool localCleanupFailed;
}

abstract interface class AuthenticationLifecyclePort implements Port {
  Stream<AuthenticationTermination> get terminations;

  Stream<AuthenticationTerminationEvent> get terminationEvents;
}

abstract interface class ErasureCleanupStatePort implements Port {
  Future<AccountErasureStatus?> pendingErasureCleanup();
}

abstract interface class LocalCleanupRetryPort implements Port {
  Future<Result<void>> retryLocalCleanup();
}

abstract interface class NewAccountEnrollmentMarkerPort implements Port {
  Future<Result<void>> markNewAccount({required String userId});
}
