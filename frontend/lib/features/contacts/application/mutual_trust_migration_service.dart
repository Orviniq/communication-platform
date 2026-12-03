import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/application/ports/identity_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';

final class MutualTrustMigrationOutbound {
  MutualTrustMigrationOutbound({
    required this.operationId,
    required this.eventId,
    required this.peerUserId,
    required Uint8List bytes,
  }) : bytes = Uint8List.fromList(bytes).asUnmodifiableView();

  final String operationId;
  final String eventId;
  final String peerUserId;
  final Uint8List bytes;

  @override
  String toString() => 'MutualTrustMigrationOutbound(<redacted>)';
}

/// Runs the one-time §5.10 upgrade migration after §3.6 directory migration.
///
/// Computes pre-upgrade carried-over confirmations for verified peers with a
/// peer-authored direct application event, stages kind-3 verification notices
/// toward verified unblocked peers (and own other devices via pairwise fanout),
/// and stages own-device kind-1 and kind-6 batches atomically with the
/// durable preference marker [preferenceKey].
final class MutualTrustMigrationService {
  const MutualTrustMigrationService({
    this.runDirectoryMigration,
    required this.local,
    required this.crypto,
    required this.applicationProtocol,
    required this.controlCrypto,
    required this.ownUserId,
    required this.isMigrated,
    required this.hasPeerAuthoredDirectEvent,
    required this.commitAtomically,
  });

  static const String preferenceKey = 'contacts.mutual_trust_migrated.v1';

  final Future<Result<void>> Function()? runDirectoryMigration;
  final ContactLocalPort local;
  final IdentityCryptoPort crypto;
  final ApplicationProtocolPort applicationProtocol;
  final ContactControlCryptoPort controlCrypto;
  final String ownUserId;
  final Future<bool> Function() isMigrated;
  final Future<bool> Function({
    required String conversationIdHex,
    required String peerUserId,
  })
  hasPeerAuthoredDirectEvent;
  final Future<Result<void>> Function({
    required List<CarriedOverConfirmation> confirmations,
    required List<MutualTrustMigrationOutbound> outbound,
  })
  commitAtomically;

