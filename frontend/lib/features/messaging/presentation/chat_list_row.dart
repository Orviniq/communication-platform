import 'dart:async';

import 'package:communication_platform/app/design_system/app_icons.dart';
import 'package:communication_platform/app/design_system/app_tokens.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/groups/presentation/group_components.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/presentation/chat_components.dart';
import 'package:communication_platform/features/messaging/presentation/chat_view_model_mapper.dart';
import 'package:communication_platform/features/messaging/presentation/chat_view_models.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

/// The conversations [summaries] describe, as the Chats list shows them.
///
/// One mapping for every surface that lists conversations, so a conversation
/// carries the same title wherever it appears: a direct conversation is named
/// after its peer's presentation name from [contacts], or [strings.userUnknown]
/// when the peer is not a contact (with an id-seeded avatar so two unknown
/// peers look distinct).
List<ChatListItemViewModel> chatListItems(
  List<ConversationSummary> summaries, {
  required List<ContactProjection> contacts,
  required DateTime now,
  required AppLocalizations strings,
  Set<String> blocked = const {},
  bool rtl = false,
}) {
  final blockedIds = {
    for (final id in blocked) id.toLowerCase(),
    for (final contact in contacts)
      if (contact.isBlocked) contact.userId.toLowerCase(),
  };
  final contactById = {
    for (final contact in contacts) contact.userId.toLowerCase(): contact,
  };
  return ChatViewModelMapper.summaries(
    summaries,
    now: now,
    savedMessagesTitle: strings.savedMessagesTitle,
    peerTitle: (id) {
      final contact = contactById[id.toLowerCase()];
      final name = contact?.presentationName ?? '';
      return name.isEmpty ? strings.userUnknown : name;
    },
    peerAvatarSeed: (id) {
      final contact = contactById[id.toLowerCase()];
      final seed = contact?.authenticatedAvatarSeed;
      if (seed != null) return seed;
      final name = contact?.presentationName ?? '';
      return name.isEmpty ? groupAvatarSeed(id) : null;
    },
    directPreview: (id) {
      final normalizedId = id.toLowerCase();
      if (blockedIds.contains(normalizedId)) {
        return strings.contactBlocked;
      }
      final contact = contactById[normalizedId];
      final state =
          contact?.directTrustState ?? DirectConversationTrustState.unverified;
      return switch (state) {
        DirectConversationTrustState.mutual => null,
        DirectConversationTrustState.blocked => strings.contactBlocked,
        DirectConversationTrustState.unverified ||
        DirectConversationTrustState.peerSaysVerified =>
          strings.chatsPreviewNotVerified,
        DirectConversationTrustState.awaitingPeer =>
          strings.chatsPreviewWaitingForPeer(
            _peerNameForPreview(
              contact: contact,
              unknownUser: strings.userUnknown,
              rtl: rtl,
            ),
          ),
        DirectConversationTrustState.keyChanged =>
          strings.chatsPreviewSafetyNumberChanged,
        DirectConversationTrustState.deviceProblem =>
          switch (contact?.trustState) {
            ContactTrustState.deviceLogFork => strings.safetyForkState,
            ContactTrustState.invalidDevice => strings.safetyInvalidDeviceState,
            _ => strings.safetyIdentityUnavailableState,
          },
      };
    },
  );
}

String _peerNameForPreview({
  required ContactProjection? contact,
  required String unknownUser,
  required bool rtl,
}) {
  final name = contact == null || contact.username.isEmpty
      ? unknownUser
      : '@${contact.username}';
  return rtl ? '\u2066$name\u2069' : name;
}

