import 'dart:async';
import 'dart:io';

import 'package:communication_platform/app/dependencies/attachment_providers.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/app/dependencies/signal_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/attachments/application/attachment_downloads.dart';
import 'package:communication_platform/features/attachments/application/attachment_file_actions.dart';
import 'package:communication_platform/features/attachments/domain/attachment_download_model.dart';
import 'package:communication_platform/features/attachments/domain/attachment_upload_model.dart';
import 'package:communication_platform/features/attachments/presentation/attachment_send_flow.dart';
import 'package:communication_platform/features/attachments/presentation/attachment_sheet.dart';
import 'package:communication_platform/features/attachments/presentation/attachment_upload_tray.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_actions.dart';
import 'package:communication_platform/features/groups/presentation/group_components.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/presentation/chat_arrivals.dart';
import 'package:communication_platform/features/messaging/presentation/chat_attachment_tiles.dart';
import 'package:communication_platform/features/messaging/presentation/chat_conversation_view.dart';
import 'package:communication_platform/features/messaging/presentation/chat_forward.dart';
import 'package:communication_platform/features/messaging/presentation/chat_history_sheets.dart';
import 'package:communication_platform/features/messaging/presentation/chat_view_model_mapper.dart';
import 'package:communication_platform/features/messaging/presentation/chat_view_models.dart';
import 'package:communication_platform/features/messaging/presentation/visible_conversation.dart';
import 'package:communication_platform/features/signals/application/chat_activity.dart';
import 'package:communication_platform/features/signals/domain/peer_status_model.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

class DirectChatPage extends ConsumerWidget {
  const DirectChatPage({
    required this.peerUserId,
    this.conversationId,
    this.injectedModel,
    this.onIntent,
    super.key,
  });

  final String peerUserId;
  final String? conversationId;
  final ChatTimelineViewModel? injectedModel;
  final ChatIntentCallback? onIntent;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _ConversationBoundary(
    peerUserId: peerUserId,
    conversationId: conversationId,
    savedMessages: false,
    injectedModel: injectedModel,
    onIntent: onIntent,
  );
}

class SavedMessagesPage extends ConsumerWidget {
  const SavedMessagesPage({
    this.conversationId,
    this.injectedModel,
    this.onIntent,
    super.key,
  });

  final String? conversationId;
  final ChatTimelineViewModel? injectedModel;
  final ChatIntentCallback? onIntent;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _ConversationBoundary(
    conversationId: conversationId,
    savedMessages: true,
    injectedModel: injectedModel,
    onIntent: onIntent,
  );
}

/// What this phone knows of the peer's online status: online, a last seen,
/// or nothing, which is also the answer while "Show my online status" is off
/// and for Saved Messages.
PeerStatus _watchPeerStatus(
  WidgetRef ref,
  String? peerUserId,
  bool savedMessages,
) => peerUserId == null || savedMessages
    ? const PeerStatusNone()
    : ref.watch(
        peerStatusProvider(
          peerUserId,
        ).select((status) => status.value ?? const PeerStatusNone()),
      );

class _ConversationBoundary extends ConsumerWidget {
  const _ConversationBoundary({
    required this.savedMessages,
    this.peerUserId,
    this.conversationId,
    this.injectedModel,
    this.onIntent,
  });

  final bool savedMessages;
  final String? peerUserId;
  final String? conversationId;
  final ChatTimelineViewModel? injectedModel;
  final ChatIntentCallback? onIntent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (injectedModel case final model?) {
      return ChatConversationView(
        model: model,
        onIntent: onIntent ?? (_) {},
        peerUserId: peerUserId,
        peerStatus: _watchPeerStatus(ref, peerUserId, savedMessages),
        now: ref.watch(timeSourceProvider).now,
      );
    }
    final auth = ref.watch(authenticationControllerProvider);
    final currentUserId = auth.userId;
    if (currentUserId == null) {
      return _ConversationFailurePage(savedMessages: savedMessages);
    }
    final identity = conversationId == null
        ? ref.watch(
            conversationIdentityProvider((
              currentUserId: currentUserId,
              peerUserId: peerUserId,
              savedMessages: savedMessages,
            )),
          )
        : AsyncValue.data(conversationId!);
    return identity.when(
      data: (id) => _ProjectedConversationPage(
        currentUserId: currentUserId,
        conversationId: id,
        peerUserId: peerUserId,
        savedMessages: savedMessages,
        offline: auth.access == AuthenticationRouteAccess.offlineFullScope,
      ),
      loading: () => _ConversationLoadingPage(savedMessages: savedMessages),
      error: (_, _) => _ConversationFailurePage(savedMessages: savedMessages),
    );
  }
}

