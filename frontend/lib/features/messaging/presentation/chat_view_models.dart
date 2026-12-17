import 'package:communication_platform/core/protocol/attachment_crypto_model.dart';
import 'package:flutter/foundation.dart';

enum ChatTimelineContentKind { text, image, attachment, system, unsupported }

enum ChatDeliveryViewState {
  localOnly,
  queued,
  encrypting,
  sending,
  accepted,
  delivered,
  read,
  failed,
  received,
}

enum ChatSecurityGate {
  /// The peer's trust state has not been read yet. Distinct from
  /// [unverifiedIdentity]: nothing is known, so nothing may be claimed. Holds
  /// the composer closed without telling the user their peer failed a check.
  checking,
  ready,
  unverifiedIdentity,
  unverifiedDevice,
  masterKeyChanged,
  deviceLogFork,
  postQuantumUnavailable,
  groupUpdating,
  groupRemoved,
  groupQueueGap,
  groupConflict,
}

enum ChatTimelineLoadState { loading, data, empty, error }

/// What the paperclip of a conversation does (ADR-089 D1).
enum ChatAttachmentAvailability {
  /// A group chat: attachments are not built for it, and the paperclip opens
  /// the sheet that says so.
  notBuilt,

  /// A direct chat or Saved Messages on a device that keeps attachment files:
  /// the paperclip opens the choice of a photo, a file or the camera.
  available,

  /// A direct chat or Saved Messages with no private cache to keep the files
  /// in: the paperclip is disabled.
  unavailable,
}

enum ChatComposerMode { compose, reply, edit }

@immutable
final class ChatReactionViewModel {
  const ChatReactionViewModel({
    required this.emoji,
    required this.count,
    required this.selectedByCurrentUser,
  });

  final String emoji;
  final int count;
  final bool selectedByCurrentUser;
}

@immutable
final class ChatMessageViewModel {
  ChatMessageViewModel({
    required this.id,
    required this.authorId,
    required this.authorName,
    required this.outgoing,
    required this.kind,
    required this.text,
    this.attachments = const [],
    this.attachmentStates = const [],
    required this.timestamp,
    required this.delivery,
    required this.firstInAuthorGroup,
    required this.lastInAuthorGroup,
    required this.edited,
    required this.deleted,
    required this.pinned,
    required this.starred,
    required this.unread,
    required this.timestampSkewed,
    required this.canEdit,
    required this.canDeleteForEveryone,
    this.canPin = true,
    this.replyToMessageId,
    this.replyAuthor,
    this.replyQuote,
    Iterable<ChatReactionViewModel> reactions = const [],
  }) : reactions = List.unmodifiable(reactions);

  final String id;
  final String authorId;
  final String authorName;
  final bool outgoing;
  final ChatTimelineContentKind kind;
  final String? text;
  final List<EncryptedAttachmentDescriptor> attachments;
  final List<AttachmentTransferState> attachmentStates;
  final DateTime timestamp;
  final ChatDeliveryViewState delivery;
  final bool firstInAuthorGroup;
  final bool lastInAuthorGroup;
  final bool edited;
  final bool deleted;
  final bool pinned;
  final bool starred;
  final bool unread;
  final bool timestampSkewed;
  final bool canEdit;
  final bool canDeleteForEveryone;

  /// Whether the message sheet offers Pin. A group does not: a pin there
  /// needs the member roles of the signed roster (ADR-090 D4).
  final bool canPin;

  final String? replyToMessageId;
  final String? replyAuthor;
  final String? replyQuote;
  final List<ChatReactionViewModel> reactions;

  /// The caption of an attachment message, or the text of any other: null
  /// when there is none to show or copy.
  String? get caption {
    final value = text;
    return value == null || value.trim().isEmpty ? null : value;
  }

  /// What a reply to this message quotes: its text, or, for an attachment
  /// message with no caption, the name of its first attachment.
  String? get quoteText =>
      caption ?? (attachments.isEmpty ? text : attachments.first.displayName);
}

/// One ask to bring a message into view and draw the reader's eye to it.
///
/// A tap on a reply quote, a search result or the pinned banner makes one. The
/// [serial] is what tells two taps on the same message apart: a host hands out
/// a new one with every tap, so the second tap on a quote is a different
/// request from the first and the timeline scrolls and pulses again.
@immutable
final class ChatJumpRequest {
  const ChatJumpRequest(this.messageId, this.serial);

  final String messageId;
  final int serial;

  @override
  bool operator ==(Object other) =>
      other is ChatJumpRequest &&
      other.messageId == messageId &&
      other.serial == serial;

  @override
  int get hashCode => Object.hash(messageId, serial);
}

