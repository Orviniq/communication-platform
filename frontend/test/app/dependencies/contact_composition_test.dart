import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/crypto_core_port.dart';
import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/crypto_core_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/infrastructure/coordinated_authentication_session.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/contacts/infrastructure/fake_profile_ports.dart';
import 'package:communication_platform/features/contacts/infrastructure/native_profile_protection_adapter.dart';
import 'package:communication_platform/features/contacts/infrastructure/pairwise_profile_key_distribution_adapter.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/networking/infrastructure/api/dio_rest_client.dart';
import 'package:communication_platform/features/pairwise/infrastructure/pairwise_verification_notice_dispatcher.dart';
import 'package:communication_platform/features/server_config/application/server_config_snapshot.dart';
import 'package:communication_platform/shared/infrastructure/crypto/crypto_core_runtime.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'message_delivery_composition_test.dart'
    show DeliveryHarness, deliveryAuthentication;

/// The authentication service the application composes reads peers from the
/// server itself.
///
/// `send_rechecks_peer_state_test.dart` proves that the service asks the port
/// it is given before every send. This is the other half: the port it is given
/// in the running application is the network repository, with nothing between
/// that could answer from memory.
void main() {
  group('verification notice coordinator', () {
    late ProviderContainer container;
    late PairwiseVerificationNoticeDispatcher dispatcher;
    const scope = (userId: _userId, deviceId: _deviceId);
    final provider = pairwiseFanoutCoordinatorProvider(scope);
    late Completer<LocalDatabase> opening;
    late Completer<void> requested;
    late LocalDatabase database;

    setUp(() async {
      database = LocalDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await _seedLocalIdentity(database);
      opening = Completer<LocalDatabase>();
      requested = Completer<void>();
      container = ProviderContainer(
        overrides: [
          contactLocalProvider.overrideWith(
            (ref) => DriftContactRepository(database),
          ),
          localDatabaseProvider.overrideWith((ref) {
            requested.complete();
            return opening.future;
          }),
          authenticatedRestClientProvider.overrideWithValue(
            DioRestClient(serverOrigin: Uri.parse('https://chat.example.test')),
          ),
          serverConfigSnapshotProvider.overrideWithValue(
            const FixedServerConfig.fallback(),
          ),
          cryptoCoreFactoryProvider.overrideWithValue(
            () => const UnsupportedCryptoCore(),
          ),
        ],
      );
      addTearDown(container.dispose);
      final service = await container.read(
        peerAuthenticationServiceProvider.future,
      );
      dispatcher =
          service.noticeDispatch! as PairwiseVerificationNoticeDispatcher;
    });

    test('reuses the coordinator already watching authentication', () async {
      opening.complete(database);
      final running = await container.read(provider.future);
      expect(await dispatcher.coordinator(), same(running));
    });

    test(
      'a cold lookup and a later lookup share the scoped coordinator',
      () async {
        opening.complete(database);
        expect(container.exists(provider), isFalse);
        final first = await dispatcher.coordinator();
        expect(first, same(await container.read(provider.future)));
        expect(await dispatcher.coordinator(), same(first));
      },
    );

    test('a stale service cannot start coordinator resolution', () async {
      opening.complete(database);
      await container.refresh(peerAuthenticationServiceProvider.future);
      await expectLater(dispatcher.coordinator(), throwsStateError);
      expect(container.exists(provider), isFalse);
    });

    test(
      'revoking storage during lookup prevents returning the coordinator',
      () async {
        final runtime = container.read(localStorageRuntimeProvider);
        final lookup = dispatcher.coordinator();
        await requested.future;
        await runtime.close();
        opening.complete(database);
        await expectLater(
          lookup,
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'reason',
              'Verification session ended.',
            ),
          ),
        );
      },
    );
  });

  test(
    'production and development compose native profile protection and pairwise '
    'distribution when crypto and local identity exist',
    () async {
      for (final environment in AppEnvironment.values) {
        final database = LocalDatabase(NativeDatabase.memory());
        addTearDown(database.close);
        await _seedLocalIdentity(database);
        final container = ProviderContainer(
          overrides: [
            appEnvironmentProvider.overrideWithValue(environment),
            authenticationUseCasesProvider.overrideWithValue(
              deliveryAuthentication(AuthenticationLifecycleBus()),
            ),
            localDatabaseProvider.overrideWith((ref) => database),
            authenticatedRestClientProvider.overrideWithValue(
              DioRestClient(
                serverOrigin: Uri.parse('https://chat.example.test'),
              ),
            ),
            serverConfigSnapshotProvider.overrideWithValue(
              const FixedServerConfig.fallback(),
            ),
            cryptoCoreFactoryProvider.overrideWithValue(
              () => _CompositionNativeCryptoCore(),
            ),
          ],
        );
        addTearDown(container.dispose);

        await container
            .read(authenticationControllerProvider.notifier)
            .restore();
        final protection = await container.read(
          profileProtectionProvider.future,
        );
        final distribution = await container.read(
          profileKeyDistributionProvider.future,
        );
        final publishing = container.read(profilePublishingProvider);
        final service = await container.read(profileServiceProvider.future);

        expect(protection, isA<NativeProfileProtectionAdapter>());
        expect(protection, isNot(isA<DevelopmentFakeProfileProtection>()));
        expect(distribution, isA<PairwiseProfileKeyDistributionAdapter>());
        expect(
          distribution,
          isNot(isA<DevelopmentFakeProfileKeyDistribution>()),
        );
        expect(publishing, ProfilePublishing.available);
        expect(service, isA<ProfileService>());
      }
    },
  );

  test(
    'profile providers fail closed when crypto core or identity is unavailable',
    () async {
      for (final environment in AppEnvironment.values) {
        // Missing native crypto core (UnsupportedCryptoCore).
        final dbWithIdentity = LocalDatabase(NativeDatabase.memory());
        addTearDown(dbWithIdentity.close);
        await _seedLocalIdentity(dbWithIdentity);
        final noCrypto = ProviderContainer(
          overrides: [
            appEnvironmentProvider.overrideWithValue(environment),
            localDatabaseProvider.overrideWith((ref) => dbWithIdentity),
            cryptoCoreFactoryProvider.overrideWithValue(
              () => const UnsupportedCryptoCore(),
            ),
          ],
        );
        addTearDown(noCrypto.dispose);

        expect(
          await noCrypto.read(profileProtectionProvider.future),
          isA<UnsupportedProfileProtection>(),
        );
        expect(
          await noCrypto.read(profileKeyDistributionProvider.future),
          isA<UnsupportedProfileKeyDistribution>(),
        );
        expect(
          noCrypto.read(profilePublishingProvider),
          ProfilePublishing.notBuilt,
        );

        // Native crypto present, but local account identity is absent.
        final emptyDb = LocalDatabase(NativeDatabase.memory());
        addTearDown(emptyDb.close);
        final noIdentity = ProviderContainer(
          overrides: [
            appEnvironmentProvider.overrideWithValue(environment),
            localDatabaseProvider.overrideWith((ref) => emptyDb),
            cryptoCoreFactoryProvider.overrideWithValue(
              () => _CompositionNativeCryptoCore(),
            ),
          ],
        );
        addTearDown(noIdentity.dispose);

        expect(
          await noIdentity.read(profileProtectionProvider.future),
          isA<NativeProfileProtectionAdapter>(),
        );
        expect(
          await noIdentity.read(profileKeyDistributionProvider.future),
          isA<UnsupportedProfileKeyDistribution>(),
        );
        expect(
          noIdentity.read(profilePublishingProvider),
          ProfilePublishing.notBuilt,
        );
      }
    },
  );

  test('the peer reads go straight to the network repository', () async {
    final database = LocalDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [
        authenticatedRestClientProvider.overrideWithValue(
          DioRestClient(serverOrigin: Uri.parse('https://chat.example.test')),
        ),
        serverConfigSnapshotProvider.overrideWithValue(
          const FixedServerConfig.fallback(),
        ),
        contactLocalProvider.overrideWith(
          (ref) => DriftContactRepository(database),
        ),
        identityCryptoProvider.overrideWithValue(
          const UnsupportedIdentityCrypto(),
        ),
      ],
    );
    addTearDown(container.dispose);

    final service = await container.read(
      peerAuthenticationServiceProvider.future,
    );

    expect(
      service.remote,
      same(container.read(contactRemoteProvider)),
      reason: 'a send verifies the state the server holds when it is made',
    );
  });
}

