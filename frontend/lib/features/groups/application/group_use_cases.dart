import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/groups/application/ports/group_ports.dart';
import 'package:communication_platform/features/groups/domain/group_model.dart';
import 'package:communication_platform/features/groups/domain/group_sync_payload.dart';

/// Creates a group: one signed create event, committed with the roster it
/// establishes and the copy it owes every member's devices.
final class CreateGroup {
  const CreateGroup({
    required this.repository,
    required this.crypto,
    required this.identity,
    required this.clock,
    this.stateMachine = const GroupControlStateMachine(),
    this.onMembersAdded,
  });

  final GroupRepositoryPort repository;
  final GroupControlCryptoPort crypto;
  final GroupIdentityPort identity;
  final TimeSource clock;
  final GroupControlStateMachine stateMachine;
  final Future<void> Function(Iterable<String> userIds)? onMembersAdded;

  Future<Result<GroupState>> call({
    required String currentUserId,
    required String currentDeviceId,
    required GroupMetadata metadata,
    required Iterable<GroupMember> selectedMembers,
  }) async {
    final normalized = metadata.normalized();
    if (!normalized.isValid) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final List<GroupMember> members;
    try {
      members = [
        GroupMember(userId: currentUserId, role: GroupRole.owner),
        for (final member in selectedMembers)
          GroupMember(userId: member.userId, role: GroupRole.member),
      ];
    } on FormatException {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    if (members.map((member) => member.userId).toSet().length !=
            members.length ||
        members.length < 2 ||
        members.length > GroupState.maximumMembers) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.limitExceeded),
      );
    }
    // A group identifier is 256 random bits and an event identifier 128, both
    // from the native core's CSPRNG.
    final randomResult = await _randomIdentifiers(identity, 3);
    if (randomResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final random = (randomResult as Success<Uint8List>).value;
    final GroupControlEvent event;
    try {
      event = GroupControlEvent(
        eventId: protocolBytesToHex(random.sublist(32, 48)),
        groupId: protocolBytesToHex(random.sublist(0, 32)),
        revision: 1,
        previousControlStateHash: null,
        signerUserId: currentUserId,
        signerDeviceId: currentDeviceId,
        createdMs: clock.now().toUtc().millisecondsSinceEpoch,
        operation: CreateGroupOperation(
          metadata: normalized,
          invitationPolicy: GroupInvitationPolicy.ownerAndAdmins,
          // Nothing re-shares earlier messages with a member who joins later,
          // so the only policy this build can honour is the one it states.
          historySharingPolicy: GroupHistorySharingPolicy.newMessagesOnly,
          members: members,
        ),
      );
    } on FormatException {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final committed = await _signApplyAndCommit(
      repository: repository,
      crypto: crypto,
      stateMachine: stateMachine,
      current: null,
      event: event,
      localUserId: currentUserId,
    );
    if (committed case Success(
      :final value,
    ) when value.lifecycle == GroupLifecycle.active) {
      try {
        await onMembersAdded?.call([
          for (final member in value.activeMembers)
            if (member.userId != currentUserId.toLowerCase()) member.userId,
        ]);
      } on Object {
        // Group grant reconciliation runs in sync post-inbox as backup.
      }
    }
    return committed;
  }
}

/// Signs one change to an existing group and commits it with the copies it
/// owes: the event itself to every member who held the state it builds on,
/// and the whole transcript to every member it adds.
final class MutateGroup {
  const MutateGroup({
    required this.repository,
    required this.crypto,
    required this.identity,
    required this.clock,
    this.stateMachine = const GroupControlStateMachine(),
    this.removalSweep,
    this.onMembersAdded,
  });

  final GroupRepositoryPort repository;
  final GroupControlCryptoPort crypto;
  final GroupIdentityPort identity;
  final TimeSource clock;
  final GroupControlStateMachine stateMachine;

  /// Asked once a change that took this account out of the group commits:
  /// the commit deleted the group's history from this phone (ADR-096 D1).
  final GroupRemovalSweepPort? removalSweep;
  final Future<void> Function(Iterable<String> userIds)? onMembersAdded;

