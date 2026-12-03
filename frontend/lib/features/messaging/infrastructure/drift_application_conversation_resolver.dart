import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/application/ports/conversation_ports.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:drift/drift.dart';

final class DriftApplicationConversationResolver
    implements ApplicationConversationResolverPort {
  const DriftApplicationConversationResolver({
    required this.database,
    required this.protocol,
    this.groupMembership,
  });

  final LocalDatabase database;
  final ApplicationProtocolPort protocol;

  /// Decides every event that names a group. Without it, none is admitted.
  final GroupConversationMembershipPort? groupMembership;

  @override
  Future<Result<ResolvedApplicationConversation>> resolve({
    required ApplicationEventRecord event,
    required String currentUserId,
  }) async {
    try {
      final current = currentUserId.toLowerCase();
      final currentBytes = protocolUuidBytes(current);
      final conversationId = protocolBytesToHex(event.conversationId);
      final sender = protocolUuidString(event.senderUserId);

      final savedResult = await protocol.deriveSavedConversationId(
        currentBytes,
      );
      if (savedResult case FailureResult(failure: final failure)) {
        return Result.failure(failure);
      }
      final savedId = protocolBytesToHex(
        (savedResult as Success).value as List<int>,
      );
      if (conversationId == savedId) {
        return sender == current
            ? const Result.success(
                ResolvedApplicationConversation(
                  kind: ConversationKind.saved,
                  peerUserId: null,
                ),
              )
            : const Result.failure(
                SecurityFailure(SecurityFailureKind.unauthenticatedInput),
              );
      }

      final existing =
          await (database.select(database.conversations)
                ..where((row) => row.conversationId.equals(conversationId)))
              .getSingleOrNull();
      if (existing != null) {
        final kind = ConversationKind.values[existing.kind];
        if (kind == ConversationKind.group) {
          return await _group(conversationId, sender, current);
        }
        final peer = existing.peerUserId;
        if (kind != ConversationKind.direct ||
            peer == null ||
            (sender != current && sender != peer)) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          );
        }
        if (sender != current) {
          return Result.success(
            ResolvedApplicationConversation(kind: kind, peerUserId: peer),
          );
        }
      }

      if (sender != current) {
        final derived = await _directId(currentBytes, event.senderUserId);
        return derived == conversationId
            ? Result.success(
                ResolvedApplicationConversation(
                  kind: ConversationKind.direct,
                  peerUserId: sender,
                ),
              )
            : await _group(conversationId, sender, current);
      }

      // An own-device copy identifies the peer by its derived conversation
      // ID. Entries include tombstones. If the conversation already exists,
      // only derive the ID for that row's peer.
      final peers = await database
          .customSelect(
            '''
SELECT user_id FROM contact_entries WHERE ?3 IS NULL AND user_id <> ?1
UNION
SELECT peer_user_id AS user_id
FROM conversations
WHERE kind = ?2 AND peer_user_id IS NOT NULL AND peer_user_id <> ?1
  AND (?3 IS NULL OR conversation_id = ?3)
''',
            variables: [
              Variable(current),
              Variable(ConversationKind.direct.index),
              Variable<String>(existing == null ? null : conversationId),
            ],
            readsFrom: {database.contactEntries, database.conversations},
          )
          .get();
      for (final row in peers) {
        final peer = row.read<String>('user_id');
        final candidate = await _directId(
          currentBytes,
          protocolUuidBytes(peer),
        );
        if (candidate == conversationId) {
          return Result.success(
            ResolvedApplicationConversation(
              kind: ConversationKind.direct,
              peerUserId: peer,
            ),
          );
        }
      }
      return await _group(conversationId, sender, current);
    } on Object {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
  }

  /// A conversation that is neither this account's saved messages nor a
  /// direct conversation can only be a group. Whether this event may enter it
  /// is the group's own roster's decision, never the conversation row's.
  Future<Result<ResolvedApplicationConversation>> _group(
    String conversationId,
    String senderUserId,
    String currentUserId,
  ) async {
    final membership = groupMembership;
    if (membership == null) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final authorized = await membership.authorizeGroupEvent(
      groupId: conversationId,
      senderUserId: senderUserId,
      currentUserId: currentUserId,
    );
    return authorized.fold(
      onSuccess: (_) => const Result.success(
        ResolvedApplicationConversation(
          kind: ConversationKind.group,
          peerUserId: null,
        ),
      ),
      onFailure: Result.failure,
    );
  }

  Future<String> _directId(List<int> first, List<int> second) async {
    final result = await protocol.deriveDirectConversationId(
      firstUserId: Uint8List.fromList(first),
      secondUserId: Uint8List.fromList(second),
    );
    if (result case FailureResult(failure: final failure)) {
      throw _ResolutionFailure(failure);
    }
    return protocolBytesToHex((result as Success).value as List<int>);
  }
}

final class _ResolutionFailure implements Exception {
  const _ResolutionFailure(this.failure);

  final Failure failure;
}
