import 'dart:async';

import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/server_config/application/ports/server_config_ports.dart';
import 'package:communication_platform/features/server_config/application/read_published_configuration.dart';
import 'package:communication_platform/features/server_config/domain/server_config_model.dart';
import 'package:communication_platform/features/server_config/infrastructure/dio_server_config_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final serverConfigReadPortProvider = Provider<ServerConfigReadPort>(
  (ref) =>
      DioServerConfigRepository(ref.watch(authenticatedRestClientProvider)),
);

/// What the configuration read is doing, as application state.
enum ServerConfigStage {
  /// No session has reached full scope, so the route cannot be called.
  idle,

  /// The call is in flight. Nothing is waiting for it.
  reading,

  /// The deployment's limits are stored.
  published,

  /// The call did not answer. The client keeps what it already held, which is
  /// the last stored answer or its own constants.
  unavailable,
}

/// Reads `GET /api/v1/config` once, when the client reaches full scope.
///
/// Owned by the application root and not by a screen, for the same reason
/// delivery and alerts are: a subscription created inside a widget build is
/// paused by Riverpod when that widget leaves the view, and a read that had not
/// happened yet would then never happen.
///
/// Nothing blocks on it. The application is already running on stored or
/// fallback limits by the time this starts, so the read is a correction rather
/// than a precondition — which is what keeps the client startable offline.
///
/// One attempt per signed-in session, in either direction. The route counts
/// against the `accounts` rate limit like every other full-scope route and its
/// values change only when the operator restarts the server, so a retry loop
/// would spend an account's budget on numbers the server is enforcing anyway.
final serverConfigControllerProvider =
    NotifierProvider<ServerConfigController, ServerConfigStage>(
      ServerConfigController.new,
    );

final class ServerConfigController extends Notifier<ServerConfigStage> {
  static final Object _transitionZoneKey = Object();

  Future<void> _transitions = Future<void>.value();
  Object? _activeTransitionToken;
  String? _attemptedUserId;
  String? _wantedUserId;
  int _generation = 0;
  bool _closed = false;

  /// The transition queue, so a test can await the read instead of pumping for
  /// it.
  @visibleForTesting
  Future<void> get settled => _transitions;

  @override
  ServerConfigStage build() {
    final runtime = ref.watch(localStorageRuntimeProvider);
    _generation = ref.watch(storageGenerationProvider);
    late final StorageTeardownParticipant participant;
    participant = StorageTeardownCallback((_) => _handleStorageTeardown());
    runtime.addTeardownParticipant(participant);
    ref.onDispose(() {
      _closed = true;
      _wantedUserId = null;
      _attemptedUserId = null;
      final activeToken = _activeTransitionToken;
      if (activeToken != null &&
          !identical(Zone.current[_transitionZoneKey], activeToken)) {
        unawaited(
          _transitions
              .catchError((Object _) {})
              .whenComplete(
                () => runtime.removeTeardownParticipant(participant),
              ),
        );
      } else {
        runtime.removeTeardownParticipant(participant);
      }
    });
    ref.listen(
      authenticationControllerProvider,
      (previous, next) => _enqueue(next, runtime),
      fireImmediately: true,
    );
    return ServerConfigStage.idle;
  }

  Future<void> _handleStorageTeardown() async {
    _wantedUserId = null;
    _attemptedUserId = null;
    final activeToken = _activeTransitionToken;
    if (activeToken != null &&
        !identical(Zone.current[_transitionZoneKey], activeToken)) {
      await _transitions.catchError((Object _) {});
    }
  }

  void _enqueue(
    AuthenticationViewState view,
    SecureLocalStorageRuntime runtime,
  ) {
    final userId = _readableUserId(view);
    final generation = runtime.generation;
    _wantedUserId = userId;
    if (userId == null) {
      _attemptedUserId = null;
    }
    _transitions = _transitions.then((_) {
      final token = Object();
      _activeTransitionToken = token;
      return runZoned(
        () => _apply(userId, generation, runtime),
        zoneValues: <Object?, Object?>{_transitionZoneKey: token},
      ).whenComplete(() {
        if (identical(_activeTransitionToken, token)) {
          _activeTransitionToken = null;
        }
      });
    });
  }

  /// The route takes a full-scope token, so a register-scope session cannot
  /// reach it and an offline one has nothing to reach. A teardown ends the
  /// session before the answer could be stored, and the wipe it runs would
  /// destroy the row anyway.
  String? _readableUserId(AuthenticationViewState view) {
    if (view.isTearingDown) {
      return null;
    }
    return view.access == AuthenticationRouteAccess.fullScope
        ? view.userId
        : null;
  }

  Future<void> _apply(
    String? userId,
    int generation,
    SecureLocalStorageRuntime runtime,
  ) async {
    if (_closed) {
      return;
    }
    if (userId == null) {
      _attemptedUserId = null;
      _setStage(ServerConfigStage.idle);
      return;
    }
    if (runtime.generation != _generation ||
        runtime.generation != generation ||
        _wantedUserId != userId ||
        _attemptedUserId == userId) {
      return;
    }
    _attemptedUserId = userId;
    _setStage(ServerConfigStage.reading);
    bool isCurrent() =>
        !_closed &&
        _wantedUserId == userId &&
        runtime.generation == _generation &&
        runtime.generation == generation;
    try {
      final store = await ref.read(serverConfigStoreProvider.future);
      if (!isCurrent()) {
        return;
      }
      final read = await ReadPublishedConfiguration(
        remote: ref.read(serverConfigReadPortProvider),
        store: _SessionServerConfigStore(store, isCurrent: isCurrent),
      ).refresh();
      if (!isCurrent()) {
        return;
      }
      // A read that did not land leaves the previous answer in force, which is
      // what `watch` was already handing out. The honest report is that this
      // read did not land, not that the limits are wrong.
      _setStage(
        read.stored
            ? ServerConfigStage.published
            : ServerConfigStage.unavailable,
      );
    } on Object {
      // Most plausibly protected storage: the database could not be opened, so
      // there is nowhere to keep an answer. Nothing durable is lost and the
      // client runs on its own constants.
      _setStage(
        isCurrent() ? ServerConfigStage.unavailable : ServerConfigStage.idle,
      );
    }
  }

  void _setStage(ServerConfigStage stage) {
    if (!_closed) {
      state = stage;
    }
  }
}

final class _SessionServerConfigStore implements ServerConfigStore {
  const _SessionServerConfigStore(this._delegate, {required this.isCurrent});

  final ServerConfigStore _delegate;
  final bool Function() isCurrent;

  @override
  Future<ServerConfig> read() => _delegate.read();

  @override
  Stream<ServerConfig> watch() => _delegate.watch();

  @override
  Future<Result<void>> write(ServerConfig config) {
    if (!isCurrent()) {
      return Future.value(
        const Result.failure(
          CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
        ),
      );
    }
    return _delegate.write(config);
  }
}