class _ProjectedConversationPage extends ConsumerStatefulWidget {
  const _ProjectedConversationPage({
    required this.currentUserId,
    required this.conversationId,
    required this.peerUserId,
    required this.savedMessages,
    required this.offline,
  });

  final String currentUserId;
  final String conversationId;
  final String? peerUserId;
  final bool savedMessages;
  final bool offline;

  @override
  ConsumerState<_ProjectedConversationPage> createState() =>
      _ProjectedConversationPageState();
}

class _ProjectedConversationPageState
    extends ConsumerState<_ProjectedConversationPage> {
  final _sheets = ChatHistorySheets();
  var _changingBlock = false;
  var _notifying = false;

  Future<void> _toggleBlock(String peerUserId, bool blocked) async {
    if (_changingBlock) return;
    if (!blocked && !await confirmBlockContact(context)) return;
    if (!mounted || _changingBlock) return;
    setState(() => _changingBlock = true);
    await runContactAction(
      context,
      () => ref.read(sessionContactManagementProvider.future),
      (service) => service.setBlocked(userId: peerUserId, blocked: !blocked),
    );
    if (mounted) setState(() => _changingBlock = false);
  }

  Future<bool> _notifyAgain(BuildContext context, String peerUserId) async {
    if (_notifying) return false;
    setState(() => _notifying = true);
    try {
      final authentication = await ref.read(
        peerAuthenticationServiceProvider.future,
      );
      final result = await authentication.sendManualVerificationNotice(
        peerUserId,
      );
      if (!context.mounted) return false;
      if (result case FailureResult()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).chatActionFailedMessage),
          ),
        );
        return false;
      }
      return true;
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).chatActionFailedMessage),
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _notifying = false);
    }
  }

  /// The two projections this page draws through, one per list.
  ///
  /// They live for as long as the conversation is open, which is what makes
  /// them worth anything: the page they are handed on the next emission is
  /// mostly the page they were handed on this one, and what they return for
  /// the unchanged part of it is the same objects, which is what stops the
  /// timeline redrawing rows nothing happened to.
  final ChatMessageProjection _timelineProjection = ChatMessageProjection();
  final ChatMessageProjection _pinnedProjection = ChatMessageProjection();

  /// Reading, as distinct from opening. Owned here rather than by the view
  /// because this is the layer that resolved a conversation identity, and the
  /// same layer that registers the identity as on screen.
  VisibleConversationReadMarker? _readMarker;

  /// What the timeline's attachment tiles read: one object for the life of
  /// the page, so that a rebuild of the page redraws no tile.
  late final _SessionAttachmentTransfers _attachmentTransfers =
      _SessionAttachmentTransfers(_downloads);

  /// The download queue of this device's session, or null when the session
  /// has no device to download for.
  Future<AttachmentDownloads?> _downloads() async {
    try {
      final deviceId = await ref.read(currentMessagingDeviceIdProvider.future);
      return ref.read(
        attachmentDownloadsProvider((
          userId: widget.currentUserId,
          deviceId: deviceId,
        )),
      );
    } on Object {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    // Subscribed, and deliberately not watched. The forward sheet is the only
    // thing on this screen that reads the conversation list, it reads it at
    // the moment it opens, and watching it here is what put a draft write —
    // which touches the `conversations` row — on a path back to a rebuild of
    // this page and a re-derivation of the whole window.
    ref.listenManual(
      conversationSummariesProvider(widget.currentUserId),
      (_, _) {},
    );
    // Live subscription for the forward picker, which reads the contacts store
    // when it opens (U5).
    ref.listenManual(contactListProvider(widget.currentUserId), (_, _) {});
    _readMarker = VisibleConversationReadMarker(
      registry: ref.read(visibleConversationProvider),
      conversationId: widget.conversationId,
      markRead: _markRead,
    );
    // After the first frame, because the scope that tells the registry this
    // conversation is on screen is created in `build`, and until it has run
    // the registry is still naming whatever was on screen before.
    WidgetsBinding.instance.addPostFrameCallback((_) => _readMarker?.start());
    // A message that lands in the conversation the user is looking at has been
    // read by them. Only the window is inspected, which is all this needs to
    // decide: anything unread outside it is cleared by the same call.
    ref.listenManual(
      conversationMessagesProvider((
        currentUserId: widget.currentUserId,
        conversationId: widget.conversationId,
      )),
      (_, next) {
        final page = next.value?.page;
        if (page != null && page.messages.any((message) => message.unread)) {
          _readMarker?.notify();
        }
        if (page != null) {
          _arrivals.follow(page.messages);
        }
      },
    );
  }

  /// Ends the typing of a device whose message just appeared (ADR-098 D3).
  late final ChatArrivals _arrivals = ChatArrivals(
    currentUserId: widget.currentUserId,
    report: (senderDeviceId) => ref
        .read(chatActivityProvider)
        .report(
          ChatMessageArrived(
            widget.conversationId,
            senderDeviceId: senderDeviceId,
          ),
        ),
  );

  @override
  void dispose() {
    _readMarker?.dispose();
    _readMarker = null;
    super.dispose();
  }

  /// Clears this conversation's unread state and reports it read, silently.
  ///
  /// The receipt is what puts the second tick on the sender's copy, so it is
  /// deliberately on the same trigger as the local mark and no other: the two
  /// ticks and this device's unread state are then two readings of one fact,
  /// and neither can claim the user saw something the other says they did not.
  /// Saved Messages sends nothing, having nobody to send to.
  ///
  /// Silence is the point: this runs because the user looked at a screen, not
  /// because they asked for anything, and neither unwritable storage nor an
  /// unreachable peer has anything to say to them here. The receipt is a
  /// durable local commit before it is a network call, so one sent with no
  /// connection is delivered by the ordinary cycle rather than lost; a failure
  /// earlier than that leaves the state alone, and the next time the
  /// conversation becomes visible this runs again.
  Future<void> _markRead() async {
    try {
      final deviceId = await ref.read(currentMessagingDeviceIdProvider.future);
      final markRead = await ref.read(
        markConversationVisiblyReadProvider((
          userId: widget.currentUserId,
          deviceId: deviceId,
        )).future,
      );
      await markRead(
        currentUserId: widget.currentUserId,
        currentDeviceId: deviceId,
        conversationId: widget.conversationId,
        allowReadReceipts: !widget.savedMessages,
      );
    } on Object {
      // Composing the send path can throw where the use case would only have
      // returned a failure — an identity that cannot be read, most plausibly.
      // Reading a screen is not a place to raise that.
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final peerUserId = widget.peerUserId;
    final conversationId = widget.conversationId;
    final savedMessages = widget.savedMessages;
    final contact = peerUserId == null
        ? const AsyncValue<ContactProjection?>.data(null)
        : ref.watch(contactProvider(peerUserId));
    final contactResolved =
        peerUserId == null || contact.hasValue || contact.hasError;
    final resolvedContact = contact.hasError ? null : contact.value;
    final isBlocked = resolvedContact?.isBlocked ?? false;
    final peerName = peerUserId == null
        ? strings.savedMessagesTitle
        : !contactResolved
        ? ''
        : resolvedContact?.presentationNameOr(strings.userUnknown) ??
              strings.userUnknown;
    final messages = ref.watch(
      conversationMessagesProvider((
        currentUserId: widget.currentUserId,
        conversationId: conversationId,
      )),
    );
    // Narrowed to the one bit of it the header draws. The projection list is
    // rebuilt on every typing heartbeat and its identity changes with it;
    // whether anybody is typing does not.
    final typing = ref.watch(
      typingProjectionsProvider(
        conversationId,
      ).select((projections) => projections.value?.isNotEmpty ?? false),
    );
    final history = ref.watch(localHistoryProvider(conversationId)).value;
    final draft = history?.draft;
    final peerStatus = _watchPeerStatus(ref, peerUserId, savedMessages);
    final directTrustState =
        savedMessages || peerUserId == null || !contactResolved
        ? null
        : resolvedContact?.directTrustState ??
              DirectConversationTrustState.unverified;
    final isMutual =
        savedMessages ||
        directTrustState == DirectConversationTrustState.mutual;
    // One gate for every load state. The projection is only allowed to speak
    // about trust once it has an answer to give: a first read that is still in
    // flight has neither a value nor an error, and reading that as "unverified"
    // opened every conversation on a security warning that cleared itself.
    // An error resolves closed, through the null branch of the mapper.
    final securityGate = savedMessages
        ? ChatSecurityGate.ready
        : ChatViewModelMapper.directSecurityGate(
            directTrustState,
            trustState: resolvedContact?.trustState,
            resolved: contactResolved,
          );
    final model = messages.when(
      data: (timeline) => ChatTimelineViewModel(
        state: timeline.page.messages.isEmpty
            ? ChatTimelineLoadState.empty
            : ChatTimelineLoadState.data,
        conversationId: conversationId,
        title: savedMessages ? strings.savedMessagesTitle : peerName,
        savedMessages: savedMessages,
        securityGate: securityGate,
        offline: widget.offline,
        hasMoreBefore: timeline.page.hasMoreBefore,
        loadingBefore: timeline.loadingBefore,
        olderLoadFailed: timeline.olderLoadFailed,
        typing: isMutual && !isBlocked && typing,
        pinnedMessages: _pinnedProjection.map(
          timeline.page.pinned,
          currentUserId: widget.currentUserId,
          currentUserName: strings.chatYouAuthor,
          peerName: peerName,
        ),
        messages: _timelineProjection.map(
          timeline.page.messages,
          currentUserId: widget.currentUserId,
          currentUserName: strings.chatYouAuthor,
          peerName: peerName,
        ),
      ),
      loading: () => ChatTimelineViewModel(
        state: ChatTimelineLoadState.loading,
        conversationId: conversationId,
        title: savedMessages ? strings.savedMessagesTitle : peerName,
        savedMessages: savedMessages,
        securityGate: securityGate,
        offline: widget.offline,
        hasMoreBefore: false,
        loadingBefore: false,
        olderLoadFailed: false,
        typing: false,
        pinnedMessages: const [],
        messages: const [],
      ),
      error: (_, _) => ChatTimelineViewModel(
        state: ChatTimelineLoadState.error,
        conversationId: conversationId,
        title: savedMessages ? strings.savedMessagesTitle : peerName,
        savedMessages: savedMessages,
        securityGate: securityGate,
        offline: widget.offline,
        hasMoreBefore: false,
        loadingBefore: false,
        olderLoadFailed: false,
        typing: false,
        pinnedMessages: const [],
        messages: const [],
        errorCode: 'local_history_unavailable',
      ),
    );
    final username = resolvedContact?.username;
    final peerTrustLabel =
        peerUserId == null || savedMessages || !contactResolved
        ? null
        : username == null || username.isEmpty
        ? strings.userUnknown
        : '@$username';
    final peerAvatarSeed =
        peerUserId != null && !savedMessages && contactResolved
        ? resolvedContact?.authenticatedAvatarSeed ??
              ((resolvedContact?.presentationName.isEmpty ?? true)
                  ? groupAvatarSeed(peerUserId)
                  : null)
        : null;
    // Registering visibility here rather than inside the view keeps it tied to
    // the route that actually resolved a conversation identity, and to the
    // identity it resolved. A message arriving into the conversation on screen
    // has already made the user aware of itself; the alert path reads this so
    // it does not announce what they are looking at.
    return VisibleConversationScope(
      registry: ref.watch(visibleConversationProvider),
      conversationId: conversationId,
      child: ChatConversationView(
        model: model,
        peerUserId: peerUserId,
        peerAvatarSeed: peerAvatarSeed,
        peerStatus: isMutual && !isBlocked
            ? peerStatus
            : const PeerStatusNone(),
        isBlocked: isBlocked,
        onToggleBlock: peerUserId == null || !contact.hasValue || _changingBlock
            ? null
            : () => unawaited(_toggleBlock(peerUserId, isBlocked)),
        directTrustState: directTrustState,
        hasUnauthenticatedClaim:
            resolvedContact?.hasUnauthenticatedClaim ?? false,
        dailyNoticeSentToday: resolvedContact?.dailyNoticeQuotaUsed ?? false,
        peerProtocolNoticeVersion: resolvedContact?.peerProtocolNoticeVersion,
        peerTrustLabel: peerTrustLabel,
        onCompareSafetyNumbers: peerUserId == null
            ? null
            : () => unawaited(context.push('/contacts/$peerUserId/safety')),
        onNotifyAgain: peerUserId == null
            ? null
            : () => _notifyAgain(context, peerUserId),
        onUnblock: peerUserId == null || !contact.hasValue || _changingBlock
            ? null
            : () => unawaited(_toggleBlock(peerUserId, isBlocked)),
        initialDraft: draft,
        sheets: _sheets,
        historyVersion: history?.historyVersion,
        forwardTargets: () => _forwardTargets(strings),
        // Attachments need the private cache to keep their files in, and
        // there is no other directory to fall back to (ADR-089 D8).
        attachments: ref.watch(attachmentCacheRootProvider).hasValue
            ? ChatAttachmentAvailability.available
            : ChatAttachmentAvailability.unavailable,
        uploads: _ConversationUploads(
          currentUserId: widget.currentUserId,
          conversationId: conversationId,
        ),
        attachmentTransfers: _attachmentTransfers,
        attachmentRetentionDays: ref.watch(
          publishedLimitsProvider.select((limits) => limits.attachmentTtlDays),
        ),
        now: ref.watch(timeSourceProvider).now,
        onIntent: (intent) => _dispatch(context, intent, history),
      ),
    );
  }

  /// Where a message may be forwarded to, resolved when the sheet asks.
  ///
  /// It was a list mapped and re-identified on every build of this page, for a
  /// sheet almost every build never opens — every conversation on the device
  /// mapped again to draw one conversation's timeline.
  List<ChatListItemViewModel> _forwardTargets(AppLocalizations strings) =>
      chatForwardTargets(
        ref,
        currentUserId: widget.currentUserId,
        conversationId: widget.conversationId,
        savedMessages: widget.savedMessages,
        strings: strings,
      );

  /// The paperclip: a photo, a file or a camera picture, through its preview
  /// step to an upload job of this session (ADR-089 D5).
  ///
  /// An attachment message carries no reply reference in this phase, so a
  /// reply the composer is holding stays for the next text message.
  Future<void> _attach(BuildContext context, int version) =>
      runAttachmentSendFlow(
        context: context,
        session: () async {
          try {
            final deviceId = await ref.read(
              currentMessagingDeviceIdProvider.future,
            );
            return ref.read(
              attachmentUploadsProvider((
                userId: widget.currentUserId,
                deviceId: deviceId,
              )),
            );
          } on Object {
            // No device identity to send from: the flow says the action failed.
            return null;
          }
        },
        conversationId: widget.conversationId,
        target: widget.savedMessages
            ? const AttachmentUploadTarget.saved()
            : AttachmentUploadTarget.direct(
                widget.peerUserId!,
                deleteVersion: version,
              ),
      );

  Future<void> _dispatch(
    BuildContext context,
    ChatIntent intent,
    LocalHistory? history,
  ) async {
    final conversationId = widget.conversationId;
    final currentUserId = widget.currentUserId;
    final savedMessages = widget.savedMessages;
    final peerUserId = widget.peerUserId;
    if (intent case CopyMessageIntent(:final text)) {
      await Clipboard.setData(ClipboardData(text: text));
      return;
    }
    if (intent case SaveDraftIntent(:final text)) {
      final manager = await ref.read(
        manageLocalConversationStateProvider.future,
      );
      await manager.saveDraft(
        conversationId: conversationId,
        text: text,
        historyVersion: history?.historyVersion ?? 0,
      );
      return;
    }
    // Typing (ADR-098 D3). Saved Messages has nobody to tell.
    if (intent case ComposerTextChangedIntent(:final hasText)) {
      if (!savedMessages) {
        ref
            .read(chatActivityProvider)
            .report(ChatTextEdited(conversationId, hasText: hasText));
      }
      return;
    }
    if (intent is SendTextIntent && !savedMessages) {
      ref.read(chatActivityProvider).report(ChatTextSent(conversationId));
    }
    if (intent is ClearConversationHistoryIntent) {
      final manager = await ref.read(
        manageLocalConversationStateProvider.future,
      );
      final result = await manager.clearHistory(conversationId);
      if (context.mounted && result is FailureResult<void>) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).chatActionFailedMessage),
          ),
        );
      }
      return;
    }
    if (intent case OpenAttachmentIntent(:final attachment)) {
      if (!context.mounted) {
        return;
      }
      if (attachment == null) {
        await _attach(context, history?.deleteVersion ?? 0);
        return;
      }
      await showAppSheet<void>(
        context: context,
        // The sheet's own title: the file's name.
        semanticLabel: attachment.displayName,
        child: _sheets.track(
          AttachmentSheet.details(
            descriptor: attachment,
            retentionDays: ref.read(publishedLimitsProvider).attachmentTtlDays,
            actions: AttachmentFileActions(
              platform: ref.read(attachmentPlatformProvider),
              files: (attachmentId) async =>
                  (await _downloads())?.open(attachmentId),
            ),
          ),
        ),
      );
      return;
    }
    // A tap on a tile (ADR-089 D7). The queue is the session's, so a download
    // goes on when this page is closed.
    if (intent case DownloadAttachmentIntent(
      :final messageId,
      :final attachment,
    )) {
      (await _downloads())?.download(
        messageId: messageId,
        descriptor: attachment,
      );
      return;
    }
    if (intent case RetryAttachmentDownloadIntent(:final attachment)) {
      (await _downloads())?.retry(attachment.capabilityId);
      return;
    }
    if (intent case CancelAttachmentDownloadIntent(:final attachment)) {
      (await _downloads())?.cancel(attachment.capabilityId);
      return;
    }
    if (intent is LoadOlderMessagesIntent) {
      final window = await ref.read(
        conversationTimelineWindowProvider((
          currentUserId: currentUserId,
          conversationId: conversationId,
        )).future,
      );
      await window.loadOlder();
      return;
    }
    if (intent case JumpToMessageIntent(:final messageId)) {
      // A jump can name a message older than anything loaded — a search hit, a
      // reply quote, or the oldest pin in the thread. The window opens far
      // enough back to contain it, and the timeline jumps when it arrives.
      final window = await ref.read(
        conversationTimelineWindowProvider((
          currentUserId: currentUserId,
          conversationId: conversationId,
        )).future,
      );
      await window.reveal(messageId);
      return;
    }
    if (intent is ReplyToMessageIntent ||
        intent is BeginEditMessageIntent ||
        intent is ForwardMessageIntent) {
      return;
    }
    final deviceId = await ref.read(currentMessagingDeviceIdProvider.future);
    if (!context.mounted) return;
    final sender = await ref.read(
      sendConversationEventsProvider((
        userId: currentUserId,
        deviceId: deviceId,
      )).future,
    );
    Result<void>? result;
    switch (intent) {
      case SendTextIntent(
        :final text,
        :final replyToMessageId,
        :final quoteFallback,
      ):
        final sent = await sender.sendText(
          currentUserId: currentUserId,
          currentDeviceId: deviceId,
          target: savedMessages
              ? const SavedConversationTarget()
              : DirectConversationTarget(
                  peerUserId!,
                  deleteVersion: history?.deleteVersion ?? 0,
                ),
          text: text,
          replyToMessageId: replyToMessageId,
          quoteFallback: quoteFallback,
        );
        result = sent.fold(
          onSuccess: (_) => const Result.success(null),
          onFailure: Result.failure,
        );
      case EditMessageIntent(:final messageId, :final text):
        result = await sender.editMessage(
          currentUserId: currentUserId,
          currentDeviceId: deviceId,
          conversationId: conversationId,
          messageId: messageId,
          replacementText: text,
        );
      case SetReactionIntent(:final messageId, :final emoji):
        result = await sender.setReaction(
          currentUserId: currentUserId,
          currentDeviceId: deviceId,
          conversationId: conversationId,
          messageId: messageId,
          emoji: emoji,
        );
      case SetPinIntent(:final messageId, :final pinned):
        result = await sender.setPin(
          currentUserId: currentUserId,
          currentDeviceId: deviceId,
          conversationId: conversationId,
          messageId: messageId,
          pinned: pinned,
        );
      case DeleteForMeIntent(:final messageId):
        final manager = await ref.read(
          manageLocalConversationStateProvider.future,
        );
        result = await manager.deleteForMe(messageId);
      case SetStarIntent(:final messageId, :final starred):
        final manager = await ref.read(
          manageLocalConversationStateProvider.future,
        );
        result = await manager.setStar(messageId: messageId, starred: starred);
      case DeleteForEveryoneIntent(:final messageId):
        result = await sender.deleteForEveryone(
          currentUserId: currentUserId,
          currentDeviceId: deviceId,
          conversationId: conversationId,
          messageId: messageId,
        );
      case RetryMessageIntent(:final message):
        result = await sender.retrySend(
          currentUserId: currentUserId,
          currentDeviceId: deviceId,
          target: savedMessages
              ? const SavedConversationTarget()
              : DirectConversationTarget(
                  peerUserId!,
                  deleteVersion: history?.deleteVersion ?? 0,
                ),
          messageId: message.id,
          text: message.text ?? '',
          replyToMessageId: message.replyToMessageId,
          quoteFallback: message.replyQuote,
          // An attachment message falls back to its own descriptors, never
          // to its caption alone (ADR-089 D11).
          attachments: message.attachments,
          imageMessage: message.kind == ChatTimelineContentKind.image,
        );
      case ForwardToConversationsIntent(:final message, :final targets):
        // A group target goes through the group use cases, and a refused
        // target does not stop the others (ADR-090 D5).
        result = await forwardChatMessage(
          ref,
          currentUserId: currentUserId,
          message: message,
          targets: targets,
        );
      default:
        break;
    }
    if (result case FailureResult()) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).chatActionFailedMessage),
          ),
        );
      }
    }
  }
}

