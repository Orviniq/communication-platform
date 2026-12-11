import 'dart:convert';

import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:drift/drift.dart';

LinkedDevice listedDevice(String id, {bool current = false}) => LinkedDevice(
  deviceId: id,
  label: current ? 'Phone' : 'Tablet',
  encryptedLabel: Uint8List.fromList([1, 2]),
  labelState: LinkedDeviceLabelState.available,
  createdDate: DateTime.utc(2026, 10, current ? 1 : 2),
  thisDevice: current,
);

PeerPublicDevice cachedDevice(String id, {int version = 1}) => PeerPublicDevice(
  deviceId: id,
  identityPublic: Uint8List(64),
  registrationId: 7,
  crossSignature: Uint8List(64),
  bundleVersion: version,
);

Future<void> seedDeviceSession(LocalDatabase db, String user, String current) =>
    db
        .into(db.accountSessions)
        .insert(
          AccountSessionsCompanion.insert(
            singletonId: const Value(1),
            userIdCiphertext: utf8.encode(user),
            deviceIdCiphertext: Value(utf8.encode(current)),
            scope: 1,
            tokenMetadataCiphertext: Uint8List(0),
            serverProfileCiphertext: Uint8List(0),
          ),
        );