  Future<Result<void>> run() async {
    if (await isMigrated()) {
      return const Result.success(null);
    }
    if (runDirectoryMigration case final directoryMigration?) {
      final migratedDirectory = await directoryMigration();
      if (migratedDirectory case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
    }

    final localIdentityResult = await local.readLocalIdentity();
    if (localIdentityResult case FailureResult(:final failure)) {
      return Result.failure(failure);
    }
    final localIdentity =
        (localIdentityResult as Success<LocalAccountIdentity>).value;
    final normalizedOwnId = ownUserId.toLowerCase();
    if (localIdentity.userId.toLowerCase() != normalizedOwnId) {
      return const Result.failure(
        SecurityFailure(SecurityFailureKind.unauthenticatedInput),
      );
    }
    final ownUuid = _tryUuidBytes(localIdentity.userId);
    if (ownUuid == null) {
      return const Result.failure(
        ValidationFailure(ValidationFailureKind.invalidInput),
      );
    }

    final trusts = [...await local.readAllTrustRecords()]
      ..sort((left, right) => left.userId.compareTo(right.userId));
    final confirmations = <CarriedOverConfirmation>[];
    final carriedWireRecords = <CarriedOverConfirmationRecord>[];
    final outbound = <MutualTrustMigrationOutbound>[];
    var sequence = 0;

    for (final trust in trusts) {
      if (trust.state != ContactTrustState.verified) {
        continue;
      }
      final peerId = trust.userId.toLowerCase();
      if (peerId == normalizedOwnId) {
        continue;
      }
      final peerUuid = _tryUuidBytes(peerId);
      final confirmedMaster = trust.confirmedMasterPublic;
      final attestation = trust.attestation;
      if (peerUuid == null || confirmedMaster == null || attestation == null) {
        continue;
      }
      final attested = await crypto.verifyUserAttestation(
        signerUserId: ownUuid,
        signerUserSigningPublic: localIdentity.identityPackage.userSigningPub,
        peerUserId: peerUuid,
        peerMasterPublic: confirmedMaster,
        attestation: attestation,
      );
      if (attested case FailureResult()) {
        continue;
      }
      final blocked = await local.readBlockedPeer(peerId);
      if (blocked?.blocked == true) {
        continue;
      }

      final directIdResult = await applicationProtocol
          .deriveDirectConversationId(
            firstUserId: ownUuid,
            secondUserId: peerUuid,
          );
      if (directIdResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final conversationIdHex = protocolBytesToHex(
        (directIdResult as Success<Uint8List>).value,
      );
      final hasPeerDm = await hasPeerAuthoredDirectEvent(
        conversationIdHex: conversationIdHex,
        peerUserId: peerId,
      );
      if (hasPeerDm) {
        confirmations.add(
          CarriedOverConfirmation(
            peerUserId: peerId,
            peerMasterPublic: confirmedMaster,
            ownMasterPublic: localIdentity.identityPackage.masterPub,
          ),
        );
        carriedWireRecords.add(
          CarriedOverConfirmationRecord(
            peerUserId: peerUuid,
            peerMasterPublic: confirmedMaster,
            ownMasterPublic: localIdentity.identityPackage.masterPub,
          ),
        );
      }

      final noticeBytesResult = await controlCrypto.encodeContactControl(
        MasterVerificationNoticeRecord(
          signerUserId: ownUuid,
          subjectUserId: peerUuid,
          subjectMasterPublic: confirmedMaster,
          signature: attestation.signature,
          replyRequested: !hasPeerDm,
        ),
      );
      if (noticeBytesResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final eventIdResult = await applicationProtocol.generateEventId();
      if (eventIdResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final eventId = protocolBytesToHex(
        (eventIdResult as Success<Uint8List>).value,
      );
      final index = (sequence++).toString().padLeft(8, '0');
      outbound.add(
        MutualTrustMigrationOutbound(
          operationId: 'mutual-migration:0-kind3:$index:$eventId',
          eventId: eventId,
          peerUserId: peerId,
          bytes: (noticeBytesResult as Success<Uint8List>).value,
        ),
      );
    }

    final contactEntries = [
      for (final entry in await local.readAllContactEntries())
        if (protocolUuidString(entry.targetUserId) != normalizedOwnId) entry,
    ];
    for (final batch in contactControlBatches(
      contactEntries,
      ContactEntries.new,
    )) {
      final bytesResult = await controlCrypto.encodeContactControl(batch);
      if (bytesResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final eventIdResult = await applicationProtocol.generateEventId();
      if (eventIdResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final eventId = protocolBytesToHex(
        (eventIdResult as Success<Uint8List>).value,
      );
      final index = (sequence++).toString().padLeft(8, '0');
      outbound.add(
        MutualTrustMigrationOutbound(
          operationId: 'mutual-migration:1-kind1:$index:$eventId',
          eventId: eventId,
          peerUserId: normalizedOwnId,
          bytes: (bytesResult as Success<Uint8List>).value,
        ),
      );
    }

    for (final batch in contactControlBatches(
      carriedWireRecords,
      CarriedOverConfirmations.new,
    )) {
      final bytesResult = await controlCrypto.encodeContactControl(batch);
      if (bytesResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final eventIdResult = await applicationProtocol.generateEventId();
      if (eventIdResult case FailureResult(:final failure)) {
        return Result.failure(failure);
      }
      final eventId = protocolBytesToHex(
        (eventIdResult as Success<Uint8List>).value,
      );
      final index = (sequence++).toString().padLeft(8, '0');
      outbound.add(
        MutualTrustMigrationOutbound(
          operationId: 'mutual-migration:2-kind6:$index:$eventId',
          eventId: eventId,
          peerUserId: normalizedOwnId,
          bytes: (bytesResult as Success<Uint8List>).value,
        ),
      );
    }

    return commitAtomically(confirmations: confirmations, outbound: outbound);
  }

  Uint8List? _tryUuidBytes(String value) {
    final compact = value.replaceAll('-', '');
    if (compact.length != 32 ||
        !RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(compact)) {
      return null;
    }
    return Uint8List.fromList([
      for (var index = 0; index < compact.length; index += 2)
        int.parse(compact.substring(index, index + 2), radix: 16),
    ]);
  }
}
