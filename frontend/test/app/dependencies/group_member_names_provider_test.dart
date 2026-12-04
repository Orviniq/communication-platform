import 'dart:async';
import 'dart:typed_data';

import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/group_member_name_providers.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/application/authentication_use_cases.dart';
import 'package:communication_platform/features/authentication/application/ports/authentication_ports.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/groups/domain/group_member_names.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/authentication_harness.dart' as auth;

/// What the names of a group's members come from: this phone's contacts and
/// the stored session for this account. The directory is never read.
const _alice = '00000000-0000-0000-0000-0000000000a1';
const _bob = '00000000-0000-0000-0000-0000000000b2';
const _carol = '00000000-0000-0000-0000-0000000000c3';
const _dave = '00000000-0000-0000-0000-0000000000d4';

const _device = '00000000-0000-0000-0000-0000000000da';

void main() {
  late LocalDatabase database;
  late DriftContactRepository repository;

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    repository = DriftContactRepository(database);
  });

  tearDown(() => database.close());

  /// A phone that holds Alice (verified, with an authenticated name) and Bob
  /// (a username only). Carol is in the directory and not in the store; Dave
  /// is in neither.
  Future<_Rig> rig({
    List<DirectoryUser> directory = const [
      DirectoryUser(userId: _alice, username: 'alice_u'),
      DirectoryUser(userId: _bob, username: 'bob_u'),
      DirectoryUser(userId: _carol, username: 'carol_u'),
    ],
    String? storedUsername = 'me_u',
    AuthenticatedProfile? ownProfile,
  }) async {
    await repository.saveLocalContact(
      userId: _alice,
      username: 'alice_u',
      localDeviceId: _device,
      ownUserId: auth.userId,
    );
    await repository.saveLocalContact(
      userId: _bob,
      username: 'bob_u',
      localDeviceId: _device,
      ownUserId: auth.userId,
    );
    await repository.writeProfile(
      _alice,
      ProfileCiphertext(blob: Uint8List(1024), version: 1),
      const AuthenticatedProfile(
        displayName: 'Alice Smith',
        avatarSeed: 1,
        version: 1,
        authorDeviceId: 'device',
      ),
    );
    final identity = PeerIdentityPublic(
      masterPublic: _bytes(32, 1),
      selfSigningPublic: _bytes(32, 2),
      userSigningPublic: _bytes(32, 3),
      masterSignature: _bytes(64, 4),
      version: 1,
    );
    await repository.writeTrust(
      ContactTrustRecord(
        userId: _alice,
        state: ContactTrustState.verified,
        identity: identity,
        confirmedMasterPublic: identity.masterPublic,
        attestation: UserSigningAttestation(_bytes(64, 5)),
        etag: '"devices"',
        logHeadSequence: 0,
        logHeadHash: _bytes(32, 6),
      ),
    );
    final remote = _Directory(directory);
    final harness = _Authentication(storedUsername);
    addTearDown(harness.close);
    final container = ProviderContainer(
      overrides: [
        authenticationUseCasesProvider.overrideWithValue(harness.useCases),
        contactLocalProvider.overrideWith((ref) => repository),
        ownAuthenticatedProfileProvider.overrideWith(
          (ref) => Stream<AuthenticatedProfile?>.value(ownProfile),
        ),
        directoryServiceProvider.overrideWith(
          (ref) => DirectoryService(remote: remote, local: repository),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(authenticationControllerProvider.notifier).restore();
    return _Rig(container, remote);
  }

  /// The names once [done] holds, or the last answer after a bounded wait.
  Future<GroupMemberNames> namesWhen(
    _Rig rig,
    GroupMemberNamesRequest request, {
    bool Function(GroupMemberNames names)? done,
  }) {
    final completer = Completer<GroupMemberNames>();
    GroupMemberNames? last;
    final subscription = rig.container.listen(
      groupMemberNamesProvider(request),
      (_, next) {
        final names = next.value;
        if (names == null) return;
        last = names;
        if ((done ?? (_) => true)(names) && !completer.isCompleted) {
          completer.complete(names);
        }
      },
      fireImmediately: true,
    );
    addTearDown(subscription.close);
    return completer.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => last ?? const GroupMemberNames.empty(),
    );
  }

  test('a verified contact is named by the authenticated name, a contact '
      'without one by the directory username, and this account by its '
      'session', () async {
    final rig_ = await rig();
    final self = rig_.container.read(authenticationControllerProvider).userId!;

    final names = await namesWhen(
      rig_,
      GroupMemberNamesRequest([self, _alice, _bob]),
    );

    expect(names.nameOf(_alice), 'Alice Smith');
    expect(names.isVerified(_alice), isTrue);
    expect(names.avatarSeedOf(_alice), 1);
    expect(names.nameOf(_bob), 'bob_u');
    expect(names.isVerified(_bob), isFalse);
    expect(names.avatarSeedOf(_bob), isNull);
    expect(names.nameOf(self), 'me_u');
    expect(names.avatarSeedOf(self), isNull);
    // Nothing was missing, so the directory was not read.
    expect(rig_.directory.reads, 0);
  });

  test(
    'this account uses its authenticated display name and avatar seed when published',
    () async {
      final rig_ = await rig(
        ownProfile: const AuthenticatedProfile(
          displayName: 'Me Published',
          avatarSeed: 4,
          version: 2,
          authorDeviceId: _device,
        ),
      );
      final self = rig_.container
          .read(authenticationControllerProvider)
          .userId!;

      final names = await namesWhen(
        rig_,
        GroupMemberNamesRequest([self, _alice]),
      );

      expect(names.nameOf(self), 'Me Published');
      expect(names.avatarSeedOf(self), 4);
      expect(names.nameOf(_alice), 'Alice Smith');
      expect(names.avatarSeedOf(_alice), 1);
    },
  );

  test(
    'a member that the store lacks stays unnamed, and the directory is never '
    'read',
    () async {
      final rig_ = await rig();

      final names = await namesWhen(
        rig_,
        GroupMemberNamesRequest([_alice, _carol, _dave]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(names.nameOf(_alice), 'Alice Smith');
      expect(names.nameOf(_carol), isNull);
      expect(names.nameOf(_dave), isNull);
      expect(rig_.directory.reads, 0);
    },
  );

  test('co-member names appear and disappear with the cache', () async {
    final testRig = await rig();
    final request = GroupMemberNamesRequest([_carol]);
    expect((await namesWhen(testRig, request)).nameOf(_carol), isNull);
    await database
        .into(database.coMemberNames)
        .insert(
          CoMemberNamesCompanion.insert(userId: _carol, username: 'kept_carol'),
        );
    expect(
      (await namesWhen(
        testRig,
        request,
        done: (names) => names.nameOf(_carol) != null,
      )).nameOf(_carol),
      'kept_carol',
    );

    await repository.pruneCoMemberNames(ownUserId: auth.userId);
    expect(
      (await namesWhen(
        testRig,
        request,
        done: (names) => names.nameOf(_carol) == null,
      )).nameOf(_carol),
      isNull,
    );
  });

  test(
    'a member added to the store later is named without any directory read',
    () async {
      final rig_ = await rig();

      final initial = await namesWhen(
        rig_,
        GroupMemberNamesRequest([_alice, _carol]),
      );
      expect(initial.nameOf(_carol), isNull);
      expect(rig_.directory.reads, 0);

      await repository.saveLocalContact(
        userId: _carol,
        username: 'carol_u',
        localDeviceId: _device,
        ownUserId: auth.userId,
      );
      final updated = await namesWhen(
        rig_,
        GroupMemberNamesRequest([_alice, _carol]),
        done: (names) => names.nameOf(_carol) == 'carol_u',
      );
      expect(updated.nameOf(_carol), 'carol_u');
      expect(rig_.directory.reads, 0);
    },
  );
}

Uint8List _bytes(int length, int value) =>
    Uint8List.fromList(List.filled(length, value));

final class _Rig {
  _Rig(this.container, this.directory);

  final ProviderContainer container;
  final _Directory directory;
}

final class _Directory implements UserLookupRemotePort {
  _Directory(this.users);

  final List<DirectoryUser> users;
  var reads = 0;

  @override
  Future<Result<DirectoryUser>> lookupUsername(String username) async {
    reads += 1;
    final match = users.where((u) => u.username == username).firstOrNull;
    return match == null
        ? const Result.failure(BackendFailure(BackendFailureCode.notFound))
        : Result.success(match);
  }
}

/// A stored session that holds [username], restored on a cold start.
final class _Authentication {
  _Authentication(String? username) {
    final repository = auth.WidgetAuthenticationRepository(
      loginResult: Result.success(
        AccountSessionGrant(
          accessToken: 'unused',
          accessExpiresAt: DateTime.utc(2026, 7, 28, 12),
          accessLifetime: const Duration(minutes: 10),
          userId: auth.userId,
          scope: AccountSessionScope.register,
        ),
      ),
      registrationResult: const Result.success(
        AccountRegistration(userId: auth.userId),
      ),
    );
    final session = auth.WidgetAuthenticationSession();
    final restoring = _Session(username);
    useCases = AuthenticationUseCases(
      register: RegisterAccount(repository),
      login: LoginAccount(repository, session),
      restore: RestoreAccountSession(restoring),
      logout: LogoutAccount(session),
      erase: EraseAccount(repository, session),
      lifecycle: lifecycle,
    );
  }

  final lifecycle = auth.WidgetLifecycle();
  late final AuthenticationUseCases useCases;

  Future<void> close() => lifecycle.close();
}

final class _Session implements AuthenticationSessionPort {
  _Session(this.username);

  final String? username;

  @override
  Future<Result<AccountSessionBoundary>> restore() async => Result.success(
    AccountSessionBoundary(
      userId: auth.userId,
      deviceId: '00000000-0000-0000-0000-000000000011',
      username: username,
      scope: AccountSessionScope.full,
      offline: false,
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
