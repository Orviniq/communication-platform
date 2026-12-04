import 'dart:math' show min;

import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';

/// Executes durable profile key lifecycle work after inbox commits (§7.3–§7.6):
/// 1. Completes any pending own-profile rotation (§7.4 / §7.5),
/// 2. Reconciles newly eligible current-version key grants (§7.3),
/// 3. Refreshes peer profiles whose admitted key version advanced, with bounded
///    retry backoff when the remote blob is missing, older, or offline.
final class ProfilePostInboxWork implements PostInboxCommitWorkPort {
  const ProfilePostInboxWork({
    required this.store,
    required this.profileService,
    required this.rotationState,
    required this.clock,
    this.maximumRefreshAttempts = 10,
  });

  final DriftSyncStore store;
  final ProfileService profileService;
  final ProfileRotationStatePort rotationState;
  final TimeSource clock;
  final int maximumRefreshAttempts;

  @override
  Future<void> run() async {
    final pending = await rotationState.hasPendingRotation();
    if (pending case Success(value: true)) {
      await profileService.rotateOwn();
    }

    await rotationState.reconcileGrants();

    final nowMs = clock.now().toUtc().millisecondsSinceEpoch;
    final dueRefreshes = await store.readDuePendingProfileRefreshes(
      nowMs: nowMs,
    );
    for (final entry in dueRefreshes) {
      final result = await profileService.refreshPeer(entry.userId);
      switch (result) {
        case Success<AuthenticatedProfile?>(value: final profile)
            when profile != null && profile.version >= entry.version:
          await store.clearPendingProfileRefresh(entry.userId);
        case FailureResult(:final failure)
            when failure is SecurityFailure ||
                failure is ValidationFailure ||
                failure is UnsupportedProtocolFailure:
          await store.clearPendingProfileRefresh(entry.userId);
        case Success<AuthenticatedProfile?>():
        case FailureResult():
          final nextAttempts = entry.attempts + 1;
          if (nextAttempts >= maximumRefreshAttempts) {
            await store.clearPendingProfileRefresh(entry.userId);
            continue;
          }
          final delayMs = entry.attempts == 0
              ? 0
              : (1 << min(entry.attempts - 1, 8)) * 1000;
          await store.reschedulePendingProfileRefresh(
            userId: entry.userId,
            version: entry.version,
            attempts: nextAttempts,
            nextRetryMs: nowMs + delayMs,
          );
      }
    }
  }
}
