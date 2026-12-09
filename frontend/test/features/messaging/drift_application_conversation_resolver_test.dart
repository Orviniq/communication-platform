import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_access_adapters.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide BlockedPeers, CarriedOverConfirmations, ContactEntries;
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_conversation_resolver.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

const _own = '00000000-0000-0000-0000-000000000001';
const _peer = '00000000-0000-0000-0000-000000000002';
const _device = '00000000-0000-0000-0000-000000000003';

void main() {
  late LocalDatabase database;
  late DriftContactRepository contacts;
  late DriftApplicationConversationResolver resolver;
  const protocol = _Protocol();

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    contacts = DriftContactRepository(database);
    resolver = DriftApplicationConversationResolver(
      database: database,
      protocol: protocol,
    );
  });
  tearDown(() => database.close());

  Future<ResolvedApplicationConversation> resolveCopy() async {
    final bytes = protocolUuidBytes(_peer);
    final id =
        (await protocol.deriveDirectConversationId(
                  firstUserId: protocolUuidBytes(_own),
                  secondUserId: bytes,
                )
                as Success<Uint8List>)
            .value;
    final result = await resolver.resolve(
      event: ApplicationEventRecord(
        version: 1,
        eventId: Uint8List(16),
        conversationId: id,
        kindValue: ApplicationEventKind.messageCreate.wireValue,
        senderUserId: protocolUuidBytes(_own),
        senderDeviceId: protocolUuidBytes(_device),
        senderCounter: 1,
        createdMs: 1,
        references: const [],
        body: MessageCreateBody(messageId: Uint8List(16), text: 'fixture'),
      ),
      currentUserId: _own,
    );
    expect(result, isA<Success<ResolvedApplicationConversation>>());
    return (result as Success<ResolvedApplicationConversation>).value;
  }

  test(
    'resolves own-device copies for both saved and removed contact entries',
    () async {
      await contacts.saveLocalContact(
        userId: _peer,
        username: 'saved_peer',
        localDeviceId: _device,
        ownUserId: _own,
      );
      expect((await resolveCopy()).peerUserId, _peer);
      await contacts.removeLocalContact(
        userId: _peer,
        localDeviceId: _device,
        ownUserId: _own,
      );
      expect((await resolveCopy()).peerUserId, _peer);
      expect(await database.select(database.users).get(), isEmpty);
    },
  );

  test(
    'resolves own-device copies for a non-contact with a direct conversation',
    () async {
      final id =
          (await protocol.deriveDirectConversationId(
                    firstUserId: protocolUuidBytes(_own),
                    secondUserId: protocolUuidBytes(_peer),
                  )
                  as Success<Uint8List>)
              .value;
      await database
          .into(database.conversations)
          .insert(
            ConversationsCompanion.insert(
              conversationId: protocolBytesToHex(id),
              kind: ConversationKind.direct.index,
              listProjectionCiphertext: Uint8List(0),
              sortKey: 0,
              peerUserId: const Value(_peer),
            ),
          );
      await database.ensureUserAnchor(_peer);
      expect(
        (await database.select(database.users).getSingle()).activated,
        isFalse,
      );
      expect(await contacts.readAllContactEntries(), isEmpty);
      final resolved = await resolveCopy();
      expect(resolved.kind, ConversationKind.direct);
      expect(resolved.peerUserId, _peer);
    },
  );

  test(
    'resolves first own-device copy for an unsaved mutually verified peer',
    () async {
      final ownMaster = _fill(0x11, 32);
      final ownSigning = _fill(0x12, 32);
      final peerMaster = _fill(0x21, 32);
      final peerSigning = _fill(0x22, 32);
      await _seedOwnAccount(
        database,
        userId: _own,
        deviceId: _device,
        master: ownMaster,
        signing: ownSigning,
      );
      final authContacts = DriftContactRepository(
        database,
        crypto: const _FakeIdentityCrypto(),
      );
      await authContacts.writeTrust(
        _trustRecord(
          peerUserId: _peer,
          state: ContactTrustState.verified,
          peerMaster: peerMaster,
          peerSigning: peerSigning,
          ownUserId: _own,
          ownSigning: ownSigning,
        ),
      );

      final cryptoResolver = DriftApplicationConversationResolver(
        database: database,
        protocol: protocol,
        groupMembership: DriftGroupConversationMembership(
          DriftGroupRepository(database),
        ),
        identityCrypto: const _FakeIdentityCrypto(),
      );
      final event = _ownCopyEvent(protocol, _peer);
      final result = await cryptoResolver.resolve(
        event: event,
        currentUserId: _own,
      );
      final resolved =
          (result as Success<ResolvedApplicationConversation>).value;
      expect(resolved.kind, ConversationKind.direct);
      expect(resolved.peerUserId, _peer);
      expect(await database.select(database.contactEntries).get(), isEmpty);
      expect(await database.select(database.conversations).get(), isEmpty);
    },
  );

  test(
    'resolves own-device copy under masterKeyChanged, carriedOver, and blocked peer without contact entry',
    () async {
      final ownMaster = _fill(0x11, 32);
      final ownSigning = _fill(0x12, 32);
      final peerMaster = _fill(0x21, 32);
      final peerSigning = _fill(0x22, 32);
      await _seedOwnAccount(
        database,
        userId: _own,
        deviceId: _device,
        master: ownMaster,
        signing: ownSigning,
      );
      final authContacts = DriftContactRepository(
        database,
        crypto: const _FakeIdentityCrypto(),
      );
      await authContacts.writeTrust(
        _trustRecord(
          peerUserId: _peer,
          state: ContactTrustState.masterKeyChanged,
          peerMaster: peerMaster,
          peerSigning: peerSigning,
          ownUserId: _own,
          ownSigning: ownSigning,
        ),
      );
      final peer2 = '00000000-0000-0000-0000-000000000004';
      await authContacts.storeCarriedOverConfirmations([
        CarriedOverConfirmation(
          peerUserId: peer2,
          peerMasterPublic: _fill(0x31, 32),
          ownMasterPublic: ownMaster,
        ),
      ]);
      final peer3 = '00000000-0000-0000-0000-000000000005';
      await authContacts.applyBlockedPeerRecordsInsideTransaction([
        BlockedPeerRecord(
          targetUserId: protocolUuidBytes(peer3),
          authorDeviceId: protocolUuidBytes(_device),
          revision: 1,
          blocked: true,
        ),
      ], ownUserId: _own);

      final cryptoResolver = DriftApplicationConversationResolver(
        database: database,
        protocol: protocol,
        identityCrypto: const _FakeIdentityCrypto(),
      );
      for (final targetPeer in [_peer, peer2, peer3]) {
        final result = await cryptoResolver.resolve(
          event: _ownCopyEvent(protocol, targetPeer),
          currentUserId: _own,
        );
        expect(
          (result as Success<ResolvedApplicationConversation>).value.peerUserId,
          targetPeer,
        );
      }
    },
  );

  test(
    'rejects stale, wrong-account, unauthenticated-claim, and colliding candidates',
    () async {
      final ownMaster = _fill(0x11, 32);
      final ownSigning = _fill(0x12, 32);
      final otherUser = '00000000-0000-0000-0000-000000000009';
      final otherSigning = _fill(0x99, 32);
      await _seedOwnAccount(
        database,
        userId: _own,
        deviceId: _device,
        master: ownMaster,
        signing: ownSigning,
      );
      final authContacts = DriftContactRepository(
        database,
        crypto: const _FakeIdentityCrypto(),
      );
      // Stale/wrong-account trust attestation (signed by otherUser).
      await authContacts.writeTrust(
        ContactTrustRecord(
          userId: _peer,
          state: ContactTrustState.verified,
          identity: PeerIdentityPublic(
            masterPublic: _fill(0x21, 32),
            selfSigningPublic: _fill(0x22, 32),
            userSigningPublic: _fill(0x23, 32),
            masterSignature: _fill(0x24, 64),
            version: 1,
          ),
          confirmedMasterPublic: _fill(0x21, 32),
          attestation: UserSigningAttestation(
            _sig(
              protocolUuidBytes(otherUser),
              otherSigning,
              protocolUuidBytes(_peer),
              _fill(0x21, 32),
            ),
          ),
          etag: '"etag"',
          logHeadSequence: 1,
          logHeadHash: _fill(0x25, 32),
        ),
      );
      // Wrong-account carried over confirmation.
      final stalePeer = '00000000-0000-0000-0000-000000000006';
      await authContacts.storeCarriedOverConfirmations([
        CarriedOverConfirmation(
          peerUserId: stalePeer,
          peerMasterPublic: _fill(0x61, 32),
          ownMasterPublic: _fill(0x98, 32),
        ),
      ]);
      // Unauthenticated peer verification claim (no verified trust).
      final unauthPeer = '00000000-0000-0000-0000-000000000007';
      final unauthSig = _fill(0x77, 64);
      await authContacts.storeVerificationClaim(
        PeerVerificationClaim(
          subjectUserId: _own,
          peerUserId: unauthPeer,
          signerUserId: unauthPeer,
          subjectMasterPublic: ownMaster,
          signature: unauthSig,
          rawNoticeBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(unauthPeer),
              subjectUserId: protocolUuidBytes(_own),
              subjectMasterPublic: ownMaster,
              signature: unauthSig,
              replyRequested: true,
            ),
          ),
          replyRequested: true,
          receivedAtMs: 1000,
        ),
      );

      final cryptoResolver = DriftApplicationConversationResolver(
        database: database,
        protocol: protocol,
        identityCrypto: const _FakeIdentityCrypto(),
      );
      for (final rejectedPeer in [_peer, stalePeer, unauthPeer]) {
        final failed = await cryptoResolver.resolve(
          event: _ownCopyEvent(protocol, rejectedPeer),
          currentUserId: _own,
        );
        expect(failed, isA<FailureResult<ResolvedApplicationConversation>>());
      }

      // Wrong ownership guard hides even saved contact_entries.
      await authContacts.saveLocalContact(
        userId: _peer,
        username: 'bob',
        localDeviceId: _device,
        ownUserId: _own,
      );
      final wrongOwnerResolver = DriftApplicationConversationResolver(
        database: database,
        protocol: protocol,
        identityCrypto: const _FakeIdentityCrypto(),
        ownershipGuard: ContactStoreOwnershipGuard(
          expectedOwnerUserId: otherUser,
          isActive: () => true,
        ),
      );
      final blockedOtherOwner = await wrongOwnerResolver.resolve(
        event: _ownCopyEvent(protocol, _peer),
        currentUserId: _own,
      );
      expect(
        blockedOtherOwner,
        isA<FailureResult<ResolvedApplicationConversation>>(),
      );

      // Colliding protocol derivation across multiple distinct candidates fails closed.
      await authContacts.saveLocalContact(
        userId: stalePeer,
        username: 'carol',
        localDeviceId: _device,
        ownUserId: _own,
      );
      final collidingResolver = DriftApplicationConversationResolver(
        database: database,
        protocol: _CollidingProtocol(),
      );
      final colliding = await collidingResolver.resolve(
        event: _ownCopyEvent(_CollidingProtocol(), _peer),
        currentUserId: _own,
      );
      expect(
        colliding,
        isA<FailureResult<ResolvedApplicationConversation>>().having(
          (r) => r.failure,
          'failure',
          isA<SecurityFailure>().having(
            (f) => f.kind,
            'kind',
            SecurityFailureKind.unauthenticatedInput,
          ),
        ),
      );
    },
  );

  test(
    'preserves saved messages and group membership auth without false direct classification',
    () async {
      final savedId = Uint8List(32);
      final savedEvent = ApplicationEventRecord(
        version: ApplicationMessageProtocolV1.version,
        eventId: Uint8List(16),
        conversationId: savedId,
        kindValue: ApplicationEventKind.messageCreate.wireValue,
        senderUserId: protocolUuidBytes(_own),
        senderDeviceId: protocolUuidBytes(_device),
        senderCounter: 1,
        createdMs: 1,
        references: const [],
        body: MessageCreateBody(messageId: Uint8List(16), text: 'note'),
      );
      final savedResolved = await resolver.resolve(
        event: savedEvent,
        currentUserId: _own,
      );
      expect(
        (savedResolved as Success<ResolvedApplicationConversation>).value.kind,
        ConversationKind.saved,
      );

      final groupIdBytes = _fill(0xab, 32);
      final groupIdHex = protocolBytesToHex(groupIdBytes);
      final groups = DriftGroupRepository(database);
      await database
          .into(database.groupStates)
          .insert(
            GroupStatesCompanion.insert(
              groupId: groupIdHex,
              stateVersion: 1,
              controlProjectionCiphertext: utf8.encode(
                jsonEncode({
                  'group_id': groupIdHex,
                  'metadata': {'name': 'Engineering', 'description': ''},
                  'invite': 0,
                  'history': 1,
                  'revision': 1,
                  'hash': '00' * 32,
                  'lifecycle': 0,
                  'members': [
                    {'user_id': _own, 'role': 0, 'membership': 0},
                    {'user_id': _peer, 'role': 2, 'membership': 0},
                  ],
                }),
              ),
              controlRevision: 1,
              controlStateHash: Uint8List(32),
              lifecycle: 0,
            ),
          );
      final groupResolver = DriftApplicationConversationResolver(
        database: database,
        protocol: protocol,
        groupMembership: DriftGroupConversationMembership(groups),
      );
      final groupEvent = ApplicationEventRecord(
        version: ApplicationMessageProtocolV1.version,
        eventId: _fill(1, 16),
        conversationId: groupIdBytes,
        kindValue: ApplicationEventKind.messageCreate.wireValue,
        senderUserId: protocolUuidBytes(_own),
        senderDeviceId: protocolUuidBytes(_device),
        senderCounter: 1,
        createdMs: 1,
        references: const [],
        body: MessageCreateBody(messageId: _fill(2, 16), text: 'hello group'),
      );
      final groupResolved = await groupResolver.resolve(
        event: groupEvent,
        currentUserId: _own,
      );
      expect(
        (groupResolved as Success<ResolvedApplicationConversation>).value.kind,
        ConversationKind.group,
      );

      // An inactive member in a known group is terminally policyBlocked, never deferred.
      await (database.update(
        database.groupStates,
      )..where((row) => row.groupId.equals(groupIdHex))).write(
        GroupStatesCompanion(
          controlProjectionCiphertext: Value(
            utf8.encode(
              jsonEncode({
                'group_id': groupIdHex,
                'metadata': {'name': 'Engineering', 'description': ''},
                'invite': 0,
                'history': 1,
                'revision': 2,
                'hash': '00' * 32,
                'lifecycle': 0,
                'members': [
                  {'user_id': _own, 'role': 2, 'membership': 1},
                  {'user_id': _peer, 'role': 0, 'membership': 0},
                ],
              }),
            ),
          ),
          controlRevision: const Value(2),
        ),
      );
      final removedCheck = await groupResolver.resolveOrDeferOwnDevice(
        event: groupEvent,
        currentUserId: _own,
        openGroupStateRequest: false,
      );
      expect(
        removedCheck.result,
        isA<FailureResult<ResolvedApplicationConversation>>().having(
          (r) => r.failure,
          'failure',
          isA<SecurityFailure>().having(
            (f) => f.kind,
            'kind',
            SecurityFailureKind.unauthenticatedInput,
          ),
        ),
      );
      expect(removedCheck.unresolvedOwnDevice, isFalse);

      // Exact-ID mismatch check even when another verified peer exists.
      await _seedOwnAccount(
        database,
        userId: _own,
        deviceId: _device,
        master: _fill(0x11, 32),
        signing: _fill(0x12, 32),
      );
      await DriftContactRepository(
        database,
        crypto: const _FakeIdentityCrypto(),
      ).writeTrust(
        _trustRecord(
          peerUserId: _peer,
          state: ContactTrustState.verified,
          peerMaster: _fill(0x21, 32),
          peerSigning: _fill(0x22, 32),
          ownUserId: _own,
          ownSigning: _fill(0x12, 32),
        ),
      );
      final mismatch = await groupResolver.resolve(
        event: _ownCopyEvent(protocol, '00000000-0000-0000-0000-000000000008'),
        currentUserId: _own,
      );
      expect(mismatch, isA<FailureResult<ResolvedApplicationConversation>>());
    },
  );
}

