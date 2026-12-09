import 'dart:async';

import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/messaging/presentation/visible_conversation.dart';
import 'package:communication_platform/features/notifications/application/ports/message_alert_ports.dart';
import 'package:communication_platform/features/notifications/application/reconcile_message_alerts.dart';
import 'package:communication_platform/features/notifications/domain/message_alert_model.dart';
import 'package:communication_platform/features/notifications/infrastructure/drift_message_alert_store.dart';
import 'package:communication_platform/features/notifications/infrastructure/platform_message_alert_presenter.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The alert text, in the locale the application itself is running in.
///
/// Resolved through Flutter's own supported-locale resolution rather than left
/// to Android string resources, so that one catalogue is reviewed, one
/// catalogue is translated, and the shade can never speak a different language
/// from the screen behind it.
Future<MessageAlertStrings> resolveMessageAlertStrings() async {
  final locale = basicLocaleListResolution(
    WidgetsBinding.instance.platformDispatcher.locales,
    AppLocalizations.supportedLocales,
  );
  final l10n = await AppLocalizations.delegate.load(locale);
  return MessageAlertStrings(
    channelName: l10n.notificationsChannelName,
    channelDescription: l10n.notificationsChannelDescription,
    oneMessage: l10n.notificationsNewMessage,
    manyMessages: l10n.notificationsNewMessages,
  );
}

/// How the application reaches the operating system notification surface.
/// Overridden by tests, which have no platform channel.
final messageAlertPresenterProvider = Provider<MessageAlertPresenterPort>(
  (ref) =>
      const PlatformMessageAlertPresenter(strings: resolveMessageAlertStrings),
);

/// What the alert path is doing, as application state.
enum MessageAlertStage {
  /// No session is signed in far enough to hold local messages.
  idle,

  /// Durable state is observed and the shade is kept in agreement with it.
  reconciling,

  /// The path could not be composed for this session, most plausibly because
  /// protected storage is unavailable. Nothing is posted and nothing pretends
  /// otherwise.
  unavailable,
}

/// Keeps the one system alert in agreement with committed local state, for the
/// life of the signed-in session.
///
/// It is owned by the application root for the same reason delivery is: a
/// subscription created inside a widget build is paused by Riverpod when that
/// widget leaves the view, and an alert path that stopped reconciling whenever
/// a route covered the screen would be wrong at exactly the moment alerts
/// matter.
///
/// It is deliberately not part of the delivery session. A session that fails to
/// compose still leaves unalerted messages in the database from before it, and
/// those are still the user's to be told about.
final messageAlertControllerProvider =
    NotifierProvider<MessageAlertController, MessageAlertStage>(
      MessageAlertController.new,
    );

final class MessageAlertController extends Notifier<MessageAlertStage> {
  static final Object _transitionZoneKey = Object();

  Future<void> _transitions = Future<void>.value();
  Object? _activeTransitionToken;
  Future<void>? _activeStop;

  /// Held as a list, not as two named fields, because they share one lifetime:
  /// a session either observes both signals or neither.
  final List<StreamSubscription<Object?>> _signals = [];
  ReconcileMessageAlerts? _reconciler;
  String? _startedUserId;
  String? _wantedUserId;
  int? _wantedGeneration;
  int? _startedGeneration;
  int _generation = 0;
  bool _closed = false;
  bool _running = false;
  bool _dirty = false;

  /// A previous process may have left an alert in the shade that this one knows
  /// nothing about. Starting from "possibly posted" is what lets the first pass
  /// withdraw one whose messages were read on another device meanwhile.
  bool _alertPosted = true;

  /// The transition queue, so a test can await composition instead of pumping
  /// for it.
  @visibleForTesting
  Future<void> get settled => _transitions;

  /// The last pass conclusion, for tests and for the Settings surface.
  @visibleForTesting
  MessageAlertOutcome lastOutcome = MessageAlertOutcome.idle;

  @override
  MessageAlertStage build() {
    final runtime = ref.watch(localStorageRuntimeProvider);
    _generation = ref.watch(storageGenerationProvider);
    late final StorageTeardownParticipant participant;
    participant = StorageTeardownCallback((_) => _handleStorageTeardown());
    runtime.addTeardownParticipant(participant);
    ref.onDispose(() {
      _closed = true;
      _wantedUserId = null;
      _wantedGeneration = null;
      unawaited(
        _stop().whenComplete(
          () => runtime.removeTeardownParticipant(participant),
        ),
      );
    });
    ref.listen(
      authenticationControllerProvider,
      (previous, next) => _enqueue(next, runtime),
      fireImmediately: true,
    );
    return MessageAlertStage.idle;
  }

