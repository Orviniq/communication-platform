import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:drift/drift.dart';

/// Takes a conversation out of Chats, with what this phone kept beside its
/// messages: the draft, the unread count, and the attachment rows of its
/// messages, whose files the next sweep of the cache deletes (ADR-089 D10).
///
/// What happens to the messages is the caller's: Delete chat keeps them,
/// deleted for me, and leaving a group deletes them (ADR-096 D1). Runs inside
/// a transaction the caller owns, and is false when no conversation has
/// [conversationId].
Future<bool> tombstoneConversationInsideTransaction(
  LocalDatabase database,
  String conversationId, {
  bool hide = true,
}) async {
  final updated =
      await (database.update(
        database.conversations,
      )..where((row) => row.conversationId.equals(conversationId))).write(
        ConversationsCompanion(
          tombstoned: Value(hide),
          listProjectionCiphertext: Value(Uint8List(0)),
          lastActivityEventId: const Value(null),
          sortKey: const Value(0),
          unreadCount: const Value(0),
          draftCiphertext: const Value(null),
        ),
      );
  if (updated != 1) return false;
  await (database.delete(database.attachments)..where(
        (row) => row.messageId.isInQuery(
          database.selectOnly(database.messages)
            ..addColumns([database.messages.messageId])
            ..where(database.messages.conversationId.equals(conversationId)),
        ),
      ))
      .go();
  return true;
}

/// Serializes with sealing and beginNextOutboxBatch. A policy deferral can
/// increment attempt_count without ever handing bytes to transport.
Future<void> cancelDirectSendsInsideTransaction(
  LocalDatabase db,
  String id,
) async {
  final events = db.storedApplicationEvents;
  final ids = db.selectOnly(events)
    ..addColumns([events.eventId])
    ..where(
      events.conversationId.equals(id) &
          events.localOrigin.equals(true) &
          events.kind.isBetweenValues(1, 5),
    );
  await (db.delete(
    db.pendingSendPreparations,
  )..where((row) => row.eventId.isInQuery(ids))).go();
  final outbox = db.outboxOperations;
  final unsent =
      outbox.eventId.isInQuery(ids) &
      outbox.lastAttemptAt.isNull() &
      outbox.attemptState.isIn([
        OutboxAttemptState.queued.index,
        OutboxAttemptState.retryWait.index,
        OutboxAttemptState.permanentlyFailed.index,
      ]);

  // A peer cannot use a session whose initial never leaves this phone.
  // Retire only that exact primary. Never rewind a regular sending chain or
  // invalidate a replacement session installed while the initial waited.
  final starters =
      await (db.select(outbox)..where(
            (row) =>
                unsent &
                CustomExpression<bool>(
                  PairwiseQueueSql.initial('exact_recipient_ciphertext'),
                ),
          ))
          .get();
  for (final starter in starters) {
    final bytes = starter.exactRecipientCiphertext;
    if (bytes.length < 22) continue;
    await (db.delete(db.pairwiseSessions)..where(
          (row) =>
              row.remoteDeviceId.equals(starter.recipientDeviceId) &
              row.remoteUserId.equals(starter.recipientUserId) &
              row.sessionId.equals(bytes.sublist(6, 22)),
        ))
        .go();
  }
  // Keep terminal evidence for the session dependency check and idempotency.
  await (db.update(outbox)..where((row) => unsent)).write(
    OutboxOperationsCompanion(
      attemptState: Value(OutboxAttemptState.removed.index),
      nextAttemptAt: const Value(null),
      terminalAt: Value(DateTime.now().toUtc()),
    ),
  );
}
