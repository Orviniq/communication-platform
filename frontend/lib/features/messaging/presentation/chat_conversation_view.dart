import 'dart:async';

import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/app/design_system/app_icons.dart';
import 'package:communication_platform/app/design_system/app_tokens.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/contacts/presentation/contact_components.dart';
import 'package:communication_platform/features/messaging/presentation/chat_attachment_tiles.dart';
import 'package:communication_platform/features/messaging/presentation/chat_components.dart';
import 'package:communication_platform/features/messaging/presentation/chat_composer_builder.dart';
import 'package:communication_platform/features/messaging/presentation/chat_forward.dart';
import 'package:communication_platform/features/messaging/presentation/chat_history_sheets.dart';
import 'package:communication_platform/features/messaging/presentation/chat_pinned_banner.dart';
import 'package:communication_platform/features/messaging/presentation/chat_timeline_adapter.dart';
import 'package:communication_platform/features/messaging/presentation/chat_view_models.dart';
import 'package:communication_platform/features/messaging/presentation/conversation_search.dart';
import 'package:communication_platform/features/signals/domain/peer_status_model.dart';
import 'package:communication_platform/features/signals/presentation/peer_status_line.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class ChatConversationView extends StatefulWidget {
  const ChatConversationView({
    required this.model,
    required this.onIntent,
    this.peerUserId,
    this.peerAvatarSeed,
    this.peerStatus = const PeerStatusNone(),
    this.isBlocked = false,
    this.onToggleBlock,
    this.directTrustState,
    this.hasUnauthenticatedClaim = false,
    this.dailyNoticeSentToday = false,
    this.peerProtocolNoticeVersion,
    this.peerTrustLabel,
    this.onCompareSafetyNumbers,
    this.onNotifyAgain,
    this.onUnblock,
    this.initialDraft,
    this.historyVersion,
    this.sheets,
    this.forwardTargets,
    this.attachments = ChatAttachmentAvailability.notBuilt,
    this.uploads,
    this.attachmentTransfers,
    this.attachmentRetentionDays = 30,
    this.now = DateTime.now,
    super.key,
  });

  final ChatTimelineViewModel model;
  final ChatIntentCallback onIntent;
  final String? peerUserId;

  /// Seed for the header avatar when the peer is not in the local contacts
  /// store. Null for a named contact, Saved Messages, or while the contact
  /// read is in flight.
  final int? peerAvatarSeed;

  /// What this phone knows of the peer's online status, drawn under the name
  /// when the peer is verified (ADR-098 D11). Nothing for Saved Messages.
  final PeerStatus peerStatus;
  final bool isBlocked;
  final VoidCallback? onToggleBlock;
  final DirectConversationTrustState? directTrustState;
  final bool hasUnauthenticatedClaim;
  final bool dailyNoticeSentToday;
  final int? peerProtocolNoticeVersion;
  final String? peerTrustLabel;
  final VoidCallback? onCompareSafetyNumbers;
  final FutureOr<bool> Function()? onNotifyAgain;
  final VoidCallback? onUnblock;
  final String? initialDraft;

  /// Null until this chat's first local history snapshot arrives.
  final int? historyVersion;
  final ChatHistorySheets? sheets;

  /// What the composer's paperclip does here.
  final ChatAttachmentAvailability attachments;

  /// The uploads of this conversation, drawn between the timeline and the
  /// composer. A slot rather than a list, so that a percent that moves
  /// rebuilds the tray and not the timeline above it.
  final Widget? uploads;

  /// The downloads and the ready pictures the timeline's attachment tiles
  /// read, or null where attachments are not built: a tile then shows its row
  /// alone.
  final ChatAttachmentTransfers? attachmentTransfers;

  /// How many days the server keeps an attachment after it was sent, which
  /// the delete dialog of an attachment message states.
  final int attachmentRetentionDays;

  /// The clock the status line's age is counted against.
  final DateTime Function() now;

  /// Where a forward may go, resolved when the sheet opens.
  ///
  /// A callback rather than a list because that is when it is needed. As a
  /// field it was a whole conversation list mapped into view models on every
  /// build of a screen that draws none of them.
  final ValueGetter<List<ChatListItemViewModel>>? forwardTargets;

  @override
  State<ChatConversationView> createState() => _ChatConversationViewState();
}