/// The senders in [held] and live unauthenticated [claims], merged per peer as
/// the Chats list shows them (ADR-093 D18, §5.11).
///
/// A sender is named by the username the local contact list holds for it, with
/// an `@`, or, for a user this phone has no row for, [unknownUser] without one
/// (with an id-seeded avatar). Snapshot claims (`fromSnapshot == true`),
/// blocked peers, and already-`verified` peers never produce a row.
List<ChatHeldSenderViewModel> chatHeldSenderItems(
  List<HeldSender> held, {
  required List<ContactProjection> contacts,
  required String unknownUser,
  String? ownUserId,
  List<PeerVerificationClaim> claims = const [],
  Set<String> blocked = const {},
  DateTime? now,
}) {
  final normalizedOwn = ownUserId?.toLowerCase();
  final blockedIds = {
    for (final id in blocked) id.toLowerCase(),
    for (final contact in contacts)
      if (contact.isBlocked) contact.userId.toLowerCase(),
  };
  final contactById = {
    for (final contact in contacts) contact.userId.toLowerCase(): contact,
  };
  final heldByPeer = <String, HeldSender>{};
  for (final sender in held) {
    final peerId = sender.userId.toLowerCase();
    if (sender.count > 0 && !blockedIds.contains(peerId)) {
      heldByPeer[peerId] = sender;
    }
  }
  final liveClaimByPeer = <String, PeerVerificationClaim>{};
  final nowMs = now?.toUtc().millisecondsSinceEpoch;
  for (final claim in claims) {
    final peerId = claim.peerUserId.toLowerCase();
    if (normalizedOwn != null &&
        claim.subjectUserId.toLowerCase() != normalizedOwn) {
      continue;
    }
    if (claim.fromSnapshot || blockedIds.contains(peerId)) {
      continue;
    }
    if (nowMs != null && claim.isExpiredAt(nowMs)) {
      continue;
    }
    final contact = contactById[peerId];
    if (contact != null &&
        (contact.isVerified ||
            contact.directTrustState == DirectConversationTrustState.mutual)) {
      continue;
    }
    if (contact != null &&
        contact.directTrustState == DirectConversationTrustState.keyChanged &&
        !contact.hasUnauthenticatedClaim) {
      continue;
    }
    final existing = liveClaimByPeer[peerId];
    if (existing == null || claim.receivedAtMs >= existing.receivedAtMs) {
      liveClaimByPeer[peerId] = claim;
    }
  }
  final orderedPeerIds = <String>[
    ...heldByPeer.keys,
    for (final peerId in liveClaimByPeer.keys)
      if (!heldByPeer.containsKey(peerId)) peerId,
  ];
  return [
    for (final peerId in orderedPeerIds)
      _heldOrClaimItem(
        heldSender: heldByPeer[peerId],
        claim: liveClaimByPeer[peerId],
        contact: contactById[peerId],
        unknownUser: unknownUser,
      ),
  ];
}

ChatHeldSenderViewModel _heldOrClaimItem({
  required HeldSender? heldSender,
  required PeerVerificationClaim? claim,
  required ContactProjection? contact,
  required String unknownUser,
}) {
  final userId = heldSender?.userId ?? claim!.peerUserId;
  final username = contact != null && contact.username.isNotEmpty
      ? contact.username
      : null;
  final hasLiveClaim = claim != null;
  final keyChanged =
      hasLiveClaim &&
      contact?.directTrustState == DirectConversationTrustState.keyChanged;
  final claimAt = claim == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(claim.receivedAtMs, isUtc: true);
  final latestHeldAt = switch ((heldSender?.latestHeldAt, claimAt)) {
    (final h?, final c?) => h.isAfter(c) ? h : c,
    (final h?, null) => h,
    (null, final c?) => c,
    (null, null) => DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
  };
  return ChatHeldSenderViewModel(
    userId: userId,
    sender: username == null ? unknownUser : '@$username',
    avatarName: username ?? unknownUser,
    avatarSeed: username == null ? groupAvatarSeed(userId) : null,
    count: heldSender?.count ?? 0,
    latestHeldAt: latestHeldAt,
    hasLiveClaim: hasLiveClaim,
    keyChanged: keyChanged,
  );
}