const _userId = DeliveryHarness.userId;
const _deviceId = DeliveryHarness.deviceId;

Future<void> _seedLocalIdentity(LocalDatabase db) async {
  await db
      .into(db.accountSessions)
      .insertOnConflictUpdate(
        AccountSessionsCompanion.insert(
          singletonId: const Value(1),
          userIdCiphertext: Uint8List.fromList(utf8.encode(_userId)),
          deviceIdCiphertext: Value(Uint8List.fromList(utf8.encode(_deviceId))),
          scope: 1,
          tokenMetadataCiphertext: Uint8List(0),
          serverProfileCiphertext: Uint8List.fromList(utf8.encode('alice')),
        ),
      );
  final compact = _userId.replaceAll('-', '');
  final identityPackage = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add([
      for (var index = 0; index < compact.length; index += 2)
        int.parse(compact.substring(index, index + 2), radix: 16),
    ])
    ..add(Uint8List(32))
    ..add(Uint8List(32))
    ..add(Uint8List(32))
    ..add(Uint8List(64))
    ..add([0, 0])
    ..add([0, 0, 0, 0])
    ..add(Uint8List(96));
  await db
      .into(db.secureSecrets)
      .insertOnConflictUpdate(
        SecureSecretsCompanion.insert(
          secretId: 'account-cross-signing-state-v1',
          kind: 1,
          formatVersion: 1,
          wrappedCiphertextOrOpaqueHandle: identityPackage.toBytes(),
        ),
      );
}

