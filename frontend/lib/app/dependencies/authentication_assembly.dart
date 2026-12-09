import 'dart:async';

import 'package:communication_platform/app/dependencies/networking_foundation.dart';
import 'package:communication_platform/core/application/ports/enrollment_crypto_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/features/authentication/application/authentication_use_cases.dart';
import 'package:communication_platform/features/authentication/application/ports/authentication_ports.dart';
import 'package:communication_platform/features/authentication/infrastructure/coordinated_authentication_session.dart';
import 'package:communication_platform/features/authentication/infrastructure/dio_account_authentication_repository.dart';
import 'package:communication_platform/features/authentication/infrastructure/secure_session_token_adapter.dart';
import 'package:communication_platform/features/devices/application/device_enrollment_coordinator.dart';
import 'package:communication_platform/features/devices/application/ports/linked_device_ports.dart';
import 'package:communication_platform/features/devices/infrastructure/dio_device_enrollment_repository.dart';
import 'package:communication_platform/features/devices/infrastructure/drift_enrollment_journal_store.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/networking/application/ports/token_ports.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';
import 'package:communication_platform/features/networking/infrastructure/api/dio_rest_client.dart';
import 'package:communication_platform/features/networking/infrastructure/diagnostics/network_diagnostics.dart';
import 'package:communication_platform/features/networking/infrastructure/realtime/socket_connector.dart';
import 'package:communication_platform/features/networking/infrastructure/tls/transport_security_native.dart';
import 'package:dio/dio.dart';

/// The application's authenticated composition root.
///
/// It owns exactly one [NetworkingFoundation], so the REST client, the token
/// coordinator, the provisioned trust and the socket origin are one set of
/// objects rather than one set per feature that happens to need them. Anything
/// that needs an authenticated transport — including the delivery path's
/// WebSocket — takes it from [networking] instead of building its own.
final class AuthenticationAssembly {
  AuthenticationAssembly._({
    required this.useCases,
    required this.lifecycle,
    required this.enrollment,
    required this.networking,
    required this.selfRevocationCleanup,
    required this.onClose,
  });

  factory AuthenticationAssembly.create({
    required Uri serverOrigin,
    required SecureLocalStorageRuntime localStorage,
    required TimeSource timeSource,
    required EnrollmentCryptoPort enrollmentCrypto,
    Dio? dio,
    SocketConnector? socketConnector,
    TransportSecurity transportSecurity =
        const TransportSecurity.platformDefault(),
    NetworkDiagnostics diagnostics = const NoopNetworkDiagnostics(),
  }) {
    final lifecycle = AuthenticationLifecycleBus();
    final tokenStore = SecureSessionTokenAdapter(localStorage);
    final terminationHandler = _TrackedTerminationHandler(
      LocalAuthenticationTerminationHandler(
        runtime: localStorage,
        lifecycle: lifecycle,
      ),
    );
    final networking = NetworkingFoundation.create(
      serverOrigin: serverOrigin,
      tokenStore: tokenStore,
      terminationHandler: terminationHandler,
      timeSource: timeSource,
      dio: dio,
      socketConnector: socketConnector,
      transportSecurity: transportSecurity,
      diagnostics: diagnostics,
    );
    final restClient = networking.restClient;
    final session = CoordinatedAuthenticationSession(
      tokens: tokenStore,
      coordinator: networking.tokenCoordinator,
      runtime: localStorage,
      lifecycle: lifecycle,
    );
    var closed = false;
    Future<void> notifyUnexpectedWipe() async {
      try {
        await localStorage.awaitPendingOperations();
      } on Object {
        // Inspect cleanup status below.
      }
      if (closed) {
        return;
      }
      lifecycle.emit(
        AuthenticationTermination.revoked,
        localCleanupFailed: localStorage.isCleanupIncomplete,
      );
    }

    final storageEvents = localStorage.lifecycleEvents.listen((event) {
      if (event is StorageGenerationRevoked) {
        tokenStore.clearMemory();
        networking.tokenCoordinator.invalidateSession();
        if (!closed &&
            event.reason != null &&
            event.previousOwner != null &&
            !terminationHandler.isTerminating &&
            !session.isAcceptingOrDiscarding) {
          unawaited(notifyUnexpectedWipe());
        }
      }
    });
    final enrollmentStore = DriftEnrollmentJournalStore(
      runtime: localStorage,
      tokens: tokenStore,
    );
    final repository = DioAccountAuthenticationRepository(restClient);
    final enrollment = DeviceEnrollmentCoordinator(
      repository: DioDeviceEnrollmentRepository(restClient),
      store: enrollmentStore,
      crypto: enrollmentCrypto,
      clock: timeSource,
    );
    return AuthenticationAssembly._(
      lifecycle: lifecycle,
      enrollment: enrollment,
      networking: networking,
      selfRevocationCleanup: _SessionSelfRevocationCleanup(session),
      onClose: () async {
        closed = true;
        await storageEvents.cancel();
        await lifecycle.close();
      },
      useCases: AuthenticationUseCases(
        register: RegisterAccount(
          repository,
          enrollmentMarker: enrollmentStore,
        ),
        login: LoginAccount(repository, session),
        restore: RestoreAccountSession(session),
        logout: LogoutAccount(session),
        erase: EraseAccount(repository, session),
        lifecycle: lifecycle,
        retryLocalCleanup: RetryLocalCleanup(session),
      ),
    );
  }

  final AuthenticationUseCases useCases;
  final AuthenticationLifecycleBus lifecycle;
  final DeviceEnrollmentCoordinator enrollment;
  final NetworkingFoundation networking;
  final SelfRevocationCleanupPort selfRevocationCleanup;

  DioRestClient get restClient => networking.restClient;

  final Future<void> Function() onClose;

  Future<void> close() => onClose();
}

final class _SessionSelfRevocationCleanup implements SelfRevocationCleanupPort {
  const _SessionSelfRevocationCleanup(this.session);

  final CoordinatedAuthenticationSession session;

  @override
  Future<void> cleanupAfterSelfRevocation() =>
      session.cleanupAfterSelfRevocation();
}

final class _TrackedTerminationHandler
    implements SessionCleanupFailureAwareTerminationHandler {
  _TrackedTerminationHandler(this._delegate);

  final LocalAuthenticationTerminationHandler _delegate;
  int _activeTerminations = 0;

  bool get isTerminating => _activeTerminations > 0;

  @override
  Future<void> terminate(SessionTerminationReason reason) =>
      terminateWithStatus(reason, localCleanupFailed: false);

  @override
  Future<void> terminateWithStatus(
    SessionTerminationReason reason, {
    required bool localCleanupFailed,
  }) async {
    _activeTerminations += 1;
    try {
      await _delegate.terminateWithStatus(
        reason,
        localCleanupFailed: localCleanupFailed,
      );
    } finally {
      _activeTerminations -= 1;
    }
  }
}