/// [ChatAttachmentTransfers] over the session's download queue, which is
/// resolved when a tile first asks: the device id it is keyed by is read
/// asynchronously.
final class _SessionAttachmentTransfers implements ChatAttachmentTransfers {
  _SessionAttachmentTransfers(this._resolve);

  final Future<AttachmentDownloads?> Function() _resolve;
  Future<AttachmentDownloads?>? _pending;
  AttachmentDownloads? _downloads;

  /// Resolved once; a session with no device yet is asked again next time.
  Future<AttachmentDownloads?> _queue() =>
      _pending ??= _resolve().then((downloads) {
        if (downloads == null) {
          _pending = null;
        }
        return _downloads = downloads;
      });

  @override
  AttachmentDownloadJob? jobOf(String attachmentId) =>
      _downloads?.jobOf(attachmentId);

  @override
  Stream<AttachmentDownloadJob?> watch(String attachmentId) async* {
    final downloads = await _queue();
    if (downloads != null) {
      yield* downloads.watch(attachmentId);
    }
  }

  @override
  Future<File?> picture(String attachmentId) async =>
      (await _queue())?.peek(attachmentId);

  @override
  String toString() => '_SessionAttachmentTransfers(<redacted>)';
}

/// The upload jobs of one conversation, read from the session's queue and
/// drawn by [AttachmentUploadTray] (ADR-089 D5).
///
/// A consumer of its own, so that a percent that moves rebuilds the tray and
/// not the page and its timeline. A job's message shows in the timeline when
/// it is committed, and its row leaves at the same moment.
class _ConversationUploads extends ConsumerWidget {
  const _ConversationUploads({
    required this.currentUserId,
    required this.conversationId,
  });

