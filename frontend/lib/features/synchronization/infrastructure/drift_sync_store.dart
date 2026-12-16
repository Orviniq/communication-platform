import 'dart:async';
import 'dart:convert';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/application/sync_retry_policy.dart';
import 'package:communication_platform/core/protocol/pairwise_sync_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_evidence.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/groups/domain/group_model.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_event_projector.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/server_config/application/server_config_snapshot.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_inbox_rows.dart';
import 'package:communication_platform/features/voice/domain/room_model.dart';
import 'package:communication_platform/features/voice/infrastructure/drift_room_repository.dart';
import 'package:drift/drift.dart';

/// The persisted ordinals of `pending_send_preparations.state`.
const int _preparationOwed = 0;
const int _preparationFailed = 1;

/// The quarantine reason of a follow-up whose initial left the held set before
/// it could join it: the security reason today's code gives an envelope with
/// no session.
const int _heldFollowUpOrphanReason = 2;
const String _queueGapNoticePendingKey = 'contact.queue_gap_notice_pending';

final class DriftSyncStore implements DurableSyncStore, HeldSessionLookupPort {
  const DriftSyncStore(
    this.database, {
    this.config = const FixedServerConfig.fallback(),
    this.identityCrypto,
    this.contactControlCrypto,
    this.applicationProtocol,
    this.clock,
    this.verificationObserver,
    this.mayDeliverProfileKey,
    this.maximumInboxEntries = 10000,
    this.maximumOutboxTargets = 50000,
    this.maximumHeldPerSender = HeldEnvelopePolicy.maximumPerSender,
    this.maximumHeldTotal = HeldEnvelopePolicy.maximumTotal,
    this.projectionWindow = const Duration(milliseconds: 250),
    this.ownershipGuard,
  }) : assert(maximumInboxEntries > 0),
       assert(maximumOutboxTargets > 0),
       assert(maximumHeldPerSender > 0),
       assert(maximumHeldTotal >= maximumHeldPerSender),
       assert(projectionWindow >= Duration.zero);

  final LocalDatabase database;
  final IdentityCryptoPort? identityCrypto;
  final ContactControlCryptoPort? contactControlCrypto;
  final ApplicationProtocolPort? applicationProtocol;
  final TimeSource? clock;
  final PeerVerificationObserver? verificationObserver;
  final ContactStoreOwnershipGuard? ownershipGuard;
  final Future<bool> Function(String operationId, String peer)?
  mayDeliverProfileKey;

  /// The deployment's ceilings, which this store measures the server's answers
  /// against and cuts its own batches to.
  ///
  /// It holds the same numbers the transport does, and must: a page the
  /// transport accepted and this refused would be an envelope lost between two
  /// copies of one limit.
  final ServerConfigSnapshot config;

  final int maximumInboxEntries;
  final int maximumOutboxTargets;

  /// The held-marked rows one claimed sender, and the whole phone, may keep
  /// (ADR-093 D14). Fields so a test can reach a limit without writing 128
  /// rows; the application uses [HeldEnvelopePolicy]'s values.
  final int maximumHeldPerSender;
  final int maximumHeldTotal;

  /// How long [watchProjection] holds a value before re-emitting.
  ///
  /// A knob so a test can collapse it to one turn of the event loop rather than
  /// wait out a real timer. In the application it is a quarter of a second,
  /// which is invisible next to the socket and REST round trips either side of
  /// it and short enough that a queued send is still signalled promptly: a
  /// window is only ever open because the engine just wrote something, and an
  /// idle process has no open window to wait out.
  final Duration projectionWindow;

  static const _retryCandidates = '''
    SELECT next_attempt_at AS candidate FROM inbox_envelopes
      WHERE processing_state IN (0, 1, 2, 3) AND next_attempt_at IS NOT NULL
    UNION ALL
    SELECT next_attempt_at AS candidate FROM outbox_operations
      WHERE attempt_state IN (0, 1, 2) AND next_attempt_at IS NOT NULL
    UNION ALL
    SELECT next_attempt_at AS candidate FROM pending_send_preparations
      WHERE state = 0 AND next_attempt_at IS NOT NULL
    UNION ALL
    SELECT reconnect_at AS candidate FROM sync_checkpoint
      WHERE reconnect_at IS NOT NULL
''';