final class _CompositionNativeCryptoCore
    implements
        CryptoCorePort,
        ProfileCryptoPort,
        ApplicationProtocolPort,
        ContactControlCryptoPort {
  @override
  Future<Result<CryptoCoreCapabilities>> capabilities() async => Result.success(
    CryptoCoreCapabilities(
      abiVersion: CryptoCoreProtocolV1.abiVersion,
      featureBits: CryptoCoreProtocolV1.knownFeatureBits,
      maxInputBytes: 1 << 20,
      maxCborDepth: 16,
      maxCborItems: 1024,
    ),
  );

  @override
  Future<Result<void>> selfTest() async => const Result.success(null);

  @override
  Future<void> close() async {}

  @override
  Future<Result<SealedAccountProfile>> sealProfile({
    required Uint8List localDevicePackage,
    required Uint8List ownerId,
    required Uint8List deviceId,
    required int version,
    required Uint8List previousHash,
    required String displayName,
    required int avatarSeed,
  }) => throw UnimplementedError();

  @override
  Future<Result<VerifiedAccountProfile>> openProfile({
    required Uint8List ownerId,
    required int version,
    required Uint8List key,
    required Uint8List blob,
    required List<ProfileSigner> liveSigners,
    required int maxDevicesPerUser,
  }) => throw UnimplementedError();

  @override
  Future<Result<Uint8List>> encodeProfilePublish(
    List<ProfileKeyRecord> records,
  ) => throw UnimplementedError();

  @override
  Future<Result<List<ProfileKeyRecord>>> decodeProfilePublish(
    Uint8List payload,
  ) => throw UnimplementedError();

  @override
  Future<Result<Uint8List>> encode(ApplicationEventRecord event) =>
      throw UnimplementedError();

  @override
  Future<Result<DecodedApplicationEvent>> decode(Uint8List bytes) =>
      throw UnimplementedError();

  @override
  Future<Result<Uint8List>> generateEventId() => throw UnimplementedError();

  @override
  Future<Result<Uint8List>> deriveDirectConversationId({
    required Uint8List firstUserId,
    required Uint8List secondUserId,
  }) => throw UnimplementedError();

  @override
  Future<Result<Uint8List>> deriveSavedConversationId(Uint8List userId) =>
      throw UnimplementedError();

  @override
  Future<Result<Uint8List>> encodeContactControl(
    ContactControlPayload payload,
  ) => throw UnimplementedError();

  @override
  Future<Result<ContactControlPayload>> decodeContactControl(Uint8List bytes) =>
      throw UnimplementedError();
}
