// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/application/sync_retry_policy.dart'
    show SyncRetryPolicy;
import 'package:communication_platform/core/protocol/pairwise_sync_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';

export 'package:communication_platform/core/application/sync_retry_policy.dart'
    show SyncRetryPolicy;

final class SyncEngineLimits {
  const SyncEngineLimits({
    this.drainPageSize = 100,
    this.acknowledgementBatchSize = 200,
    this.maximumDrainPagesPerRun = 100,
    this.maximumInspectionsPerRun = 1000,
    this.maximumAcknowledgementBatchesPerRun = 100,
    this.maximumOutboxBatchesPerRun = 100,
    this.maximumSendPreparationsPerRun = 32,
    this.maximumStaleRefreshesPerRun = 32,
    this.maximumInspectionAttempts = 8,
    this.minimumInspectionRetry = const Duration(seconds: 1),
  }) : assert(drainPageSize >= 1),
       assert(acknowledgementBatchSize >= 1),
       assert(maximumDrainPagesPerRun > 0),
       assert(maximumInspectionsPerRun > 0),
       assert(maximumAcknowledgementBatchesPerRun > 0),
       assert(maximumOutboxBatchesPerRun > 0),
       assert(maximumSendPreparationsPerRun > 0),
       assert(maximumStaleRefreshesPerRun > 0),
       assert(maximumInspectionAttempts > 0);

  /// How many envelopes one page asks for, and how many ids one
  /// acknowledgement carries.
  ///
  /// Both are what this run *wants*, not what the deployment permits. The
  /// deployment's own ceilings — `drain_page_max` and `ack_max` — are held
  /// against these by the adapters that can see them, so a run that asks for
  /// more than an operator allows is cut down rather than refused, and this
  /// layer needs to know none of those numbers. They stay separate settings so
  /// a run with reason to take smaller bites — a background catch-up on a
  /// metered connection — still can.
  final int drainPageSize;
  final int acknowledgementBatchSize;

  final int maximumDrainPagesPerRun;
  final int maximumInspectionsPerRun;
  final int maximumAcknowledgementBatchesPerRun;
  final int maximumOutboxBatchesPerRun;

  /// How many echoed sends one run will seal.
  ///
  /// Lower than the outbox budget because a preparation is the expensive half:
  /// two authenticated device lookups, possibly a prekey claim, and one ratchet
  /// step per recipient device, against a batch send that is one request. A run
  /// that hits this reports itself deferred and the next one continues.
  final int maximumSendPreparationsPerRun;
  final int maximumStaleRefreshesPerRun;

  /// How many times inspecting one envelope may fail for a cause that will not
  /// resolve itself before the envelope is quarantined and acknowledged.
  ///
  /// Without a ceiling there is no terminal state for an envelope this device
  /// can never open: it is re-served by the server on every drain, re-fetched,
  /// re-inspected, re-failed, and counted forever in `pending_inbound`. Eight
  /// is generous for a cause that is already known not to be transient, and it
  /// is a field rather than a constant so a test can set it to two.
  final int maximumInspectionAttempts;

  /// The shortest time an envelope left for later may become due again.
  ///
  /// [SyncRetryPolicy] draws uniformly from `[0, cap]` and so returns zero on a
  /// real fraction of draws. That is harmless for a batch the run will not look
  /// at again, and wrong for an envelope the same pass is about to re-read from
  /// the head of the queue: a zero backoff on the lowest-sequence row is a
  /// pass that inspects one envelope a thousand times and never reaches the
  /// second. A floor is what makes "leave it for later" mean later.
  final Duration minimumInspectionRetry;
}

/// Crash-safe coordinator for the durable queue only.
///
/// All network requests are preceded by a Drift journal transition. A response is
/// recorded in a second transaction. Consequently process death can only cause an
/// idempotent acknowledgement or exact-ciphertext send to be retried.
final class DurableSyncEngine {
  DurableSyncEngine({
    required DurableSyncStore store,
    required SyncRemotePort remote,
    required OpaqueEnvelopeInspector inspector,
    required StaleDeviceRefreshPort staleDeviceRefresh,
    required TimeSource clock,
    required JitterSource jitter,
    PostInboxCommitWorkPort? postInboxCommitWork,
    CommittedEnvelopeSenderPort? committedSenders,
    SendPreparationPort? sendPreparation,
    HeldSenderTrustPort? heldSenderTrust,
    DeviceMaintenancePort? deviceMaintenance,
    DeliveryStandDownSignal standDown = const NeverStandsDown(),
    this.retryPolicy = const SyncRetryPolicy(),
    this.limits = const SyncEngineLimits(),
  }) : _store = store,
       _remote = remote,
       _inspector = inspector,
       _staleDeviceRefresh = staleDeviceRefresh,
       _clock = clock,
       _jitter = jitter,
       _postInboxCommitWork = postInboxCommitWork,
       _committedSenders = committedSenders,
       _sendPreparation = sendPreparation,
       _heldSenderTrust = heldSenderTrust,
       _deviceMaintenance = deviceMaintenance,
       _standDown = standDown;