@immutable
final class ChatTimelineViewModel {
  ChatTimelineViewModel({
    required this.state,
    required this.conversationId,
    required this.title,
    required this.savedMessages,
    required this.securityGate,
    required this.offline,
    required this.hasMoreBefore,
    required this.loadingBefore,
    required this.olderLoadFailed,
    required this.typing,
    required Iterable<ChatMessageViewModel> pinnedMessages,
    required Iterable<ChatMessageViewModel> messages,
    this.errorCode,
    this.jump,
  }) : pinnedMessages = List.unmodifiable(pinnedMessages),
       messages = List.unmodifiable(messages);

  final ChatTimelineLoadState state;
  final String conversationId;
  final String title;
  final bool savedMessages;
  final ChatSecurityGate securityGate;
  final bool offline;
  final bool hasMoreBefore;
  final bool loadingBefore;
  final bool olderLoadFailed;
  final bool typing;

  /// Every pinned message in the conversation, not only the loaded ones.
  ///
  /// Complete rather than page-scoped because the banner counts them and the
  /// sheet lists them, and a banner reading three above a sheet listing one is
  /// a wrong answer rather than a narrower one. [messages] is the window;
  /// this is not a subset of it.
  final List<ChatMessageViewModel> pinnedMessages;
  final List<ChatMessageViewModel> messages;
  final String? errorCode;

  /// The message the reader last asked to be taken to. The timeline scrolls to
  /// it and pulses it each time this changes, also when only the serial does.
  final ChatJumpRequest? jump;

  bool get composerEnabled => securityGate == ChatSecurityGate.ready;
}

@immutable
final class ChatListItemViewModel {
  const ChatListItemViewModel({
    required this.conversationId,
    required this.title,
    required this.preview,
    required this.timestamp,
    required this.unreadCount,
    required this.muted,
    required this.pinned,
    required this.savedMessages,
    required this.peerUserId,
    this.avatarSeed,
    this.delivery,
    this.group = false,
    this.deleteVersion = 0,
  });

  final String conversationId;
  final String title;
  final String preview;
  final DateTime timestamp;
  final int unreadCount;
  final bool muted;
  final bool pinned;
  final bool savedMessages;
  final String? peerUserId;

  /// Seed for the avatar when the peer is not in the local contacts store, so
  /// two unknown users look distinct. Null for named contacts, groups, and Saved
  /// Messages.
  final int? avatarSeed;
  final ChatDeliveryViewState? delivery;
  final bool group;
  final int deleteVersion;
}

/// What the delivery engine is doing, as far as a screen is allowed to say.
///
/// Content-free by construction: four states, no counts, no identifiers, no
/// timings. It exists because a jammed engine and a slow network were
/// indistinguishable from the outside — the application looked identical in
/// both cases, which is how a stall that lasted twenty-seven minutes went
/// unnoticed by the person it was happening to. The Chats title shows it, in
/// the place of its own name, once a state other than [settled] has lasted a
/// second (ADR-087).
enum ChatDeliveryIndicator {
  /// Nothing to say. The session is connected and the last cycle completed.
  settled,

  /// A socket is being opened.
  connecting,

  /// A cycle is in flight.
  syncing,

  /// There is no usable connection, or the session is waiting to retry one.
  waiting,
}

/// One claimed sender with envelopes held for a verification, as the Chats list
/// shows it (ADR-093 D18).
///
/// Not a conversation: none exists until an envelope opens. It carries a name
/// and a count and nothing of the held messages.
@immutable
final class ChatHeldSenderViewModel {
  const ChatHeldSenderViewModel({
    required this.userId,
    required this.sender,
    required this.avatarName,
    required this.count,
    required this.latestHeldAt,
    this.avatarSeed,
    this.hasLiveClaim = false,
    this.keyChanged = false,
  });

  /// The claimed sender, which the safety-number route is opened for.
  final String userId;

  /// How the row names the sender: `@username`, or the localized unknown-user
  /// label without the `@` for a user this phone has no contact row for.
  final String sender;

  /// What the deterministic local avatar initials are drawn from.
  final String avatarName;

  /// Seed for the avatar color when the sender is not in the local contacts
  /// store.
  final int? avatarSeed;

  final int count;
  final DateTime latestHeldAt;
  final bool hasLiveClaim;
  final bool keyChanged;
}

/// One row of the Chats list: a conversation or a sender waiting for a
/// verification.
sealed class ChatListEntry {
  const ChatListEntry();
}

final class ChatListConversationEntry extends ChatListEntry {
  const ChatListConversationEntry(this.item);

  final ChatListItemViewModel item;
}

final class ChatListHeldSenderEntry extends ChatListEntry {
  const ChatListHeldSenderEntry(this.sender);

  final ChatHeldSenderViewModel sender;
}

@immutable
final class ChatListViewModel {
  ChatListViewModel({
    required Iterable<ChatListItemViewModel> items,
    required this.loading,
    required this.failed,
    Iterable<ChatHeldSenderViewModel> heldSenders = const [],
  }) : items = List.unmodifiable(items),
       heldSenders = List.unmodifiable(heldSenders);