ApplicationEventRecord _ownCopyEvent(
  ApplicationProtocolPort protocol,
  String peer,
) => ApplicationEventRecord(
  version: ApplicationMessageProtocolV1.version,
  eventId: Uint8List(16),
  conversationId: Uint8List.fromList([
    ...protocolUuidBytes(_own),
    ...protocolUuidBytes(peer),
  ]),
  kindValue: ApplicationEventKind.messageCreate.wireValue,
  senderUserId: protocolUuidBytes(_own),
  senderDeviceId: protocolUuidBytes(_device),
  senderCounter: 1,
  createdMs: 1,
  references: const [],
  body: MessageCreateBody(messageId: Uint8List(16), text: 'hi'),
);

Uint8List _fill(int byte, int length) =>
    Uint8List.fromList(List<int>.filled(length, byte));

Uint8List _sig(
  Uint8List signerId,
  Uint8List signingPub,
  Uint8List peerId,
  Uint8List peerMasterPub,
) {
  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    out[i] = signerId[i] ^ peerId[i];
  }
  for (var i = 0; i < 32; i++) {
    out[16 + i] = signingPub[i] ^ peerMasterPub[i];
  }
  return out;
}

Future<void> _seedOwnAccount(
  LocalDatabase db, {
  required String userId,
  required String deviceId,
  required Uint8List master,
  required Uint8List signing,
}) async {
  await db
      .into(db.accountSessions)
      .insertOnConflictUpdate(
        AccountSessionsCompanion.insert(
          singletonId: const Value(1),
          userIdCiphertext: Uint8List.fromList(utf8.encode(userId)),
          deviceIdCiphertext: Value(Uint8List.fromList(utf8.encode(deviceId))),
          scope: 1,
          tokenMetadataCiphertext: Uint8List(0),
          serverProfileCiphertext: Uint8List.fromList(utf8.encode('alice')),
        ),
      );
  final pkg = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(protocolUuidBytes(userId))
    ..add(master)
    ..add(_fill(0x22, 32))
    ..add(signing)
    ..add(_fill(0x33, 64))
    ..add([0, 0])
    ..add([0, 0, 0, 0])
    ..add(_fill(0x44, 96));
  await db
      .into(db.secureSecrets)
      .insertOnConflictUpdate(
        SecureSecretsCompanion.insert(
          secretId: 'account-cross-signing-state-v1',
          kind: 1,
          wrappedCiphertextOrOpaqueHandle: pkg.toBytes(),
          formatVersion: 1,
        ),
      );
}

