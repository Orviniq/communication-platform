import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/features/local_storage/application/ports/local_storage_ports.dart';
import 'package:communication_platform/features/local_storage/domain/local_storage_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/drift_conversation_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/local_storage/infrastructure/local_storage_runtime.dart';
import 'package:communication_platform/features/local_storage/infrastructure/platform/platform_local_storage_native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final localStorageRuntimeProvider = Provider<SecureLocalStorageRuntime>((ref) {
  final runtime = createPlatformLocalStorageRuntime(
    pairwiseCrypto: ref.watch(pairwiseCryptoProvider),
  );
  ref.onDispose(runtime.close);
  return runtime;
});

final storageGenerationProvider = NotifierProvider<StorageGeneration, int>(
  StorageGeneration.new,
);

final class StorageGeneration extends Notifier<int> {
  @override
  int build() {
    final runtime = ref.watch(localStorageRuntimeProvider);
    final subscription = runtime.lifecycleEvents.listen((event) {
      final nextGeneration = switch (event) {
        StorageGenerationRevoked(:final generation) => generation,
        StorageWipeCompleted(:final generation) => generation,
        StorageHandlePublished(:final generation) => generation,
      };
      if (ref.mounted && nextGeneration != state) {
        state = nextGeneration;
      }
    });
    ref.onDispose(subscription.cancel);
    return runtime.generation;
  }
}

final localDatabaseProvider = FutureProvider<LocalDatabase>((ref) async {
  final runtime = ref.watch(localStorageRuntimeProvider);
  final initialGeneration = ref.watch(storageGenerationProvider);
  final subscription = runtime.lifecycleEvents.listen((event) {
    final shouldInvalidate = switch (event) {
      StorageWipeCompleted(:final generation) =>
        generation != initialGeneration,
      StorageHandlePublished(:final generation) =>
        generation != initialGeneration,
      StorageGenerationRevoked(:final generation) =>
        generation != initialGeneration,
    };
    if (shouldInvalidate) {
      ref.invalidateSelf();
    }
  });
  ref.onDispose(subscription.cancel);
  final result = await runtime.open();
  if (runtime.generation != initialGeneration) {
    throw const LocalStorageProjectionException(
      CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
    );
  }
  return result.fold(
    onSuccess: (database) => database,
    onFailure: (failure) => throw LocalStorageProjectionException(failure),
  );
});

/// Device preferences may be read before authentication establishes an owner.
final devicePreferenceDatabaseProvider = FutureProvider<LocalDatabase>(
  (ref) => ref.watch(localDatabaseProvider.future),
);

final conversationProjectionRepositoryProvider =
    FutureProvider<ConversationProjectionRepository>((ref) async {
      final database = await ref.watch(localDatabaseProvider.future);
      return DriftConversationProjectionRepository(database);
    });

final conversationProjectionsProvider =
    StreamProvider<List<ConversationProjection>>((ref) async* {
      final repository = await ref.watch(
        conversationProjectionRepositoryProvider.future,
      );
      yield* repository.watchConversations();
    });

final class LocalStorageProjectionException implements Exception {
  const LocalStorageProjectionException(this.failure);

  final Failure failure;

  @override
  String toString() =>
      'Local storage projection unavailable (${failure.category.name})';
}
