import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';

final class NativeProfileProtectionAdapter implements ProfileProtectionPort {
  const NativeProfileProtectionAdapter({
    required this.crypto,
    required this.transport,
    required this.maxDevicesPerUser,
  });

  final ProfileCryptoPort crypto;
  final DriftPairwiseTransportStore transport;
  final int maxDevicesPerUser;

  @override
  bool get isProductionReady => true;

  @override
  Future<Result<(ProfileCiphertext, ProfileKeyMaterial, Uint8List)>> seal({
    required ProfileDraft profile,
    required String authorUserId,
    required String authorDeviceId,
    required int revision,
    Uint8List? previousHash,
  }) async {
    final db = transport.database;
    try {
      final Uint8List resolvedPreviousHash;
      if (previousHash != null) {
        if (previousHash.length != 32 ||
            revision < 1 ||
            (revision == 1 && previousHash.any((byte) => byte != 0)) ||
            (revision > 1 && previousHash.every((byte) => byte == 0))) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.policyBlocked),
          );
        }
        resolvedPreviousHash = Uint8List.fromList(previousHash);
      } else {
        final head = await db.select(db.ownProfileStates).getSingleOrNull();
        if (revision != (head?.profileVersion ?? 0) + 1 ||
            (head != null && head.recordHash.every((byte) => byte == 0))) {
          return const Result.failure(
            SecurityFailure(SecurityFailureKind.policyBlocked),
          );
        }
        resolvedPreviousHash = head?.recordHash ?? Uint8List(32);
      }
      final package = await transport.readLocalDevicePackage();
      if (package == null) {
        return const Result.failure(
          SecurityFailure(SecurityFailureKind.policyBlocked),
        );
      }
      final sealed = await crypto.sealProfile(
        localDevicePackage: package,
        ownerId: protocolUuidBytes(authorUserId),
        deviceId: protocolUuidBytes(authorDeviceId),
        version: revision,
        previousHash: resolvedPreviousHash,
        displayName: profile.trimmedName,
        avatarSeed: profile.avatarSeed,
      );
      return sealed.fold(
        onFailure: Result.failure,
        onSuccess: (value) => Result.success((
          ProfileCiphertext(blob: value.blob, version: revision),
          ProfileKeyMaterial(value.key),
          value.recordHash,
        )),
      );
    } on FormatException {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    } on Exception {
      return const Result.failure(
        StorageFailure(StorageFailureKind.unavailable),
      );
    }
  }

  @override
  Future<Result<OpenedProfile>> open({
    required ProfileCiphertext ciphertext,
    required String ownerUserId,
    required List<ProfileSigner> liveSigners,
    required ProfileKeyMaterial key,
  }) async {
    try {
      final opened = await crypto.openProfile(
        ownerId: protocolUuidBytes(ownerUserId),
        version: ciphertext.version,
        key: key.bytes,
        blob: ciphertext.blob,
        liveSigners: liveSigners,
        maxDevicesPerUser: maxDevicesPerUser,
      );
      return opened.fold(
        onFailure: Result.failure,
        onSuccess: (value) => Result.success(
          OpenedProfile(
            draft: ProfileDraft(
              displayName: value.displayName,
              avatarSeed: value.avatarSeed,
            ),
            authorUserId: protocolUuidString(value.ownerId),
            authorDeviceId: protocolUuidString(value.deviceId),
            revision: value.version,
            recordHash: Uint8List.fromList(value.recordHash),
          ),
        ),
      );
    } on FormatException {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }
  }
}
