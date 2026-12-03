import 'dart:typed_data';

abstract final class ProfileProtocolV1 {
  static const bucketBytes = 1024;
  static const maxRevision = 0x7fffffff;
  static const maxRecords = 256;
  static const kindProfilePublish = 5;

  static const _magic = [0x43, 0x50, 0x43, 0x54, 0x56, 0x30, 0x30, 0x31];

  static bool matches(List<int> bytes) {
    if (bytes.length < _magic.length + 1 || bytes[8] != kindProfilePublish) {
      return false;
    }
    for (var index = 0; index < _magic.length; index++) {
      if (bytes[index] != _magic[index]) return false;
    }
    return true;
  }

  // ADR-107 fixes the trim set across Dart SDKs and native platforms.
  static const _trimChars =
      r'\u0009-\u000d \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff';
  static final _edges = RegExp('^[$_trimChars]+|[$_trimChars]+\$');

  static String trimName(String value) => value.replaceAll(_edges, '');

  static bool validContent(String name, int seed) =>
      seed >= 0 &&
      seed <= 7 &&
      name.isNotEmpty &&
      name.length <= 128 &&
      trimName(name) == name &&
      name.runes.length <= 64 &&
      name.runes.every(
        (c) =>
            c > 0x1f &&
            (c < 0x7f || c > 0x9f) &&
            (c < 0xd800 || c > 0xdfff) &&
            c != 0x2028 &&
            c != 0x2029,
      );
}

final class ProfileSigner {
  const ProfileSigner({required this.deviceId, required this.signingPublic});

  final Uint8List deviceId;
  final Uint8List signingPublic;
}

final class SealedAccountProfile {
  const SealedAccountProfile({
    required this.key,
    required this.recordHash,
    required this.blob,
  });

  final Uint8List key;
  final Uint8List recordHash;
  final Uint8List blob;
}

final class VerifiedAccountProfile {
  const VerifiedAccountProfile({
    required this.ownerId,
    required this.deviceId,
    required this.version,
    required this.previousHash,
    required this.recordHash,
    required this.displayName,
    required this.avatarSeed,
  });

  final Uint8List ownerId;
  final Uint8List deviceId;
  final int version;
  final Uint8List previousHash;
  final Uint8List recordHash;
  final String displayName;
  final int avatarSeed;
}

enum ProfileKeyScope {
  own(0),
  direct(1),
  groupOrRoom(2);

  const ProfileKeyScope(this.code);
  final int code;
}

/// One record in a CPCTV001 kind-5 profile.publish batch.
final class ProfileKeyRecord {
  const ProfileKeyRecord({
    required this.ownerId,
    required this.version,
    required this.key,
    required this.scope,
    this.groupOrRoomId,
    this.audience = const [],
  });

  final Uint8List ownerId;
  final int version;
  final Uint8List key;
  final ProfileKeyScope scope;
  final Uint8List? groupOrRoomId;
  final List<Uint8List> audience;
}