  final String currentUserId;
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final deviceId = ref.watch(currentMessagingDeviceIdProvider).value;
    if (deviceId == null) {
      return const SizedBox.shrink();
    }
    final scope = (userId: currentUserId, deviceId: deviceId);
    final jobs =
        ref
            .watch(
              attachmentUploadJobsProvider((
                scope: scope,
                conversationId: conversationId,
              )),
            )
            .value ??
        const <AttachmentUploadJob>[];
    return AttachmentUploadTray(
      rows: attachmentUploadRows(jobs),
      onIntent: (intent) {
        final uploads = ref.read(attachmentUploadsProvider(scope));
        switch (intent) {
          case CancelAttachmentUploadIntent(:final id):
            unawaited(uploads.cancel(id));
          case RetryAttachmentUploadIntent(:final id):
            uploads.retry(id);
          case DiscardAttachmentUploadIntent(:final id):
            unawaited(uploads.discard(id));
        }
      },
    );
  }
}

class _ConversationLoadingPage extends StatelessWidget {
  const _ConversationLoadingPage({required this.savedMessages});

  final bool savedMessages;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        savedMessages
            ? AppLocalizations.of(context).savedMessagesTitle
            : AppLocalizations.of(context).chatTitle,
      ),
    ),
    body: AppStatePanel.loading(
      title: AppLocalizations.of(context).chatHistoryLoading,
    ),
  );
}

class _ConversationFailurePage extends StatelessWidget {
  const _ConversationFailurePage({required this.savedMessages});

  final bool savedMessages;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        savedMessages
            ? AppLocalizations.of(context).savedMessagesTitle
            : AppLocalizations.of(context).chatTitle,
      ),
    ),
    body: AppStatePanel.error(
      title: AppLocalizations.of(context).chatHistoryErrorTitle,
      message: AppLocalizations.of(context).chatHistoryErrorMessage,
    ),
  );
}