  Future<Result<GroupState>> call({
    required String groupId,
    required String actorUserId,
    required String actorDeviceId,
    required GroupControlOperation operation,
  }) async {
    final groupResult = await repository.readGroup(groupId);
    if (groupResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final current = (groupResult as Success<GroupState?>).value;
    if (current == null) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    // A group waiting on a member to confirm its state, or holding a control it
    // refused, is read-only: a change signed now could build on a roster that
    // is already stale.
    if (current.lifecycle != GroupLifecycle.active ||
        !_authorized(current, actorUserId.toLowerCase(), operation)) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    final randomResult = await _randomIdentifiers(identity, 1);
    if (randomResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final GroupControlEvent event;
    try {
      event = GroupControlEvent(
        eventId: protocolBytesToHex((randomResult as Success<Uint8List>).value),
        groupId: current.groupId,
        revision: current.controlRevision + 1,
        previousControlStateHash: current.controlStateHash,
        signerUserId: actorUserId,
        signerDeviceId: actorDeviceId,
        createdMs: clock.now().toUtc().millisecondsSinceEpoch,
        operation: switch (operation) {
          RenameGroupOperation(:final metadata) => RenameGroupOperation(
            metadata.normalized(),
          ),
          _ => operation,
        },
      );
    } on FormatException {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final committed = await _signApplyAndCommit(
      repository: repository,
      crypto: crypto,
      stateMachine: stateMachine,
      current: current,
      event: event,
      localUserId: actorUserId,
    );
    if (committed case Success(:final value)
        when value.lifecycle == GroupLifecycle.left ||
            value.lifecycle == GroupLifecycle.removed) {
      await removalSweep?.sweepAfterGroupRemoval();
    } else if (committed case Success(:final value)
        when value.lifecycle == GroupLifecycle.active &&
            operation is AddGroupMembersOperation) {
      try {
        await onMembersAdded?.call([
          for (final member in operation.members)
            if (member.userId.toLowerCase() != actorUserId.toLowerCase())
              member.userId.toLowerCase(),
        ]);
      } on Object {
        // Group grant reconciliation runs in sync post-inbox as backup.
      }
    }
    return committed;
  }

  bool _authorized(
    GroupState state,
    String actorUserId,
    GroupControlOperation operation,
  ) => switch (operation) {
    CreateGroupOperation() => false,
    AddGroupMembersOperation(:final members) =>
      members.every(
            (member) => member.isActive && member.role == GroupRole.member,
          ) &&
          GroupAuthorization.canAdd(
            state,
            actorUserId: actorUserId,
            targetUserIds: members.map((member) => member.userId),
          ),
    RemoveGroupMemberOperation(:final targetUserId)
        when targetUserId == actorUserId =>
      GroupAuthorization.canLeave(state, actorUserId),
    RemoveGroupMemberOperation(:final targetUserId) =>
      GroupAuthorization.canRemove(
        state,
        actorUserId: actorUserId,
        targetUserId: targetUserId,
      ),
    ChangeGroupRoleOperation(:final targetUserId, :final role)
        when role == GroupRole.owner =>
      GroupAuthorization.canTransferOwnership(
        state,
        actorUserId: actorUserId,
        targetUserId: targetUserId,
      ),
    ChangeGroupRoleOperation(:final targetUserId, :final role) =>
      GroupAuthorization.canChangeRole(
        state,
        actorUserId: actorUserId,
        targetUserId: targetUserId,
        role: role,
      ),
    RenameGroupOperation(:final metadata) =>
      metadata.isValid &&
          GroupAuthorization.allows(
            state,
            actorUserId,
            GroupPermission.editMetadata,
          ),
  };
}

/// Sends a text message into a group.
///
/// The message is an ordinary application event whose conversation is the
/// group, so it takes the same durable path a direct message takes: a local
/// echo now, and one pairwise copy for every live device of every member once
/// the delivery cycle resolves who those devices are.
final class SendGroupMessage {
  const SendGroupMessage({required this.repository, required this.sender});

  final GroupRepositoryPort repository;
  final GroupMessageSenderPort sender;

  Future<Result<void>> call({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String text,
    String? replyToMessageId,
    String? quoteFallback,
  }) async {
    final normalized = text.trim();
    if (normalized.isEmpty ||
        normalized.runes.length >
            ApplicationMessageProtocolV1.maximumTextScalars ||
        normalized.codeUnits.length >
            ApplicationMessageProtocolV1.maximumTextBytes) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
    final allowed = await _requireSender(repository, groupId, senderUserId);
    if (allowed case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return sender.sendText(
      currentUserId: senderUserId.toLowerCase(),
      currentDeviceId: senderDeviceId.toLowerCase(),
      groupId: (allowed as Success<GroupState>).value.groupId,
      text: normalized,
      replyToMessageId: replyToMessageId,
      quoteFallback: quoteFallback,
    );
  }
}

/// Retries a group message the user was told had failed.
///
/// Held to the rule a send is held to: a group this device may no longer send
/// into is sent nothing, whether the message is new or retried.
final class RetryGroupMessage {
  const RetryGroupMessage({required this.repository, required this.sender});

  final GroupRepositoryPort repository;
  final GroupMessageSenderPort sender;

  Future<Result<void>> call({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String messageId,
    required String text,
    String? replyToMessageId,
    String? quoteFallback,
  }) async {
    final allowed = await _requireSender(repository, groupId, senderUserId);
    if (allowed case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return sender.retryText(
      currentUserId: senderUserId.toLowerCase(),
      currentDeviceId: senderDeviceId.toLowerCase(),
      groupId: (allowed as Success<GroupState>).value.groupId,
      messageId: messageId,
      text: text,
      replyToMessageId: replyToMessageId,
      quoteFallback: quoteFallback,
    );
  }
}

/// Sets or removes a reaction to a message of a group.
///
/// A reaction is an event of the group's conversation, so it goes to every
/// member as a message does, and it is held to the rule a message is held to:
/// a member this group no longer lets send, or a group this device has left,
/// is sent nothing.
final class SetGroupReaction {
  const SetGroupReaction({required this.repository, required this.sender});

  final GroupRepositoryPort repository;
  final GroupMessageSenderPort sender;

  /// A null [emoji] removes the reaction this user set.
  Future<Result<void>> call({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String messageId,
    required String? emoji,
  }) async {
    final allowed = await _requireSender(repository, groupId, senderUserId);
    if (allowed case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return sender.setReaction(
      currentUserId: senderUserId.toLowerCase(),
      currentDeviceId: senderDeviceId.toLowerCase(),
      groupId: (allowed as Success<GroupState>).value.groupId,
      messageId: messageId,
      emoji: emoji,
    );
  }
}

/// Deletes a group message for every member: one of this user's own
/// (ADR-096 D4), or another member's that the roster's roles let this user
/// delete (D5).
///
/// A delete is an event of the group's conversation, held to the rule a
/// reaction is held to: a member this group no longer lets send, or a group
/// this device has left, is sent nothing. Whose message it is, and what the
/// roles allow, the conversation send path checks before anything is
/// written.
final class DeleteGroupMessageForEveryone {
  const DeleteGroupMessageForEveryone({
    required this.repository,
    required this.sender,
  });

  final GroupRepositoryPort repository;
  final GroupMessageSenderPort sender;

  Future<Result<void>> call({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String messageId,
  }) async {
    final allowed = await _requireSender(repository, groupId, senderUserId);
    if (allowed case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    return sender.deleteForEveryone(
      currentUserId: senderUserId.toLowerCase(),
      currentDeviceId: senderDeviceId.toLowerCase(),
      groupId: (allowed as Success<GroupState>).value.groupId,
      messageId: messageId,
    );
  }
}

/// Pins or unpins a group message for every member (ADR-096 D6).
///
/// Only the owner and the admins of a group this device is active in pin;
/// anyone else is sent nothing.
final class SetGroupPin {
  const SetGroupPin({required this.repository, required this.sender});

  final GroupRepositoryPort repository;
  final GroupMessageSenderPort sender;

  Future<Result<void>> call({
    required String groupId,
    required String senderUserId,
    required String senderDeviceId,
    required String messageId,
    required bool pinned,
  }) async {
    final allowed = await _requireSender(repository, groupId, senderUserId);
    if (allowed case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final group = (allowed as Success<GroupState>).value;
    if (!GroupAuthorization.allows(
      group,
      senderUserId,
      GroupPermission.pinMessages,
    )) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    return sender.setPin(
      currentUserId: senderUserId.toLowerCase(),
      currentDeviceId: senderDeviceId.toLowerCase(),
      groupId: group.groupId,
      messageId: messageId,
      pinned: pinned,
    );
  }
}

/// The group, once [userId] is known to be allowed to send into it.
Future<Result<GroupState>> _requireSender(
  GroupRepositoryPort repository,
  String groupId,
  String userId,
) async {
  final groupResult = await repository.readGroup(groupId);
  if (groupResult case FailureResult(failure: final failure)) {
    return Result.failure(failure);
  }
  final group = (groupResult as Success<GroupState?>).value;
  if (group == null ||
      !GroupAuthorization.allows(group, userId, GroupPermission.sendMessages)) {
    return const Result.failure(
      SecurityFailure(SecurityFailureKind.policyBlocked),
    );
  }
  return Result.success(group);
}

final class GroupUseCases {
  const GroupUseCases({
    required this.create,
    required this.mutate,
    required this.sendMessage,
    required this.retryMessage,
    required this.setReaction,
    required this.deleteForEveryone,
    required this.setPin,
  });

  final CreateGroup create;
  final MutateGroup mutate;
  final SendGroupMessage sendMessage;
  final RetryGroupMessage retryMessage;
  final SetGroupReaction setReaction;
  final DeleteGroupMessageForEveryone deleteForEveryone;
  final SetGroupPin setPin;
}

/// Who a locally signed control event is owed to, and in which payloads.
abstract final class GroupControlDistribution {
  /// [transcriptBefore] is every accepted event before [signed], which a
  /// member this event adds needs to replay the group from its first event.
  ///
  /// Throws [FormatException] when a payload would not fit one envelope.
  static List<GroupOutboundWork> forLocalControl({
    required GroupState? previous,
    required GroupState next,
    required SignedGroupControlEvent signed,
    required String currentUserId,
    List<StoredGroupControl> transcriptBefore = const [],
  }) {
    final local = currentUserId.toLowerCase();
    final event = signed.event;
    final added = <String>{
      if (event.operation case AddGroupMembersOperation(:final members))
        ...members.map((member) => member.userId),
    };
    // Everybody who held the state this event builds on, the member it removes
    // included, so that member learns it. A member the event adds cannot apply
    // it alone and is sent the transcript instead.
    final recipients =
        <String>{
            ...(previous ?? next).activeMembers.map((member) => member.userId),
          }
          ..remove(local)
          ..removeAll(added);
    final work = <GroupOutboundWork>[
      GroupOutboundWork(
        operationId: 'group-control:${event.eventId}',
        groupId: event.groupId,
        eventId: 'group-control:${event.eventId}',
        payload: GroupSyncPayloadCodec.encode(
          GroupControlDelivery(GroupSignedControlBytes.fromSigned(signed)),
        ),
        recipientUserIds: recipients.toList(growable: false)..sort(),
        includeOwnDevices: true,
      ),
    ];
    if (added.isNotEmpty) {
      final transcript = GroupSyncPayloadCodec.encode(
        GroupTranscriptPayload(
          groupId: event.groupId,
          baseRevision: 0,
          baseStateHash: null,
          entries: [
            ...transcriptBefore.map(GroupSignedControlBytes.fromStored),
            GroupSignedControlBytes.fromSigned(signed),
          ],
        ),
      );
      for (final member in added.toList(growable: false)..sort()) {
        work.add(
          GroupOutboundWork(
            operationId: 'group-transcript:${event.eventId}:$member',
            groupId: event.groupId,
            eventId: 'group-transcript:${event.eventId}:$member',
            payload: transcript,
            recipientUserIds: [member],
          ),
        );
      }
    }
    return work;
  }
}

Future<Result<GroupState>> _signApplyAndCommit({
  required GroupRepositoryPort repository,
  required GroupControlCryptoPort crypto,
  required GroupControlStateMachine stateMachine,
  required GroupState? current,
  required GroupControlEvent event,
  required String localUserId,
}) async {
  final sealedResult = await crypto.seal(event);
  if (sealedResult case FailureResult(failure: final failure)) {
    return Result.failure(failure);
  }
  final sealed = (sealedResult as Success<SignedGroupControlEvent>).value;
  final applied = stateMachine.apply(
    previous: current,
    signedControl: sealed,
    localUserId: localUserId,
  );
  // The caller authorized this change against the same state, so a refusal
  // here means the signed bytes do not say what was asked for.
  if (applied is! GroupControlAccepted) {
    return const Result.failure(
      SecurityFailure(SecurityFailureKind.integrityCheckFailed),
    );
  }
  var transcriptBefore = const <StoredGroupControl>[];
  if (current != null && event.operation is AddGroupMembersOperation) {
    final transcriptResult = await repository.readTranscript(event.groupId);
    if (transcriptResult case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    transcriptBefore =
        (transcriptResult as Success<List<StoredGroupControl>>).value;
    if (transcriptBefore.isEmpty ||
        transcriptBefore.last.revision != current.controlRevision ||
        transcriptBefore.last.controlStateHash != current.controlStateHash) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
  }
  final List<GroupOutboundWork> outbound;
  try {
    outbound = GroupControlDistribution.forLocalControl(
      previous: current,
      next: applied.state,
      signed: sealed,
      currentUserId: localUserId,
      transcriptBefore: transcriptBefore,
    );
  } on FormatException {
    // A transcript too long for one envelope cannot be handed to a member who
    // needs all of it, so the member is not added rather than added blind.
    return const Result.failure(
      ValidationFailure(ValidationFailureKind.limitExceeded),
    );
  }
  final committed = await repository.commitTransition(
    expectedPrevious: current,
    next: applied.state,
    prepared: PreparedGroupTransition(
      controls: [sealed],
      localUserId: localUserId,
      outbound: outbound,
    ),
  );
  return committed.fold(
    onSuccess: (_) => Result.success(applied.state),
    onFailure: Result.failure,
  );
}

Future<Result<Uint8List>> _randomIdentifiers(
  GroupIdentityPort identity,
  int count,
) async {
  final builder = BytesBuilder(copy: false);
  for (var index = 0; index < count; index += 1) {
    final result = await identity.randomIdentifier();
    if (result case FailureResult(failure: final failure)) {
      return Result.failure(failure);
    }
    final value = (result as Success<Uint8List>).value;
    if (value.length != GroupControlEvent.eventIdBytes) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.integrityCheckFailed),
      );
    }
    builder.add(value);
  }
  return Result.success(builder.takeBytes());
}
