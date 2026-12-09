import 'dart:typed_data';

import 'package:communication_platform/core/protocol/application_message_model.dart'
    show protocolUuidString;

abstract final class ContactControlProtocolV1 {
  static const version = 1;
  static const maximumBatchRecords = 256;
  static const maximumUint32Revision = 0xffffffff;
  static const kind3NoticeLength = 140;

  static const _magic = [0x43, 0x50, 0x43, 0x54, 0x56, 0x30, 0x30, 0x31];

  static bool matches(List<int> bytes) {
    if (bytes.length < _magic.length) return false;
    for (var index = 0; index < _magic.length; index++) {
      if (bytes[index] != _magic[index]) return false;
    }
    return true;
  }
}

final class ContactControlFormatException implements Exception {
  const ContactControlFormatException();
}

sealed class ContactControlPayload {
  const ContactControlPayload();
}

final class ContactEntries extends ContactControlPayload {
  ContactEntries(List<ContactEntryRecord> records) : records = _batch(records);
  final List<ContactEntryRecord> records;
}

/// Splits a typed snapshot or migration section into wire-sized payloads.
Iterable<ContactControlPayload> contactControlBatches<T>(
  List<T> records,
  ContactControlPayload Function(List<T>) payload,
) sync* {
  const maximum = ContactControlProtocolV1.maximumBatchRecords;
  for (var start = 0; start < records.length; start += maximum) {
    final end = (start + maximum).clamp(0, records.length);
    yield payload(records.sublist(start, end));
  }
}

final class ContactEntryRecord {
  ContactEntryRecord({
    required Uint8List targetUserId,
    required this.revision,
    required Uint8List authorDeviceId,
    required this.present,
    this.username = '',
  }) : targetUserId = _id(targetUserId),
       authorDeviceId = _id(authorDeviceId) {
    _revision(revision);
    if (username.isNotEmpty && (!present || !_username.hasMatch(username))) {
      throw const ContactControlFormatException();
    }
  }

  final Uint8List targetUserId;
  final int revision;
  final Uint8List authorDeviceId;
  final bool present;
  final String username;
}

final _username = RegExp(r'^[a-z0-9_]{3,32}$');

final class BlockedPeers extends ContactControlPayload {
  BlockedPeers(List<BlockedPeerRecord> records) : records = _batch(records);
  final List<BlockedPeerRecord> records;
}

final class BlockedPeerRecord {
  BlockedPeerRecord({
    required Uint8List targetUserId,
    required this.revision,
    required Uint8List authorDeviceId,
    required this.blocked,
  }) : targetUserId = _id(targetUserId),
       authorDeviceId = _id(authorDeviceId) {
    _revision(revision);
  }

  final Uint8List targetUserId;
  final int revision;
  final Uint8List authorDeviceId;
  final bool blocked;
}

final class MasterVerificationNoticeRecord extends ContactControlPayload {
  MasterVerificationNoticeRecord({
    required Uint8List signerUserId,
    required Uint8List subjectUserId,
    required Uint8List subjectMasterPublic,
    required Uint8List signature,
    required this.replyRequested,
  }) : signerUserId = _id(signerUserId),
       subjectUserId = _id(subjectUserId),
       subjectMasterPublic = _fixed(subjectMasterPublic, 32),
       signature = _fixed(signature, 64) {
    if (_compareIds(signerUserId, subjectUserId) == 0) {
      throw const ContactControlFormatException();
    }
  }

  final Uint8List signerUserId;
  final Uint8List subjectUserId;
  final Uint8List subjectMasterPublic;
  final Uint8List signature;
  final bool replyRequested;
}

final class ProtocolNoticeRecord extends ContactControlPayload {
  ProtocolNoticeRecord(this.version) {
    if (version < 1 || version > 255) {
      throw const ContactControlFormatException();
    }
  }
  final int version;
}

final class CarriedOverConfirmations extends ContactControlPayload {
  CarriedOverConfirmations(List<CarriedOverConfirmationRecord> records)
    : records = _batch(records);
  final List<CarriedOverConfirmationRecord> records;
}

final class CarriedOverConfirmationRecord {
  CarriedOverConfirmationRecord({
    required Uint8List peerUserId,
    required Uint8List peerMasterPublic,
    required Uint8List ownMasterPublic,
  }) : peerUserId = _id(peerUserId),
       peerMasterPublic = _fixed(peerMasterPublic, 32),
       ownMasterPublic = _fixed(ownMasterPublic, 32);
  final Uint8List peerUserId;
  final Uint8List peerMasterPublic;
  final Uint8List ownMasterPublic;
}

