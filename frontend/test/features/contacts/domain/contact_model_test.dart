import 'dart:typed_data';

import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an empty username keeps the unknown avatar initial', () {
    final style = PlaceholderAvatarStyle.fromUsername(
      '',
      placeholderUserId: 'synthetic-peer',
    );
    expect(style.initials, '?');
  });

  test('unverified profile data never replaces the username fallback', () {
    const profile = AuthenticatedProfile(
      displayName: 'Server-substituted name',
      avatarSeed: 7,
      version: 1,
      authorDeviceId: 'device',
    );

    const unverified = ContactProjection(
      userId: 'user',
      username: 'backend_username',
      trustState: ContactTrustState.unverified,
      authenticatedProfile: profile,
    );
    const verified = ContactProjection(
      userId: 'user',
      username: 'backend_username',
      trustState: ContactTrustState.verified,
      authenticatedProfile: profile,
    );

    expect(unverified.presentationName, 'backend_username');
    expect(unverified.authenticatedAvatarSeed, isNull);
    expect(unverified.sensitiveActionsBlocked, isTrue);
    expect(verified.presentationName, 'Server-substituted name');
    expect(verified.authenticatedAvatarSeed, 7);
  });

  test('username placeholder avatar is deterministic and case-normalized', () {
    final first = PlaceholderAvatarStyle.fromUsername('Alice_Smith');
    final second = PlaceholderAvatarStyle.fromUsername(' alice_smith ');

    expect(first.initials, 'AS');
    expect(second.initials, first.initials);
    expect(second.paletteIndex, first.paletteIndex);
    expect(first.paletteIndex, inInclusiveRange(0, 7));
  });

  test('directory pagination is bounded and retains cached offline rows', () {
    const service = DirectoryService(
      remote: _UnusedLookupRemote(),
      local: _UnusedContactLocal(),
    );
    final contacts = List<ContactProjection>.generate(
      75,
      (index) => ContactProjection(
        userId: '$index',
        username: 'user_$index',
        trustState: ContactTrustState.unverified,
      ),
    );

    final first = service.page(
      contacts: contacts,
      offset: 0,
      pageSize: 20,
      offline: true,
    );
    final second = service.page(
      contacts: contacts,
      offset: first.offset,
      pageSize: 1000,
      offline: true,
    );

    expect(first.contacts, hasLength(20));
    expect(first.offset, 20);
    expect(first.hasMore, isTrue);
    expect(first.offline, isTrue);
    expect(second.contacts, hasLength(70));
    expect(second.offset, 70);
    expect(second.hasMore, isTrue);
  });

  test(
    'exact username lookup rejects invalid names locally and upserts peers',
    () async {
      final remote = _RecordingLookupRemote();
      final local = _RecordingContactLocal();
      final service = DirectoryService(remote: remote, local: local);

      final invalid = await service.lookupByUsername('ab');
      expect(
        (invalid as FailureResult<DirectoryUser>).failure,
        const ValidationFailure(ValidationFailureKind.invalidInput),
      );
      expect(remote.lookups, isEmpty);
      expect(local.upserted, isEmpty);

      final found = await service.lookupByUsername(
        '  Alice_1 ',
        ownUserId: 'self-id',
        localDeviceId: 'self-device',
      );
      expect((found as Success<DirectoryUser>).value.username, 'alice_1');
      expect(remote.lookups, ['alice_1']);
      expect(local.upserted.single.userId, 'peer-id');

      remote.nextUser = const DirectoryUser(
        userId: 'self-id',
        username: 'self_user',
      );
      final own = await service.lookupByUsername(
        'self_user',
        ownUserId: 'self-id',
        localDeviceId: 'self-device',
      );
      expect((own as Success<DirectoryUser>).value.userId, 'self-id');
      expect(local.upserted, hasLength(1));
    },
  );
}

// These ports are deliberately unreachable: this test exercises the pure paging
// operation without introducing a second cache beside Drift.
final class _UnusedLookupRemote implements UserLookupRemotePort {
  const _UnusedLookupRemote();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnusedContactLocal implements ContactLocalPort {
  const _UnusedContactLocal();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _RecordingLookupRemote implements UserLookupRemotePort {
  final lookups = <String>[];
  DirectoryUser nextUser = const DirectoryUser(
    userId: 'peer-id',
    username: 'alice_1',
  );

  @override
  Future<Result<DirectoryUser>> lookupUsername(String username) async {
    lookups.add(username);
    return Result.success(nextUser);
  }
}

final class _RecordingContactLocal extends _UnusedContactLocal {
  final upserted = <DirectoryUser>[];

  @override
  Future<Result<ContactEntryRecord>> saveLocalContact({
    required String userId,
    required String? username,
    required String localDeviceId,
    required String ownUserId,
  }) async {
    upserted.add(DirectoryUser(userId: userId, username: username!));
    return Result.success(
      ContactEntryRecord(
        targetUserId: Uint8List(16)..[15] = 1,
        authorDeviceId: Uint8List(16)..[15] = 2,
        revision: 1,
        present: true,
        username: username,
      ),
    );
  }
}