  final DurableSyncStore _store;
  final SyncRemotePort _remote;
  final OpaqueEnvelopeInspector _inspector;
  final StaleDeviceRefreshPort _staleDeviceRefresh;
  final TimeSource _clock;
  final JitterSource _jitter;
  final PostInboxCommitWorkPort? _postInboxCommitWork;

  /// Told the authenticated sender device of each envelope this pass
  /// commits (ADR-098 D8).
  final CommittedEnvelopeSenderPort? _committedSenders;
  final SendPreparationPort? _sendPreparation;

  /// Which held senders are verified now, for the sweep that releases their
  /// envelopes (ADR-093 D16). Without it nothing is swept, and only the
  /// verification itself releases a sender.
  final HeldSenderTrustPort? _heldSenderTrust;

  /// This device's prekey upkeep, offered once at the end of every healthy
  /// cycle (ADR-095). Without it no key is rotated, pruned or replenished.
  final DeviceMaintenancePort? _deviceMaintenance;

  /// Read between units of work, never in the middle of one. A cycle that is
  /// asked to give way finishes the envelope, batch or transaction it is
  /// holding and then reports `deferred`, which is the same thing it reports
  /// when it hits a per-run limit: work remains, and the next owner does it.
  final DeliveryStandDownSignal _standDown;

  final SyncRetryPolicy retryPolicy;
  final SyncEngineLimits limits;

  Future<Result<SyncRunReport>>? _activeRun;

  Future<Result<void>> queuePreparedOperation({
    required String operationId,
    required String eventId,
    required List<PreparedOutboxTarget> targets,
  }) => _store.queuePreparedOperation(
    operationId: operationId,
    eventId: eventId,
    targets: targets,
  );

  Future<Result<SyncRunReport>> synchronize() {
    final active = _activeRun;
    if (active != null) {
      return active;
    }
    final run = _run();
    _activeRun = run;
    return run.whenComplete(() {
      if (identical(_activeRun, run)) {
        _activeRun = null;
      }
    });
  }