  Future<void> _handleStorageTeardown() async {
    _wantedUserId = null;
    _wantedGeneration = null;
    _dirty = false;
    await _stop();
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
    final userId = _alertableUserId(view);
    final generation = runtime.generation;
    _wantedUserId = userId;
    _wantedGeneration = userId == null ? null : generation;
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

  /// Alerts belong to a device-bound full session and stop the moment a
  /// teardown begins: `TokenCoordinator.logout` wipes protected storage and
  /// closes the database before it emits the termination a completion-triggered
  /// stop would wait for. An account erasure ends in that same wipe, so it is
  /// the same stop and not a second one.
  String? _alertableUserId(AuthenticationViewState view) {
    if (view.isTearingDown) {
      return null;
    }
    return switch (view.access) {
      AuthenticationRouteAccess.fullScope ||
      AuthenticationRouteAccess.offlineFullScope => view.userId,
      _ => null,
    };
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
      await _stop();
      return;
    }
    if (runtime.generation != _generation || runtime.generation != generation) {
      await _stop();
      return;
    }
    if (_reconciler != null &&
        _startedUserId == userId &&
        _startedGeneration == generation) {
      return;
    }
    await _stop();
    await _start(userId, generation, runtime);
  }

  Future<void> _start(
    String userId,
    int generation,
    SecureLocalStorageRuntime runtime,
  ) async {
    try {
      final database = await ref.read(localDatabaseProvider.future);
      if (_closed ||
          _wantedUserId != userId ||
          _wantedGeneration != generation ||
          runtime.generation != generation) {
        return;
      }
      final store = DriftMessageAlertStore(database);
      final visible = _VisibleConversationAdapter(
        ref.read(visibleConversationProvider),
      );
      _reconciler = ReconcileMessageAlerts(
        store: store,
        presenter: ref.read(messageAlertPresenterProvider),
        visible: visible,
        clock: ref.read(timeSourceProvider),
      );
      _startedUserId = userId;
      _startedGeneration = generation;
      _signals
        ..add(store.changes.listen((_) => _schedule(generation, runtime)))
        ..add(visible.changes.listen((_) => _schedule(generation, runtime)));
      _setStage(MessageAlertStage.reconciling);
      _schedule(generation, runtime);
    } on Object {
      // Storage is unavailable. Durable state is untouched, no marker is spent,
      // and the next session that composes successfully alerts for whatever is
      // still unread and unalerted.
      await _stop();
      _setStage(
        _wantedUserId == userId
            ? MessageAlertStage.unavailable
            : MessageAlertStage.idle,
      );
    }
  }

  Future<void> _stop() {
    final running = _activeStop;
    if (running != null) {
      return running;
    }
    final signals = List<StreamSubscription<Object?>>.of(_signals);
    _signals.clear();
    _reconciler = null;
    _startedUserId = null;
    _startedGeneration = null;
    _dirty = false;
    final run = () async {
      for (final signal in signals) {
        await signal.cancel();
      }
      _setStage(MessageAlertStage.idle);
    }();
    _activeStop = run;
    return run.whenComplete(() {
      if (identical(_activeStop, run)) {
        _activeStop = null;
      }
    });
  }

  /// Coalesces bursts. A drain commits envelopes one at a time, so a single
  /// arrival wave produces many signals; running one pass at a time behind a
  /// dirty flag collapses them, and a pass that spends every fresh marker
  /// leaves the follow-up pass with nothing left to alert about.
  void _schedule(int generation, SecureLocalStorageRuntime runtime) {
    if (_running) {
      _dirty = true;
      return;
    }
    _running = true;
    _transitions = _transitions.then((_) {
      final token = Object();
      _activeTransitionToken = token;
      return runZoned(
        () => _drain(generation, runtime),
        zoneValues: <Object?, Object?>{_transitionZoneKey: token},
      ).whenComplete(() {
        if (identical(_activeTransitionToken, token)) {
          _activeTransitionToken = null;
        }
      });
    });
  }

  Future<void> _drain(int generation, SecureLocalStorageRuntime runtime) async {
    try {
      do {
        _dirty = false;
        final reconciler = _reconciler;
        if (reconciler == null ||
            _closed ||
            _startedGeneration != generation ||
            runtime.generation != generation) {
          return;
        }
        final outcome = await reconciler.call(alertPosted: _alertPosted);
        if (_closed ||
            _startedGeneration != generation ||
            runtime.generation != generation) {
          return;
        }
        lastOutcome = outcome;
        if (outcome.shown) {
          _alertPosted = true;
        } else if (outcome.hidden) {
          _alertPosted = false;
        }
      } while (_dirty);
    } finally {
      _running = false;
    }
  }

  void _setStage(MessageAlertStage stage) {
    if (!_closed) {
      state = stage;
    }
  }
}

/// Adapts the messaging feature on-screen state to the port the notification
/// use case declares, so neither feature has to import the other.
final class _VisibleConversationAdapter implements VisibleConversationPort {
  const _VisibleConversationAdapter(this._registry);

  final VisibleConversationRegistry _registry;

  @override
  String? get conversationId => _registry.conversationId;

  @override
  bool get isForeground => _registry.isForeground;

  @override
  Stream<void> get changes => _registry.changes;
}