  @override
  Future<Result<DateTime?>> readNextRetryAfter(DateTime deadline) async {
    try {
      return Result.success(
        await database.transaction(() async {
          final row = await database
              .customSelect(
                'SELECT MIN(candidate) AS next_retry FROM ($_retryCandidates) WHERE candidate > ?',
                variables: [Variable.withDateTime(deadline)],
              )
              .getSingle();
          return _earliestInitialNoticeRetry(
            row.readNullable<DateTime>('next_retry'),
            await _readScheduledInitialNotices(),
            after: deadline,
          );
        }),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Stream<SyncProjection> watchProjection() async* {
    await _ensureCheckpoint();
    yield* _conflated(
      _projectionQuery().watchSingle().asyncMap(
        (row) => row.read<bool>('has_initial_notices')
            ? _readProjection()
            : _projectionFromRow(row),
      ),
      // Growth of the durable outbox is never held back. It is the one
      // transition in this projection that somebody is waiting on — a message
      // the user has already sent, whose only route out of this process is a
      // listener noticing the depth rise — so it goes out the moment it
      // happens, and the window governs everything else.
      urgent: (previous, next) => next.outboxDepth > previous.outboxDepth,
    );
  }

  /// One projection at a time, and never more often than [projectionWindow].
  ///
  /// The query above is a three-subquery aggregate over `sync_checkpoint`,
  /// `inbox_envelopes` and `outbox_operations` — precisely the three tables the
  /// engine writes on every state transition — so an unconflated watch re-runs
  /// the whole aggregate once per write and re-delivers it to every listener.
  ///
  /// Every property a listener depends on survives. The first value is emitted
  /// immediately, which is what lets a restart replay the durable outbox depth
  /// and drain what was queued before the process died. The last value of every
  /// window is always emitted, so no state is skipped — only the intermediate
  /// values a writer passed through on its way there. And a value [urgent]
  /// accepts bypasses an open window entirely, so conflation can never cost a
  /// send its latency.
  Stream<T> _conflated<T>(
    Stream<T> source, {
    required bool Function(T previous, T next) urgent,
  }) {
    late StreamController<T> controller;
    StreamSubscription<T>? subscription;
    Timer? timer;
    var hasPending = false;
    late T pending;
    T? emitted;
    var closed = false;

    void emit(T value) {
      emitted = value;
      if (!controller.isClosed) {
        controller.add(value);
      }
    }

    void openWindow() {
      timer = Timer(projectionWindow, () {
        timer = null;
        if (!hasPending) {
          return;
        }
        hasPending = false;
        emit(pending);
        openWindow();
      });
    }

    controller = StreamController<T>(
      onListen: () {
        subscription = source.listen(
          (value) {
            final previous = emitted;
            if (timer == null ||
                (previous != null && urgent(previous, value))) {
              // Whatever was waiting is superseded: this value is newer, and it
              // is going out now. The window restarts from here so an urgent
              // value does not become a way to bypass conflation entirely.
              timer?.cancel();
              hasPending = false;
              emit(value);
              openWindow();
              return;
            }
            pending = value;
            hasPending = true;
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!controller.isClosed) {
              controller.addError(error, stackTrace);
            }
          },
          onDone: () {
            closed = true;
            // A trailing value is never dropped: the source ending is the last
            // chance to deliver it.
            if (hasPending) {
              hasPending = false;
              emit(pending);
            }
            timer?.cancel();
            timer = null;
            unawaited(controller.close());
          },
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () async {
        timer?.cancel();
        timer = null;
        hasPending = false;
        if (!closed) {
          await subscription?.cancel();
        }
        subscription = null;
      },
    );
    return controller.stream;
  }

  @override
  Future<Result<SyncProjection>> readProjection() async {
    try {
      await _ensureCheckpoint();
      return Result.success(await _readProjection());
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Selectable<QueryRow> _projectionQuery() => database.customSelect(
    '''
SELECT
  c.highest_contiguous_acked_sequence,
  c.pruned_through,
  c.queue_gap_state,
  c.connection_phase,
  c.reconnect_at,
  c.last_successful_sync_at,
  EXISTS (SELECT 1 FROM local_preferences
    WHERE preference_key GLOB '${DriftContactRepository.pendingInitialNoticePrefix}*'
  ) AS has_initial_notices,
  (SELECT COUNT(*) FROM inbox_envelopes WHERE processing_state NOT IN (4, 5)) AS inbox_depth,
  (SELECT COUNT(*) FROM (
    SELECT operation_id FROM outbox_operations WHERE attempt_state IN (0, 1, 2)
    UNION
    SELECT operation_id FROM pending_send_preparations WHERE state = 0
    UNION
    SELECT operation_id FROM group_outbound_objects WHERE delivery_state = 1
    UNION
    SELECT operation_id FROM room_outbound_objects WHERE delivery_state = 1
  )) AS outbox_depth,
  (SELECT MIN(candidate) FROM (
    $_retryCandidates
  )) AS next_retry_at
FROM sync_checkpoint c
WHERE c.singleton_id = 1
''',
    readsFrom: {
      database.syncCheckpoints,
      database.inboxEnvelopes,
      database.outboxOperations,
      database.pendingSendPreparations,
      database.groupOutboundObjects,
      database.roomOutboundObjects,
      database.localPreferences,
      database.accountSessions,
      database.secureSecrets,
      database.blockedPeers,
      database.securityPostures,
    },
  );

  Future<SyncProjection> _readProjection() => database.transaction(() async {
    final row = await _projectionQuery().getSingle();
    if (!row.read<bool>('has_initial_notices')) return _projectionFromRow(row);
    final notices = await _readScheduledInitialNotices();
    var owedNotices = notices.length;
    if (notices.any((notice) => notice.operationId != null)) {
      // A crash can leave an obligation after committing exact ciphertext.
      // Keep its deadline but count the logical operation only once.
      final outbox = database.outboxOperations;
      final active =
          await (database.selectOnly(outbox, distinct: true)
                ..addColumns([outbox.operationId])
                ..where(
                  outbox.attemptState.isIn([0, 1, 2]) &
                      outbox.operationId.like('verify-notice:%'),
                ))
              .map((row) => row.read(outbox.operationId))
              .get();
      final prepared = active.toSet();
      owedNotices -= notices
          .where((notice) => prepared.contains(notice.operationId))
          .length;
    }
    return _projectionFromRow(
      row,
      owedNotices: owedNotices,
      nextRetryAt: _earliestInitialNoticeRetry(
        row.readNullable<DateTime>('next_retry_at'),
        notices,
      ),
    );
  });

  Future<List<PendingInitialVerificationNotice>>
  _readScheduledInitialNotices() => DriftContactRepository(
    database,
    ownershipGuard: ownershipGuard,
  ).readScheduledInitialVerificationNotices();

  DateTime? _earliestInitialNoticeRetry(
    DateTime? earliest,
    List<PendingInitialVerificationNotice> notices, {
    DateTime? after,
  }) {
    for (final notice in notices) {
      final due = notice.nextAttemptAt;
      if (due != null &&
          (after == null || due.isAfter(after)) &&
          (earliest == null || due.isBefore(earliest))) {
        earliest = due;
      }
    }
    return earliest;
  }

  @override
  Future<Result<void>> queuePreparedOperation({
    required String operationId,
    required String eventId,
    required List<PreparedOutboxTarget> targets,
  }) async {
    if (operationId.isEmpty ||
        eventId.isEmpty ||
        targets.isEmpty ||
        targets.any(
          (target) =>
              !_isUuid(target.recipientDeviceId) ||
              target.recipientUserId.isEmpty ||
              !config.current.envelopeBuckets.contains(
                target.exactCiphertext.length,
              ),
        )) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final sorted = List<PreparedOutboxTarget>.of(targets)
      ..sort(
        (left, right) =>
            _compareUuidBytes(left.recipientDeviceId, right.recipientDeviceId),
      );
    if (sorted
            .map((target) => target.recipientDeviceId.toLowerCase())
            .toSet()
            .length !=
        sorted.length) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.conflict),
      );
    }
    try {
      await database.guardedWrite(ownershipGuard, () async {
        final existing = await (database.select(
          database.outboxOperations,
        )..where((row) => row.operationId.equals(operationId))).get();
        if (existing.isNotEmpty) {
          if (existing.any((row) => row.eventId != eventId) ||
              !_samePreparedTargets(existing, sorted)) {
            throw const _SyncConflict();
          }
          return;
        }
        final currentCount = await _count(database.outboxOperations);
        if (currentCount + sorted.length > maximumOutboxTargets) {
          throw const _SyncCapacity();
        }
        for (var index = 0; index < sorted.length; index += 1) {
          final target = sorted[index];
          await database
              .into(database.outboxOperations)
              .insert(
                OutboxOperationsCompanion.insert(
                  operationId: operationId,
                  eventId: eventId,
                  recipientDeviceId: target.recipientDeviceId.toLowerCase(),
                  recipientUserId: Value(target.recipientUserId),
                  batchIndex: index ~/ config.current.sendBatchMax,
                  exactRecipientCiphertext: target.exactCiphertext,
                  attemptState: OutboxAttemptState.queued.index,
                ),
              );
        }
      });
      return const Result.success(null);
    } on ContactEvidenceUnavailable {
      return const Result.failure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    } on _SyncConflict {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.conflict),
      );
    } on _SyncCapacity {
      return const Result.failure(
        StorageFailure(StorageFailureKind.capacityExceeded),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> requestAuthoritativeDrain() => _write(() async {
    await _ensureCheckpointInTransaction();
    await (database.update(database.syncCheckpoints)
          ..where((row) => row.singletonId.equals(1)))
        .write(const SyncCheckpointsCompanion(drainRequested: Value(true)));
  });

  @override
  Future<Result<void>> persistDrainPage(DrainPage page) async {
    if (page.envelopes.length > config.current.drainPageMax ||
        page.prunedThrough < 0 ||
        page.envelopes.any(
          (envelope) =>
              !_isUuid(envelope.id) ||
              envelope.sequence < 1 ||
              !config.current.envelopeBuckets.contains(
                envelope.exactCiphertext.length,
              ),
        )) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.malformedServerResponse),
      );
    }
    try {
      await database.guardedWrite(ownershipGuard, () async {
        final checkpoint = await _checkpointInTransaction();
        if (page.prunedThrough < checkpoint.prunedThrough) {
          throw const _ServerInvariant();
        }
        final candidates = page.envelopes
            .where(
              (envelope) =>
                  envelope.sequence > checkpoint.highestContiguousAckedSequence,
            )
            .toList(growable: false);

        // Two set-based reads for the whole page, not two per envelope.
        //
        // A page the server re-serves is the ordinary case, not the exception:
        // an envelope stays in the mailbox until this device acknowledges it,
        // so every drain during a backlog returns rows that are already here.
        // Asking about each one individually meant roughly two hundred
        // statements inside one write transaction to establish that nothing had
        // changed. The invariant they check is unchanged — a re-served envelope
        // whose sequence or ciphertext disagrees with the stored row is still a
        // hard violation, and so is a second envelope claiming a taken
        // sequence.
        final ids = candidates
            .map((envelope) => envelope.id)
            .toList(growable: false);
        final sequences = candidates
            .map((envelope) => envelope.sequence)
            .toList(growable: false);
        final storedById = <String, InboxEnvelope>{};
        final storedBySequence = <int, InboxEnvelope>{};
        if (candidates.isNotEmpty) {
          for (final row in await (database.select(
            database.inboxEnvelopes,
          )..where((row) => row.envelopeId.isIn(ids))).get()) {
            storedById[row.envelopeId] = row;
          }
          for (final row in await (database.select(
            database.inboxEnvelopes,
          )..where((row) => row.sequence.isIn(sequences))).get()) {
            storedBySequence[row.sequence] = row;
          }
        }

        final fresh = <SyncEnvelope>[];
        for (final envelope in candidates) {
          final byId = storedById[envelope.id];
          if (byId != null) {
            if (byId.sequence != envelope.sequence ||
                !_bytesEqual(
                  byId.envelopeCiphertext,
                  envelope.exactCiphertext,
                )) {
              throw const _ServerInvariant();
            }
            continue;
          }
          if (storedBySequence.containsKey(envelope.sequence)) {
            throw const _ServerInvariant();
          }
          fresh.add(envelope);
        }

        if (fresh.isNotEmpty) {
          if (fresh.length > maximumInboxEntries ||
              await _isAtOrOverCapacity(maximumInboxEntries - fresh.length)) {
            throw const _SyncCapacity();
          }
          for (final envelope in fresh) {
            await database
                .into(database.inboxEnvelopes)
                .insert(
                  InboxEnvelopesCompanion.insert(
                    envelopeId: envelope.id,
                    sequence: envelope.sequence,
                    envelopeCiphertext: envelope.exactCiphertext,
                    processingState: InboxProcessingState.received.index,
                  ),
                  mode: InsertMode.insertOrIgnore,
                );
          }
        }
        final gapDetected =
            checkpoint.highestContiguousAckedSequence < page.prunedThrough;
        await (database.update(
          database.syncCheckpoints,
        )..where((row) => row.singletonId.equals(1))).write(
          SyncCheckpointsCompanion(
            prunedThrough: Value(page.prunedThrough),
            queueGapState: gapDetected
                ? Value(QueueGapState.recoveryRequired.index)
                : const Value.absent(),
            drainRequested: Value(page.hasMore),
          ),
        );
        if (gapDetected) {
          // A lost envelope may have carried any group's control event, so
          // every group this device follows asks a member for its state. The
          // gap closes when the last of those requests is answered.
          await DriftGroupRepository(
            database,
          ).recordQueueGapInsideTransaction();
          // Or any room's, a removal included: every active room waits for a
          // member's answer before it joins a call, invites or renames. Each
          // room waits on its own answer and holds no part of the gap open.
          await DriftRoomRepository(database).recordQueueGapInsideTransaction();
          await database
              .into(database.localPreferences)
              .insertOnConflictUpdate(
                LocalPreferencesCompanion.insert(
                  preferenceKey: _queueGapNoticePendingKey,
                  valueVersion: 1,
                  valueCiphertext: Uint8List.fromList([1]),
                ),
              );
        }
      });
      return const Result.success(null);
    } on _ServerInvariant {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.malformedServerResponse),
      );
    } on _SyncCapacity {
      return const Result.failure(
        StorageFailure(StorageFailureKind.capacityExceeded),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  /// Whether the inbox already holds more than [headroom] rows.
  ///
  /// A `COUNT(*)` answers a question nobody asked. The ceiling is ten thousand
  /// rows and the only thing that matters is whether one more page fits, so
  /// this reads a single primary-key value past the headroom and stops: it
  /// touches at most `headroom + 1` index entries where the count scanned the
  /// whole table on every page of every drain.
  Future<bool> _isAtOrOverCapacity(int headroom) async {
    if (headroom < 0) {
      return true;
    }
    final probe = database.selectOnly(database.inboxEnvelopes)
      ..addColumns([database.inboxEnvelopes.envelopeId])
      ..limit(1, offset: headroom);
    return (await probe.get()).isNotEmpty;
  }

  // An earlier retry can be the initial, or a notice carried on an
  // established session. Leave dependents untouched until that row exits
  // inspection. Its deadline alone drives the wake. Held/acknowledging rows
  // leave this index, so ADR-093 still owns their follow-ups. A colliding
  // initial cannot stall traffic on an already established session.
  static final _inspectionReady = CustomExpression<bool>('''
    NOT (${PairwiseQueueSql.regular('envelope_ciphertext')}) OR NOT EXISTS (
      SELECT 1 FROM inbox_envelopes prior
      WHERE prior.processing_state IN (0, 1)
        AND substr(prior.envelope_ciphertext, 7, 16) =
            substr(inbox_envelopes.envelope_ciphertext, 7, 16)
        AND prior.sequence < inbox_envelopes.sequence
        AND (${PairwiseQueueSql.regular('prior.envelope_ciphertext')} OR (
          ${PairwiseQueueSql.initial('prior.envelope_ciphertext')}
          AND NOT EXISTS (
            SELECT 1 FROM pairwise_sessions
            WHERE session_id = substr(prior.envelope_ciphertext, 7, 16)
          )
        ))
    )
  ''');

  @override
  Future<Result<SyncEnvelope?>> beginNextEnvelopeInspection({
    required DateTime now,
  }) async {
    try {
      final envelope = await database.guardedWrite(ownershipGuard, () async {
        // Oldest due envelope first, which is what keeps healthy delivery in
        // order. It is safe to leave it that way now that an envelope that will
        // not open carries a retry time after every failure and a terminal
        // state after `maximumInspectionAttempts` of them: the row stops being
        // due instead of being picked ahead of everything else on every pass.
        final query = database.select(database.inboxEnvelopes)
          ..where(
            (row) =>
                (row.processingState.equals(
                      InboxProcessingState.received.index,
                    ) |
                    row.processingState.equals(
                      InboxProcessingState.inspecting.index,
                    )) &
                _inspectionReady &
                (row.nextAttemptAt.isNull() |
                    row.nextAttemptAt.isSmallerOrEqualValue(now)),
          )
          ..orderBy([(row) => OrderingTerm.asc(row.sequence)])
          ..limit(1);
        final row = await query.getSingleOrNull();
        if (row == null) {
          return null;
        }
        final attempt = row.attemptCount + 1;
        await (database.update(
          database.inboxEnvelopes,
        )..where((item) => item.envelopeId.equals(row.envelopeId))).write(
          InboxEnvelopesCompanion(
            processingState: Value(InboxProcessingState.inspecting.index),
            attemptCount: Value(attempt),
            nextAttemptAt: const Value(null),
          ),
        );
        return SyncEnvelope(
          id: row.envelopeId,
          sequence: row.sequence,
          attempt: attempt,
          inspectionFailures: row.inspectionFailures,
          exactCiphertext: row.envelopeCiphertext,
        );
      });
      return Result.success(envelope);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<bool>> commitOpaqueInspection({
    required String envelopeId,
    required OpaqueEnvelopeInspection inspection,
  }) async {
    if (inspection.opaqueEventId.isEmpty) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final pairwise = inspection.pairwiseCommit;
    final rawGroup = inspection.groupCommit;
    final rawRoom = inspection.roomCommit;
    if ((rawGroup != null && rawGroup is! PreparedGroupInboxCommit) ||
        (rawRoom != null && rawRoom is! PreparedRoomInboxCommit) ||
        (rawGroup != null && rawRoom != null)) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.malformedServerResponse),
      );
    }
    final group = rawGroup as PreparedGroupInboxCommit?;
    final room = rawRoom as PreparedRoomInboxCommit?;
    // A group's change and a room's are the same class of dependency: signed
    // control state, committed with the receive that carried it.
    final ({String opaqueEventId, String senderUserId, String senderDeviceId})?
    control = group != null
        ? (
            opaqueEventId: group.opaqueEventId,
            senderUserId: group.senderUserId,
            senderDeviceId: group.senderDeviceId,
          )
        : room != null
        ? (
            opaqueEventId: room.opaqueEventId,
            senderUserId: room.senderUserId,
            senderDeviceId: room.senderDeviceId,
          )
        : null;
    if ((control != null) !=
        (pairwise != null &&
            inspection.dependency == EnvelopeDependency.groupState)) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.malformedServerResponse),
      );
    }
    if (pairwise != null) {
      final expectedDependency = control == null
          ? EnvelopeDependency.directOrLocal
          : EnvelopeDependency.groupState;
      if (inspection.dependency != expectedDependency ||
          pairwise.envelopeId != envelopeId ||
          pairwise.opaqueEventId != inspection.opaqueEventId ||
          (control != null &&
              (control.opaqueEventId != inspection.opaqueEventId ||
                  control.senderUserId != pairwise.senderUserId ||
                  control.senderDeviceId != pairwise.senderDeviceId)) ||
          pairwise.sessionTransition.disposition < 0 ||
          pairwise.sessionTransition.disposition >=
              PairwiseSessionDisposition.values.length ||
          pairwise.sessionTransition.repairState < 0 ||
          pairwise.sessionTransition.repairState >=
              PairwiseRepairState.values.length ||
          pairwise.consumedOneTimePrekeys.any(
            (key) =>
                key.algorithm < 0 ||
                key.algorithm >= PairwiseOneTimePrekeyKind.values.length,
          )) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.malformedServerResponse),
        );
      }
      final receiveCommit = PairwiseReceiveCommit(
        envelopeId: pairwise.envelopeId,
        opaqueEventId: pairwise.opaqueEventId,
        senderUserId: pairwise.senderUserId,
        senderDeviceId: pairwise.senderDeviceId,
        replayMarker: pairwise.replayMarker,
        openedOpaquePayload: pairwise.openedOpaquePayload,
        signedPrekeyId: pairwise.signedPrekeyId,
        pqSignedPrekeyId: pairwise.pqSignedPrekeyId,
        sessionTransition: PairwiseSessionTransition(
          localDeviceId: pairwise.sessionTransition.localDeviceId,
          remoteUserId: pairwise.sessionTransition.remoteUserId,
          remoteDeviceId: pairwise.sessionTransition.remoteDeviceId,
          sessionId: pairwise.sessionTransition.sessionId,
          nextOpaqueState: pairwise.sessionTransition.nextOpaqueState,
          expectedStateVersion: pairwise.sessionTransition.expectedStateVersion,
          nextStateVersion: pairwise.sessionTransition.nextStateVersion,
          nextSkippedKeyCount: pairwise.sessionTransition.nextSkippedKeyCount,
          disposition: PairwiseSessionDisposition
              .values[pairwise.sessionTransition.disposition],
          repairState: PairwiseRepairState
              .values[pairwise.sessionTransition.repairState],
          repairAuthorization: pairwise.sessionTransition.repairAuthorization,
        ),
        demotedExistingSessionTransition:
            pairwise.demotedExistingSessionTransition == null
            ? null
            : PairwiseSessionTransition(
                localDeviceId:
                    pairwise.demotedExistingSessionTransition!.localDeviceId,
                remoteUserId:
                    pairwise.demotedExistingSessionTransition!.remoteUserId,
                remoteDeviceId:
                    pairwise.demotedExistingSessionTransition!.remoteDeviceId,
                sessionId: pairwise.demotedExistingSessionTransition!.sessionId,
                nextOpaqueState:
                    pairwise.demotedExistingSessionTransition!.nextOpaqueState,
                expectedStateVersion: pairwise
                    .demotedExistingSessionTransition!
                    .expectedStateVersion,
                nextStateVersion:
                    pairwise.demotedExistingSessionTransition!.nextStateVersion,
                nextSkippedKeyCount: pairwise
                    .demotedExistingSessionTransition!
                    .nextSkippedKeyCount,
                disposition:
                    PairwiseSessionDisposition.values[pairwise
                        .demotedExistingSessionTransition!
                        .disposition],
                repairState:
                    PairwiseRepairState.values[pairwise
                        .demotedExistingSessionTransition!
                        .repairState],
                repairAuthorization: pairwise
                    .demotedExistingSessionTransition!
                    .repairAuthorization,
              ),
        replacedSessionId: pairwise.replacedSessionId,
        deviceStateTransition: pairwise.deviceStateTransition == null
            ? null
            : PairwiseDeviceStateTransition(
                nextOpaqueState:
                    pairwise.deviceStateTransition!.nextOpaqueState,
                expectedStateVersion:
                    pairwise.deviceStateTransition!.expectedStateVersion,
                nextStateVersion:
                    pairwise.deviceStateTransition!.nextStateVersion,
              ),
        consumedOneTimePrekeys: [
          for (final key in pairwise.consumedOneTimePrekeys)
            ConsumedPairwiseOneTimePrekey(
              kind: PairwiseOneTimePrekeyKind.values[key.algorithm],
              keyId: key.keyId,
            ),
        ],
        applicationEvent: pairwise.applicationEvent,
        unsupportedApplicationEvent: pairwise.unsupportedApplicationEvent,
        deviceControlEvent: pairwise.deviceControlEvent,
        contactControl: pairwise.contactControl,
        contactControlPlan: pairwise.contactControlPlan,
        profilePublishPlan: pairwise.profilePublishPlan,
        discardOpenedPayload: pairwise.discardOpenedPayload,
        deferredApplicationProjection: pairwise.deferredApplicationProjection,
        historyApplicationEvents: pairwise.historyApplicationEvents,
        deferredHistoryApplicationEvents:
            pairwise.deferredHistoryApplicationEvents,
      );
      final pairwiseStore = DriftPairwiseTransportStore(
        database,
        config: config,
        identityCrypto: identityCrypto,
        contactControlCrypto: contactControlCrypto,
        applicationProtocol: applicationProtocol,
        clock: clock,
        ownershipGuard: ownershipGuard,
      );
      if (room != null) {
        final roomRepository = DriftRoomRepository(database);
        return pairwiseStore.commitPreparedReceiveWithAdditionalTransaction(
          commit: receiveCommit,
          dependency: EnvelopeDependency.groupState,
          additionalCommit: () => switch (room) {
            PreparedRoomInboxTransition(
              :final expectedPrevious,
              :final next,
              :final prepared,
            ) =>
              roomRepository.commitTransitionInsideTransaction(
                expectedPrevious: expectedPrevious,
                next: next,
                prepared: prepared,
              ),
            PreparedRoomInboxQuarantine(
              :final record,
              :final retainLifecycle,
              :final completesStateRequest,
            ) =>
              roomRepository.quarantineInsideTransaction(
                record,
                retainLifecycle: retainLifecycle,
                completesStateRequest: completesStateRequest,
              ),
            PreparedRoomInboxStateRequest(:final roomId, :final peerUserId) =>
              roomRepository.recordStateRequestInsideTransaction(
                roomId: roomId,
                peerUserId: peerUserId,
              ),
            PreparedRoomInboxOutbound(:final work) =>
              roomRepository.queueOutboundInsideTransaction(work),
            PreparedRoomInboxStateCurrent(
              :final roomId,
              :final controlRevision,
              :final controlStateHash,
            ) =>
              roomRepository.confirmStateCurrentInsideTransaction(
                roomId: roomId,
                controlRevision: controlRevision,
                controlStateHash: controlStateHash,
              ),
          },
        );
      }
      if (group == null) {
        final committed = await pairwiseStore.commitPreparedReceive(
          receiveCommit,
        );
        if (committed case Success(value: final applied) when applied) {
          final plan = pairwise.contactControlPlan;
          if (plan is OwnDeviceVerificationCommitPlan &&
              plan.releaseHeldEnvelopesForUserId != null) {
            final releaseUserId = plan.releaseHeldEnvelopesForUserId!;
            if (verificationObserver != null) {
              try {
                await verificationObserver!.peerVerified(releaseUserId);
              } on Object {
                // Best effort: the trust record is committed.
              }
            } else {
              await releaseHeldEnvelopes(
                senderUserId: releaseUserId,
                dueAt: (clock?.now() ?? DateTime.now()).add(
                  const Duration(seconds: 1),
                ),
              );
            }
          }
        }
        return committed;
      }
      final groupRepository = DriftGroupRepository(database);
      return pairwiseStore.commitPreparedReceiveWithAdditionalTransaction(
        commit: receiveCommit,
        dependency: EnvelopeDependency.groupState,
        additionalCommit: () => switch (group) {
          PreparedGroupInboxTransition(
            :final expectedPrevious,
            :final next,
            :final prepared,
          ) =>
            groupRepository.commitTransitionInsideTransaction(
              expectedPrevious: expectedPrevious,
              next: next,
              prepared: prepared,
            ),
          PreparedGroupInboxQuarantine(
            :final record,
            :final retainLifecycle,
            :final completesStateRequest,
          ) =>
            groupRepository.quarantineInsideTransaction(
              record,
              retainLifecycle: retainLifecycle,
              completesStateRequest: completesStateRequest,
            ),
          PreparedGroupInboxStateRequest(:final groupId, :final peerUserId) =>
            groupRepository.recordStateRequestInsideTransaction(
              groupId: groupId,
              peerUserId: peerUserId,
            ),
          PreparedGroupInboxOutbound(:final work) =>
            groupRepository.queueOutboundInsideTransaction(work),
          PreparedGroupInboxStateCurrent(
            :final groupId,
            :final controlRevision,
            :final controlStateHash,
          ) =>
            groupRepository.confirmStateCurrentInsideTransaction(
              groupId: groupId,
              controlRevision: controlRevision,
              controlStateHash: controlStateHash,
            ),
        },
      );
    }
    try {
      final applied = await database.guardedWrite(ownershipGuard, () async {
        final envelope = await (database.select(
          database.inboxEnvelopes,
        )..where((row) => row.envelopeId.equals(envelopeId))).getSingleOrNull();
        if (envelope == null ||
            envelope.processingState != InboxProcessingState.inspecting.index) {
          throw const _SyncConflict();
        }
        final inserted = await database
            .into(database.inboxEventDeduplications)
            .insert(
              InboxEventDeduplicationsCompanion.insert(
                opaqueEventId: inspection.opaqueEventId,
                firstEnvelopeId: envelopeId,
                dependencyClass: inspection.dependency.index,
              ),
              mode: InsertMode.insertOrIgnore,
            );
        await (database.update(
          database.inboxEnvelopes,
        )..where((row) => row.envelopeId.equals(envelopeId))).write(
          committedInboxRow(
            envelope,
            opaqueEventId: inspection.opaqueEventId,
            dependency: inspection.dependency,
          ),
        );
        return inserted > 0;
      });
      return Result.success(applied);
    } on _SyncConflict {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.conflict),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> recordEnvelopeInspectionRetry({
    required String envelopeId,
    required DateTime retryAt,
    required bool countsAgainstBudget,
  }) => _write(() async {
    // Read-modify-write inside the caller's transaction rather than a bare
    // increment expression, so the value the budget is checked against is the
    // value this row actually holds.
    final row = await (database.select(
      database.inboxEnvelopes,
    )..where((item) => item.envelopeId.equals(envelopeId))).getSingleOrNull();
    if (row == null) {
      return;
    }
    await (database.update(
      database.inboxEnvelopes,
    )..where((item) => item.envelopeId.equals(envelopeId))).write(
      InboxEnvelopesCompanion(
        processingState: Value(InboxProcessingState.received.index),
        inspectionFailures: countsAgainstBudget
            ? Value(row.inspectionFailures + 1)
            : const Value.absent(),
        nextAttemptAt: Value(retryAt),
      ),
    );
  });

  @override
  Future<Result<void>> recordEnvelopeRejection({
    required String envelopeId,
    required int reasonCode,
  }) => _write(() async {
    final row = await _inboxRow(envelopeId);
    if (row != null && isHeldMarked(row)) {
      // A released envelope that failed its new inspection: a forged sender,
      // a forged follow-up, a core that refused it.
      await _retireHeldRowInsideTransaction(row, reasonCode: reasonCode);
      return;
    }
    await _insertQuarantineInsideTransaction(reasonCode);
    await (database.update(
      database.inboxEnvelopes,
    )..where((row) => row.envelopeId.equals(envelopeId))).write(
      InboxEnvelopesCompanion(
        processingState: Value(InboxProcessingState.readyToAcknowledge.index),
        readyToAcknowledge: const Value(true),
        nextAttemptAt: const Value(null),
      ),
    );
    await _trimQuarantineInsideTransaction();
  });

  @override
  Future<Result<void>> recordEnvelopeHold({
    required String envelopeId,
    required HeldEnvelopeInspection hold,
    required DateTime now,
  }) async {
    try {
      await database.guardedWrite(ownershipGuard, () async {
        final row = await _inboxRow(envelopeId);
        if (row == null ||
            row.processingState != InboxProcessingState.inspecting.index) {
          throw const _SyncConflict();
        }
        if (isHeldMarked(row)) {
          // Released, inspected and held again: the peer is not verified any
          // more. The server copy went when the row was first held, so it is
          // acknowledged as it stands, and its hold time stays the first one,
          // which is what its expiry and its prekey count from.
          await _updateInboxRow(
            envelopeId,
            InboxEnvelopesCompanion(
              processingState: Value(InboxProcessingState.held.index),
              readyToAcknowledge: const Value(false),
              nextAttemptAt: const Value(null),
              heldSenderUserId: Value(hold.claimedSenderUserId),
              heldSessionId: Value(hold.sessionId),
              heldInitial: Value(hold.initial),
            ),
          );
          return;
        }
        if (!hold.initial && !await _hasOneHeldInitial(hold.sessionId)) {
          await _rejectOrphanedFollowUpInsideTransaction(envelopeId);
          return;
        }
        // Room first, oldest first. The oldest held-marked row of a sender is
        // its first initial, and it leaves with every follow-up of its
        // session, so one eviction usually makes room for more than one row.
        while (await _heldCount(senderUserId: hold.claimedSenderUserId) >=
            maximumHeldPerSender) {
          final oldest = await _oldestHeldRow(
            senderUserId: hold.claimedSenderUserId,
          );
          await _retireHeldRowInsideTransaction(
            oldest!,
            reasonCode: HeldEnvelopePolicy.evictedReason,
          );
        }
        while (await _heldCount() >= maximumHeldTotal) {
          final oldest = await _oldestHeldRow();
          await _retireHeldRowInsideTransaction(
            oldest!,
            reasonCode: HeldEnvelopePolicy.evictedReason,
          );
        }
        if (!hold.initial && !await _hasOneHeldInitial(hold.sessionId)) {
          // Its initial was the row the limit just took.
          await _rejectOrphanedFollowUpInsideTransaction(envelopeId);
          return;
        }
        // Acknowledged in the next batch, beside every other envelope this
        // pass inspected (D15). The exact ciphertext is already in this row,
        // which is what the acknowledgement asks for first.
        await _updateInboxRow(
          envelopeId,
          InboxEnvelopesCompanion(
            processingState: Value(
              InboxProcessingState.readyToAcknowledge.index,
            ),
            readyToAcknowledge: const Value(true),
            nextAttemptAt: const Value(null),
            heldSenderUserId: Value(hold.claimedSenderUserId),
            heldSessionId: Value(hold.sessionId),
            heldInitial: Value(hold.initial),
            heldAt: Value(now),
          ),
        );
        if (hold.unverifiedNoticeClaim case final plan?) {
          await DriftContactRepository(
            database,
            crypto: identityCrypto,
            clock: clock?.now,
            ownershipGuard: ownershipGuard,
          ).storeVerificationClaimInsideTransaction(
            PeerVerificationClaim(
              subjectUserId: plan.subjectUserId,
              peerUserId: plan.peerUserId,
              signerUserId: plan.signerUserId,
              subjectMasterPublic: plan.subjectMasterPublic,
              signature: plan.signature,
              rawNoticeBytes: plan.rawNoticeBytes,
              replyRequested: plan.replyRequested,
              receivedAtMs: plan.receivedAtMs,
              fromSnapshot: plan.fromSnapshot,
            ),
          );
        }
      });
      return const Result.success(null);
    } on _SyncConflict {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.conflict),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<int>> expireHeldEnvelopes({required DateTime now}) async {
    final cutoff = now.subtract(HeldEnvelopePolicy.lifetime);
    try {
      final retired = await database.guardedWrite(ownershipGuard, () async {
        // Unordered, so the read walks the held set's partial index and not
        // the inbox's sequence index; it is at most 128 rows, and they are
        // put in mailbox order here.
        final expired =
            await (database.select(database.inboxEnvelopes)..where(
                    (row) =>
                        row.heldSenderUserId.isNotNull() &
                        row.heldAt.isSmallerOrEqualValue(cutoff),
                  ))
                  .get()
              ..sort((left, right) => left.sequence.compareTo(right.sequence));
        var count = 0;
        for (final candidate in expired) {
          // An expired initial takes its follow-ups with it, so a row this
          // loop has not reached yet may have left already.
          final current = await _inboxRow(candidate.envelopeId);
          if (current == null || !isHeldMarked(current)) {
            continue;
          }
          count += await _retireHeldRowInsideTransaction(
            current,
            reasonCode: HeldEnvelopePolicy.expiredReason,
          );
        }
        return count;
      });
      return Result.success(retired);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<List<String>>> readReleasableHeldSenders() async {
    try {
      final sender = database.inboxEnvelopes.heldSenderUserId;
      final query = database.selectOnly(database.inboxEnvelopes, distinct: true)
        ..addColumns([sender])
        ..where(
          sender.isNotNull() &
              database.inboxEnvelopes.processingState.equals(
                InboxProcessingState.held.index,
              ),
        )
        ..orderBy([OrderingTerm.asc(sender)]);
      final senders = await query.map((row) => row.read(sender)!).get();
      return Result.success(List.unmodifiable(senders));
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  /// Rows still waiting for their acknowledgement stay where they are: a
  /// released row has no server copy, so one released before its
  /// acknowledgement landed would be acknowledged by nothing. The engine's
  /// sweep moves it once it has.
  @override
  Future<Result<int>> releaseHeldEnvelopes({
    required String senderUserId,
    required DateTime dueAt,
  }) async {
    try {
      final moved =
          await (database.update(database.inboxEnvelopes)..where(
                (row) =>
                    row.heldSenderUserId.equals(senderUserId.toLowerCase()) &
                    row.processingState.equals(InboxProcessingState.held.index),
              ))
              .write(
                InboxEnvelopesCompanion(
                  processingState: Value(InboxProcessingState.received.index),
                  nextAttemptAt: Value(dueAt),
                ),
              );
      return Result.success(moved);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Stream<List<HeldSender>> watchHeldSenders() {
    final query = database.customSelect(
      '''
SELECT
  held_sender_user_id,
  COUNT(*) AS held_count,
  MAX(held_at) AS latest_held_at
FROM inbox_envelopes
WHERE held_sender_user_id IS NOT NULL AND processing_state IN (2, 3, 5)
  AND NOT EXISTS (
    SELECT 1 FROM blocked_peers b
    WHERE b.user_id = held_sender_user_id AND b.blocked = 1
  )
GROUP BY held_sender_user_id
ORDER BY held_sender_user_id
''',
      readsFrom: {database.inboxEnvelopes, database.blockedPeers},
    );
    return query
        .watch()
        .map(
          (rows) => List<HeldSender>.unmodifiable([
            for (final row in rows)
              HeldSender(
                userId: row.read<String>('held_sender_user_id'),
                count: row.read<int>('held_count'),
                latestHeldAt: row.read<DateTime>('latest_held_at'),
              ),
          ]),
        )
        // Every inbox write re-runs the query; only a changed answer is news.
        .distinct(_sameHeldSenders);
  }

  /// When the oldest held-marked row was first held, or null when there is
  /// none: the prekey prune keeps every pair such a row may need
  /// (ADR-093 D17).
  Future<Result<DateTime?>> readEarliestHoldTime() async {
    try {
      final row = await database
          .customSelect(
            'SELECT MIN(held_at) AS earliest FROM inbox_envelopes '
            'WHERE held_sender_user_id IS NOT NULL',
            readsFrom: {database.inboxEnvelopes},
          )
          .getSingle();
      return Result.success(row.readNullable<DateTime>('earliest'));
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<String?>> heldInitialSender(Uint8List sessionId) async {
    try {
      final rows =
          await (database.select(database.inboxEnvelopes)
                ..where(
                  (row) =>
                      row.heldSessionId.equals(sessionId) &
                      row.heldInitial.equals(true),
                )
                ..limit(2))
              .get();
      return Result.success(
        rows.length == 1 ? rows.single.heldSenderUserId : null,
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<AcknowledgementBatch?>> beginAcknowledgementBatch({
    required DateTime now,
    required int maximumIds,
  }) async {
    if (maximumIds < 1) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.limitExceeded),
      );
    }
    // The caller's budget, held against what one `POST /me/envelopes/ack` body
    // may carry. A batch past `ack_max` is refused whole, and a refused batch
    // is envelopes the server keeps re-serving.
    final ackMax = config.current.ackMax;
    final batchSize = maximumIds < ackMax ? maximumIds : ackMax;
    try {
      final batch = await database.guardedWrite(ownershipGuard, () async {
        final interrupted = database.select(database.inboxEnvelopes)
          ..where(
            (row) =>
                row.processingState.equals(
                  InboxProcessingState.acknowledgementSending.index,
                ) &
                (row.nextAttemptAt.isNull() |
                    row.nextAttemptAt.isSmallerOrEqualValue(now)),
          )
          ..orderBy([(row) => OrderingTerm.asc(row.sequence)])
          ..limit(batchSize);
        var rows = await interrupted.get();
        if (rows.isEmpty) {
          final ready = database.select(database.inboxEnvelopes)
            ..where(
              (row) =>
                  row.processingState.equals(
                    InboxProcessingState.readyToAcknowledge.index,
                  ) &
                  (row.nextAttemptAt.isNull() |
                      row.nextAttemptAt.isSmallerOrEqualValue(now)),
            )
            ..orderBy([(row) => OrderingTerm.asc(row.sequence)])
            ..limit(batchSize);
          rows = await ready.get();
        }
        if (rows.isEmpty) {
          return null;
        }
        final ids = rows.map((row) => row.envelopeId).toList(growable: false);
        final attempt =
            rows
                .map((row) => row.attemptCount)
                .fold<int>(0, (left, right) => left > right ? left : right) +
            1;
        await (database.update(
          database.inboxEnvelopes,
        )..where((row) => row.envelopeId.isIn(ids))).write(
          InboxEnvelopesCompanion(
            processingState: Value(
              InboxProcessingState.acknowledgementSending.index,
            ),
            attemptCount: Value(attempt),
            nextAttemptAt: const Value(null),
          ),
        );
        return AcknowledgementBatch(
          envelopeIds: ids,
          attempt: attempt,
          heldSenders: {for (final row in rows) ?row.heldSenderUserId},
        );
      });
      return Result.success(batch);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> recordAcknowledgementSuccess({
    required AcknowledgementBatch batch,
    required DateTime now,
  }) => _write(() async {
    // A held envelope survives its acknowledgement (ADR-093 D15): it is kept,
    // in its own state, for a verification of its sender.
    await (database.update(database.inboxEnvelopes)..where(
          (row) =>
              row.envelopeId.isIn(batch.envelopeIds) &
              row.heldSenderUserId.isNull(),
        ))
        .write(
          InboxEnvelopesCompanion(
            processingState: Value(InboxProcessingState.acknowledged.index),
            readyToAcknowledge: const Value(false),
            nextAttemptAt: const Value(null),
          ),
        );
    await (database.update(database.inboxEnvelopes)..where(
          (row) =>
              row.envelopeId.isIn(batch.envelopeIds) &
              row.heldSenderUserId.isNotNull(),
        ))
        .write(
          InboxEnvelopesCompanion(
            processingState: Value(InboxProcessingState.held.index),
            readyToAcknowledge: const Value(false),
            nextAttemptAt: const Value(null),
          ),
        );
    final checkpoint = await _checkpointInTransaction();
    var contiguous = checkpoint.highestContiguousAckedSequence;
    // A held row is acknowledged too, so it does not keep the rows after it
    // from being deleted. The delete below still takes state 4 only, which is
    // what keeps the held row itself.
    final acknowledgedRows =
        await (database.select(database.inboxEnvelopes)
              ..where(
                (row) =>
                    row.processingState.isIn([
                      InboxProcessingState.acknowledged.index,
                      InboxProcessingState.held.index,
                    ]) &
                    row.sequence.isBiggerThanValue(contiguous),
              )
              ..orderBy([(row) => OrderingTerm.asc(row.sequence)]))
            .get();
    for (final row in acknowledgedRows) {
      if (row.sequence != contiguous + 1) {
        break;
      }
      contiguous = row.sequence;
    }
    await (database.update(
      database.syncCheckpoints,
    )..where((row) => row.singletonId.equals(1))).write(
      SyncCheckpointsCompanion(
        highestContiguousAckedSequence: Value(contiguous),
      ),
    );
    await (database.delete(database.inboxEnvelopes)..where(
          (row) =>
              row.processingState.equals(
                InboxProcessingState.acknowledged.index,
              ) &
              row.sequence.isSmallerOrEqualValue(contiguous),
        ))
        .go();
  });

  @override
  Future<Result<void>> recordAcknowledgementFailure({
    required AcknowledgementBatch batch,
    required DateTime retryAt,
  }) => _write(() async {
    await (database.update(
      database.inboxEnvelopes,
    )..where((row) => row.envelopeId.isIn(batch.envelopeIds))).write(
      InboxEnvelopesCompanion(
        processingState: Value(InboxProcessingState.readyToAcknowledge.index),
        nextAttemptAt: Value(retryAt),
      ),
    );
  });

  // A locally mutual sender may still owe the notice that admits the DM
  // on the other phone. Keep its local echo unsealed until the notice has
  // an outbox row. A block must still reach the ordinary policy refusal.
  static final _preparationReady = CustomExpression<bool>('''
    NOT EXISTS (
      SELECT 1 FROM local_preferences pref
      JOIN application_events event ON event.event_id = pending_send_preparations.event_id
      JOIN conversations chat ON chat.conversation_id = event.conversation_id
      WHERE chat.kind = ${ConversationKind.direct.index} AND event.local_origin = 1
        AND chat.peer_user_id = pending_send_preparations.peer_user_id
        AND pref.preference_key = '${DriftContactRepository.pendingInitialNoticePrefix}' || chat.peer_user_id
        AND NOT EXISTS (SELECT 1 FROM blocked_peers b WHERE b.user_id = chat.peer_user_id AND b.blocked = 1)
    )
  ''');

  @override
  Future<Result<PendingSendPreparation?>> beginNextSendPreparation({
    required DateTime now,
  }) async {
    try {
      final row =
          await (database.select(database.pendingSendPreparations)
                ..where(
                  (item) =>
                      item.state.equals(_preparationOwed) &
                      _preparationReady &
                      (item.nextAttemptAt.isNull() |
                          item.nextAttemptAt.isSmallerOrEqualValue(now)),
                )
                ..orderBy([
                  (item) => OrderingTerm.asc(item.createdAt),
                  (item) => OrderingTerm.asc(item.operationId),
                ])
                ..limit(1))
              .getSingleOrNull();
      if (row == null) {
        return const Result.success(null);
      }
      final owner = ownershipGuard;
      if (owner != null &&
          (!owner.isActive() ||
              owner.expectedOwnerUserId != row.localUserId.toLowerCase() ||
              (owner.expectedDeviceId != null &&
                  owner.expectedDeviceId != row.localDeviceId.toLowerCase()))) {
        return const Result.failure(ContactEvidenceUnavailable.failure);
      }
      return Result.success(
        PendingSendPreparation(
          operationId: row.operationId,
          eventId: row.eventId,
          localUserId: row.localUserId,
          localDeviceId: row.localDeviceId,
          peerUserId: row.peerUserId,
          attempt: row.attemptCount + 1,
        ),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  /// Nothing is marked in-flight, and nothing needs to be.
  ///
  /// An outbox row is marked `sending` because the bytes have left this device
  /// and the record of that has to survive the answer. A preparation has sent
  /// nothing: it either commits — in the transaction that also retires it — or
  /// it does not, and a process that dies mid-attempt comes back to a row that
  /// is still exactly owed. What stops the same run picking it up twice is the
  /// due time written here.
  @override
  Future<Result<void>> recordSendPreparationRetry({
    required PendingSendPreparation preparation,
    required DateTime retryAt,
  }) => _write(() async {
    await (database.update(database.pendingSendPreparations)..where(
          (row) =>
              row.operationId.equals(preparation.operationId) &
              row.state.equals(_preparationOwed),
        ))
        .write(
          PendingSendPreparationsCompanion(
            attemptCount: Value(preparation.attempt),
            nextAttemptAt: Value(retryAt),
          ),
        );
  });

  @override
  Future<Result<void>> recordSendPreparationFailure({
    required PendingSendPreparation preparation,
  }) => _write(() async {
    final updated =
        await (database.update(database.pendingSendPreparations)..where(
              (row) =>
                  row.operationId.equals(preparation.operationId) &
                  row.state.equals(_preparationOwed),
            ))
            .write(
              PendingSendPreparationsCompanion(
                state: const Value(_preparationFailed),
                attemptCount: Value(preparation.attempt),
                nextAttemptAt: const Value(null),
              ),
            );
    if (updated == 0) {
      return;
    }
    // The row outlives its work here, alone among the queues in this file,
    // because it is the only durable record that a message the user can see has
    // no route to the wire. Deleting it would make that message read as one
    // that never left this device on purpose.
    await DriftApplicationEventProjector(
      database,
    ).refreshTransportForEventInsideTransaction(preparation.eventId);
  });

  // Keep transfer completion behind its history and snapshot even when a
  // prerequisite is waiting for a relay retry. Other transfers are independent.
  Expression<bool> get _historyPrerequisitesAccepted =>
      CustomExpression<bool>('''
CASE
  WHEN operation_id LIKE 'history-batch:%' OR
       operation_id LIKE 'history-snapshot:%' OR
       operation_id LIKE 'history-transfer-complete:%' OR
       operation_id LIKE 'history-unavailable:%'
  THEN NOT EXISTS (
    SELECT 1 FROM outbox_operations prior
    WHERE prior.recipient_device_id = outbox_operations.recipient_device_id
      AND prior.attempt_state <> ${OutboxAttemptState.accepted.index}
      AND (
        (prior.operation_id LIKE 'history-batch:' ||
            substr(outbox_operations.operation_id, instr(outbox_operations.operation_id, ':') + 1, 32) || ':%'
          AND (outbox_operations.operation_id NOT LIKE 'history-batch:%' OR
            CAST(substr(prior.operation_id, 48) AS INTEGER) <
              CAST(substr(outbox_operations.operation_id, 48) AS INTEGER)))
        OR (outbox_operations.operation_id NOT LIKE 'history-batch:%' AND
            outbox_operations.operation_id NOT LIKE 'history-snapshot:%' AND
            prior.operation_id LIKE 'history-snapshot:' ||
              substr(outbox_operations.operation_id, instr(outbox_operations.operation_id, ':') + 1, 32) || ':%')
      )
  )
  ELSE 1
END
''');

  Future<bool> hasPendingQueueGapNotice() async {
    final row =
        await (database.select(database.localPreferences)..where(
              (item) => item.preferenceKey.equals(_queueGapNoticePendingKey),
            ))
            .getSingleOrNull();
    return row != null;
  }

  Future<void> clearPendingQueueGapNotice() =>
      (database.delete(database.localPreferences)..where(
            (item) => item.preferenceKey.equals(_queueGapNoticePendingKey),
          ))
          .go();

  Future<List<({String userId, int version, int attempts, int nextRetryMs})>>
  readDuePendingProfileRefreshes({required int nowMs}) async {
    final prefix = DriftPairwiseTransportStore.pendingProfileRefreshPrefix;
    final rows = await (database.select(
      database.localPreferences,
    )..where((row) => row.preferenceKey.like('$prefix%'))).get();
    final due =
        <({String userId, int version, int attempts, int nextRetryMs})>[];
    for (final row in rows) {
      final userId = row.preferenceKey.substring(prefix.length);
      if (userId.isEmpty) continue;
      var version = row.valueVersion;
      var attempts = 0;
      var nextRetryMs = 0;
      if (row.valueCiphertext.isNotEmpty) {
        try {
          final decoded = jsonDecode(utf8.decode(row.valueCiphertext));
          if (decoded is Map) {
            version = (decoded['version'] as int?) ?? version;
            attempts = (decoded['attempts'] as int?) ?? 0;
            nextRetryMs = (decoded['next_retry_ms'] as int?) ?? 0;
          }
        } on Object {
          // Use raw column version when legacy or empty marker bytes exist.
        }
      }
      if (nextRetryMs <= nowMs) {
        due.add((
          userId: userId,
          version: version,
          attempts: attempts,
          nextRetryMs: nextRetryMs,
        ));
      }
    }
    return due;
  }

  Future<void> reschedulePendingProfileRefresh({
    required String userId,
    required int version,
    required int attempts,
    required int nextRetryMs,
  }) async {
    final key =
        '${DriftPairwiseTransportStore.pendingProfileRefreshPrefix}'
        '${userId.toLowerCase()}';
    await database
        .into(database.localPreferences)
        .insertOnConflictUpdate(
          LocalPreferencesCompanion.insert(
            preferenceKey: key,
            valueCiphertext: Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'version': version,
                  'attempts': attempts,
                  'next_retry_ms': nextRetryMs,
                }),
              ),
            ),
            valueVersion: version,
          ),
        );
  }

  Future<void> clearPendingProfileRefresh(String userId) =>
      (database.delete(database.localPreferences)..where(
            (row) => row.preferenceKey.equals(
              '${DriftPairwiseTransportStore.pendingProfileRefreshPrefix}'
              '${userId.toLowerCase()}',
            ),
          ))
          .go();

  Future<void> _stopBlockedDirectOutbox(DateTime now) async {
    // Blocking cancels even a future retry. Unblocking must not silently
    // send a DM the user has not retried (§5.6).
    final blocked = await database
        .customSelect(
          '''
SELECT ob.operation_id, ob.event_id, ob.recipient_device_id
FROM outbox_operations ob
JOIN ${database.storedApplicationEvents.actualTableName} event ON event.event_id = ob.event_id
JOIN conversations chat ON chat.conversation_id = event.conversation_id
JOIN blocked_peers block ON block.user_id = ob.recipient_user_id
WHERE chat.kind = ${ConversationKind.direct.index}
  AND chat.peer_user_id = ob.recipient_user_id
  AND block.blocked = 1
  AND ob.attempt_state IN (${OutboxAttemptState.queued.index},
    ${OutboxAttemptState.sending.index}, ${OutboxAttemptState.retryWait.index})
''',
          readsFrom: {
            database.outboxOperations,
            database.storedApplicationEvents,
            database.conversations,
            database.blockedPeers,
          },
        )
        .get();
    await _failDirectOutboxRowsInsideTransaction(blocked, now);
    if (identityCrypto != null) await _stopNonMutualDirectOutbox(now);
  }

  Future<void> _stopNonMutualDirectOutbox(DateTime now) async {
    final pending = await database
        .customSelect(
          '''
SELECT ob.operation_id, ob.event_id, ob.recipient_device_id, ob.attempt_count, chat.peer_user_id
FROM outbox_operations ob
JOIN ${database.storedApplicationEvents.actualTableName} event ON event.event_id = ob.event_id
JOIN conversations chat ON chat.conversation_id = event.conversation_id
WHERE chat.kind = ${ConversationKind.direct.index}
  AND chat.peer_user_id IS NOT NULL
  AND event.local_origin = 1
  AND (ob.next_attempt_at IS NULL OR ob.next_attempt_at <= ?)
  AND ob.attempt_state IN (${OutboxAttemptState.queued.index},
    ${OutboxAttemptState.sending.index}, ${OutboxAttemptState.retryWait.index})
''',
          variables: [Variable.withDateTime(now)],
          readsFrom: {
            database.outboxOperations,
            database.storedApplicationEvents,
            database.conversations,
          },
        )
        .get();
    if (pending.isEmpty) return;
    final contacts = DriftContactRepository(
      database,
      crypto: identityCrypto,
      clock: clock?.now,
      ownershipGuard: ownershipGuard,
    );
    final mutualByPeer = <String, bool?>{};
    final disallowed = <QueryRow>[];
    for (final row in pending) {
      final peerUserId = row.read<String>('peer_user_id').toLowerCase();
      if (!mutualByPeer.containsKey(peerUserId)) {
        try {
          mutualByPeer[peerUserId] =
              await contacts.readDirectConversationTrustState(peerUserId) ==
              DirectConversationTrustState.mutual;
        } on ContactEvidenceUnavailable {
          mutualByPeer[peerUserId] = null;
        }
      }
      final mutual = mutualByPeer[peerUserId];
      if (mutual == null) {
        await _deferOutbox(
          row.read<String>('operation_id'),
          row.read<String>('recipient_device_id'),
          row.read<int>('attempt_count'),
          now,
        );
      } else if (!mutual) {
        disallowed.add(row);
      }
    }
    await _failDirectOutboxRowsInsideTransaction(disallowed, now);
  }

  Future<void> _deferOutbox(
    String operation,
    String recipient,
    int attempts,
    DateTime now,
  ) async {
    final delay = const SyncRetryPolicy().delayFor(
      attempt: attempts + 1,
      failure: ContactEvidenceUnavailable.failure,
    );
    await (database.update(database.outboxOperations)..where(
          (item) =>
              item.operationId.equals(operation) &
              item.recipientDeviceId.equals(recipient),
        ))
        .write(
          OutboxOperationsCompanion(
            attemptState: Value(OutboxAttemptState.retryWait.index),
            attemptCount: Value(attempts + 1),
            nextAttemptAt: Value(now.add(delay)),
          ),
        );
  }

  Future<void> _failDirectOutboxRowsInsideTransaction(
    List<QueryRow> rows,
    DateTime now,
  ) async {
    if (rows.isEmpty) return;
    final events = <String>{};
    for (final row in rows) {
      await (database.update(database.outboxOperations)..where(
            (item) =>
                item.operationId.equals(row.read<String>('operation_id')) &
                item.recipientDeviceId.equals(
                  row.read<String>('recipient_device_id'),
                ),
          ))
          .write(
            OutboxOperationsCompanion(
              attemptState: Value(OutboxAttemptState.permanentlyFailed.index),
              terminalAt: Value(now),
              nextAttemptAt: const Value(null),
            ),
          );
      events.add(row.read<String>('event_id'));
    }
    final projector = DriftApplicationEventProjector(database);
    for (final event in events) {
      await projector.refreshTransportForEventInsideTransaction(event);
    }
  }

  // Derive the dependency from the exact durable copy, never from the
  // operation ID, wall clock, or today's primary (which can change).
  static String _requiresInitial(String target, {bool failed = false}) =>
      '''
    ${PairwiseQueueSql.regular('$target.exact_recipient_ciphertext')} AND EXISTS (
      SELECT 1 FROM outbox_operations starter
      WHERE starter.recipient_device_id = $target.recipient_device_id
        AND substr(starter.exact_recipient_ciphertext, 7, 16) =
            substr($target.exact_recipient_ciphertext, 7, 16)
        AND starter.attempt_state <> 3
        AND ${PairwiseQueueSql.initial('starter.exact_recipient_ciphertext')}
        ${failed ? 'AND starter.attempt_state IN (4, 5, 6)' : ''}
    )
  ''';

  static final _deliveryReady = CustomExpression<bool>('''
    NOT (${_requiresInitial('outbox_operations')})
    AND NOT EXISTS (
      SELECT 1 FROM application_events event
      JOIN conversations chat ON chat.conversation_id = event.conversation_id
      WHERE event.event_id = outbox_operations.event_id AND event.local_origin = 1
        AND chat.kind = ${ConversationKind.direct.index}
        AND chat.peer_user_id = outbox_operations.recipient_user_id
        AND (EXISTS (
          SELECT 1 FROM local_preferences pref
          WHERE pref.preference_key = '${DriftContactRepository.pendingInitialNoticePrefix}' || chat.peer_user_id
        ) OR EXISTS (
          SELECT 1 FROM outbox_operations notice
          WHERE notice.recipient_device_id = outbox_operations.recipient_device_id
            AND notice.attempt_state IN (0, 1, 2)
            AND ${PairwiseQueueSql.notice('notice.operation_id')}
            -- A later resend may itself require this already sealed
            -- initial. Only the initial can go first in that case.
            AND NOT (
              ${PairwiseQueueSql.initial('outbox_operations.exact_recipient_ciphertext')}
              AND ${PairwiseQueueSql.regular('notice.exact_recipient_ciphertext')}
              AND substr(notice.exact_recipient_ciphertext, 7, 16) =
                  substr(outbox_operations.exact_recipient_ciphertext, 7, 16)
            )
        ))
    )
    AND (NOT ${PairwiseQueueSql.notice('outbox_operations.operation_id')} OR NOT EXISTS (
      SELECT 1 FROM outbox_operations sibling
      WHERE sibling.operation_id = outbox_operations.operation_id
        AND sibling.attempt_state IN (0, 1, 2)
        AND ${_requiresInitial('sibling')}
    ))
  ''');

  Future<void> _retireFailedDependencies(DateTime now) async {
    final preparations = await database.customSelect('''
      SELECT prep.operation_id, prep.event_id FROM pending_send_preparations prep
      JOIN application_events event ON event.event_id = prep.event_id
      JOIN conversations chat ON chat.conversation_id = event.conversation_id
      WHERE prep.state = $_preparationOwed AND event.local_origin = 1
        AND chat.kind = ${ConversationKind.direct.index}
        AND chat.peer_user_id = prep.peer_user_id
        AND (EXISTS (SELECT 1 FROM blocked_peers b WHERE b.user_id = prep.peer_user_id AND b.blocked = 1)
          OR EXISTS (SELECT 1 FROM local_preferences failed WHERE failed.preference_key =
            '${DriftContactRepository.failedInitialNoticePrefix}' || prep.peer_user_id))
    ''').get();
    final projector = DriftApplicationEventProjector(database);
    for (final row in preparations) {
      await (database.update(database.pendingSendPreparations)..where(
            (prep) =>
                prep.operationId.equals(row.read<String>('operation_id')) &
                prep.state.equals(_preparationOwed),
          ))
          .write(
            const PendingSendPreparationsCompanion(
              state: Value(_preparationFailed),
              nextAttemptAt: Value(null),
            ),
          );
      await projector.refreshTransportForEventInsideTransaction(
        row.read<String>('event_id'),
      );
    }
    // Notices have no application event. Cancel the entire unsent operation
    // if the peer was blocked, including any own-device copies.
    final blocked = await database.customSelect('''
      SELECT DISTINCT n.operation_id, n.recipient_user_id FROM outbox_operations n
      JOIN blocked_peers b ON b.user_id = n.recipient_user_id
      WHERE b.blocked = 1 AND n.attempt_state IN (0, 1, 2)
        AND ${PairwiseQueueSql.notice('n.operation_id')}
    ''').get();
    for (final row in blocked) {
      final operation = row.read<String>('operation_id');
      if (operation.startsWith(PairwiseQueueSql.initialNoticePrefix)) {
        await DriftContactRepository(
          database,
        ).recordFailedNoticeInsideTransaction(
          row.read<String>('recipient_user_id'),
        );
      }
      await (database.update(database.outboxOperations)..where(
            (ob) =>
                ob.operationId.equals(operation) &
                ob.attemptState.isIn([0, 1, 2]),
          ))
          .write(
            OutboxOperationsCompanion(
              attemptState: Value(OutboxAttemptState.permanentlyFailed.index),
              terminalAt: Value(now),
              nextAttemptAt: const Value(null),
            ),
          );
    }
    final rows = await database.customSelect('''
      SELECT ob.operation_id, ob.event_id, ob.recipient_device_id
      FROM outbox_operations ob WHERE ob.attempt_state IN (0, 1, 2) AND (
        (${_requiresInitial('ob', failed: true)}) OR EXISTS (
          SELECT 1 FROM application_events event
          JOIN conversations chat ON chat.conversation_id = event.conversation_id
          JOIN local_preferences failed ON failed.preference_key =
            '${DriftContactRepository.failedInitialNoticePrefix}' || chat.peer_user_id
          WHERE event.event_id = ob.event_id AND event.local_origin = 1
            AND chat.kind = ${ConversationKind.direct.index}
            AND chat.peer_user_id = ob.recipient_user_id
        )
      )
    ''').get();
    await _failDirectOutboxRowsInsideTransaction(rows, now);
  }

  @override
  Future<Result<OutboxBatch?>> beginNextOutboxBatch({
    required DateTime now,
  }) async {
    try {
      final batch = await database.guardedWrite(ownershipGuard, () async {
        await _stopBlockedDirectOutbox(now);
        await _retireFailedDependencies(now);
        // Each skipped grant is no longer due. Keep unrelated work moving.
        while (true) {
          var first =
              await (database.select(database.outboxOperations)
                    ..where(
                      (row) =>
                          _deliveryReady &
                          row.attemptState.equals(
                            OutboxAttemptState.sending.index,
                          ),
                    )
                    ..orderBy([
                      (row) => OrderingTerm.asc(row.operationId),
                      (row) => OrderingTerm.asc(row.batchIndex),
                      (row) => OrderingTerm.asc(row.recipientDeviceId),
                    ])
                    ..limit(1))
                  .getSingleOrNull();
          first ??=
              await (database.select(database.outboxOperations)
                    ..where(
                      (row) =>
                          (row.attemptState.equals(
                                OutboxAttemptState.queued.index,
                              ) |
                              row.attemptState.equals(
                                OutboxAttemptState.retryWait.index,
                              )) &
                          (row.nextAttemptAt.isNull() |
                              row.nextAttemptAt.isSmallerOrEqualValue(now)) &
                          _historyPrerequisitesAccepted &
                          _deliveryReady,
                    )
                    ..orderBy([
                      (row) => OrderingTerm.asc(row.operationId),
                      (row) => OrderingTerm.asc(row.batchIndex),
                      (row) => OrderingTerm.asc(row.recipientDeviceId),
                    ])
                    ..limit(1))
                  .getSingleOrNull();
          if (first == null) {
            return null;
          }
          final rows =
              await (database.select(database.outboxOperations)
                    ..where(
                      (row) =>
                          row.operationId.equals(first!.operationId) &
                          row.batchIndex.equals(first.batchIndex) &
                          _deliveryReady &
                          (row.attemptState.equals(
                                OutboxAttemptState.queued.index,
                              ) |
                              row.attemptState.equals(
                                OutboxAttemptState.sending.index,
                              ) |
                              row.attemptState.equals(
                                OutboxAttemptState.retryWait.index,
                              )),
                    )
                    ..orderBy([
                      (row) => OrderingTerm.asc(row.recipientDeviceId),
                    ]))
                  .get();
          final dueRows = rows
              .where(
                (row) =>
                    row.attemptState == OutboxAttemptState.sending.index ||
                    row.nextAttemptAt == null ||
                    !row.nextAttemptAt!.isAfter(now),
              )
              .toList(growable: false);
          if (dueRows.isEmpty) {
            return null;
          }
          if (first.operationId.startsWith('profile-key:')) {
            final peer = first.recipientUserId;
            final bool allowed;
            try {
              final check = mayDeliverProfileKey;
              if (check == null) throw const ContactEvidenceUnavailable();
              allowed =
                  dueRows.every((row) => row.recipientUserId == peer) &&
                  await check(first.operationId, peer);
            } on Exception {
              for (final row in dueRows) {
                await _deferOutbox(
                  row.operationId,
                  row.recipientDeviceId,
                  row.attemptCount,
                  now,
                );
              }
              continue;
            }
            if (!allowed) {
              await (database.update(database.outboxOperations)..where(
                    (row) =>
                        row.operationId.equals(first!.operationId) &
                        row.attemptState.isNotIn([
                          OutboxAttemptState.accepted.index,
                          OutboxAttemptState.permanentlyFailed.index,
                        ]),
                  ))
                  .write(
                    OutboxOperationsCompanion(
                      attemptState: Value(
                        OutboxAttemptState.permanentlyFailed.index,
                      ),
                      terminalAt: Value(now),
                      nextAttemptAt: const Value(null),
                    ),
                  );
              continue;
            }
          }
          final ids = dueRows
              .map((row) => row.recipientDeviceId)
              .toList(growable: false);
          final attempt =
              dueRows
                  .map((row) => row.attemptCount)
                  .fold<int>(0, (left, right) => left > right ? left : right) +
              1;
          await (database.update(database.outboxOperations)..where(
                (row) =>
                    row.operationId.equals(first!.operationId) &
                    row.recipientDeviceId.isIn(ids),
              ))
              .write(
                OutboxOperationsCompanion(
                  attemptState: Value(OutboxAttemptState.sending.index),
                  attemptCount: Value(attempt),
                  nextAttemptAt: const Value(null),
                  lastAttemptAt: Value(now),
                ),
              );
          await DriftApplicationEventProjector(
            database,
          ).refreshTransportForEventInsideTransaction(first.eventId);
          return OutboxBatch(
            operationId: first.operationId,
            eventId: first.eventId,
            batchIndex: first.batchIndex,
            attempt: attempt,
            targets: dueRows
                .map(
                  (row) => OutboxTarget(
                    recipientUserId: row.recipientUserId,
                    recipientDeviceId: row.recipientDeviceId,
                    exactCiphertext: row.exactRecipientCiphertext,
                  ),
                )
                .toList(growable: false),
          );
        }
      });
      return Result.success(batch);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  /// Three outcomes, one row each, and the two that are not `accepted` are not
  /// the same thing.
  ///
  /// A **stale** device is gone: its row is terminal, its pairwise sessions are
  /// deleted, and its owner's device list is queued for a refresh. A **full**
  /// device is live and merely out of room, so its row goes back to waiting
  /// with a due time, its sessions are untouched, and nothing about its owner
  /// is re-read. Recording a full device as stale would tear down a working
  /// session and drop a live participant out of a conversation
  /// (`backend/CLIENT_CONTRACT.md` §F).
  @override
  Future<Result<void>> recordOutboxAcceptance({
    required OutboxBatch batch,
    required OutboxAcceptance acceptance,
    required DateTime now,
    required DateTime retryFullAt,
  }) => _write(() async {
    for (final target in batch.targets) {
      final stale = acceptance.staleDeviceIds.contains(
        target.recipientDeviceId,
      );
      final full =
          !stale && acceptance.fullDeviceIds.contains(target.recipientDeviceId);
      await (database.update(database.outboxOperations)..where(
            (row) =>
                row.operationId.equals(batch.operationId) &
                row.recipientDeviceId.equals(target.recipientDeviceId),
          ))
          .write(
            full
                ? OutboxOperationsCompanion(
                    attemptState: Value(OutboxAttemptState.retryWait.index),
                    nextAttemptAt: Value(retryFullAt),
                    lastAttemptAt: Value(now),
                  )
                : OutboxOperationsCompanion(
                    attemptState: Value(
                      stale
                          ? OutboxAttemptState.stale.index
                          : OutboxAttemptState.accepted.index,
                    ),
                    nextAttemptAt: const Value(null),
                    terminalAt: Value(now),
                  ),
          );
      if (!stale &&
          !full &&
          PairwiseQueueSql.noticePrefixes.any(batch.operationId.startsWith)) {
        await (database.delete(database.localPreferences)..where(
              (pref) => pref.preferenceKey.equals(
                '${DriftContactRepository.failedInitialNoticePrefix}${target.recipientUserId}',
              ),
            ))
            .go();
      }
      if (!stale) {
        continue;
      }
      await (database.delete(database.pairwiseSessions)..where(
            (row) => row.remoteDeviceId.equals(target.recipientDeviceId),
          ))
          .go();
      await (database.delete(database.pairwiseSessionAlternates)..where(
            (row) => row.remoteDeviceId.equals(target.recipientDeviceId),
          ))
          .go();
      await database
          .into(database.staleDeviceRefreshRequests)
          .insert(
            StaleDeviceRefreshRequestsCompanion.insert(
              userId: target.recipientUserId,
              staleDeviceId: target.recipientDeviceId,
            ),
            mode: InsertMode.insertOrIgnore,
          );
    }
    await DriftApplicationEventProjector(
      database,
    ).refreshTransportForEventInsideTransaction(batch.eventId);
  });

  @override
  Future<Result<void>> recordOutboxRetry({
    required OutboxBatch batch,
    required DateTime retryAt,
  }) => _updateOutboxBatch(
    batch,
    OutboxOperationsCompanion(
      attemptState: Value(OutboxAttemptState.retryWait.index),
      nextAttemptAt: Value(retryAt),
    ),
  );

  @override
  Future<Result<void>> recordOutboxPermanentFailure({
    required OutboxBatch batch,
    required DateTime now,
  }) => _updateOutboxBatch(
    batch,
    OutboxOperationsCompanion(
      attemptState: Value(OutboxAttemptState.permanentlyFailed.index),
      nextAttemptAt: const Value(null),
      terminalAt: Value(now),
    ),
  );

  @override
  Future<Result<List<StaleDeviceRefreshWork>>> pendingStaleDeviceRefreshes({
    required DateTime now,
  }) async {
    try {
      final work = await database.guardedWrite(ownershipGuard, () async {
        final rows =
            await (database.select(database.staleDeviceRefreshRequests)
                  ..where(
                    (row) =>
                        row.state.isIn(const [0, 1, 2]) &
                        (row.nextAttemptAt.isNull() |
                            row.nextAttemptAt.isSmallerOrEqualValue(now)),
                  )
                  ..orderBy([(row) => OrderingTerm.asc(row.userId)]))
                .get();
        final attempts = <String, int>{};
        for (final row in rows) {
          final attempt = row.attemptCount + 1;
          final previous = attempts[row.userId] ?? 0;
          if (attempt > previous) {
            attempts[row.userId] = attempt;
          }
          await (database.update(database.staleDeviceRefreshRequests)..where(
                (item) =>
                    item.userId.equals(row.userId) &
                    item.staleDeviceId.equals(row.staleDeviceId),
              ))
              .write(
                StaleDeviceRefreshRequestsCompanion(
                  state: const Value(1),
                  attemptCount: Value(attempt),
                  nextAttemptAt: const Value(null),
                ),
              );
        }
        return attempts.entries
            .map(
              (entry) => StaleDeviceRefreshWork(
                userId: entry.key,
                attempt: entry.value,
              ),
            )
            .toList(growable: false);
      });
      return Result.success(List.unmodifiable(work));
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> completeStaleDeviceRefresh(String userId) =>
      _write(() async {
        await (database.delete(
          database.staleDeviceRefreshRequests,
        )..where((row) => row.userId.equals(userId))).go();
      });

  @override
  Future<Result<void>> retryStaleDeviceRefresh({
    required String userId,
    required DateTime retryAt,
  }) => _write(() async {
    await (database.update(
      database.staleDeviceRefreshRequests,
    )..where((row) => row.userId.equals(userId))).write(
      StaleDeviceRefreshRequestsCompanion(
        state: const Value(2),
        nextAttemptAt: Value(retryAt),
      ),
    );
  });

  @override
  Future<Result<void>> markConnectionPhase(SyncConnectionPhase phase) => _write(
    () async {
      await _ensureCheckpointInTransaction();
      await (database.update(database.syncCheckpoints)
            ..where((row) => row.singletonId.equals(1)))
          .write(SyncCheckpointsCompanion(connectionPhase: Value(phase.index)));
    },
  );

  @override
  Future<Result<DurableReconnectState>> scheduleReconnect({
    required DateTime dueAt,
  }) async {
    try {
      final state = await database.guardedWrite(ownershipGuard, () async {
        final checkpoint = await _checkpointInTransaction();
        final attempt = checkpoint.reconnectAttempt + 1;
        await (database.update(
          database.syncCheckpoints,
        )..where((row) => row.singletonId.equals(1))).write(
          SyncCheckpointsCompanion(
            connectionPhase: Value(SyncConnectionPhase.reconnectWaiting.index),
            reconnectAttempt: Value(attempt),
            reconnectAt: Value(dueAt),
          ),
        );
        return DurableReconnectState(
          attempt: attempt,
          dueAt: dueAt,
          phase: SyncConnectionPhase.reconnectWaiting,
        );
      });
      return Result.success(state);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<DurableReconnectState>> readReconnectState() async {
    try {
      final checkpoint = await _checkpoint();
      return Result.success(
        DurableReconnectState(
          attempt: checkpoint.reconnectAttempt,
          dueAt: checkpoint.reconnectAt,
          phase: _connectionPhase(checkpoint.connectionPhase),
        ),
      );
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<void>> clearReconnect({required DateTime? syncedAt}) =>
      _write(() async {
        await _ensureCheckpointInTransaction();
        await (database.update(
          database.syncCheckpoints,
        )..where((row) => row.singletonId.equals(1))).write(
          SyncCheckpointsCompanion(
            reconnectAttempt: const Value(0),
            reconnectAt: const Value(null),
            lastSuccessfulSyncAt: syncedAt == null
                ? const Value.absent()
                : Value(syncedAt),
          ),
        );
      });

  @override
  Future<Result<void>> recordSuccessfulSync(DateTime syncedAt) =>
      _write(() async {
        await _ensureCheckpointInTransaction();
        await (database.update(
          database.syncCheckpoints,
        )..where((row) => row.singletonId.equals(1))).write(
          SyncCheckpointsCompanion(lastSuccessfulSyncAt: Value(syncedAt)),
        );
      });

  Future<Result<void>> _updateOutboxBatch(
    OutboxBatch batch,
    OutboxOperationsCompanion companion,
  ) => _write(() async {
    if (companion.attemptState.value ==
            OutboxAttemptState.permanentlyFailed.index &&
        batch.operationId.startsWith(PairwiseQueueSql.initialNoticePrefix)) {
      final contacts = DriftContactRepository(database);
      for (final peer
          in batch.targets.map((target) => target.recipientUserId).toSet()) {
        await contacts.recordFailedNoticeInsideTransaction(peer);
      }
    }
    final ids = batch.targets
        .map((target) => target.recipientDeviceId)
        .toList(growable: false);
    await (database.update(database.outboxOperations)..where(
          (row) =>
              row.operationId.equals(batch.operationId) &
              row.recipientDeviceId.isIn(ids),
        ))
        .write(companion);
    await DriftApplicationEventProjector(
      database,
    ).refreshTransportForEventInsideTransaction(batch.eventId);
  });

  Future<InboxEnvelope?> _inboxRow(String envelopeId) => (database.select(
    database.inboxEnvelopes,
  )..where((row) => row.envelopeId.equals(envelopeId))).getSingleOrNull();

  Future<void> _updateInboxRow(
    String envelopeId,
    InboxEnvelopesCompanion companion,
  ) => (database.update(
    database.inboxEnvelopes,
  )..where((row) => row.envelopeId.equals(envelopeId))).write(companion);

  /// Takes one held-marked row out of the held set into quarantine, with
  /// every follow-up of its session when it is an initial (ADR-093 D14).
  /// Answers how many rows left.
  ///
  /// None of the follow-ups can open without their initial, and each is an
  /// envelope today's code would quarantine at once. A row whose server copy
  /// is gone is marked acknowledged, so the contiguity walk deletes it as it
  /// deletes every acknowledged row; deleting it here would leave a hole the
  /// walk stops at. A row whose acknowledgement is still owed keeps it.
  Future<int> _retireHeldRowInsideTransaction(
    InboxEnvelope row, {
    required int reasonCode,
  }) async {
    final retired = <InboxEnvelope>[row];
    final sessionId = row.heldSessionId;
    if (row.heldInitial == true && sessionId != null) {
      retired.addAll(
        await (database.select(database.inboxEnvelopes)..where(
              (item) =>
                  item.heldSessionId.equals(sessionId) &
                  item.heldInitial.equals(false) &
                  item.envelopeId.equals(row.envelopeId).not(),
            ))
            .get(),
      );
    }
    for (final item in retired) {
      await _insertQuarantineInsideTransaction(reasonCode);
      await _updateInboxRow(
        item.envelopeId,
        heldRowAwaitsAcknowledgement(item)
            ? const InboxEnvelopesCompanion(
                heldSenderUserId: Value(null),
                heldSessionId: Value(null),
                heldInitial: Value(null),
                heldAt: Value(null),
              )
            : InboxEnvelopesCompanion(
                processingState: Value(InboxProcessingState.acknowledged.index),
                readyToAcknowledge: const Value(false),
                nextAttemptAt: const Value(null),
                heldSenderUserId: const Value(null),
                heldSessionId: const Value(null),
                heldInitial: const Value(null),
                heldAt: const Value(null),
              ),
      );
    }
    await _trimQuarantineInsideTransaction();
    return retired.length;
  }

  /// A follow-up whose initial is not held: today's answer to an envelope
  /// with no session, quarantined and acknowledged.
  Future<void> _rejectOrphanedFollowUpInsideTransaction(
    String envelopeId,
  ) async {
    await _insertQuarantineInsideTransaction(_heldFollowUpOrphanReason);
    await _updateInboxRow(
      envelopeId,
      InboxEnvelopesCompanion(
        processingState: Value(InboxProcessingState.readyToAcknowledge.index),
        readyToAcknowledge: const Value(true),
        nextAttemptAt: const Value(null),
      ),
    );
    await _trimQuarantineInsideTransaction();
  }

  Future<bool> _hasOneHeldInitial(Uint8List sessionId) async =>
      (await (database.select(database.inboxEnvelopes)
                ..where(
                  (row) =>
                      row.heldSessionId.equals(sessionId) &
                      row.heldInitial.equals(true),
                )
                ..limit(2))
              .get())
          .length ==
      1;

  /// The held-marked rows of one claimed sender, or of the whole phone.
  Future<int> _heldCount({String? senderUserId}) async {
    final count = database.inboxEnvelopes.envelopeId.count();
    final sender = database.inboxEnvelopes.heldSenderUserId;
    final query = database.selectOnly(database.inboxEnvelopes)
      ..addColumns([count])
      ..where(
        senderUserId == null ? sender.isNotNull() : sender.equals(senderUserId),
      );
    return (await query.getSingle()).read(count) ?? 0;
  }

  /// The held-marked row with the lowest sequence, of one claimed sender or of
  /// the whole phone.
  ///
  /// A sender's is a seek on `(held_sender_user_id, sequence)`. The phone's
  /// reads the whole held set, at most 128 rows, unordered: ordered by
  /// sequence, the planner walks the inbox's own sequence index instead.
  Future<InboxEnvelope?> _oldestHeldRow({String? senderUserId}) async {
    if (senderUserId != null) {
      return (database.select(database.inboxEnvelopes)
            ..where((row) => row.heldSenderUserId.equals(senderUserId))
            ..orderBy([(row) => OrderingTerm.asc(row.sequence)])
            ..limit(1))
          .getSingleOrNull();
    }
    final held = await (database.select(
      database.inboxEnvelopes,
    )..where((row) => row.heldSenderUserId.isNotNull())).get();
    if (held.isEmpty) {
      return null;
    }
    return held.reduce(
      (oldest, row) => row.sequence < oldest.sequence ? row : oldest,
    );
  }

  Future<void> _insertQuarantineInsideTransaction(int reasonCode) => database
      .into(database.quarantineRecords)
      .insert(
        QuarantineRecordsCompanion.insert(
          reasonCode: reasonCode,
          opaqueDigest: Uint8List(0),
        ),
      );

  Future<void> _trimQuarantineInsideTransaction() => database.customStatement(
    'DELETE FROM quarantine WHERE id NOT IN '
    '(SELECT id FROM quarantine ORDER BY received_at DESC, id DESC LIMIT 256)',
  );

  Future<Result<void>> _write(Future<void> Function() operation) async {
    try {
      await database.guardedWrite(ownershipGuard, operation);
      return const Result.success(null);
    } on Object {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  /// Reads first, and writes only when the singleton row is genuinely absent.
  ///
  /// This is on the path of every projection read, every phase transition and
  /// every checkpoint read, so an unconditional `INSERT OR IGNORE` here is an
  /// insert statement against `sync_checkpoint` several times per envelope —
  /// and `sync_checkpoint` is one of the three tables the projection watch
  /// reads from, so each one is also a reason to re-run that aggregate.
  Future<void> _ensureCheckpoint() async {
    if (await _existingCheckpoint() != null) {
      return;
    }
    await database
        .into(database.syncCheckpoints)
        .insert(
          SyncCheckpointsCompanion.insert(
            etagsCiphertext: Uint8List(0),
            retryState: 0,
            protocolVersion: 1,
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  Future<void> _ensureCheckpointInTransaction() => _ensureCheckpoint();

  Future<SyncCheckpoint?> _existingCheckpoint() => (database.select(
    database.syncCheckpoints,
  )..where((row) => row.singletonId.equals(1))).getSingleOrNull();

  Future<SyncCheckpoint> _checkpoint() async {
    final existing = await _existingCheckpoint();
    if (existing != null) {
      return existing;
    }
    await _ensureCheckpoint();
    return (database.select(
      database.syncCheckpoints,
    )..where((row) => row.singletonId.equals(1))).getSingle();
  }

  Future<SyncCheckpoint> _checkpointInTransaction() => _checkpoint();

  SyncProjection _projectionFromRow(
    QueryRow row, {
    int owedNotices = 0,
    DateTime? nextRetryAt,
  }) => SyncProjection(
    connectionPhase: _connectionPhase(row.read<int>('connection_phase')),
    queueGapState: row.read<int>('queue_gap_state') == 0
        ? QueueGapState.clear
        : QueueGapState.recoveryRequired,
    highestContiguousAcknowledgedSequence: row.read<int>(
      'highest_contiguous_acked_sequence',
    ),
    prunedThrough: row.read<int>('pruned_through'),
    inboxDepth: row.read<int>('inbox_depth'),
    outboxDepth: row.read<int>('outbox_depth') + owedNotices,
    nextRetryAt: nextRetryAt ?? row.readNullable<DateTime>('next_retry_at'),
    lastSuccessfulSyncAt: row.readNullable<DateTime>('last_successful_sync_at'),
  );

  SyncConnectionPhase _connectionPhase(int index) =>
      index >= 0 && index < SyncConnectionPhase.values.length
      ? SyncConnectionPhase.values[index]
      : SyncConnectionPhase.protocolCircuitOpen;

  Future<int> _count(TableInfo<Table, Object?> table) async {
    final count = table.$columns.first.count();
    final row = await (database.selectOnly(
      table,
    )..addColumns([count])).getSingle();
    return row.read(count) ?? 0;
  }

  bool _samePreparedTargets(
    List<OutboxOperation> existing,
    List<PreparedOutboxTarget> prepared,
  ) {
    if (existing.length != prepared.length) {
      return false;
    }
    final sortedExisting = List<OutboxOperation>.of(existing)
      ..sort(
        (left, right) =>
            _compareUuidBytes(left.recipientDeviceId, right.recipientDeviceId),
      );
    for (var index = 0; index < prepared.length; index += 1) {
      final row = sortedExisting[index];
      final target = prepared[index];
      if (row.recipientDeviceId != target.recipientDeviceId.toLowerCase() ||
          row.recipientUserId != target.recipientUserId ||
          !_bytesEqual(row.exactRecipientCiphertext, target.exactCiphertext)) {
        return false;
      }
    }
    return true;
  }
}

final class _SyncConflict implements Exception {
  const _SyncConflict();
}

final class _SyncCapacity implements Exception {
  const _SyncCapacity();
}

final class _ServerInvariant implements Exception {
  const _ServerInvariant();
}

bool _bytesEqual(Uint8List left, Uint8List right) {
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index += 1) {
    if (left[index] != right[index]) {
      return false;
    }
  }
  return true;
}

bool _sameHeldSenders(List<HeldSender> left, List<HeldSender> right) {
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index += 1) {
    if (left[index] != right[index]) {
      return false;
    }
  }
  return true;
}

bool _isUuid(String value) => _uuid.hasMatch(value);

int _compareUuidBytes(String left, String right) {
  final leftHex = left.replaceAll('-', '').toLowerCase();
  final rightHex = right.replaceAll('-', '').toLowerCase();
  for (var index = 0; index < 32; index += 2) {
    final leftByte = int.parse(leftHex.substring(index, index + 2), radix: 16);
    final rightByte = int.parse(
      rightHex.substring(index, index + 2),
      radix: 16,
    );
    final comparison = leftByte.compareTo(rightByte);
    if (comparison != 0) {
      return comparison;
    }
  }
  return 0;
}

final RegExp _uuid = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