/// The rows of the Chats list, in order.
///
/// Pinned conversations stay first, as they are given. A held sender sorts
/// among the other conversations by its latest hold time, as a conversation
/// sorts by its last activity: an envelope that arrived is new activity, and
/// an unpinned row never pushes a pinned one down.
List<ChatListEntry> chatListEntries(
  List<ChatListItemViewModel> items,
  List<ChatHeldSenderViewModel> heldSenders,
) {
  final pinned = items.takeWhile((item) => item.pinned).toList();
  final rest = items.skip(pinned.length).toList();
  final waiting = [...heldSenders]
    ..sort((left, right) {
      final byTime = right.latestHeldAt.compareTo(left.latestHeldAt);
      return byTime != 0 ? byTime : left.userId.compareTo(right.userId);
    });
  final entries = <ChatListEntry>[
    for (final item in pinned) ChatListConversationEntry(item),
  ];
  var next = 0;
  for (final item in rest) {
    while (next < waiting.length &&
        waiting[next].latestHeldAt.isAfter(item.timestamp)) {
      entries.add(ChatListHeldSenderEntry(waiting[next++]));
    }
    entries.add(ChatListConversationEntry(item));
  }
  while (next < waiting.length) {
    entries.add(ChatListHeldSenderEntry(waiting[next++]));
  }
  return entries;
}

/// Where a tap on a held sender's row leads: the safety number of the claimed
/// sender, whose out-of-band confirmation is the verification (ADR-093 D18).
String chatHeldSenderLocation(ChatHeldSenderViewModel sender) =>
    '/contacts/${sender.userId}/safety';

/// Where a tap on [item] leads: Saved Messages, a group, or a direct
/// conversation.
String chatListItemLocation(ChatListItemViewModel item) {
  if (item.savedMessages) {
    return '/saved-messages?conversationId=${item.conversationId}';
  }
  if (item.group) return '/groups/${item.conversationId}';
  return '/chats/conversation/${item.conversationId}'
      '?peer=${item.peerUserId ?? ''}';
}

/// The reading of the clock a list's muted state is decided against.
///
/// `DateTime.now()` inside `build` made every conversation's view model
/// depend on the frame it happened to be built in, which is not something a
/// mapper that has to be idempotent may do. Held here instead, and refreshed
/// on a schedule the list can state: exactly when the earliest mute on
/// screen expires, and never otherwise.
mixin ChatListMuteClock<T extends StatefulWidget> on State<T> {
  DateTime _mutedAsOf = DateTime.now();
  DateTime? _scheduledMuteExpiry;
  Timer? _muteExpiry;

  /// The instant the rows' muted state is read at.
  DateTime get mutedAsOf => _mutedAsOf;

  @override
  void dispose() {
    _muteExpiry?.cancel();
    super.dispose();
  }

  /// Schedules the one refresh the mute clock owes, and no others.
  ///
  /// Idempotent, so calling it from `build` costs a walk of the list and
  /// nothing else when the answer has not moved. A list with nothing muted
  /// holds no timer at all.
  void trackMuteExpiry(List<ConversationSummary> summaries) {
    DateTime? earliest;
    for (final summary in summaries) {
      final until = summary.mutedUntil;
      if (until == null || !until.isAfter(_mutedAsOf)) continue;
      if (earliest == null || until.isBefore(earliest)) earliest = until;
    }
    if (earliest == _scheduledMuteExpiry) return;
    _scheduledMuteExpiry = earliest;
    _muteExpiry?.cancel();
    _muteExpiry = null;
    if (earliest == null) return;
    final wait = earliest.difference(DateTime.now());
    _muteExpiry = Timer(wait.isNegative ? Duration.zero : wait, () {
      if (!mounted) return;
      setState(() {
        _mutedAsOf = DateTime.now();
        _scheduledMuteExpiry = null;
      });
    });
  }
}

/// A sender whose messages wait for a verification, as a row of the Chats list
/// (ADR-093 D18).
///
/// One line, "@username sent you N messages. Verify to read them.", and nothing
/// of what was sent: no preview, no time, no unread badge and no menu, because
/// there is no conversation to pin, mute or delete. A screen reader meets one
/// button that says the line and where the tap leads.
class ChatHeldSenderRow extends StatelessWidget {
  const ChatHeldSenderRow({
    required this.sender,
    required this.onTap,
    super.key,
  });

