import 'dart:typed_data';

/// An immutable ciphertext-only projection safe to expose from Drift streams.
final class ConversationProjection {
  ConversationProjection({
    required this.conversationId,
    required this.kind,
    required Uint8List authenticatedCiphertext,
    required this.sortKey,
  }) : authenticatedCiphertext = Uint8List.fromList(authenticatedCiphertext);

  final String conversationId;
  final int kind;
  final Uint8List authenticatedCiphertext;
  final int sortKey;
}

/// Minimal documented fields needed to atomically apply an authenticated event.
/// Message bodies and metadata remain inside [authenticatedCiphertext].
final class StoredMessageEvent {
  StoredMessageEvent({
    required this.eventId,
    required this.messageId,
    required this.conversationId,
    required this.eventKind,
    required Uint8List authenticatedCiphertext,
    required this.messageStatus,
    required this.revision,
    required this.createdAt,
    required this.conversationKind,
    required Uint8List conversationProjectionCiphertext,
    required this.sortKey,
  }) : authenticatedCiphertext = Uint8List.fromList(authenticatedCiphertext),
       conversationProjectionCiphertext = Uint8List.fromList(
         conversationProjectionCiphertext,
       );

  final String eventId;
  final String messageId;
  final String conversationId;
  final int eventKind;
  final Uint8List authenticatedCiphertext;
  final int messageStatus;
  final int revision;
  final DateTime createdAt;
  final int conversationKind;
  final Uint8List conversationProjectionCiphertext;
  final int sortKey;
}

enum LocalWipeReason {
  logout,
  selfRevocation,
  remoteRevocation,
  wrappingKeyLoss,
  authenticatedStorageTamper,
  ownerChange,
  ambiguousOwnership,
  serverMismatch,
}

/// Installation-local diagnostic for the last unexpected protected-store wipe.
enum UnexpectedStorageWipeCode {
  none,
  unknown,
  wrappingKeyLoss,
  authenticatedStorageTamper,
  serverMismatch,
  ambiguousCorruptOwnershipRecord,
  ambiguousInconsistentBoundState,
  ambiguousCorruptLegacySecret,
  ambiguousLegacyEvidence,
  ambiguousOwnershipOther,
}

/// Canonical owner binding persisted inside the protected store.
final class StoreOwnershipRecord {
  const StoreOwnershipRecord({
    required this.userId,
    this.deviceId,
    this.serverOrigin,
  });

  final String userId;
  final String? deviceId;
  final String? serverOrigin;

  bool matchesUser(String otherUserId) =>
      userId.toLowerCase() == otherUserId.toLowerCase();

  bool matchesDevice(String? otherDeviceId) {
    if (deviceId == null || otherDeviceId == null) {
      return deviceId == otherDeviceId;
    }
    return deviceId!.toLowerCase() == otherDeviceId.toLowerCase();
  }

  bool matchesServerOrigin(String? expectedServerOrigin) {
    if (expectedServerOrigin == null) {
      return true;
    }
    return serverOrigin == expectedServerOrigin;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StoreOwnershipRecord &&
          runtimeType == other.runtimeType &&
          userId == other.userId &&
          deviceId == other.deviceId &&
          serverOrigin == other.serverOrigin;

  @override
  int get hashCode => Object.hash(userId, deviceId, serverOrigin);
}

/// Lifecycle signals emitted by the storage runtime for worker shutdown and
/// reactive handle invalidation.
sealed class StorageLifecycleEvent {
  const StorageLifecycleEvent({required this.generation});

  final int generation;
}

final class StorageGenerationRevoked extends StorageLifecycleEvent {
  const StorageGenerationRevoked({
    required super.generation,
    required this.reason,
    this.previousOwner,
  });

  final LocalWipeReason? reason;
  final StoreOwnershipRecord? previousOwner;
}

final class StorageHandlePublished extends StorageLifecycleEvent {
  const StorageHandlePublished({required super.generation, this.owner});

  final StoreOwnershipRecord? owner;
}

final class StorageWipeCompleted extends StorageLifecycleEvent {
  const StorageWipeCompleted({required super.generation, required this.reason});

  final LocalWipeReason reason;
}

enum PlatformStorageProtection { strongBox, tee, software, browser, unknown }

enum PlatformStorageKeyStatus {
  ready,
  unavailable,
  wrappingKeyLost,
  integrityFailure,
}

/// Android includes a transient SQLCipher key. Web deliberately exposes only an
/// opaque handle because its storage key is managed by WebCrypto page code.
final class PlatformStorageUnlock {
  PlatformStorageUnlock({
    required this.status,
    required this.protection,
    Uint8List? databaseKey,
  }) : databaseKey = databaseKey == null
           ? null
           : Uint8List.fromList(databaseKey);

  final PlatformStorageKeyStatus status;
  final PlatformStorageProtection protection;
  final Uint8List? databaseKey;

  bool get isReady => status == PlatformStorageKeyStatus.ready;
}

final class CleanupReport {
  const CleanupReport({required this.removedEntries, required this.hasMore});

  final int removedEntries;
  final bool hasMore;
}
