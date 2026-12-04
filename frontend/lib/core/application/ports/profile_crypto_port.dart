import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/result.dart';

abstract interface class ProfileCryptoPort implements Port {
  Future<Result<SealedAccountProfile>> sealProfile({
    required Uint8List localDevicePackage,
    required Uint8List ownerId,
    required Uint8List deviceId,
    required int version,
    required Uint8List previousHash,
    required String displayName,
    required int avatarSeed,
  });

  /// The caller supplies the authenticated live set for this owner and the
  /// max_devices_per_user value from the deployment's published limits.
  Future<Result<VerifiedAccountProfile>> openProfile({
    required Uint8List ownerId,
    required int version,
    required Uint8List key,
    required Uint8List blob,
    required List<ProfileSigner> liveSigners,
    required int maxDevicesPerUser,
  });

  Future<Result<Uint8List>> encodeProfilePublish(
    List<ProfileKeyRecord> records,
  );
  Future<Result<List<ProfileKeyRecord>>> decodeProfilePublish(
    Uint8List payload,
  );
}

extension ProfileKeyBatchEncoding on ProfileCryptoPort {
  Future<Result<Uint8List>> encodeProfileKeyBatch(
    List<ProfileKeyRecord> records,
  ) => encodeProfilePublish(records);

  Future<Result<List<ProfileKeyRecord>>> decodeProfileKeyBatch(
    Uint8List payload,
  ) => decodeProfilePublish(payload);
}