class _ChatConversationViewState extends State<ChatConversationView> {
  late final _sheets = widget.sheets ?? ChatHistorySheets();
  final GlobalKey<ChatComposerBuilderState> _composerKey = GlobalKey();

  /// The last jump a tap here asked for. Every tap makes a new request, so a
  /// second tap on the same quote scrolls and pulses again.
  ChatJumpRequest? _jump;
  var _jumpSerial = 0;
  var _notifyInFlight = false;
  var _notifiedToday = false;

  @override
  void didUpdateWidget(covariant ChatConversationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final reset =
        (oldWidget.historyVersion != null &&
            widget.historyVersion != oldWidget.historyVersion) ||
        widget.model.conversationId != oldWidget.model.conversationId;
    if (reset ||
        !identical(widget.model.messages, oldWidget.model.messages) ||
        !identical(
          widget.model.pinnedMessages,
          oldWidget.model.pinnedMessages,
        )) {
      final live = {
        for (final m in [
          ...widget.model.messages,
          ...widget.model.pinnedMessages,
        ])
          if (!m.deleted) m.id,
      };
      if (reset ||
          oldWidget.model.messages.any(
            (m) => !m.deleted && !live.contains(m.id),
          ) ||
          oldWidget.model.pinnedMessages.any((m) => !live.contains(m.id))) {
        _sheets.invalidate();
        _composerKey.currentState?.forgetRemoved(live, reset: reset);
        _jump = null;
      }
    }
    if (widget.peerUserId != oldWidget.peerUserId ||
        (oldWidget.dailyNoticeSentToday && !widget.dailyNoticeSentToday)) {
      _notifiedToday = false;
      _notifyInFlight = false;
    }
  }

  @override
  void dispose() {
    _sheets.invalidate();
    super.dispose();
  }

  Future<void> _handleNotifyAgain() async {
    final notify = widget.onNotifyAgain;
    if (_notifyInFlight ||
        widget.dailyNoticeSentToday ||
        _notifiedToday ||
        notify == null) {
      return;
    }
    setState(() => _notifyInFlight = true);
    try {
      final sent = await notify();
      if (!mounted) return;
      setState(() {
        _notifyInFlight = false;
        if (sent) {
          _notifiedToday = true;
        }
      });
    } on Object {
      if (mounted) {
        setState(() => _notifyInFlight = false);
      }
    }
  }

  VoidCallback? _compareAction(BuildContext context) {
    if (widget.onCompareSafetyNumbers case final callback?) {
      return callback;
    }
    final peerUserId = widget.peerUserId;
    if (peerUserId == null) return null;
    return () => unawaited(context.push('/contacts/$peerUserId/safety'));
  }

  String _peerSentenceName(BuildContext context, AppLocalizations strings) {
    final raw = widget.peerTrustLabel;
    final label = raw != null && raw.isNotEmpty
        ? raw
        : widget.model.title.isNotEmpty
        ? widget.model.title
        : strings.userUnknown;
    return chatNameForSentence(context, label);
  }

  void _handleIntent(ChatIntent intent) {
    if (intent is ReplyToMessageIntent || intent is BeginEditMessageIntent) {
      _composerKey.currentState?.handleIntent(intent);
    }
    if (intent case JumpToMessageIntent(:final messageId)) {
      setState(() => _jump = ChatJumpRequest(messageId, ++_jumpSerial));
    }
    if (intent case ForwardMessageIntent(:final message)) {
      unawaited(_showForwardPicker(message));
      return;
    }
    widget.onIntent(intent);
  }

