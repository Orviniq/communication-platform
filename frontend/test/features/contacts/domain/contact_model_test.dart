import 'dart:typed_data';

import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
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
    const blockedVerified = ContactProjection(
      userId: 'user',
      username: 'backend_username',
      trustState: ContactTrustState.verified,
      isBlocked: true,
      authenticatedProfile: profile,
    );

    expect(unverified.presentationName, 'backend_username');
    expect(unverified.authenticatedAvatarSeed, isNull);
    expect(unverified.sensitiveActionsBlocked, isTrue);
    expect(verified.presentationName, 'Server-substituted name');
    expect(verified.authenticatedAvatarSeed, 7);
    expect(blockedVerified.canUseAuthenticatedProfile, isFalse);
    expect(blockedVerified.presentationName, 'backend_username');
    expect(blockedVerified.authenticatedAvatarSeed, isNull);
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
    'exact username lookup validates labels and leaves contacts unchanged',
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

      final found = await service.lookupByUsername('  Alice_1 ');
      expect((found as Success<DirectoryUser>).value.username, 'alice_1');
      expect(remote.lookups, ['alice_1']);
      expect(local.upserted, isEmpty);

      remote.nextUser = const DirectoryUser(
        userId: 'self-id',
        username: 'self_user',
      );
      final own = await service.lookupByUsername('self_user');
      expect((own as Success<DirectoryUser>).value.userId, 'self-id');
      expect(local.upserted, isEmpty);
    },
  );

  group('evaluateDirectConversationTrustState', () {
    const peerId = '00000000-0000-0000-0000-000000000002';
    final peerMaster = Uint8List(32)..fillRange(0, 32, 0x11);
    final newPeerMaster = Uint8List(32)..fillRange(0, 32, 0x22);
    final ownMaster = Uint8List(32)..fillRange(0, 32, 0xaa);
    final newOwnMaster = Uint8List(32)..fillRange(0, 32, 0xbb);
    final nowMs = DateTime.utc(2026, 6, 1).millisecondsSinceEpoch;
    final thirtyDaysMs =
        MutualVerificationPolicy.unauthenticatedClaimExpiry.inMilliseconds;

    PeerIdentityPublic identityWithMaster(Uint8List master) =>
        PeerIdentityPublic(
          masterPublic: master,
          selfSigningPublic: Uint8List(32)..[0] = 2,
          userSigningPublic: Uint8List(32)..[0] = 3,
          masterSignature: Uint8List(64)..[0] = 4,
          version: 1,
        );

    ContactTrustRecord trustWithState(
      ContactTrustState state, {
      Uint8List? confirmedMaster,
      Uint8List? identityMaster,
    }) => ContactTrustRecord(
      userId: peerId,
      state: state,
      identity: identityMaster == null
          ? null
          : identityWithMaster(identityMaster),
      confirmedMasterPublic: confirmedMaster,
      attestation: UserSigningAttestation(Uint8List(64)..[0] = 9),
      etag: '"etag"',
      logHeadSequence: 1,
      logHeadHash: Uint8List(32)..[0] = 8,
    );

    PeerVerificationClaim claim({
      Uint8List? subjectMaster,
      String? subjectUserId,
      int? receivedAtMs,
    }) => PeerVerificationClaim(
      subjectUserId: subjectUserId ?? '00000000-0000-0000-0000-000000000001',
      peerUserId: peerId,
      signerUserId: peerId,
      subjectMasterPublic: subjectMaster ?? ownMaster,
      signature: Uint8List(64)..[0] = 7,
      rawNoticeBytes: Uint8List(140)..[0] = 6,
      replyRequested: false,
      receivedAtMs: receivedAtMs ?? nowMs,
    );

    CarriedOverConfirmation carriedOver({
      Uint8List? peerMasterBytes,
      Uint8List? ownMasterBytes,
    }) => CarriedOverConfirmation(
      peerUserId: peerId,
      peerMasterPublic: peerMasterBytes ?? peerMaster,
      ownMasterPublic: ownMasterBytes ?? ownMaster,
    );

    test('row 1: blocked takes precedence over everything', () {
      final state = evaluateDirectConversationTrustState(
        isBlocked: true,
        trust: trustWithState(
          ContactTrustState.verified,
          confirmedMaster: peerMaster,
          identityMaster: peerMaster,
        ),
        hasAnyDeviceLogFork: true,
        claim: claim(),
        carriedOverConfirmation: carriedOver(),
        ownMasterPublic: ownMaster,
        claimSignatureValid: true,
        nowMs: nowMs,
      );
      expect(state, DirectConversationTrustState.blocked);
    });

    test(
      'row 2: device problems and global fork beat keyChanged and mutual',
      () {
        for (final broken in [
          ContactTrustState.invalidDevice,
          ContactTrustState.deviceLogFork,
          ContactTrustState.identityUnavailable,
        ]) {
          expect(
            evaluateDirectConversationTrustState(
              isBlocked: false,
              trust: trustWithState(broken),
              claim: claim(),
              ownMasterPublic: ownMaster,
              nowMs: nowMs,
            ),
            DirectConversationTrustState.deviceProblem,
          );
        }
        expect(
          evaluateDirectConversationTrustState(
            isBlocked: false,
            trust: trustWithState(
              ContactTrustState.verified,
              confirmedMaster: peerMaster,
              identityMaster: peerMaster,
            ),
            hasAnyDeviceLogFork: true,
            claim: claim(),
            ownMasterPublic: ownMaster,
            claimSignatureValid: true,
            nowMs: nowMs,
          ),
          DirectConversationTrustState.deviceProblem,
        );
        expect(
          evaluateDirectConversationTrustState(
            isBlocked: false,
            trust: trustWithState(ContactTrustState.masterKeyChanged),
            hasAnyDeviceLogFork: true,
            nowMs: nowMs,
          ),
          DirectConversationTrustState.deviceProblem,
        );
      },
    );

    test('row 3: keyChanged beats claims and carried-over confirmations', () {
      final state = evaluateDirectConversationTrustState(
        isBlocked: false,
        trust: trustWithState(
          ContactTrustState.masterKeyChanged,
          confirmedMaster: peerMaster,
          identityMaster: newPeerMaster,
        ),
        claim: claim(),
        carriedOverConfirmation: carriedOver(),
        ownMasterPublic: ownMaster,
        claimSignatureValid: true,
        nowMs: nowMs,
      );
      expect(state, DirectConversationTrustState.keyChanged);
    });

    test('rows 4 and 5: unverified vs peerSaysVerified and 30-day expiry', () {
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: null,
          ownMasterPublic: ownMaster,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.unverified,
      );
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: trustWithState(ContactTrustState.unverified),
          claim: claim(receivedAtMs: nowMs - (thirtyDaysMs - 1)),
          ownMasterPublic: ownMaster,
          claimSignatureValid: false,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.peerSaysVerified,
      );
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: null,
          claim: claim(receivedAtMs: nowMs - thirtyDaysMs),
          ownMasterPublic: ownMaster,
          claimSignatureValid: false,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.unverified,
      );
    });

    test('rows 6 and 7: awaitingPeer vs mutual and dynamic key invalidation', () {
      final verifiedTrust = trustWithState(
        ContactTrustState.verified,
        confirmedMaster: peerMaster,
        identityMaster: peerMaster,
      );

      // No claim, no carried-over -> awaitingPeer.
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: verifiedTrust,
          ownMasterPublic: ownMaster,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.awaitingPeer,
      );

      // Claim whose signature is invalid when verified -> still awaitingPeer.
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: verifiedTrust,
          claim: claim(),
          ownMasterPublic: ownMaster,
          claimSignatureValid: false,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.awaitingPeer,
      );

      // Authentic claim never expires at 30+ days -> mutual.
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: verifiedTrust,
          claim: claim(receivedAtMs: nowMs - thirtyDaysMs * 3),
          ownMasterPublic: ownMaster,
          claimSignatureValid: true,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.mutual,
      );

      // Valid carried-over confirmation -> mutual.
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: verifiedTrust,
          carriedOverConfirmation: carriedOver(),
          ownMasterPublic: ownMaster,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.mutual,
      );

      // Peer master key mismatch voids carried-over and claim.
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: trustWithState(
            ContactTrustState.verified,
            confirmedMaster: newPeerMaster,
            identityMaster: newPeerMaster,
          ),
          carriedOverConfirmation: carriedOver(peerMasterBytes: peerMaster),
          claim: claim(),
          ownMasterPublic: ownMaster,
          claimSignatureValid: false,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.awaitingPeer,
      );

      // Own master key rotation invalidates attestation and voids claim/carried-over -> unverified.
      expect(
        evaluateDirectConversationTrustState(
          isBlocked: false,
          trust: verifiedTrust,
          claim: claim(subjectMaster: ownMaster),
          carriedOverConfirmation: carriedOver(ownMasterBytes: ownMaster),
          ownMasterPublic: newOwnMaster,
          ownAttestationValid: false,
          claimSignatureValid: true,
          nowMs: nowMs,
        ),
        DirectConversationTrustState.unverified,
      );
    });
  });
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
