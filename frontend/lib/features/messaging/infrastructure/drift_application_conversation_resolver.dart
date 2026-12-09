import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/groups/domain/group_model.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/application/ports/conversation_ports.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';

final class DriftApplicationConversationResolver
    implements ApplicationConversationResolverPort {
  const DriftApplicationConversationResolver({
    required this.database,
    required this.protocol,
    this.groupMembership,
    this.identityCrypto,
    this.ownershipGuard,
  });

  final LocalDatabase database;
  final ApplicationProtocolPort protocol;

  /// Decides every event that names a group. Without it, none is admitted.
  final GroupConversationMembershipPort? groupMembership;
  final IdentityCryptoPort? identityCrypto;
  final ContactStoreOwnershipGuard? ownershipGuard;

  @override
  Future<Result<ResolvedApplicationConversation>> resolve({
    required ApplicationEventRecord event,
    required String currentUserId,
  }) async {
    final detailed = await _resolveDetailed(
      event: event,
      currentUserId: currentUserId,
    );
    return detailed.result;
  }

  /// Resolves [event] and reports whether an unresolved failure represents an
  /// ambiguous own-device copy whose direct peer trust or group state may still
  /// arrive later.
  ///
  /// When [openGroupStateRequest] is false, reprocessing checks existing group
  /// state read-only without re-opening `group_state_requests`.
  Future<
    ({Result<ResolvedApplicationConversation> result, bool unresolvedOwnDevice})
  >
  resolveOrDeferOwnDevice({
    required ApplicationEventRecord event,
    required String currentUserId,
    bool openGroupStateRequest = true,
  }) => _resolveDetailed(
    event: event,
    currentUserId: currentUserId,
    openGroupStateRequest: openGroupStateRequest,
  );

  Future<
    ({Result<ResolvedApplicationConversation> result, bool unresolvedOwnDevice})
  >
  _resolveDetailed({
    required ApplicationEventRecord event,
    required String currentUserId,
    bool openGroupStateRequest = true,
  }) async {
    try {
      final current = normalizeCanonicalContactUuid(currentUserId);
      if (current == null) {
        return const (
          result: Result<ResolvedApplicationConversation>.failure(
            SecurityFailure(SecurityFailureKind.unauthenticatedInput),
          ),
          unresolvedOwnDevice: false,
        );
      }
      final currentBytes = protocolUuidBytes(current);
      final conversationId = protocolBytesToHex(event.conversationId);
      final sender = protocolUuidString(event.senderUserId);

      final savedResult = await protocol.deriveSavedConversationId(
        currentBytes,
      );
      if (savedResult case FailureResult(failure: final failure)) {
        return (
          result: Result<ResolvedApplicationConversation>.failure(failure),
          unresolvedOwnDevice: false,
        );
      }
      final savedId = protocolBytesToHex(
        (savedResult as Success).value as List<int>,
      );
      if (conversationId == savedId) {
        return (
          result: sender == current
              ? const Result<ResolvedApplicationConversation>.success(
                  ResolvedApplicationConversation(
                    kind: ConversationKind.saved,
                    peerUserId: null,
                  ),
                )
              : const Result<ResolvedApplicationConversation>.failure(
                  SecurityFailure(SecurityFailureKind.unauthenticatedInput),
                ),
          unresolvedOwnDevice: false,
        );
      }

      final existing =
          await (database.select(database.conversations)
                ..where((row) => row.conversationId.equals(conversationId)))
              .getSingleOrNull();
      if (existing != null) {
        final kind = ConversationKind.values[existing.kind];
        if (kind == ConversationKind.group) {
          return (
            result: await _group(conversationId, sender, current),
            unresolvedOwnDevice: false,
          );
        }
        final peer = existing.peerUserId;
        if (kind != ConversationKind.direct ||
            peer == null ||
            (sender != current && sender != peer)) {
          return const (
            result: Result<ResolvedApplicationConversation>.failure(
              SecurityFailure(SecurityFailureKind.unauthenticatedInput),
            ),
            unresolvedOwnDevice: false,
          );
        }
        if (sender != current) {
          return (
            result: Result<ResolvedApplicationConversation>.success(
              ResolvedApplicationConversation(kind: kind, peerUserId: peer),
            ),
            unresolvedOwnDevice: false,
          );
        }
        final normalizedPeer = normalizeCanonicalContactUuid(peer);
        if (normalizedPeer != null &&
            normalizedPeer == peer &&
            normalizedPeer != current) {
          final derived = await _directId(
            currentBytes,
            protocolUuidBytes(normalizedPeer),
          );
          if (derived == conversationId) {
            return (
              result: Result<ResolvedApplicationConversation>.success(
                ResolvedApplicationConversation(
                  kind: ConversationKind.direct,
                  peerUserId: normalizedPeer,
                ),
              ),
              unresolvedOwnDevice: false,
            );
          }
        }
        return (
          result: await _group(conversationId, sender, current),
          unresolvedOwnDevice: false,
        );
      }

      if (sender != current) {
        final derived = await _directId(currentBytes, event.senderUserId);
        return (
          result: derived == conversationId
              ? Result<ResolvedApplicationConversation>.success(
                  ResolvedApplicationConversation(
                    kind: ConversationKind.direct,
                    peerUserId: sender,
                  ),
                )
              : await _group(conversationId, sender, current),
          unresolvedOwnDevice: false,
        );
      }

      // First own-device copy for an unknown conversation: consider distinct
      // canonical peers from this account's contacts, direct chats, blocks,
      // and authoritative trust/identity tables, requiring a unique match.
      final contacts = DriftContactRepository(
        database,
        crypto: identityCrypto,
        ownershipGuard: ownershipGuard,
      );
      final peers = await contacts.readEligibleDirectPeerCandidates(
        currentUserId: current,
      );
      String? matchedPeer;
      for (final peer in peers) {
        final candidate = await _directId(
          currentBytes,
          protocolUuidBytes(peer),
        );
        if (candidate == conversationId) {
          if (matchedPeer != null) {
            return const (
              result: Result<ResolvedApplicationConversation>.failure(
                SecurityFailure(SecurityFailureKind.unauthenticatedInput),
              ),
              unresolvedOwnDevice: false,
            );
          }
          matchedPeer = peer;
        }
      }
      if (matchedPeer != null) {
        return (
          result: Result<ResolvedApplicationConversation>.success(
            ResolvedApplicationConversation(
              kind: ConversationKind.direct,
              peerUserId: matchedPeer,
            ),
          ),
          unresolvedOwnDevice: false,
        );
      }

      final storedGroupResult = await DriftGroupRepository(
        database,
      ).readStoredGroup(conversationId);
      final storedGroup = storedGroupResult is Success<GroupState?>
          ? storedGroupResult.value
          : null;
      if (!openGroupStateRequest && storedGroup == null) {
        final failure = groupMembership == null
            ? const SecurityFailure(SecurityFailureKind.unauthenticatedInput)
            : const SecurityFailure(SecurityFailureKind.policyBlocked);
        return (
          result: Result<ResolvedApplicationConversation>.failure(failure),
          unresolvedOwnDevice: true,
        );
      }

      final groupResult = await _group(conversationId, sender, current);
      if (groupResult is Success<ResolvedApplicationConversation>) {
        return (result: groupResult, unresolvedOwnDevice: false);
      }
      final failure =
          (groupResult as FailureResult<ResolvedApplicationConversation>)
              .failure;
      final deferrable = await _canDeferUnknownGroupOrTrust(
        storedGroup: storedGroup,
        sender: sender,
        failure: failure,
      );
      return (result: groupResult, unresolvedOwnDevice: deferrable);
    } on _ResolutionFailure catch (error) {
      return (
        result: Result<ResolvedApplicationConversation>.failure(error.failure),
        unresolvedOwnDevice: false,
      );
    } on Object {
      return const (
        result: Result<ResolvedApplicationConversation>.failure(
          SecurityFailure(SecurityFailureKind.unauthenticatedInput),
        ),
        unresolvedOwnDevice: false,
      );
    }
  }

  Future<bool> _canDeferUnknownGroupOrTrust({
    required GroupState? storedGroup,
    required String sender,
    required Failure failure,
  }) async {
    if (failure is! SecurityFailure ||
        (failure.kind != SecurityFailureKind.policyBlocked &&
            failure.kind != SecurityFailureKind.unauthenticatedInput)) {
      return false;
    }
    if (storedGroup == null) {
      return true;
    }
    // Group exists locally; only a missing member transcript may still arrive,
    // while an inactive roster member is a terminal policy rejection.
    return storedGroup.member(sender) == null;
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