  final List<ChatListItemViewModel> items;
  final bool loading;
  final bool failed;

  /// The senders with held envelopes, in no particular order; the list places
  /// them (`chatListEntries`).
  final List<ChatHeldSenderViewModel> heldSenders;
}

typedef ChatIntentCallback = void Function(ChatIntent intent);

sealed class ChatIntent {
  const ChatIntent();
}

final class SendTextIntent extends ChatIntent {
  const SendTextIntent({
    required this.text,
    this.replyToMessageId,
    this.quoteFallback,
  });

  final String text;
  final String? replyToMessageId;
  final String? quoteFallback;
}

final class EditMessageIntent extends ChatIntent {
  const EditMessageIntent({required this.messageId, required this.text});

  final String messageId;
  final String text;
}

final class ReplyToMessageIntent extends ChatIntent {
  const ReplyToMessageIntent(this.message);

  final ChatMessageViewModel message;
}

final class BeginEditMessageIntent extends ChatIntent {
  const BeginEditMessageIntent(this.message);

  final ChatMessageViewModel message;
}

final class SetReactionIntent extends ChatIntent {
  const SetReactionIntent({required this.messageId, required this.emoji});

  final String messageId;
  final String? emoji;
}

final class SetPinIntent extends ChatIntent {
  const SetPinIntent({required this.messageId, required this.pinned});

  final String messageId;
  final bool pinned;
}

final class SetStarIntent extends ChatIntent {
  const SetStarIntent({required this.messageId, required this.starred});

  final String messageId;
  final bool starred;
}

final class DeleteForMeIntent extends ChatIntent {
  const DeleteForMeIntent(this.messageId);

  final String messageId;
}

final class DeleteForEveryoneIntent extends ChatIntent {
  const DeleteForEveryoneIntent(this.messageId);

  final String messageId;
}

final class RetryMessageIntent extends ChatIntent {
  const RetryMessageIntent(this.message);

  final ChatMessageViewModel message;
}

final class CopyMessageIntent extends ChatIntent {
  const CopyMessageIntent(this.text);

  final String text;
}

final class ForwardMessageIntent extends ChatIntent {
  const ForwardMessageIntent(this.message);

  final ChatMessageViewModel message;
}

final class ForwardToConversationsIntent extends ChatIntent {
  ForwardToConversationsIntent({
    required this.message,
    required Iterable<ChatListItemViewModel> targets,
  }) : targets = List.unmodifiable(targets);

  final ChatMessageViewModel message;
  final List<ChatListItemViewModel> targets;
}

final class LoadOlderMessagesIntent extends ChatIntent {
  const LoadOlderMessagesIntent();
}

final class JumpToMessageIntent extends ChatIntent {
  const JumpToMessageIntent(this.messageId);

  final String messageId;
}

final class SaveDraftIntent extends ChatIntent {
  const SaveDraftIntent(this.text);

  final String? text;
}

/// The composer's text changed, which typing follows (ADR-098 D3). It carries
/// no text: only whether the composer now holds a message being written, which
/// an edit of an earlier message is not.
final class ComposerTextChangedIntent extends ChatIntent {
  const ComposerTextChangedIntent({required this.hasText});

  final bool hasText;
}

/// The paperclip when [attachment] is null; otherwise the details sheet of a
/// ready attachment, with Open, Save and Share.
final class OpenAttachmentIntent extends ChatIntent {
  const OpenAttachmentIntent({this.attachment});

  final EncryptedAttachmentDescriptor? attachment;
}

/// A tap on a received attachment that is not downloaded (ADR-089 D7).
final class DownloadAttachmentIntent extends ChatIntent {
  const DownloadAttachmentIntent({
    required this.messageId,
    required this.attachment,
  });

  final String messageId;
  final EncryptedAttachmentDescriptor attachment;
}

/// A tap on an attachment whose download failed.
final class RetryAttachmentDownloadIntent extends ChatIntent {
  const RetryAttachmentDownloadIntent(this.attachment);

  final EncryptedAttachmentDescriptor attachment;
}

/// A tap on an attachment that waits, downloads or is being verified.
final class CancelAttachmentDownloadIntent extends ChatIntent {
  const CancelAttachmentDownloadIntent(this.attachment);

  final EncryptedAttachmentDescriptor attachment;
}

/// Remove this device's copy of the whole conversation.
///
/// Dispatched only after the confirmation that states the consequence. It
/// carries no identifier: the surface that handles it already knows which
/// conversation it resolved, and a message identifier travelling through an
/// intent is one more place a caller could clear the wrong one.
final class ClearConversationHistoryIntent extends ChatIntent {
  const ClearConversationHistoryIntent();
}