  Future<Result<SyncRunReport>> _run() async {
    if (_standDown.standDownRequested) {
      return const Result.failure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    }
    final phaseResult = await _store.markConnectionPhase(
      SyncConnectionPhase.draining,
    );
    if (phaseResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    final progress = _RunProgress();

    // The outbox goes first now, and it goes again at the end.
    //
    // It used to go last, behind the whole inbound half of the cycle, and every
    // stage of that half ended the run on its first failure. One envelope this
    // device could not open was therefore enough to stop a message the user had
    // already sent from ever leaving the process. Nothing a queued outbox row
    // needs comes from the inbox: its per-recipient ciphertext is sealed and
    // durable before the row exists, so the only thing this ordering decides is
    // who waits for whom. The second pass exists because the inbound half
    // queues rows of its own — delivery receipts, group Commits, eviction
    // fan-out — and they are ready by the time it finishes.
    // Before the outbox, because a send the user has already made is not in
    // the outbox yet. Its event is committed and on their screen; what it is
    // waiting for is the fan-out that seals it, and doing that here means the
    // same cycle carries it all the way to the wire.
    final firstPreparation = await _prepareSends(progress);
    if (firstPreparation case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    final firstOutbox = await _flushOutbox(progress);
    if (firstOutbox case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    final heldMaintenance = await _maintainHeldEnvelopes(progress);
    if (heldMaintenance case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    final existingInbox = await _processInbox(progress);
    if (existingInbox case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    await _runPostInboxWork();

    final existingAcks = await _flushAcknowledgements(progress);
    if (existingAcks case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    final drained = await _drainPages(progress);
    if (drained case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    // Only while the cycle is still healthy. A transport that has already
    // refused one batch will refuse this one, and the rows the inbound half
    // queued are durable — the next cycle sends them.
    if (progress.failure == null) {
      // The inbound half queues sends of its own — a delivered receipt is an
      // application event like any other — so the second pass owes them the
      // same preparation.
      final finalPreparation = await _prepareSends(progress);
      if (finalPreparation case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final finalOutbox = await _flushOutbox(progress);
      if (finalOutbox case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
    }

    final refreshes = await _refreshStaleDevices();
    if (refreshes case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }

    // Carried, rather than returned at the point it happened. A drain the
    // server refused or a batch the transport could not deliver still means
    // this cycle failed, and the supervisor still has to be told so it can back
    // off — but the local half of the cycle runs to completion first, which is
    // the whole point of the reordering above. Per-envelope failures are never
    // carried here: they belong to their envelope, they are counted in the
    // report, and a mailbox holding one is still a healthy session.
    final carried = progress.failure;
    if (carried != null) {
      return Result.failure(carried);
    }

    if (_standDown.standDownRequested) {
      progress.deferred = true;
      return Result.success(progress.report());
    }
    final finishedAt = _clock.now();
    final recordedSync = await _store.recordSuccessfulSync(finishedAt);
    if (recordedSync case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final online = await _store.markConnectionPhase(SyncConnectionPhase.online);
    if (online case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    await _runDeviceMaintenance();
    return Result.success(progress.report());
  }

  /// Offers this device's upkeep the end of a cycle that worked (ADR-095).
  ///
  /// Last, so nothing anybody is waiting for stands behind its uploads, and
  /// after the phase is online, so the Chats title does not read as updating
  /// while it runs. Only a healthy cycle reaches here: one that carried a
  /// failure has just shown the server cannot be reached, and maintenance would
  /// learn the same thing more slowly. A displaced owner leaves it to the
  /// foreground, which runs it at the end of its own cycle. Inside the cycle,
  /// because the cycle is what one delivery owner owns (ADR-050) and is never
  /// two at once in one engine: no inbox commit can move the device state
  /// while a plan holds a candidate of it, and no two plans run together.
  Future<void> _runDeviceMaintenance() async {
    final maintenance = _deviceMaintenance;
    if (maintenance == null || _standDown.standDownRequested) {
      return;
    }
    try {
      await maintenance.runIfDue();
    } on Object {
      // Upkeep never decides whether delivery worked. The keys a peer claims
      // last for days; the port retries on its own schedule.
    }
  }

  /// Drains authoritative pages until the server says there are none left.
  ///
  /// Returns failure only when the store itself could not be written. A page
  /// the transport could not fetch, or one that violated a server invariant, is
  /// carried out through [progress] so that the rest of the run still happens.
  Future<Result<void>> _drainPages(_RunProgress progress) async {
    for (
      var pageIndex = 0;
      pageIndex < limits.maximumDrainPagesPerRun;
      pageIndex += 1
    ) {
      if (_standDown.standDownRequested) {
        progress.deferred = true;
        return const Result.success(null);
      }
      final drain = await _remote.drain(limit: limits.drainPageSize);
      if (drain case FailureResult(failure: final failure)) {
        progress.fail(failure);
        return const Result.success(null);
      }
      final page = (drain as Success<DrainPage>).value;
      progress.drainedPages += 1;
      final persisted = await _store.persistDrainPage(page);
      if (persisted case FailureResult(failure: final failure)) {
        if (failure is StorageFailure) {
          return Result.failure(failure);
        }
        // A re-served envelope whose ciphertext or sequence disagrees with the
        // stored one is a server invariant violation, not an envelope fault. It
        // ends the drain and is reported, and the local half of the cycle still
        // finishes.
        progress.fail(failure);
        return const Result.success(null);
      }

      final inspectedBefore = progress.inspected;
      final inbox = await _processInbox(progress);
      if (inbox case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      await _runPostInboxWork();

      final acknowledgedBefore = progress.acknowledged;
      final acks = await _flushAcknowledgements(progress);
      if (acks case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }

      if (!page.hasMore) {
        return const Result.success(null);
      }
      if (progress.inspected == inspectedBefore &&
          progress.acknowledged == acknowledgedBefore) {
        progress.deferred = true;
        return const Result.success(null);
      }
      if (pageIndex + 1 == limits.maximumDrainPagesPerRun) {
        progress.deferred = true;
      }
    }
    return const Result.success(null);
  }

  /// Seals every echoed send whose fan-out is due.
  ///
  /// The shape is the outbox's, and deliberately so: a cause that says this
  /// device cannot reach the server ends the stage and is carried out through
  /// [progress], because the next preparation would fail the same way and the
  /// rows are durable. A cause that is settled — a peer with no device this
  /// build can encrypt to, a claim the server refused on its contents — is
  /// retired against that one send, and the stage continues to the next.
  ///
  /// A retired send is not silence. It leaves the message on screen in the one
  /// state the timeline offers a retry from, which is the only honest thing to
  /// show for bytes that will never be sealed.
  ///
  /// The two classes are the ones [_isTransientEnvelopeFailure] already draws.
  /// The question is the same one: has this device learned anything about the
  /// work in hand, or only about its own connection? A device that is offline,
  /// rate limited, out of storage or momentarily out of entropy has learned
  /// nothing, and retiring a send on that would tell somebody their message
  /// failed because their train went into a tunnel.
  ///
  /// Returns failure only when the store itself could not be written.
  Future<Result<void>> _prepareSends(_RunProgress progress) async {
    final preparer = _sendPreparation;
    if (preparer == null) {
      return const Result.success(null);
    }
    for (
      var index = 0;
      index < limits.maximumSendPreparationsPerRun;
      index += 1
    ) {
      if (_standDown.standDownRequested) {
        progress.deferred = true;
        return const Result.success(null);
      }
      final now = _clock.now();
      final owedResult = await _store.beginNextSendPreparation(now: now);
      if (owedResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final owed = (owedResult as Success<PendingSendPreparation?>).value;
      if (owed == null) {
        return const Result.success(null);
      }
      if (_standDown.standDownRequested) return const Result.success(null);
      final prepared = await preparer.prepare(owed);
      if (_standDown.standDownRequested) return const Result.success(null);
      if (prepared case FailureResult(failure: final failure)) {
        if (!_isTransientEnvelopeFailure(failure)) {
          final retired = await _store.recordSendPreparationFailure(
            preparation: owed,
          );
          if (retired case FailureResult(failure: final storageFailure)) {
            return Result.failure(storageFailure);
          }
          continue;
        }
        final delay = _retryDelay(attempt: owed.attempt, failure: failure);
        final retry = await _store.recordSendPreparationRetry(
          preparation: owed,
          retryAt: _clock.now().add(delay),
        );
        if (retry case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        progress.fail(failure);
        // Missing evidence and a lost ratchet race can affect just this
        // peer. Its retry is durable. Check ownership again at the top of
        // the loop before taking another peer's work.
        if (failure
            case StorageFailure(kind: StorageFailureKind.unavailable) ||
                CancellationFailure(
                  kind: CancellationFailureKind.lifecycleInterrupted,
                )) {
          progress.deferred = true;
          continue;
        }
        return const Result.success(null);
      }
      progress.prepared += 1;
    }
    progress.deferred = true;
    return const Result.success(null);
  }

  /// Sends every outbox batch that is due.
  ///
  /// Returns failure only when the store itself could not be written. A batch
  /// the server refused permanently is retired against that batch; one the
  /// transport could not deliver is left in retry-wait and the failure is
  /// carried out through [progress].
  Future<Result<void>> _flushOutbox(_RunProgress progress) async {
    for (var index = 0; index < limits.maximumOutboxBatchesPerRun; index += 1) {
      if (_standDown.standDownRequested) {
        progress.deferred = true;
        return const Result.success(null);
      }
      final now = _clock.now();
      final batchResult = await _store.beginNextOutboxBatch(now: now);
      if (batchResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final batch = (batchResult as Success<OutboxBatch?>).value;
      if (batch == null) {
        return const Result.success(null);
      }
      if (_standDown.standDownRequested) return const Result.success(null);
      final response = await _remote.send(batch);
      if (response case FailureResult(failure: final failure)) {
        if (_isPermanentSendFailure(failure)) {
          final recorded = await _store.recordOutboxPermanentFailure(
            batch: batch,
            now: now,
          );
          if (recorded case FailureResult(failure: final storageFailure)) {
            return Result.failure(storageFailure);
          }
          continue;
        }
        final retry = await _store.recordOutboxRetry(
          batch: batch,
          retryAt: now.add(
            retryPolicy.delayFor(
              attempt: batch.attempt,
              failure: failure,
              jitter: _jitter,
            ),
          ),
        );
        if (retry case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        progress.fail(failure);
        return const Result.success(null);
      }
      final acceptance = (response as Success<OutboxAcceptance>).value;
      if (!_isValidAcceptance(batch, acceptance)) {
        const failure = SecurityFailure(
          SecurityFailureKind.malformedServerResponse,
        );
        final retry = await _store.recordOutboxRetry(
          batch: batch,
          retryAt: now.add(
            retryPolicy.delayFor(
              attempt: batch.attempt,
              failure: failure,
              jitter: _jitter,
            ),
          ),
        );
        if (retry case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        progress.fail(failure);
        return const Result.success(null);
      }
      final recorded = await _store.recordOutboxAcceptance(
        batch: batch,
        acceptance: acceptance,
        now: now,
        // A full mailbox is cleared by its owner collecting their post and by
        // nothing this device can do, so the item waits out the ordinary
        // backoff rather than being re-offered on the next pass of this run.
        // The attempt is the batch's, so a device that stays full backs off
        // further each time instead of spending the run on refusals.
        retryFullAt: _clock.now().add(
          _retryDelay(
            attempt: batch.attempt,
            failure: const StorageFailure(StorageFailureKind.capacityExceeded),
          ),
        ),
      );
      if (recorded case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      progress.sent += acceptance.accepted;
    }
    progress.deferred = true;
    return const Result.success(null);
  }

  Future<void> _runPostInboxWork() async {
    if (_standDown.standDownRequested) return;
    try {
      await _postInboxCommitWork?.run();
    } on Object {
      // Delivery receipts are best effort and remain in their durable local
      // work table. They never block acknowledgement of an applied envelope.
    }
  }

  /// Tells [_committedSenders] the device a committed envelope came from, as
  /// its session authenticated it. Best effort: the envelope is committed
  /// either way.
  Future<void> _reportCommittedSender(PairwiseSyncReceiveCommit? commit) async {
    final senders = _committedSenders;
    if (senders == null || commit == null || commit.discardOpenedPayload) {
      return;
    }
    try {
      await senders.committedFrom(
        userId: commit.senderUserId,
        deviceId: commit.senderDeviceId,
      );
    } on Object {
      // The probe ledger is bookkeeping for presence; it never holds up the
      // inbox.
    }
  }

  Future<Result<void>> _processInbox(_RunProgress progress) async {
    // A mailbox gap holds no envelope back. A group payload is a signed event
    // that is checked on its own, and a group that may have lost one asks a
    // member for its state instead (`backend/CLIENT_CONTRACT.md` §H).

    // Every envelope this pass has already been handed. Only a deferred one can
    // come back — an applied envelope advances and a quarantined one moves out
    // of the due set — and the retry floor below ordinarily keeps even that from
    // happening inside the same pass. But a pass working through a large
    // mailbox can outlive the floor, and the row it deferred first is also the
    // lowest-sequence one, so without this it would return to the head of the
    // queue and be handed out again in place of everything behind it.
    final handled = <String>{};

    for (var index = 0; index < limits.maximumInspectionsPerRun; index += 1) {
      if (_standDown.standDownRequested) {
        progress.deferred = true;
        return const Result.success(null);
      }
      final envelopeResult = await _store.beginNextEnvelopeInspection(
        now: _clock.now(),
      );
      if (envelopeResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final envelope = (envelopeResult as Success<SyncEnvelope?>).value;
      if (envelope == null) {
        return const Result.success(null);
      }
      if (!handled.add(envelope.id)) {
        // The head of the queue is something this pass has already dealt with,
        // so there is nothing new here. The pass ends; the drain, the
        // acknowledgements and the outbox all still run, and the next cycle
        // picks this up.
        progress.deferred = true;
        return const Result.success(null);
      }
      if (_standDown.standDownRequested) return const Result.success(null);
      final inspection = await _inspector.inspect(
        envelopeId: envelope.id,
        exactCiphertext: envelope.exactCiphertext,
      );
      if (_standDown.standDownRequested) return const Result.success(null);
      if (inspection case FailureResult(failure: final failure)) {
        final recorded = await _recordEnvelopeFailure(
          envelope: envelope,
          failure: failure,
          progress: progress,
        );
        if (recorded case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        continue;
      }
      final outcome = (inspection as Success<OpaqueEnvelopeOutcome>).value;
      if (outcome is HeldEnvelopeInspection) {
        final recorded = await _holdEnvelope(
          envelope: envelope,
          hold: outcome,
          progress: progress,
        );
        if (recorded case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        continue;
      }
      final inspectedEnvelope = switch (outcome) {
        OpaqueEnvelopeInspection() => outcome,
        DroppedEnvelopeOutcome(:final opaqueEventId, :final pairwiseCommit) =>
          OpaqueEnvelopeInspection(
            opaqueEventId: opaqueEventId,
            dependency: EnvelopeDependency.directOrLocal,
            pairwiseCommit: pairwiseCommit,
          ),
        HeldEnvelopeInspection() => throw StateError('handled above'),
      };
      final committed = await _store.commitOpaqueInspection(
        envelopeId: envelope.id,
        inspection: inspectedEnvelope,
      );
      if (committed case FailureResult(failure: final failure)) {
        // A commit that could not be written at all is the store being
        // unavailable, and that ends the run. Anything else — a row that moved
        // underneath this inspection, a projection the transaction refused —
        // belongs to this envelope exactly as an inspection failure does.
        if (failure is StorageFailure) {
          return Result.failure(failure);
        }
        final recorded = await _recordEnvelopeFailure(
          envelope: envelope,
          failure: failure,
          progress: progress,
        );
        if (recorded case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        continue;
      }
      progress.inspected += 1;
      await _reportCommittedSender(inspectedEnvelope.pairwiseCommit);
      if (index + 1 == limits.maximumInspectionsPerRun) {
        progress.deferred = true;
      }
    }
    return const Result.success(null);
  }

  /// Expires the envelopes held too long, then releases the held senders this
  /// account has verified since (ADR-093 D14, D16).
  ///
  /// Once per cycle, before the first inbox pass, so a released envelope is
  /// inspected in the same cycle. The sweep covers what the verification's own
  /// release cannot: a process that died between the trust write and the
  /// release or a hold left by an interrupted cycle. It decides nothing: the
  /// inspection after it runs the whole peer refresh again.
  ///
  /// Returns failure only when the store itself could not be written. A trust
  /// read that failed leaves the envelopes held for the next cycle.
  Future<Result<void>> _maintainHeldEnvelopes(_RunProgress progress) async {
    final now = _clock.now();
    final expired = await _store.expireHeldEnvelopes(now: now);
    if (expired case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    progress.quarantined += (expired as Success<int>).value;

    if (_heldSenderTrust == null) return const Result.success(null);
    final sendersResult = await _store.readReleasableHeldSenders();
    if (sendersResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final released = await _releaseVerifiedHeldSenders(
      (sendersResult as Success<List<String>>).value,
    );
    if (released case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return const Result.success(null);
  }

  Future<Result<int>> _releaseVerifiedHeldSenders(List<String> senders) async {
    final trust = _heldSenderTrust;
    if (trust == null || senders.isEmpty) return const Result.success(0);
    final verifiedResult = await trust.verifiedAmong(senders);
    if (verifiedResult case FailureResult()) return const Result.success(0);
    var moved = 0;
    for (final sender in (verifiedResult as Success<Set<String>>).value) {
      final released = await _store.releaseHeldEnvelopes(
        senderUserId: sender,
        dueAt: _clock.now(),
      );
      if (released case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      moved += (released as Success<int>).value;
    }
    return Result.success(moved);
  }

  /// Keeps one envelope for a verification of its claimed sender.
  ///
  /// Not a failure, and nothing the inspection budget may count (ADR-093 D2):
  /// the bytes stay in their row, and the next acknowledgement batch tells the
  /// server it may delete its copy. Returns failure only when the store could
  /// not be written; a hold the store refused belongs to this envelope, as a
  /// refused commit does.
  Future<Result<void>> _holdEnvelope({
    required SyncEnvelope envelope,
    required HeldEnvelopeInspection hold,
    required _RunProgress progress,
  }) async {
    final held = await _store.recordEnvelopeHold(
      envelopeId: envelope.id,
      hold: hold,
      now: _clock.now(),
    );
    if (held case FailureResult(failure: final failure)) {
      if (failure is StorageFailure) {
        return Result.failure(failure);
      }
      return _recordEnvelopeFailure(
        envelope: envelope,
        failure: failure,
        progress: progress,
      );
    }
    progress.held += 1;
    return const Result.success(null);
  }

  /// Records one envelope's failure against that envelope, and returns.
  ///
  /// It returns failure only when the store could not record the outcome, which
  /// is the single condition under which continuing is unsafe: a run that
  /// cannot write cannot make progress, and would spin. Everything else stays
  /// where it belongs — on the envelope — so a mailbox holding one unopenable
  /// message still drains, still acknowledges, and still sends.
  Future<Result<void>> _recordEnvelopeFailure({
    required SyncEnvelope envelope,
    required Failure failure,
    required _RunProgress progress,
  }) {
    if (_isRejectableEnvelopeFailure(failure)) {
      return _quarantineEnvelope(
        envelope: envelope,
        failure: failure,
        progress: progress,
      );
    }
    final transient = _isTransientEnvelopeFailure(failure);
    if (!transient &&
        envelope.inspectionFailures + 1 >= limits.maximumInspectionAttempts) {
      // A cause that will not succeed on a retry, tried as often as this engine
      // is willing to try it. Without a budget the envelope was re-served by
      // the server, re-fetched, re-inspected and re-failed forever, which is
      // what a frozen `pending_inbound` beside `quarantined_input=0` looks like
      // from outside the process. Quarantining marks it terminal locally; the
      // acknowledgement that follows is what makes the server stop serving it.
      return _quarantineEnvelope(
        envelope: envelope,
        failure: failure,
        progress: progress,
      );
    }
    progress.failedInspections += 1;
    return _store.recordEnvelopeInspectionRetry(
      envelopeId: envelope.id,
      retryAt: _clock.now().add(
        _retryDelay(attempt: envelope.attempt, failure: failure),
      ),
      countsAgainstBudget: !transient,
    );
  }

  // A zero draw (or a sub-second deadline rounded down by Drift) must not
  // make the same batch immediately eligible in this pass.
  Duration _retryDelay({required int attempt, required Failure failure}) {
    final delay = retryPolicy.delayFor(
      attempt: attempt,
      failure: failure,
      jitter: _jitter,
    );
    return delay < limits.minimumInspectionRetry
        ? limits.minimumInspectionRetry
        : delay;
  }

  Future<Result<void>> _quarantineEnvelope({
    required SyncEnvelope envelope,
    required Failure failure,
    required _RunProgress progress,
  }) async {
    final rejected = await _store.recordEnvelopeRejection(
      envelopeId: envelope.id,
      reasonCode: _rejectionReason(failure),
    );
    if (rejected case FailureResult(failure: final storageFailure)) {
      return Result.failure(storageFailure);
    }
    progress.quarantined += 1;
    return const Result.success(null);
  }

  Future<Result<void>> _flushAcknowledgements(_RunProgress progress) async {
    for (
      var index = 0;
      index < limits.maximumAcknowledgementBatchesPerRun;
      index += 1
    ) {
      final now = _clock.now();
      if (_standDown.standDownRequested) return const Result.success(null);
      final batchResult = await _store.beginAcknowledgementBatch(
        now: now,
        maximumIds: limits.acknowledgementBatchSize,
      );
      if (batchResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final batch = (batchResult as Success<AcknowledgementBatch?>).value;
      if (batch == null) {
        return const Result.success(null);
      }
      if (_standDown.standDownRequested) return const Result.success(null);
      final response = await _remote.acknowledge(batch.envelopeIds);
      if (response case FailureResult(failure: final failure)) {
        final retry = await _store.recordAcknowledgementFailure(
          batch: batch,
          retryAt: now.add(
            retryPolicy.delayFor(
              attempt: batch.attempt,
              failure: failure,
              jitter: _jitter,
            ),
          ),
        );
        if (retry case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        progress.fail(failure);
        return const Result.success(null);
      }
      final recorded = await _store.recordAcknowledgementSuccess(
        batch: batch,
        now: now,
      );
      if (recorded case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      progress.acknowledged += batch.envelopeIds.length;
      if (batch.heldSenders.isNotEmpty) {
        // Verification may have found no releasable rows while this ACK was in flight.
        final released = await _releaseVerifiedHeldSenders(
          batch.heldSenders.toList(),
        );
        if (released case FailureResult(failure: final failure)) {
          return Result.failure(failure);
        }
        if ((released as Success<int>).value > 0) {
          final inspected = await _processInbox(progress);
          if (inspected is FailureResult<void>) return inspected;
          await _runPostInboxWork();
        }
      }
    }
    return const Result.success(null);
  }

  Future<Result<void>> _refreshStaleDevices() async {
    if (_standDown.standDownRequested) return const Result.success(null);
    final pending = await _store.pendingStaleDeviceRefreshes(now: _clock.now());
    if (pending case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    var count = 0;
    for (final work
        in (pending as Success<List<StaleDeviceRefreshWork>>).value) {
      if (_standDown.standDownRequested ||
          count >= limits.maximumStaleRefreshesPerRun) {
        break;
      }
      count += 1;
      final refreshed = await _staleDeviceRefresh.refreshUserDevices(
        work.userId,
      );
      if (refreshed case FailureResult(failure: final failure)) {
        final retryAt = _clock.now().add(
          retryPolicy.delayFor(
            attempt: work.attempt,
            failure: failure,
            jitter: _jitter,
          ),
        );
        final recorded = await _store.retryStaleDeviceRefresh(
          userId: work.userId,
          retryAt: retryAt,
        );
        if (recorded case FailureResult(failure: final storageFailure)) {
          return Result.failure(storageFailure);
        }
        continue;
      }
      final completed = await _store.completeStaleDeviceRefresh(work.userId);
      if (completed case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
    }
    return const Result.success(null);
  }

  /// Whether one answer accounts for exactly the batch that was sent.
  ///
  /// Every device the server names must be one this batch addressed, and
  /// `accepted` must be the batch less the two kinds it did not write: the
  /// stale devices, which are gone, and the full ones, which are live and out
  /// of room. An answer that does not add up is not a partial success to
  /// record — it is a response this client cannot act on, so the batch is
  /// retried whole.
  bool _isValidAcceptance(OutboxBatch batch, OutboxAcceptance acceptance) {
    final targetIds = batch.targets
        .map((target) => target.recipientDeviceId)
        .toSet();
    return targetIds.containsAll(acceptance.staleDeviceIds) &&
        targetIds.containsAll(acceptance.fullDeviceIds) &&
        acceptance.accepted ==
            batch.targets.length -
                acceptance.staleDeviceIds.length -
                acceptance.fullDeviceIds.length;
  }

  bool _isPermanentSendFailure(Failure failure) {
    if (failure is ValidationFailure) {
      return true;
    }
    return failure is BackendFailure &&
        const {
          BackendFailureCode.invalidRequest,
          BackendFailureCode.badBucket,
          // The route refused this body's size or this method outright. Both
          // are client defects, and sending the same bytes again answers the
          // same way for as long as the outbox keeps trying.
          BackendFailureCode.payloadTooLarge,
          BackendFailureCode.methodNotAllowed,
        }.contains(failure.code);
  }

  bool _isRejectableEnvelopeFailure(Failure failure) =>
      failure is ValidationFailure ||
      (failure is SecurityFailure &&
          failure.kind != SecurityFailureKind.policyBlocked);

  /// Whether a cause may succeed later without anything about the envelope
  /// changing.
  ///
  /// A transient cause never consumes the attempt budget. A device that is
  /// offline, rate limited, out of storage or momentarily out of entropy has
  /// learned nothing about the bytes in hand, and spending the budget on it
  /// would quarantine messages this device could have opened. Everything not
  /// listed here has already been decided: the native core refused these bytes,
  /// policy rejected them, or the protocol is one this build does not
  /// implement — and no later attempt changes any of those.
  bool _isTransientEnvelopeFailure(Failure failure) => switch (failure) {
    TransportFailure() => true,
    StorageFailure() => true,
    CancellationFailure() => true,
    AuthenticationFailure() => true,
    BackendFailure(:final code) =>
      code == BackendFailureCode.throttled ||
          code == BackendFailureCode.quotaExceeded ||
          // Every 5xx: an outage, a disk the operator has to free, an internal
          // failure, and whatever a proxy answered that the mapper could not
          // name. None of them is a fact about these bytes, so none of them
          // may retire the work — the alternative is a message dropped
          // because a server hiccuped once.
          code == BackendFailureCode.unavailable ||
          code == BackendFailureCode.storageFull ||
          code == BackendFailureCode.serverError ||
          code == BackendFailureCode.unknown,
    CryptoCoreFailure(:final code) =>
      code == CryptoCoreFailureCode.resourceExhausted ||
          code == CryptoCoreFailureCode.entropyUnavailable,
    ValidationFailure() ||
    SecurityFailure() ||
    UnsupportedProtocolFailure() => false,
  };

  int _rejectionReason(Failure failure) => switch (failure.category) {
    FailureCategory.validation => 1,
    FailureCategory.security => 2,
    FailureCategory.unsupportedProtocol => 3,
    _ => 4,
  };
}

/// What one run has done so far, and the one failure it will report.
///
/// A run used to return the moment any stage failed, which is why a device with
/// an unopenable envelope in its inbox never reached its own outbox. Progress
/// accumulates here instead and the run finishes; a failure that says the
/// session rather than one envelope is unhealthy is held in [failure] and
/// returned at the end, so the supervisor still backs off on a transport that
/// will not carry a request.
final class _RunProgress {
  int drainedPages = 0;
  int inspected = 0;
  int acknowledged = 0;
  int sent = 0;
  int prepared = 0;
  int quarantined = 0;
  int failedInspections = 0;
  int held = 0;
  bool deferred = false;
  Failure? failure;

  /// Keeps the first such failure. A later one is a consequence of the first
  /// far more often than it is new information.
  void fail(Failure value) => failure ??= value;

  SyncRunReport report() => SyncRunReport(
    drainedPages: drainedPages,
    inspectedEnvelopes: inspected,
    acknowledgedEnvelopes: acknowledged,
    sentTargets: sent,
    deferred: deferred,
    quarantinedEnvelopes: quarantined,
    failedInspections: failedInspections,
    preparedSends: prepared,
    heldEnvelopes: held,
  );
}