final class PrivacySettingsRecord extends ContactControlPayload {
  PrivacySettingsRecord({
    required this.revision,
    required Uint8List authorDeviceId,
    required this.presenceAudience,
    required this.readReceipts,
  }) : authorDeviceId = _id(authorDeviceId) {
    _revision(revision);
    if (presenceAudience < 0 || presenceAudience > 2) {
      throw const ContactControlFormatException();
    }
  }
  final int revision;
  final Uint8List authorDeviceId;
  final int presenceAudience;
  final bool readReceipts;
}

int compareContactOrderKeys(
  int leftRevision,
  Uint8List leftDeviceId,
  int rightRevision,
  Uint8List rightDeviceId,
) {
  _revision(leftRevision);
  _revision(rightRevision);
  _validateId(leftDeviceId);
  _validateId(rightDeviceId);
  final revisionOrder = leftRevision.compareTo(rightRevision);
  return revisionOrder == 0
      ? _compareIds(leftDeviceId, rightDeviceId)
      : revisionOrder;
}

int _compareIds(Uint8List left, Uint8List right) {
  for (var i = 0; i < 16; i++) {
    final diff = left[i].compareTo(right[i]);
    if (diff != 0) return diff;
  }
  return 0;
}

void _revision(int value) {
  if (value < 1 || value > ContactControlProtocolV1.maximumUint32Revision) {
    throw const ContactControlFormatException();
  }
}

List<T> _batch<T>(List<T> records) {
  if (records.isEmpty ||
      records.length > ContactControlProtocolV1.maximumBatchRecords) {
    throw const ContactControlFormatException();
  }
  return List.unmodifiable(records);
}

void _validateId(Uint8List bytes) {
  if (bytes.length != 16 || bytes.every((byte) => byte == 0)) {
    throw const ContactControlFormatException();
  }
}

Uint8List _id(Uint8List bytes) {
  _validateId(bytes);
  return Uint8List.fromList(bytes).asUnmodifiableView();
}

Uint8List _fixed(Uint8List bytes, int length) {
  if (bytes.length != length) throw const ContactControlFormatException();
  return Uint8List.fromList(bytes).asUnmodifiableView();
}

final RegExp _canonicalUuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Returns [value] normalized to canonical lowercase UUID form, or null.
String? normalizeCanonicalContactUuid(String? value) {
  if (value == null || !_canonicalUuidPattern.hasMatch(value)) {
    return null;
  }
  return value.toLowerCase();
}

/// Parses a 140-byte `CPCTV001` kind-3 verification notice wire payload, or
/// returns null when its magic, kind, count, flags, or identifiers are invalid.
MasterVerificationNoticeRecord? tryParseKind3VerificationNoticeBytes(
  List<int> rawBytes,
) {
  if (rawBytes.length != ContactControlProtocolV1.kind3NoticeLength ||
      !ContactControlProtocolV1.matches(rawBytes)) {
    return null;
  }
  if (rawBytes[8] != 3 || rawBytes[9] != 0 || rawBytes[10] != 1) {
    return null;
  }
  final flags = rawBytes[139];
  if ((flags & ~0x01) != 0) {
    return null;
  }
  try {
    return MasterVerificationNoticeRecord(
      signerUserId: Uint8List.fromList(rawBytes.sublist(11, 27)),
      subjectUserId: Uint8List.fromList(rawBytes.sublist(27, 43)),
      subjectMasterPublic: Uint8List.fromList(rawBytes.sublist(43, 75)),
      signature: Uint8List.fromList(rawBytes.sublist(75, 139)),
      replyRequested: (flags & 0x01) != 0,
    );
  } on ContactControlFormatException {
    return null;
  }
}

/// Encodes [record] into its canonical 140-byte `CPCTV001` kind-3 payload.
Uint8List encodeKind3VerificationNoticeBytes(
  MasterVerificationNoticeRecord record,
) {
  final out = Uint8List(ContactControlProtocolV1.kind3NoticeLength);
  out.setRange(0, 8, ContactControlProtocolV1._magic);
  out[8] = 3;
  out[9] = 0;
  out[10] = 1;
  out.setRange(11, 27, record.signerUserId);
  out.setRange(27, 43, record.subjectUserId);
  out.setRange(43, 75, record.subjectMasterPublic);
  out.setRange(75, 139, record.signature);
  out[139] = record.replyRequested ? 1 : 0;
  return out;
}

/// Formats [bytes] as a canonical lowercase UUID if valid, or returns null.
String? tryFormatContactUuidBytes(List<int> bytes) {
  if (bytes.length != 16 || bytes.every((byte) => byte == 0)) {
    return null;
  }
  return protocolUuidString(bytes);
}