  final ChatHeldSenderViewModel sender;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final peer = chatNameForSentence(context, sender.sender);
    final line = sender.hasLiveClaim
        ? (sender.keyChanged
              ? strings.chatsClaimKeyChangedLine(peer)
              : strings.chatsClaimSenderLine(peer))
        : strings.chatsHeldSenderLine(sender.count, peer);
    return Semantics(
      button: true,
      label: line,
      hint: strings.chatsHeldSenderHint,
      child: InkWell(
        onTap: onTap,
        child: ExcludeSemantics(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 76),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.x4,
                vertical: AppSpacing.x2,
              ),
              child: Row(
                children: [
                  ContactAvatar(
                    username: sender.avatarName,
                    semanticLabel: sender.sender,
                    authenticatedSeed: sender.avatarSeed,
                  ),
                  const SizedBox(width: AppSpacing.x3),
                  Expanded(
                    child: Text(line, style: context.tokens.typography.body),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One conversation, as a row of the Chats list.
///
/// Shared by the Chats list and the search page, so a conversation looks the
/// same in both. [onMenu] opens the list's conversation menu, on a long press
/// or a secondary click; a row without it offers neither.
class ChatListRow extends StatelessWidget {
  const ChatListRow({
    required this.item,
    required this.onTap,
    this.onMenu,
    super.key,
  });

  final ChatListItemViewModel item;
  final VoidCallback onTap;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final semanticLabel = strings.chatsItemSemantics(
      item.title,
      item.preview,
      item.unreadCount,
    );
    final onMenu = this.onMenu;
    return Semantics(
      button: true,
      label: semanticLabel,
      child: InkWell(
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTapUp: onMenu == null ? null : (_) => onMenu(),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 76),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.x4,
              vertical: AppSpacing.x2,
            ),
            child: Row(
              children: [
                if (item.savedMessages)
                  CircleAvatar(
                    backgroundColor: context.tokens.colors.accentSoft,
                    child: const AppIcon(AppIcons.saved),
                  )
                else
                  ContactAvatar(
                    username: item.title,
                    semanticLabel: item.title,
                    authenticatedSeed: item.avatarSeed,
                  ),
                const SizedBox(width: AppSpacing.x3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.tokens.typography.body.copyWith(
                                fontWeight: item.unreadCount > 0
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                          Text(
                            MaterialLocalizations.of(context).formatTimeOfDay(
                              TimeOfDay.fromDateTime(item.timestamp),
                            ),
                            style: context.tokens.typography.label.copyWith(
                              color: context.tokens.colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.x1),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.preview.isEmpty
                                  ? strings.chatsNoMessagesPreview
                                  : item.preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.tokens.typography.compact.copyWith(
                                color: context.tokens.colors.textMuted,
                              ),
                            ),
                          ),
                          if (item.muted)
                            AppIcon(
                              AppIcons.muted,
                              color: context.tokens.colors.textMuted,
                              size: 16,
                            ),
                          if (item.pinned)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(
                                start: AppSpacing.x1,
                              ),
                              child: AppIcon(
                                AppIcons.pin,
                                color: context.tokens.colors.textMuted,
                                size: 16,
                              ),
                            ),
                          if (item.unreadCount > 0)
                            Container(
                              margin: const EdgeInsetsDirectional.only(
                                start: AppSpacing.x2,
                              ),
                              constraints: const BoxConstraints(
                                minWidth: 24,
                                minHeight: 24,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.x1,
                              ),
                              decoration: BoxDecoration(
                                color: context.tokens.colors.accent,
                                borderRadius: AppRadii.pill,
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                '${item.unreadCount}',
                                style: context.tokens.typography.label.copyWith(
                                  color: context.tokens.colors.canvas,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
