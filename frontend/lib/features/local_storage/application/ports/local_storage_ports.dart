import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';

abstract interface class ConversationProjectionRepository implements Port {
  Stream<List<ConversationProjection>> watchConversations();

  Future<Result<bool>> applyAuthenticatedEvent(StoredMessageEvent event);
}

/// Platform key APIs stay behind this port. Implementations must not return raw
/// WebCrypto wrapping keys or Android Keystore keys.
abstract interface class PlatformProtectedStoragePort implements Port {
  Future<bool> isAvailable();

  Future<PlatformStorageUnlock> loadOrCreateStorageKey();

  Future<void> destroyWrappingKey();
}

abstract interface class LocalArtifactCleanupPort implements Port {
  Future<CleanupReport> cleanupBounded({required int maximumEntries});

  Future<void> erasePersistentArtifacts();

  Future<void> clearVolatilePlaintext();
}

/// Installation-local status that survives destroying the protected store.
abstract interface class ErasureCleanupJournal implements Port {
  Future<String?> read();
  Future<void> write(String status);
  Future<void> clear();
}

/// Installation-local pending-wipe marker outside the protected store.
///
/// Written before destroying the wrapping key or erasing persistent artifacts
/// so that an interrupted teardown blocks normal access across restarts until
/// cleanup finishes safely.
abstract interface class StorageWipeJournal implements Port {
  Future<String?> read();
  Future<void> write(String reason);
  Future<void> clear();
}

/// Holds the last unexpected wipe code outside the protected store.
///
/// A missing record reads as [UnexpectedStorageWipeCode.none]. The `none` and
/// `unknown` read results are not valid writes.
abstract interface class UnexpectedWipeDiagnosticJournal implements Port {
  Future<UnexpectedStorageWipeCode> read();
  Future<void> write(UnexpectedStorageWipeCode code);
  Future<void> clear();
}

/// Worker/controller boundary notified before handles close or keys are wiped.
abstract interface class StorageTeardownParticipant {
  Future<void> onBeforeStorageTeardown(LocalWipeReason? reason);
}

/// Adapts a tear-down callback into a registered [StorageTeardownParticipant].
final class StorageTeardownCallback implements StorageTeardownParticipant {
  const StorageTeardownCallback(this._callback);

  final Future<void> Function(LocalWipeReason? reason) _callback;

  @override
  Future<void> onBeforeStorageTeardown(LocalWipeReason? reason) =>
      _callback(reason);
}
