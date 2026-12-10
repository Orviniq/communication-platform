import 'dart:convert';

import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/devices/infrastructure/drift_linked_device_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/device_projection_fixtures.dart';

void main() {
  late LocalDatabase database;
  late DriftLinkedDeviceRepository repository;

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    repository = DriftLinkedDeviceRepository(database);
  });

  tearDown(() => database.close());

  test(
    'contact refresh preserves listing fields and the native rotation version',
    () async {
      const user = '10000000-0000-4000-8000-000000000001';
      const phone = '10000000-0000-4000-8000-000000000002';
      const tablet = '10000000-0000-4000-8000-000000000003';
      const other = '10000000-0000-4000-8000-000000000004';
      final contacts = DriftContactRepository(database);
      await seedDeviceSession(database, user, phone);
      await repository.replaceOwnDevices(
        userId: user,
        etag: '"own"',
        devices: [listedDevice(phone, current: true), listedDevice(tablet)],
      );
      final current = database.update(database.devices)
        ..where((d) => d.deviceId.equals(phone));
      await current.write(
        const DevicesCompanion(
          bundleVersion: Value(4),
          lastSignedPrekeyRotationUnixDay: Value(77),
        ),
      );
      Future<List<Object>> listing() async => [
        for (final d in await repository.watchOwnDevices(user).first)
          (
            d.deviceId,
            d.thisDevice,
            d.label,
            d.createdDate,
            base64Encode(d.encryptedLabel!),
          ),
      ];
      final before = await listing();
      expect(before, hasLength(2));
      final result = await contacts.replaceDevices(user, [
        cachedDevice(phone, version: 5),
        cachedDevice(other),
      ]);
      expect(result, isA<Success<void>>());
      expect(await listing(), before);
      final row = await (database.select(
        database.devices,
      )..where((d) => d.deviceId.equals(phone))).getSingle();
      expect(row.etagCiphertext, utf8.encode('"own"'));
      expect(row.bundleVersion, 4);
      expect(row.lastSignedPrekeyRotationUnixDay, 77);
      final recipients =
          (await contacts.readDevices(user) as Success<List<PeerPublicDevice>>)
              .value;
      expect(recipients.map((d) => (d.deviceId, d.bundleVersion)), [
        (phone, 5),
        (other, 1),
      ]);
      await contacts.replaceDevices(user, []);
      expect(await listing(), before);
      expect(
        (await contacts.readDevices(user) as Success<List<PeerPublicDevice>>)
            .value,
        isEmpty,
      );
      final absent = await (database.select(
        database.devices,
      )..where((d) => d.deviceId.equals(phone))).getSingle();
      expect(absent.bundleVersion, 4);
      expect(absent.lastSignedPrekeyRotationUnixDay, 77);
      expect(absent.revocationState, 1);
    },
  );

  test(
    'authenticated source disappearance marks only receiver work no-source',
    () async {
      await database
          .into(database.historyTransfers)
          .insert(
            HistoryTransfersCompanion.insert(
              transferId: '10000000000040008000000000000001',
              manifestCiphertext: Uint8List.fromList([1]),
              sourceDeviceId: const Value(
                '10000000-0000-4000-8000-000000000001',
              ),
              targetDeviceId: const Value(
                '10000000-0000-4000-8000-000000000003',
              ),
              state: const Value(1),
              sourceCompleteness: 0,
            ),
          );
      await database
          .into(database.historyTransfers)
          .insert(
            HistoryTransfersCompanion.insert(
              transferId: '10000000000040008000000000000002',
              manifestCiphertext: Uint8List.fromList([2]),
              sourceDeviceId: const Value(
                '10000000-0000-4000-8000-000000000002',
              ),
              targetDeviceId: const Value(
                '10000000-0000-4000-8000-000000000003',
              ),
              state: const Value(2),
              sourceCompleteness: 0,
            ),
          );
      await database
          .into(database.historyTransfers)
          .insert(
            HistoryTransfersCompanion.insert(
              transferId: '10000000000040008000000000000003',
              manifestCiphertext: Uint8List.fromList([3]),
              sourceDeviceId: const Value(
                '10000000-0000-4000-8000-000000000001',
              ),
              targetDeviceId: const Value(
                '10000000-0000-4000-8000-000000000003',
              ),
              direction: const Value(1),
              state: const Value(1),
              sourceCompleteness: 0,
            ),
          );

      final result = await repository.markMissingHistorySources({
        '10000000-0000-4000-8000-000000000002',
        '10000000-0000-4000-8000-000000000003',
      });

      expect(result, isA<Success<void>>());
      final rows = await (database.select(
        database.historyTransfers,
      )..orderBy([(row) => OrderingTerm.asc(row.transferId)])).get();
      expect(rows.map((row) => row.state), [4, 2, 1]);
    },
  );
}