  /// The line under the peer's name, or null for none. Typing wins over
  /// online, which wins over a last seen. Saved Messages has no peer, and a
  /// peer this user has not verified shows no status (T2, T4).
  Widget? _statusLine(BuildContext context, AppLocalizations strings) {
    if (widget.model.savedMessages) {
      return null;
    }
    final verified = widget.model.securityGate == ChatSecurityGate.ready;
    final text = widget.model.typing
        ? strings.chatTypingStatus
        : verified
        ? peerStatusLine(context, widget.peerStatus, now: widget.now())
        : null;
    if (text == null) {
      return null;
    }
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.tokens.typography.label.copyWith(
        color: widget.model.typing || widget.peerStatus is PeerStatusOnline
            ? context.tokens.colors.accent
            : context.tokens.colors.textMuted,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ChatHistoryScope(
    sheets: _sheets,
    child: Builder(builder: _buildChat),
  );

  Widget _buildChat(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final model = ChatTimelineViewModel(
      state: widget.model.state,
      conversationId: widget.model.conversationId,
      title: widget.model.title,
      savedMessages: widget.model.savedMessages,
      securityGate: widget.model.securityGate,
      offline: widget.model.offline,
      hasMoreBefore: widget.model.hasMoreBefore,
      loadingBefore: widget.model.loadingBefore,
      olderLoadFailed: widget.model.olderLoadFailed,
      typing: widget.model.typing,
      pinnedMessages: widget.model.pinnedMessages,
      messages: widget.model.messages,
      errorCode: widget.model.errorCode,
      jump: _jump ?? widget.model.jump,
    );
    return RepaintBoundary(
      key: const ValueKey('chat-interface-golden'),
      child: Scaffold(
        key: ValueKey(
          widget.model.savedMessages
              ? 'saved-messages-screen'
              : 'direct-chat-screen',
        ),
        appBar: AppBar(
          leading: AppIconButton(
            icon: AppIcons.back,
            semanticLabel: strings.authBackAction,
            onPressed: () =>
                context.canPop() ? context.pop() : context.go('/chats'),
            kind: AppButtonKind.ghost,
          ),
          titleSpacing: 0,
          title: Semantics(
            button: !widget.model.savedMessages,
            label: widget.model.title,
            child: InkWell(
              onTap: widget.model.savedMessages || widget.peerUserId == null
                  ? null
                  : () => context.push('/contacts/${widget.peerUserId}'),
              child: Row(
                children: [
                  if (widget.model.savedMessages)
                    CircleAvatar(
                      backgroundColor: context.tokens.colors.accentSoft,
                      foregroundColor: context.tokens.colors.accent,
                      child: const AppIcon(AppIcons.saved),
                    )
                  else
                    ContactAvatar(
                      username: widget.model.title,
                      semanticLabel: widget.model.title,
                      authenticatedSeed: widget.peerAvatarSeed,
                      radius: 20,
                    ),
                  const SizedBox(width: AppSpacing.x2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.model.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        // Typing, else online, else last seen, else nothing
                        // (ADR-098 D11). Every claim here is one this phone
                        // heard from the peer in a `signal` frame; the server
                        // holds no presence (server ADR-0022), so a peer this
                        // phone has not heard from says nothing rather than
                        // "offline".
                        ?_statusLine(context, strings),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            AppIconButton(
              icon: AppIcons.search,
              semanticLabel: strings.chatSearchAction,
              onPressed: () => _showSearch(context),
              kind: AppButtonKind.ghost,
            ),
            AppIconButton(
              icon: AppIcons.more,
              semanticLabel: strings.chatMoreAction,
              onPressed: () => _showConversationMenu(context),
              kind: AppButtonKind.ghost,
            ),
          ],
        ),
        body: Column(
          children: [
            if (widget.model.pinnedMessages.isNotEmpty)
              ChatPinnedBanner(
                count: widget.model.pinnedMessages.length,
                onJump: () => _handleIntent(
                  JumpToMessageIntent(widget.model.pinnedMessages.first.id),
                ),
                onExpand: () => _showPinnedMessages(context),
              ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: AppContentWidths.readable,
                  ),
                  child: switch (widget.attachmentTransfers) {
                    final transfers? => ChatAttachmentScope(
                      transfers: transfers,
                      retentionDays: widget.attachmentRetentionDays,
                      child: ChatTimelineAdapter(
                        model: model,
                        onIntent: _handleIntent,
                      ),
                    ),
                    null => ChatTimelineAdapter(
                      model: model,
                      onIntent: _handleIntent,
                    ),
                  },
                ),
              ),
            ),
            if (!widget.model.savedMessages &&
                widget.peerProtocolNoticeVersion != null &&
                widget.peerProtocolNoticeVersion !=
                    MutualVerificationPolicy.protocolVersion)
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: AppContentWidths.readable,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.x3,
                      AppSpacing.x2,
                      AppSpacing.x3,
                      0,
                    ),
                    child: Notice(
                      key: const ValueKey('chat-protocol-notice'),
                      kind: AppStatusKind.warning,
                      message:
                          widget.peerProtocolNoticeVersion! >
                              MutualVerificationPolicy.protocolVersion
                          ? strings.chatProtocolNoticeNewer(
                              _peerSentenceName(context, strings),
                            )
                          : strings.chatProtocolNoticeOlder(
                              _peerSentenceName(context, strings),
                            ),
                    ),
                  ),
                ),
              ),
            if (!widget.isBlocked && widget.uploads != null)
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: AppContentWidths.readable,
                  ),
                  child: widget.uploads,
                ),
              ),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: AppContentWidths.readable,
                ),
                child: _bottomControl(context, strings),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomControl(BuildContext context, AppLocalizations strings) {
    if (widget.isBlocked ||
        widget.directTrustState == DirectConversationTrustState.blocked) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.x3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Notice(
                kind: AppStatusKind.danger,
                message: strings.chatBlockedBanner,
              ),
              const SizedBox(height: AppSpacing.x2),
              AppButton(
                key: const ValueKey('chat-unblock'),
                label: strings.contactUnblockAction,
                onPressed: widget.onUnblock ?? widget.onToggleBlock,
              ),
            ],
          ),
        ),
      );
    }
    final directState = widget.directTrustState;
    if (!widget.model.savedMessages &&
        directState != null &&
        directState != DirectConversationTrustState.mutual) {
      final peer = _peerSentenceName(context, strings);
      final sentToday = widget.dailyNoticeSentToday || _notifiedToday;
      return _MutualVerificationPanel(
        state: directState,
        securityGate: widget.model.securityGate,
        peerSentenceName: peer,
        hasUnauthenticatedClaim: widget.hasUnauthenticatedClaim,
        sentToday: sentToday,
        notifyInFlight: _notifyInFlight,
        onCompareSafetyNumbers: _compareAction(context),
        onNotifyAgain: widget.onNotifyAgain == null ? null : _handleNotifyAgain,
      );
    }
    return ChatComposerBuilder(
      key: _composerKey,
      securityGate: widget.model.securityGate,
      offline: widget.model.offline,
      savedMessages: widget.model.savedMessages,
      initialDraft: widget.initialDraft,
      attachments: widget.attachments,
      onIntent: _handleIntent,
    );
  }

  Future<void> _showSearch(BuildContext context) => showConversationSearch(
    context: context,
    messages: widget.model.messages,
    onJumpToMessage: (id) => _handleIntent(JumpToMessageIntent(id)),
  );

  Future<void> _showPinnedMessages(BuildContext context) =>
      showChatPinnedMessages(
        context: context,
        pinned: widget.model.pinnedMessages,
        onIntent: _handleIntent,
      );

  Future<void> _showForwardPicker(ChatMessageViewModel message) =>
      showChatForwardPicker(
        context: context,
        message: message,
        // Resolved here, once, because here is where it is wanted.
        targets:
            widget.forwardTargets?.call() ?? const <ChatListItemViewModel>[],
        onForward: (targets) {
          if (!mounted) return;
          final current = widget.model.messages
              .where((m) => m.id == message.id && !m.deleted)
              .firstOrNull;
          if (current != null) {
            widget.onIntent(
              ForwardToConversationsIntent(message: current, targets: targets),
            );
          }
        },
      );

  Future<void> _confirmClearHistory() async {
    if (await confirmClearHistory(context) && mounted) {
      _handleIntent(const ClearConversationHistoryIntent());
    }
  }

  Future<void> _showConversationMenu(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    await showAppSheet<void>(
      context: context,
      semanticLabel: strings.chatMoreAction,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.model.savedMessages)
            ChatMenuRow(
              label: strings.contactVerifyAction,
              icon: AppIcons.security,
              onTap: () {
                popAppModal(context);
                if (widget.peerUserId != null) {
                  unawaited(
                    context.push('/contacts/${widget.peerUserId}/safety'),
                  );
                }
              },
            ),
          ChatMenuRow(
            label: strings.chatPinnedMessagesTitle,
            icon: AppIcons.pin,
            onTap: () {
              popAppModal(context);
              unawaited(_showPinnedMessages(context));
            },
          ),
          if (widget.onToggleBlock != null)
            ChatMenuRow(
              label: widget.isBlocked
                  ? strings.contactUnblockAction
                  : strings.contactBlockAction,
              icon: AppIcons.error,
              danger: !widget.isBlocked,
              onTap: () {
                popAppModal(context);
                widget.onToggleBlock?.call();
              },
            ),
          ChatMenuRow(
            label: strings.contactClearHistoryAction,
            icon: AppIcons.delete,
            danger: true,
            onTap: () {
              popAppModal(context);
              unawaited(_confirmClearHistory());
            },
          ),
        ],
      ),
    );
  }
}

