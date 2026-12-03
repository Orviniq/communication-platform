import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/device_control_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/device_control_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/devices/application/ports/linked_device_ports.dart';
import 'package:communication_platform/features/devices/domain/linked_device_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart'
    hide ContactEntries, BlockedPeers;
import 'package:communication_platform/features/messaging/infrastructure/drift_application_event_projector.dart';
import 'package:communication_platform/features/pairwise/application/pairwise_fanout_coordinator.dart';
import 'package:communication_platform/features/synchronization/domain/history_transfer_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/history_transfer_coordinator.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/contact_control_harness.dart';
import '../../support/local_send_harness.dart';
import '../pairwise/pairwise_fanout_coordinator_test.dart'
    show
        FakePairwiseStore,
        FakeLiveResolver,
        FakeSelectiveClaims,
        FakeOutboundCrypto,
        FixedClock,
        context,
        session,
        live,
        uuid;

void main() {
  for (final empty in [true, false]) {
    test(
      'contact tombstones and block registers precede ${empty ? 'empty history' : 'history'} completion',
      () async {
        final db = LocalDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        const source = localDeviceId;
        final target = uuid(3);
        final store = FakePairwiseStore()
          ..contexts[target] = context(primary: session(1, 3));
        final devices = FakeLiveResolver({
          localUserId: [live(1, 17), live(1, 3), live(1, 4)],
        });
        final contactCrypto = RecordingContactCrypto();
        final controls = _TestDeviceControls();
        final coordinator = HistoryTransferCoordinator(
          database: db,
          applicationProtocol: SequentialEventIds(),
          controlCrypto: controls,
          contactCrypto: contactCrypto,
          fanout: PairwiseFanoutCoordinator(
            store: store,
            liveDevices: devices,
            claims: FakeSelectiveClaims(devices),
            crypto: FakeOutboundCrypto(),
            clock: const FixedClock(),
          ),
          local: const _Local(),
          currentUserId: localUserId,
          currentDeviceId: source,
        );
        final contacts = DriftContactRepository(db);
        final author = protocolUuidBytes(source);
        await contacts.applyContactEntryRecordsInsideTransaction([
          for (var index = 0; index < 257; index++)
            ContactEntryRecord(
              targetUserId: protocolUuidBytes(uuid(index + 100)),
              revision: 2,
              authorDeviceId: author,
              present: index != 0,
              username: index == 0 ? '' : 'stored_peer',
            ),
        ], ownUserId: localUserId);
        await contacts.setLocalBlock(
          userId: peerUserId,
          blocked: true,
          localDeviceId: source,
          ownUserId: localUserId,
        );
        await contacts.setLocalBlock(
          userId: uuid(90),
          blocked: false,
          localDeviceId: source,
          ownUserId: localUserId,
        );

        final transferId = '000000000000000000000000000000ab';
        await db
            .into(db.historyTransfers)
            .insert(
              HistoryTransfersCompanion.insert(
                transferId: transferId,
                manifestCiphertext: Uint8List(0),
                sourceDeviceId: Value(source),
                targetDeviceId: Value(target),
                direction: const Value(1),
                state: Value(HistoryTransferState.waitingForSource.index),
                sourceCompleteness: 0,
              ),
            );
        if (!empty) {
          await db.writeTransaction(
            () => DriftApplicationEventProjector(
              db,
            ).applyInsideTransaction(localMessageCommit(seed: 1, counter: 1)),
          );
        }
        final result = await coordinator.sendNextBatch(
          transferId: transferId,
          targetDeviceId: target,
          batchIndex: 0,
        );
        expect(result, isA<Success<bool>>());
        if (!(result as Success<bool>).value) {
          final finished = await coordinator.sendNextBatch(
            transferId: transferId,
            targetDeviceId: target,
            batchIndex: 1,
          );
          expect((finished as Success<bool>).value, isTrue);
        }

        final operations = store.commits
            .map((commit) => commit.operationId)
            .toList();
        expect(operations, [
          if (!empty) startsWith('history-batch:'),
          startsWith('history-snapshot:'),
          startsWith('history-snapshot:'),
          startsWith('history-snapshot:'),
          startsWith(
            empty ? 'history-unavailable:' : 'history-transfer-complete:',
          ),
        ]);
        expect(
          store.commits
              .expand((commit) => commit.targets)
              .map((item) => item.recipientDeviceId),
          everyElement(target),
        );
        expect(
          devices.batches.expand((batch) => batch),
          everyElement(localUserId),
        );
        final sections = contactCrypto.encoded.values.toList();
        final entries = sections.whereType<ContactEntries>().toList();
        expect(entries.map((batch) => batch.records.length), [256, 1]);
        expect(entries.first.records.first.present, isFalse);
        expect(entries.first.records.first.revision, 2);
        expect(entries.first.records.first.authorDeviceId, author);
        expect(
          sections.whereType<BlockedPeers>().single.records.map(
            (record) => record.blocked,
          ),
          unorderedEquals([true, false]),
        );
        expect(
          controls.encoded.last,
          empty
              ? isA<HistoryTransferUnavailableEvent>()
              : isA<HistoryTransferCompleteEvent>(),
        );
      },
    );
  }
}

final class _TestDeviceControls implements DeviceControlCryptoPort {
  @override
  Never noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected device-control call');

  final encoded = <DeviceControlEvent>[];

  @override
  Future<Result<Uint8List>> encodeDeviceControl(
    DeviceControlEvent event,
  ) async {
    encoded.add(event);
    return Result.success(
      Uint8List.fromList([...'CPDCV001'.codeUnits, encoded.length]),
    );
  }

  @override
  Future<Result<DeviceControlEvent>> decodeDeviceControl(
    Uint8List bytes,
  ) async => Result.success(encoded[bytes.last - 1]);
}

final class _Local implements LinkedDeviceLocalPort {
  const _Local();

  @override
  Future<Result<GlobalSecurityState>> readGlobalSecurityState() async =>
      const Result.success(GlobalSecurityState.normal);

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected linked device call');
}