ContactTrustRecord _trustRecord({
  required String peerUserId,
  required ContactTrustState state,
  required Uint8List peerMaster,
  required Uint8List peerSigning,
  required String ownUserId,
  required Uint8List ownSigning,
}) => ContactTrustRecord(
  userId: peerUserId,
  state: state,
  identity: PeerIdentityPublic(
    masterPublic: peerMaster,
    selfSigningPublic: _fill(0x20, 32),
    userSigningPublic: peerSigning,
    masterSignature: _fill(0x21, 64),
    version: 1,
  ),
  confirmedMasterPublic: peerMaster,
  attestation: UserSigningAttestation(
    _sig(
      protocolUuidBytes(ownUserId),
      ownSigning,
      protocolUuidBytes(peerUserId),
      peerMaster,
    ),
  ),
  etag: '"etag-$peerUserId"',
  logHeadSequence: 1,
  logHeadHash: _fill(0x23, 32),
);

final class _FakeIdentityCrypto implements IdentityCryptoPort {
  const _FakeIdentityCrypto();

  @override
  Future<Result<void>> verifyUserAttestation({
    required Uint8List signerUserId,
    required Uint8List signerUserSigningPublic,
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
    required UserSigningAttestation attestation,
  }) async {
    final expected = _sig(
      signerUserId,
      signerUserSigningPublic,
      peerUserId,
      peerMasterPublic,
    );
    for (var i = 0; i < 64; i++) {
      if (attestation.signature[i] != expected[i]) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.integrityCheckFailed),
        );
      }
    }
    return const Result.success(null);
  }

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _CollidingProtocol implements ApplicationProtocolPort {
  @override
  Future<Result<Uint8List>> deriveDirectConversationId({
    required Uint8List firstUserId,
    required Uint8List secondUserId,
  }) async => Result.success(
    Uint8List.fromList([
      ...protocolUuidBytes(_own),
      ...protocolUuidBytes(_peer),
    ]),
  );

  @override
  Future<Result<Uint8List>> deriveSavedConversationId(Uint8List userId) async =>
      Result.success(Uint8List(32));

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _Protocol implements ApplicationProtocolPort {
  const _Protocol();

  @override
  Future<Result<Uint8List>> deriveDirectConversationId({
    required Uint8List firstUserId,
    required Uint8List secondUserId,
  }) async =>
      Result.success(Uint8List.fromList([...firstUserId, ...secondUserId]));

  @override
  Future<Result<Uint8List>> deriveSavedConversationId(Uint8List userId) async =>
      Result.success(Uint8List(32));

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}