class _MutualVerificationPanel extends StatelessWidget {
  const _MutualVerificationPanel({
    required this.state,
    required this.securityGate,
    required this.peerSentenceName,
    required this.hasUnauthenticatedClaim,
    required this.sentToday,
    required this.notifyInFlight,
    required this.onCompareSafetyNumbers,
    required this.onNotifyAgain,
  });

  final DirectConversationTrustState state;
  final ChatSecurityGate securityGate;
  final String peerSentenceName;
  final bool hasUnauthenticatedClaim;
  final bool sentToday;
  final bool notifyInFlight;
  final VoidCallback? onCompareSafetyNumbers;
  final VoidCallback? onNotifyAgain;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final colors = context.tokens.colors;
    final (message, isAlert) = switch (state) {
      DirectConversationTrustState.unverified => (
        strings.chatMutualUnverifiedPanel(peerSentenceName),
        false,
      ),
      DirectConversationTrustState.peerSaysVerified => (
        strings.chatMutualPeerSaysVerifiedPanel(peerSentenceName),
        false,
      ),
      DirectConversationTrustState.awaitingPeer => (
        strings.chatMutualAwaitingPeerPanel(peerSentenceName),
        false,
      ),
      DirectConversationTrustState.keyChanged => (
        hasUnauthenticatedClaim
            ? strings.chatMutualKeyChangedWithClaimPanel(peerSentenceName)
            : strings.chatMutualKeyChangedPanel(peerSentenceName),
        true,
      ),
      DirectConversationTrustState.deviceProblem => (
        switch (securityGate) {
          ChatSecurityGate.deviceLogFork => strings.chatWithheldLogFork,
          ChatSecurityGate.unverifiedDevice =>
            strings.chatWithheldUnverifiedDevice,
          _ => strings.safetyIdentityUnavailableState,
        },
        true,
      ),
      DirectConversationTrustState.blocked ||
      DirectConversationTrustState.mutual => ('', false),
    };
    final accentColor = isAlert
        ? colors.danger
        : state == DirectConversationTrustState.awaitingPeer
        ? colors.accent
        : colors.warning;

    return Semantics(
      key: ValueKey('chat-mutual-panel-${state.name}'),
      container: true,
      liveRegion: isAlert,
      child: Material(
        color: colors.surface,
        child: SafeArea(
          top: false,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.x4),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: accentColor)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppIcon(
                      isAlert ? AppIcons.warning : AppIcons.security,
                      color: accentColor,
                    ),
                    const SizedBox(width: AppSpacing.x3),
                    Expanded(
                      child: Text(
                        message,
                        style: context.tokens.typography.compact.copyWith(
                          color: isAlert ? colors.danger : colors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.x3),
                if (state == DirectConversationTrustState.awaitingPeer)
                  AppButton(
                    key: const ValueKey('chat-notify-again'),
                    label: sentToday
                        ? strings.chatMutualSentToday
                        : strings.chatMutualNotifyAgain,
                    onPressed: sentToday || notifyInFlight
                        ? null
                        : onNotifyAgain,
                  )
                else
                  AppButton(
                    key: const ValueKey('chat-compare-safety-numbers'),
                    label: strings.chatMutualCompareSafetyNumbers,
                    leading: AppIcons.security,
                    onPressed: onCompareSafetyNumbers,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
