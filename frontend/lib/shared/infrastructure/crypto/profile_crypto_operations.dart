part of 'package:communication_platform/shared/infrastructure/crypto/crypto_core_runtime.dart';

mixin _ProfileCryptoOperations implements ProfileCryptoPort {
  Future<Result<Uint8List>> _applicationCall(int operation, Uint8List payload);

  static const _limit = ApplicationMessageProtocolV1.maximumApplicationBytes;
  static const _invalid = ValidationFailure(ValidationFailureKind.invalidInput);
  static bool _validVersion(int n) =>
      n > 0 && n <= ProfileProtocolV1.maxRevision;

  Future<Result<T>> _profileCall<T>(
    int operation,
    Uint8List input,
    String magic,
    T Function(_ApplicationReader) parse,
  ) async {
    final result = await _applicationCall(operation, input);
    return result.fold(
      onFailure: Result.failure,
      onSuccess: (bytes) {
        try {
          if (bytes.length > _limit + 8) throw const FormatException();
          final reader = _ApplicationReader(bytes)..expectMagic(magic);
          final value = parse(reader);
          if (!reader.finished) throw const FormatException();
          return Result.success(value);
        } on FormatException {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.malformedServerResponse),
          );
        }
      },
    );
  }

  @override
  Future<Result<SealedAccountProfile>> sealProfile({
    required Uint8List localDevicePackage,
    required Uint8List ownerId,
    required Uint8List deviceId,
    required int version,
    required Uint8List previousHash,
    required String displayName,
    required int avatarSeed,
  }) async {
    final name = ProfileProtocolV1.trimName(displayName);
    if (!ProfileProtocolV1.validContent(name, avatarSeed) ||
        ownerId.length != 16 ||
        deviceId.length != 16 ||
        previousHash.length != 32 ||
        !_validVersion(version) ||
        (version == 1) != previousHash.every((b) => b == 0) ||
        localDevicePackage.isEmpty ||
        localDevicePackage.length + 85 + utf8.encode(name).length > _limit) {
      return const Result.failure(_invalid);
    }
    final writer = _ApplicationWriter()
      ..bytes(ascii.encode('CPPSE001'))
      ..u32(localDevicePackage.length)
      ..bytes(localDevicePackage)
      ..bytes(ownerId)
      ..bytes(deviceId)
      ..u32(version)
      ..bytes(previousHash)
      ..u8(avatarSeed)
      ..text(name);
    return _profileCall(
      10,
      writer.takeBytes(),
      'CPPSO001',
      (r) => SealedAccountProfile(
        key: r.take(32),
        recordHash: r.take(32),
        blob: r.take(ProfileProtocolV1.bucketBytes),
      ),
    );
  }

  @override
  Future<Result<VerifiedAccountProfile>> openProfile({
    required Uint8List ownerId,
    required int version,
    required Uint8List key,
    required Uint8List blob,
    required List<ProfileSigner> liveSigners,
    required int maxDevicesPerUser,
  }) async {
    if (ownerId.length != 16 ||
        !_validVersion(version) ||
        key.length != 32 ||
        blob.length != ProfileProtocolV1.bucketBytes ||
        liveSigners.isEmpty ||
        liveSigners.length > maxDevicesPerUser ||
        1086 + 48 * liveSigners.length > _limit) {
      return const Result.failure(_invalid);
    }
    final writer = _ApplicationWriter()
      ..bytes(ascii.encode('CPPOE001'))
      ..bytes(ownerId)
      ..u32(version)
      ..bytes(key)
      ..bytes(blob)
      ..u16(liveSigners.length);
    for (final signer in liveSigners) {
      if (signer.deviceId.length != 16 || signer.signingPublic.length != 32) {
        return const Result.failure(_invalid);
      }
      writer
        ..bytes(signer.deviceId)
        ..bytes(signer.signingPublic);
    }
    return _profileCall(11, writer.takeBytes(), 'CPPOO001', (r) {
      final owner = r.take(16);
      final device = r.take(16);
      final revision = r.u32();
      final prev = r.take(32);
      final hash = r.take(32);
      final seed = r.u8();
      final name = r.text(maximumBytes: 256, maximumScalars: 64);
      if (!_sameProfileBytes(owner, ownerId) ||
          revision != version ||
          (revision == 1) != prev.every((b) => b == 0) ||
          !liveSigners.any((s) => _sameProfileBytes(s.deviceId, device)) ||
          !ProfileProtocolV1.validContent(name, seed)) {
        throw const FormatException();
      }
      return VerifiedAccountProfile(
        ownerId: owner,
        deviceId: device,
        version: revision,
        previousHash: prev,
        recordHash: hash,
        avatarSeed: seed,
        displayName: name,
      );
    });
  }

  @override
  Future<Result<Uint8List>> encodeProfilePublish(
    List<ProfileKeyRecord> records,
  ) async {
    if (records.isEmpty || records.length > ProfileProtocolV1.maxRecords) {
      return const Result.failure(_invalid);
    }
    final writer = _ApplicationWriter()
      ..bytes(ascii.encode('CPPKE001'))
      ..u16(records.length);
    var wireLength = 11;
    for (final record in records) {
      final group = record.groupOrRoomId;
      wireLength += 55 + (group?.length ?? 0) + 16 * record.audience.length;
      if (wireLength > _limit ||
          record.ownerId.length != 16 ||
          record.key.length != 32 ||
          !_validVersion(record.version) ||
          (record.scope == ProfileKeyScope.groupOrRoom) != (group != null) ||
          (group != null && group.length != 32) ||
          (record.scope != ProfileKeyScope.own &&
              (records.length != 1 || record.audience.isNotEmpty))) {
        return const Result.failure(_invalid);
      }
      writer
        ..bytes(record.ownerId)
        ..u32(record.version)
        ..bytes(record.key)
        ..u8(record.scope.code);
      if (group != null) writer.bytes(group);
      writer.u16(record.audience.length);
      for (final id in record.audience) {
        if (id.length != 16) return const Result.failure(_invalid);
        writer.bytes(id);
      }
    }
    final input = writer.takeBytes();
    return _profileCall(12, input, 'CPPKW001', (r) {
      final wire = r.take(wireLength);
      final header = _ApplicationReader(wire)..expectMagic('CPCTV001');
      if (header.u8() != 5 ||
          !_sameProfileBytes(
            Uint8List.sublistView(wire, 9),
            Uint8List.sublistView(input, 8),
          )) {
        throw const FormatException();
      }
      return wire;
    });
  }

  @override
  Future<Result<List<ProfileKeyRecord>>> decodeProfilePublish(
    Uint8List payload,
  ) async {
    if (payload.length < 11 || payload.length > _limit) {
      return const Result.failure(_invalid);
    }
    return _profileCall(13, payload, 'CPPKD001', (r) {
      final count = r.u16();
      if (count == 0 ||
          count > ProfileProtocolV1.maxRecords ||
          r.remaining < count * 55) {
        throw const FormatException();
      }
      final records = <ProfileKeyRecord>[];
      for (var i = 0; i < count; i++) {
        final owner = r.take(16);
        final version = r.u32();
        final key = r.take(32);
        final scope = switch (r.u8()) {
          0 => ProfileKeyScope.own,
          1 => ProfileKeyScope.direct,
          2 => ProfileKeyScope.groupOrRoom,
          _ => throw const FormatException(),
        };
        final group = scope == ProfileKeyScope.groupOrRoom ? r.take(32) : null;
        final n = r.u16();
        if (!_validVersion(version) ||
            r.remaining < n * 16 ||
            (scope != ProfileKeyScope.own && (count != 1 || n != 0))) {
          throw const FormatException();
        }
        records.add(
          ProfileKeyRecord(
            ownerId: owner,
            version: version,
            key: key,
            scope: scope,
            groupOrRoomId: group,
            audience: List.generate(n, (_) => r.take(16), growable: false),
          ),
        );
      }
      return records;
    });
  }
}

bool _sameProfileBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
