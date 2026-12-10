import 'dart:convert';

import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/devices/domain/prekey_maintenance_model.dart';
import 'package:communication_platform/features/devices/infrastructure/drift_prekey_maintenance_store.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'enrolled identity and revision guards survive the maintenance cycle',
    () async {
      const device = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
      const user = '11111111-1111-4111-8111-111111111111';
      const deviceSecret = 'current-device-key-state-v1';
      final db = LocalDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = DriftPrekeyMaintenanceStore(db);
      await db.ensureUserAnchor(user);
      await db
          .into(db.devices)
          .insert(
            DevicesCompanion.insert(
              deviceId: device,
              userId: user,
              publicBundle: Value(Uint8List(1)),
              revocationState: 0,
              bundleVersion: const Value(1),
            ),
          );
      final identity = Uint8List.fromList(ascii.encode('CPIDV001'));
      final initial = Uint8List.fromList(ascii.encode('CPDVV001'));
      for (final (id, kind, bytes) in [
        (deviceSecret, 0, initial),
        ('account-cross-signing-state-v1', 1, identity),
      ]) {
        await db
            .into(db.secureSecrets)
            .insert(
              SecureSecretsCompanion.insert(
                secretId: id,
                kind: kind,
                wrappedCiphertextOrOpaqueHandle: bytes,
                formatVersion: 1,
              ),
            );
      }
      Future<SecureSecret> secret() => (db.select(
        db.secureSecrets,
      )..where((s) => s.secretId.equals(deviceSecret))).getSingle();
      final context =
          (await store.readContext(deviceId: device)
                  as Success<PrekeyMaintenanceContext>)
              .value;
      expect(context.opaqueIdentityState, identity);
      expect(context.opaqueDeviceState, initial);
      expect(context.stateRevision, 1);
      final migrated = Uint8List.fromList(ascii.encode('CPDVV002'));
      final pending = Uint8List.fromList([...migrated, 1]);
      final completed = Uint8List.fromList([...migrated, 2]);
      Future<Result<void>> summarize() => store.persistNativeSummary(
        deviceId: device,
        expectedStateRevision: context.stateRevision,
        nextDeviceState: migrated,
        stateChanged: true,
        bundleVersion: 1,
        currentSignedPrekeyCreatedUnixDay: 10,
        erasedSignedPrekeys: const [],
      );
      final conflict = isA<FailureResult<void>>().having(
        (r) => r.failure,
        'failure',
        isA<ValidationFailure>().having(
          (f) => f.kind,
          'kind',
          ValidationFailureKind.conflict,
        ),
      );
      expect(await summarize(), isA<Success<void>>());
      expect(await summarize(), conflict);
      expect((await secret()).formatVersion, 2);
      expect((await secret()).stateRevision, 2);

      final key = PrekeyUploadEntry.classical(
        keyId: 7,
        publicKey: Uint8List(32),
      );
      final batch = Uint8List.fromList(List.filled(16, 1));
      PrekeyMaintenancePlan planAt(int revision) => PrekeyMaintenancePlan(
        deviceId: device,
        expectedStateRevision: revision,
        preparedUnixDay: 11,
        bundleVersion: 1,
        currentSignedPrekeyCreatedUnixDay: 10,
        batchId: batch,
        pendingDeviceState: pending,
        nativeUploadProjection: Uint8List.fromList([
          ...ascii.encode('CPKUV001'),
          ...batch,
          1,
          0,
          0,
          0,
          1,
          0,
          1,
          0,
          0,
          0,
          7,
          ...key.publicKey,
          0,
          0,
        ]),
        upload: PrekeyUploadProjection(
          classicalOneTimePrekeys: [key],
          pqOneTimePrekeys: const [],
        ),
      );
      expect(await store.persistPrepared(planAt(1)), conflict);
      final plan = planAt(2);
      expect(await store.persistPrepared(plan), isA<Success<void>>());
      expect(await store.persistPrepared(plan), isA<Success<void>>());
      expect((await secret()).stateRevision, 3);
      expect((await secret()).wrappedCiphertextOrOpaqueHandle, pending);
      Future<Result<void>> complete(PrekeyMaintenancePlan candidate) =>
          store.complete(
            plan: candidate,
            confirmedCounts: const PrekeyCounts(classical: 1, postQuantum: 0),
            committed: PrekeyCommitResult(
              nextDeviceState: completed,
              bundleVersion: 1,
              currentSignedPrekeyCreatedUnixDay: 10,
            ),
          );
      expect(await complete(planAt(1)), conflict);
      expect(await complete(plan), isA<Success<void>>());
      expect(await complete(plan), conflict);
      final result = await secret();
      expect(result.stateRevision, 4);
      expect(result.formatVersion, 2);
      expect(result.wrappedCiphertextOrOpaqueHandle, completed);
      expect(await db.select(db.prekeyMaintenancePlans).get(), isEmpty);
    },
  );
}
