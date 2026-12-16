import 'dart:typed_data';

import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/synchronization/application/durable_sync_engine.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/held_envelope_adapters.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/held_inbound_harness.dart';
import '../../support/local_send_harness.dart';
import '../../support/volatile_pairwise_harness.dart';
import 'durable_sync_engine_test.dart'
    show
        FakeClock,
        FakeSyncRemote,
        RecordingStaleRefresh,
        VerifiedSenders,
        ZeroJitter,
        uuid;

/// The defect of the field test of 2026-10-17, end to end (ADR-093): a peer
/// this account has not verified sends three messages. They are held, not
/// lost; a verification releases them; they open in order, and each queues
/// its delivery receipt.
void main() {
  late FakeClock clock;
  late HeldInboundHarness harness;
  late FakeSyncRemote remote;

  setUp(() async {
    clock = FakeClock(DateTime.utc(2026, 10, 17, 12));
    harness = await HeldInboundHarness.open(clock);
    remote = FakeSyncRemote();
  });

  tearDown(() => harness.close());

  DurableSyncEngine engine({VerifiedSenders? trust}) => DurableSyncEngine(
    store: harness.sync,
    remote: remote,
    inspector: harness.inspector,
    staleDeviceRefresh: RecordingStaleRefresh(),
    clock: clock,
    jitter: const ZeroJitter(),
    heldSenderTrust: trust,
  );

  Future<SyncRunReport> run({VerifiedSenders? trust}) async {
    final report = await engine(trust: trust).synchronize();
    expect(report, isA<Success<SyncRunReport>>());
    return (report as Success<SyncRunReport>).value;
  }

  void serveThreeMessages() => remote.pages.add(
    DrainPage(
      envelopes: [
        SyncEnvelope(
          id: uuid(1),
          sequence: 1,
          exactCiphertext: harness.initial(1),
        ),
        SyncEnvelope(
          id: uuid(2),
          sequence: 2,
          exactCiphertext: harness.followUp(2, messageNumber: 1),
        ),
        SyncEnvelope(
          id: uuid(3),
          sequence: 3,
          exactCiphertext: harness.followUp(3, messageNumber: 2),
        ),
      ],
      hasMore: false,
      prunedThrough: 0,
    ),
  );

  Future<List<int>> openedCounters() async {
    final database = harness.device.database;
    final events = await database
        .select(database.storedApplicationEvents)
        .get();
    return [for (final event in events) event.senderCounter]..sort();
  }

  Future<int> queuedReceipts() async =>
      (await harness.device.database
              .select(harness.device.database.pendingApplicationReceipts)
              .get())
          .length;

  Uint8List controlInitial(Uint8List payload, String sender) =>
      FakeRatchetCrypto.initialEnvelope(
        sessionId: HeldInboundHarness.session,
        senderUserId: sender,
        senderDeviceId: peerDeviceId,
        senderIdentityPublic: HeldInboundHarness.peerIdentity,
        recipientDeviceId: localDeviceId,
        inner: payload,
      );

  void serve(List<Uint8List> ciphertexts) => remote.pages.add(
    DrainPage(
      envelopes: [
        for (final (index, ciphertext) in ciphertexts.indexed)
          SyncEnvelope(
            id: uuid(index + 1),
            sequence: index + 1,
            exactCiphertext: ciphertext,
          ),
      ],
      hasMore: false,
      prunedThrough: 0,
    ),
  );

  Future<Uint8List> encoded(ContactControlPayload payload) async =>
      (await harness.contactCrypto.encodeContactControl(payload)
              as Success<Uint8List>)
          .value;

  ContactEntries entry(
    String target,
    int revision,
    String author,
    bool present,
  ) => ContactEntries([
    ContactEntryRecord(
      targetUserId: protocolUuidBytes(target),
      revision: revision,
      authorDeviceId: protocolUuidBytes(author),
      present: present,
      username: present ? 'test_peer' : '',
    ),
  ]);

  BlockedPeers block(
    String target,
    int revision,
    String author,
    bool blocked,
  ) => BlockedPeers([
    BlockedPeerRecord(
      targetUserId: protocolUuidBytes(target),
      revision: revision,
      authorDeviceId: protocolUuidBytes(author),
      blocked: blocked,
    ),
  ]);

  test(
    'own contact controls commit and use revision then author bytes',
    () async {
      harness.senders.verified = true;
      final payloads = [
        await encoded(entry(peerUserId, 2, localDeviceId, true)),
        await encoded(entry(peerUserId, 2, peerDeviceId, false)),
        await encoded(entry(peerUserId, 1, peerDeviceId, true)),
        await encoded(block(peerUserId, 3, peerDeviceId, true)),
        await encoded(block(peerUserId, 3, localDeviceId, false)),
      ];
      serve([
        controlInitial(payloads.first, localUserId),
        for (var index = 1; index < payloads.length; index++)
          FakeRatchetCrypto.regularEnvelope(
            sessionId: HeldInboundHarness.session,
            messageNumber: index,
            recipientDeviceId: localDeviceId,
            inner: payloads[index],
          ),
      ]);

      expect((await run()).quarantinedEnvelopes, 0);
      expect(
        (await harness.contacts.readContactEntry(peerUserId))!.present,
        isFalse,
      );
      expect(
        (await harness.contacts.readBlockedPeer(peerUserId))!.blocked,
        isTrue,
      );
      expect(await openedCounters(), isEmpty);
      expect(await queuedReceipts(), 0);
    },
  );

  for (final own in [false, true]) {
    for (final kind in [1, 2]) {
      test(
        'kind $kind quarantines ${own ? 'a self target' : 'a peer sender'}',
        () async {
          harness.senders.verified = true;
          final target = own
              ? localUserId
              : '00000000-0000-0000-0000-000000000003';
          final payload = kind == 1
              ? entry(target, 1, peerDeviceId, true)
              : block(target, 1, peerDeviceId, true);
          serve([
            controlInitial(
              await encoded(payload),
              own ? localUserId : peerUserId,
            ),
          ]);

          expect((await run()).quarantinedEnvelopes, 1);
          expect(await harness.contacts.readAllContactEntries(), isEmpty);
          expect(await harness.contacts.readAllBlockedPeers(), isEmpty);
          final db = harness.device.database;
          expect(await db.select(db.pairwiseReplayMarkers).get(), isEmpty);
          expect(remote.acknowledgedIds.expand((ids) => ids), [uuid(1)]);
        },
      );
    }
  }

  test(
    'blocked verified direct traffic advances the session and leaves no content',
    () async {
      harness.senders.verified = true;
      await harness.contacts.setLocalBlock(
        userId: peerUserId,
        blocked: true,
        localDeviceId: localDeviceId,
        ownUserId: localUserId,
      );
      serve([
        harness.initial(1),
        harness.followUp(2, messageNumber: 1),
        FakeRatchetCrypto.regularEnvelope(
          sessionId: HeldInboundHarness.session,
          messageNumber: 2,
          recipientDeviceId: localDeviceId,
          inner: Uint8List.fromList('CPPSV001'.codeUnits),
        ),
      ]);

      expect((await run()).quarantinedEnvelopes, 0);
      final db = harness.device.database;
      expect(await db.select(db.pairwiseReplayMarkers).get(), hasLength(3));
      expect(await db.select(db.pairwiseOpenedPayloads).get(), isEmpty);
      expect(await openedCounters(), isEmpty);
      expect(await queuedReceipts(), 0);
      expect(remote.acknowledgedIds.expand((ids) => ids), [
        uuid(1),
        uuid(2),
        uuid(3),
      ]);
    },
  );

  test(
    'blocked unverified initials are held with no held-sender projection',
    () async {
      await harness.contacts.setLocalBlock(
        userId: peerUserId,
        blocked: true,
        localDeviceId: localDeviceId,
        ownUserId: localUserId,
      );
      serve([harness.initial(1)]);
      expect((await run()).heldEnvelopes, 1);
      expect(harness.crypto.accepted, 0);
      expect(await harness.sync.watchHeldSenders().first, isEmpty);
    },
  );

  test('deferred resolution precedes holding, release and one ack', () async {
    harness.senders.failure = const StorageFailure(
      StorageFailureKind.unavailable,
    );
    serveThreeMessages();
    final db = harness.device.database;
    final first = await run();
    expect(first.quarantinedEnvelopes, 0);
    expect(first.heldEnvelopes, 0);
    expect(remote.acknowledgedIds, isEmpty);
    expect(await harness.sync.watchHeldSenders().first, isEmpty);
    expect(
      await harness.sync.readEarliestHoldTime(),
      isA<Success<DateTime?>>().having((r) => r.value, 'hold', isNull),
    );
    for (final row in await db.select(db.inboxEnvelopes).get()) {
      expect(row.heldAt, isNull);
      expect(row.inspectionFailures, 0);
      expect(row.readyToAcknowledge, isFalse);
    }
    harness.senders.failure = null;
    clock.advance(const Duration(seconds: 2));
    expect((await run()).heldEnvelopes, 3);
    expect(await openedCounters(), isEmpty);
    harness.senders.verified = true;
    await run(trust: VerifiedSenders()..verified.add(peerUserId));
    expect(await openedCounters(), [1, 2, 3]);
    expect(await queuedReceipts(), 3);
    expect(remote.acknowledgedIds.expand((ids) => ids), [
      uuid(1),
      uuid(2),
      uuid(3),
    ]);
  });

  test(
    'a refused predecessor releases unrelated unknown and forged input to quarantine',
    () async {
      harness.senders.failure = const TransportFailure(
        TransportFailureKind.offline,
      );
      serve([
        harness.initial(1),
        ...List.generate(
          8,
          (i) => harness.followUp(i + 2, messageNumber: i + 1),
        ),
        FakeRatchetCrypto.regularEnvelope(
          sessionId: Uint8List(16),
          messageNumber: 1,
          recipientDeviceId: localDeviceId,
          inner: harness.message(10),
        ),
        Uint8List(1024),
      ]);
      await run();
      expect(remote.acknowledgedIds.expand((ids) => ids), [uuid(10)]);
      harness.senders.failure = const SecurityFailure(
        SecurityFailureKind.unauthenticatedInput,
      );
      clock.advance(const Duration(seconds: 2));
      expect((await run()).quarantinedEnvelopes, 9);
      // A malformed public header keeps the normal bounded native-refusal budget.
      for (var i = 2; i < 8; i++) {
        clock.advance(const Duration(seconds: 2));
        await run();
      }
      expect(remote.acknowledgedIds.expand((ids) => ids), contains(uuid(11)));
      final db = harness.device.database;
      expect(await db.select(db.inboxEnvelopes).get(), isEmpty);
      expect(await db.select(db.pairwiseReplayMarkers).get(), isEmpty);
      expect(await openedCounters(), isEmpty);
      expect(await queuedReceipts(), 0);
    },
  );

  test('three messages of an unverified sender are held, and a verification '
      'opens them in order with a receipt queued for each', () async {
    serveThreeMessages();

    final held = await run();

    expect(held.heldEnvelopes, 3);
    expect(held.quarantinedEnvelopes, 0);
    expect(remote.acknowledgedIds.expand((ids) => ids), [
      uuid(1),
      uuid(2),
      uuid(3),
    ]);
    expect(await openedCounters(), isEmpty);
    expect(await queuedReceipts(), 0);
    expect(harness.crypto.accepted, 0);

    // The safety-number page's confirmation, as the contacts application
    // reports it.
    harness.senders.verified = true;
    await SyncHeldEnvelopeRelease(
      store: () async => harness.sync,
      clock: clock,
    ).peerVerified(peerUserId);
    clock.advance(SyncHeldEnvelopeRelease.releaseDelay);

    final opened = await run();

    expect(opened.inspectedEnvelopes, 3);
    expect(opened.heldEnvelopes, 0);
    expect(await openedCounters(), [1, 2, 3]);
    expect(await queuedReceipts(), 3);
    // Opened without a second acknowledgement of any of them.
    expect(remote.acknowledgedIds.expand((ids) => ids), [
      uuid(1),
      uuid(2),
      uuid(3),
    ]);
    final rows = await harness.device.database
        .select(harness.device.database.inboxEnvelopes)
        .get();
    expect(rows.every((row) => row.heldSenderUserId == null), isTrue);
  });

  test('a release the verification never made is made by the sweep', () async {
    serveThreeMessages();
    await run();

    // The trust record is written, and the process died before it released
    // anything.
    harness.senders.verified = true;
    final trust = VerifiedSenders()..verified.add(peerUserId);

    final opened = await run(trust: trust);

    expect(opened.inspectedEnvelopes, 3);
    expect(await openedCounters(), [1, 2, 3]);
  });

  test('a sender still not verified at the release is held again, and keeps '
      'its first hold time', () async {
    serveThreeMessages();
    await run();
    final first =
        (await harness.sync.readEarliestHoldTime() as Success<DateTime?>).value;

    await harness.sync.releaseHeldEnvelopes(
      senderUserId: peerUserId,
      dueAt: clock.now(),
    );
    clock.advance(const Duration(days: 1));
    final again = await run();

    expect(again.heldEnvelopes, 3);
    expect(await openedCounters(), isEmpty);
    expect(
      (await harness.sync.readEarliestHoldTime() as Success<DateTime?>).value,
      first,
    );
    expect(remote.acknowledgedIds.expand((ids) => ids), hasLength(3));
  });

  test('the held envelope keeps its exact ciphertext', () async {
    serveThreeMessages();
    final exact = Uint8List.fromList(
      remote.pages.single.envelopes.first.exactCiphertext,
    );
    await run();

    final row = await (harness.device.database.select(
      harness.device.database.inboxEnvelopes,
    )..where((item) => item.sequence.equals(1))).getSingle();
    expect(row.envelopeCiphertext, exact);
    expect(row.processingState, InboxProcessingState.held.index);
  });
}
