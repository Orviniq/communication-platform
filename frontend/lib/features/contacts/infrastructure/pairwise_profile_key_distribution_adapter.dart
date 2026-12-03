import 'dart:collection';
import 'dart:convert';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/groups/domain/group_model.dart';
import 'package:communication_platform/features/groups/infrastructure/drift_group_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/voice/domain/room_model.dart';
import 'package:communication_platform/features/voice/infrastructure/drift_room_repository.dart';
import 'package:drift/drift.dart';

/// The own-device delivery is implicit. External routes are sorted by UUID.
/// A null roster denotes a direct grant, otherwise the value is its scope-2 ID.
final class PairwiseProfileKeyDistributionAdapter
    implements ProfileKeyDistributionPort {
  const PairwiseProfileKeyDistributionAdapter({
    required this.transport,
    required this.contacts,
    required this.crypto,
    required this.protocol,
    required this.ownUserId,
    required this.deviceId,
  });

  final DriftPairwiseTransportStore transport;
  final ContactLocalPort contacts;
  final ProfileCryptoPort crypto;
  final ApplicationProtocolPort protocol;
  final String ownUserId;
  final String deviceId;
  LocalDatabase get db => transport.database;

  @override
  bool get isProductionReady => true;

  Future<Map<String, String?>> computeAudience(String owner) async {
    if (owner != ownUserId) {
      throw const _ProfileFailure(
        SecurityFailure(SecurityFailureKind.policyBlocked),
      );
    }
    final blocked = {
      for (final row in await db.select(db.blockedPeers).get())
        if (row.blocked) row.userId,
    };
    final routes = SplayTreeMap<String, String?>();
    for (final entry in await (db.select(
      db.contactEntries,
    )..where((c) => c.state.equals(1))).get()) {
      if (entry.userId != owner &&
          !blocked.contains(entry.userId) &&
          await contacts.readDirectConversationTrustState(entry.userId) ==
              DirectConversationTrustState.mutual) {
        routes[entry.userId] = null;
      }
    }
    void addRoster(String id, Iterable<String> members) {
      if (!members.contains(owner)) return;
      for (final peer in members) {
        if (peer == owner || blocked.contains(peer)) continue;
        final previous = routes[peer];
        if (!routes.containsKey(peer) ||
            (previous != null && id.compareTo(previous) < 0)) {
          routes[peer] = id;
        }
      }
    }

    final groups = DriftGroupRepository(db);
    for (final row in await db.select(db.groupStates).get()) {
      final group = _value(await groups.readGroup(row.groupId));
      if (group != null && group.lifecycle == GroupLifecycle.active) {
        addRoster(group.groupId, group.activeMembers.map((m) => m.userId));
      }
    }
    final rooms = DriftRoomRepository(db);
    for (final row in await db.select(db.roomStates).get()) {
      final room = _value(await rooms.readRoom(row.roomId));
      if (room != null && room.lifecycle == RoomLifecycle.active) {
        addRoster(room.roomId, room.activeMembers.map((m) => m.userId));
      }
    }
    return routes;
  }

  @override
  Future<Result<void>> publish({
    required String ownerUserId,
    required int profileVersion,
    required ProfileKeyMaterial key,
    required ProfileDraft draft,
    required Uint8List recordHash,
  }) => _atomic(() async {
    final routes = await computeAudience(ownerUserId);
    final previous = await _key(ownerUserId);
    if (previous != null && previous.profileVersion >= profileVersion) {
      if (previous.profileVersion == profileVersion &&
          _equal(previous.keyBytes, key.bytes)) {
        return;
      }
      throw const _ProfileFailure(
        ValidationFailure(ValidationFailureKind.conflict),
      );
    }
    await db
        .into(db.profileKeys)
        .insertOnConflictUpdate(
          ProfileKeysCompanion.insert(
            ownerUserId: ownerUserId,
            profileVersion: profileVersion,
            keyBytes: key.bytes,
            grantedRoutes: Value(jsonEncode(routes)),
          ),
        );
    await db
        .into(db.ownProfileStates)
        .insertOnConflictUpdate(
          OwnProfileStatesCompanion.insert(
            singletonId: const Value(1),
            profileVersion: profileVersion,
            recordHash: recordHash,
            displayName: draft.trimmedName,
            avatarSeed: draft.avatarSeed,
          ),
        );
    await _stage(ownUserId, profileVersion, key.bytes, routes);
    for (final peer in routes.keys) {
      await _stage(peer, profileVersion, key.bytes, routes);
    }
  });

  Future<ProfileKey?> _key(String owner) => (db.select(
    db.profileKeys,
  )..where((r) => r.ownerUserId.equals(owner))).getSingleOrNull();

  @override
  Future<Result<ProfileKeyMaterial?>> receive({
    required String ownerUserId,
    required int profileVersion,
  }) async {
    try {
      final row = await _key(ownerUserId.toLowerCase());
      return Result.success(
        row != null && row.profileVersion == profileVersion
            ? ProfileKeyMaterial(row.keyBytes)
            : null,
      );
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<Result<void>> grantCurrentKeyToPeerIfEligible(String peerUserId) =>
      _reconcile(peerUserId.toLowerCase());

  Future<Result<void>> _reconcile([String? onlyPeer]) => _atomic(() async {
    final key = await _key(ownUserId);
    if (key == null) return;
    final previous = Map<String, String?>.from(
      jsonDecode(key.grantedRoutes) as Map,
    );
    final routes = await computeAudience(ownUserId);
    final updated = Map.of(previous);
    final peers = onlyPeer == null
        ? {...previous.keys, ...routes.keys}
        : {onlyPeer};
    for (final peer in peers) {
      if (!routes.containsKey(peer)) {
        updated.remove(peer);
      } else if (!previous.containsKey(peer) ||
          previous[peer] != routes[peer]) {
        await _stage(peer, key.profileVersion, key.keyBytes, routes);
        updated[peer] = routes[peer];
      }
    }
    final encoded = jsonEncode(updated);
    if (encoded != key.grantedRoutes) {
      await (db.update(db.profileKeys)
            ..where((r) => r.ownerUserId.equals(ownUserId)))
          .write(ProfileKeysCompanion(grantedRoutes: Value(encoded)));
    }
  });

  /// Reconcile on startup and after committed changes to contact trust or either roster.
  Stream<Result<void>> watchGrants() => db
      .customSelect(
        'SELECT 1',
        readsFrom: {
          db.contactEntries,
          db.blockedPeers,
          db.groupStates,
          db.roomStates,
          db.groupStateRequests,
          db.roomStateRequests,
          db.localPreferences,
          db.carriedOverConfirmations,
          db.peerVerificationClaims,
          db.secureSecrets,
          db.profileKeys,
        },
      )
      .watch()
      .asyncMap((_) => _reconcile());

  Future<void> _stage(
    String peer,
    int version,
    Uint8List key,
    Map<String, String?> routes,
  ) async {
    final own = peer == ownUserId;
    final roster = routes[peer];
    final scope = own
        ? ProfileKeyScope.own
        : roster == null
        ? ProfileKeyScope.direct
        : ProfileKeyScope.groupOrRoom;
    final record = ProfileKeyRecord(
      ownerId: protocolUuidBytes(ownUserId),
      version: version,
      key: key,
      scope: scope,
      groupOrRoomId: roster == null
          ? null
          : Uint8List.fromList([
              for (var i = 0; i < roster.length; i += 2)
                int.parse(roster.substring(i, i + 2), radix: 16),
            ]),
      audience: own ? routes.keys.map(protocolUuidBytes).toList() : const [],
    );
    final bytes = _value(await crypto.encodeProfileKeyBatch([record]));
    final event = protocolBytesToHex(_value(await protocol.generateEventId()));
    // The delivery queue sorts equal timestamps by operation ID. Scope 0 sorts first.
    await transport.stageControlInsideTransaction(
      operationId: 'profile-key:${scope.code}:$event',
      eventId: event,
      currentUserId: ownUserId,
      currentDeviceId: deviceId,
      peerUserId: peer,
      bytes: bytes,
    );
  }

  Future<bool> mayDeliver(String operationId, String peer) async {
    final work = _value(await transport.readPreparedOperation(operationId));
    if (work == null) return false;
    final record = _value(
      await crypto.decodeProfilePublish(work.openedLocalPayload),
    ).single;
    final current = await _key(ownUserId);
    if (protocolUuidString(record.ownerId) != ownUserId ||
        current == null ||
        record.version != current.profileVersion ||
        !_equal(record.key, current.keyBytes)) {
      return false;
    }
    if (peer == ownUserId) {
      if (record.scope != ProfileKeyScope.own) return false;
    } else {
      final routes = await computeAudience(ownUserId);
      final roster = routes[peer];
      if (!routes.containsKey(peer) ||
          record.scope !=
              (roster == null
                  ? ProfileKeyScope.direct
                  : ProfileKeyScope.groupOrRoom) ||
          (roster != null &&
              protocolBytesToHex(record.groupOrRoomId!) != roster)) {
        return false;
      }
    }
    return true;
  }

  Future<Result<void>> prepare(
    PendingSendPreparation pending,
    PairwiseFanoutCoordinator coordinator,
  ) async {
    try {
      final peer = pending.peerUserId;
      if (pending.localUserId != ownUserId ||
          pending.localDeviceId != deviceId ||
          !await mayDeliver(pending.operationId, peer)) {
        return transport.settleSendPreparation(pending.operationId);
      }
      return coordinator.prepareOwedSend(
        OwedSendPreparation(
          operationId: pending.operationId,
          eventId: pending.eventId,
          currentUserId: ownUserId,
          currentDeviceId: deviceId,
          peerUserId: peer,
          audienceUserIds: {peer},
        ),
        includeOwnDevices: false,
      );
    } on _ProfileFailure catch (error) {
      return Result.failure(error.failure);
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  Future<Result<void>> _atomic(Future<void> Function() action) async {
    try {
      await db.writeTransaction(action);
      return const Result.success(null);
    } on _ProfileFailure catch (error) {
      return Result.failure(error.failure);
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }
}

T _value<T>(Result<T> result) => switch (result) {
  Success(:final value) => value,
  FailureResult(:final failure) => throw _ProfileFailure(failure),
};

final class _ProfileFailure implements Exception {
  const _ProfileFailure(this.failure);
  final Failure failure;
}

bool _equal(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
