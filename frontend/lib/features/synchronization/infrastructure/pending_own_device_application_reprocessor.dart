import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/application/ports/conversation_ports.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_conversation_resolver.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_event_projector.dart';
import 'package:communication_platform/features/synchronization/application/ports/sync_ports.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:drift/drift.dart';

/// Bounded, idempotent reprocessor for authenticated own-device application
/// payloads persisted with `applicationApplied = false` when trust or group
/// state had not yet arrived on first receipt.
final class PendingOwnDeviceApplicationReprocessor {
  const PendingOwnDeviceApplicationReprocessor({
    required this.database,
    required this.applicationProtocol,
    required this.conversationResolver,
    required this.currentUserId,
    required this.currentDeviceId,
    required this.clock,
    this.retentionLimit = HeldEnvelopePolicy.lifetime,
  });

  final LocalDatabase database;
  final ApplicationProtocolPort applicationProtocol;
  final ApplicationConversationResolverPort conversationResolver;
  final String currentUserId;
  final String currentDeviceId;
  final TimeSource clock;
  final Duration retentionLimit;

  /// Re-evaluates unresolved own-device opened payloads, projecting those whose
  /// conversation now resolves and deleting terminal or expired entries.
  Future<int> reprocess() async {
    final current = currentUserId.toLowerCase();
    final rows =
        await (database.select(database.pairwiseOpenedPayloads)
              ..where(
                (row) =>
                    row.applicationApplied.equals(false) &
                    row.senderUserId.equals(current),
              )
              ..orderBy([
                (row) => OrderingTerm.asc(row.committedAt),
                (row) => OrderingTerm.asc(row.envelopeId),
              ]))
            .get();
    if (rows.isEmpty) {
      return 0;
    }

    var appliedCount = 0;
    final now = clock.now().toUtc();
    for (final row in rows) {
      if (now.difference(row.committedAt.toUtc()) >= retentionLimit) {
        await _deletePendingRow(row.envelopeId);
        continue;
      }
      final decodedResult = await applicationProtocol.decode(
        row.openedOpaquePayload,
      );
      if (decodedResult case FailureResult()) {
        await _deletePendingRow(row.envelopeId);
        continue;
      }
      final decoded = (decodedResult as Success<DecodedApplicationEvent>).value;
      if (decoded is! SupportedApplicationEvent ||
          decoded.event.kind == ApplicationEventKind.typingSet ||
          protocolUuidString(decoded.event.senderUserId) != current ||
          protocolUuidString(decoded.event.senderDeviceId) !=
              row.senderDeviceId.toLowerCase()) {
        await _deletePendingRow(row.envelopeId);
        continue;
      }

      final resolution = await _resolveReadOnly(decoded.event, current);
      if (resolution.result case FailureResult()) {
        if (!resolution.unresolvedOwnDevice) {
          await _deletePendingRow(row.envelopeId);
        }
        continue;
      }
      final conversation =
          (resolution.result as Success<ResolvedApplicationConversation>).value;
      final projected = await _projectPendingRow(
        row: row,
        event: decoded.event,
        canonicalBytes: decoded.canonicalBytes,
        conversation: conversation,
        current: current,
      );
      if (projected) {
        appliedCount += 1;
      }
    }
    return appliedCount;
  }

  Future<
    ({Result<ResolvedApplicationConversation> result, bool unresolvedOwnDevice})
  >
  _resolveReadOnly(ApplicationEventRecord event, String current) async {
    final resolver = conversationResolver;
    if (resolver is DriftApplicationConversationResolver) {
      return resolver.resolveOrDeferOwnDevice(
        event: event,
        currentUserId: current,
        openGroupStateRequest: false,
      );
    }
    final result = await resolver.resolve(event: event, currentUserId: current);
    return (result: result, unresolvedOwnDevice: false);
  }

  Future<bool> _projectPendingRow({
    required PairwiseOpenedPayload row,
    required ApplicationEventRecord event,
    required Uint8List canonicalBytes,
    required ResolvedApplicationConversation conversation,
    required String current,
  }) => database.transaction(() async {
    final latest =
        await (database.select(database.pairwiseOpenedPayloads)
              ..where((entry) => entry.envelopeId.equals(row.envelopeId)))
            .getSingleOrNull();
    if (latest == null || latest.applicationApplied) {
      return false;
    }
    await DriftApplicationEventProjector(database).applyInsideTransaction(
      ApplicationEventCommit(
        event: event,
        canonicalBytes: canonicalBytes,
        currentUserId: current,
        currentDeviceId: currentDeviceId.toLowerCase(),
        conversationKind: conversation.kind.index,
        peerUserId: conversation.peerUserId,
        localOrigin: false,
        authenticatedAt: row.committedAt.toUtc(),
      ),
    );
    await (database.update(
      database.pairwiseOpenedPayloads,
    )..where((entry) => entry.envelopeId.equals(row.envelopeId))).write(
      const PairwiseOpenedPayloadsCompanion(applicationApplied: Value(true)),
    );
    if (conversation.kind == ConversationKind.direct) {
      final conversationId = protocolBytesToHex(event.conversationId);
      await (database.delete(database.groupStateRequests)..where(
            (entry) =>
                entry.groupId.equals(conversationId) & entry.reason.equals(1),
          ))
          .go();
    }
    return true;
  });

  Future<void> _deletePendingRow(String envelopeId) async {
    await (database.delete(database.pairwiseOpenedPayloads)..where(
          (entry) =>
              entry.envelopeId.equals(envelopeId) &
              entry.applicationApplied.equals(false),
        ))
        .go();
  }
}

final class PendingOwnDeviceApplicationPostInboxWork
    implements PostInboxCommitWorkPort {
  const PendingOwnDeviceApplicationPostInboxWork(this.reprocessor);

  final PendingOwnDeviceApplicationReprocessor reprocessor;

  @override
  Future<void> run() async {
    await reprocessor.reprocess();
  }
}
