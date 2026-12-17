import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_conversation_domain_repository.dart';
import 'package:communication_platform/features/pairwise/domain/pairwise_model.dart';
import 'package:communication_platform/features/pairwise/infrastructure/drift_pairwise_transport_store.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/features/synchronization/infrastructure/drift_sync_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/application_event_harness.dart';
import '../../support/local_send_harness.dart';
import '../../support/storage_fault_injection.dart';

/// The window local echo opens, and what a process death inside it leaves.
///
/// Before this change there was no window: one transaction both projected the
/// message and wrote its ciphertext, so a message the user could see and a
/// message with a route to the wire were the same thing. Now they are two
/// transactions, and the whole of what makes that safe is the durable request
/// between them — which is why every assertion here is made against a
/// reopened file rather than against objects the interrupted run left behind.
void main() {
  late RestartableDatabase restartable;
  late StorageFaultInjector faults;

  setUp(() async {
    restartable = await RestartableDatabase.create('cp-local-echo-');
    faults = StorageFaultInjector(restartable.database);
    await seedDeviceState(restartable.database);
  });

  tearDown(() => restartable.dispose());

  final commit = localMessageCommit(seed: 40, counter: 1);
  final eventId = protocolBytesToHex(commit.event.eventId);
  final operationId = 'application:$eventId';

  Future<void> echo(LocalDatabase database) async {
    expect(
      await DriftPairwiseTransportStore(database).commitLocalEcho(
        operationId: operationId,
        eventId: eventId,
        currentUserId: localUserId,
        currentDeviceId: localDeviceId,
        peerUserId: peerUserId,
        openedLocalPayload: commit.canonicalBytes,
        applicationEvent: commit,
      ),
      isA<Success<void>>(),
    );
  }

  Future<void> expectOwedAndVisible(LocalDatabase database) async {
    final message = await database.select(database.messages).getSingle();
    expect(message.messageId, eventId);
    expect(message.status, MessageTransportState.preparing.index);
    final owed = await database.select(database.pendingSendPreparations).get();
    expect(owed, hasLength(1));
    expect(owed.single.operationId, operationId);
    expect(owed.single.state, 0);
    expect(await database.select(database.outboxOperations).get(), isEmpty);
  }

  final chat = protocolBytesToHex(commit.event.conversationId);
  for (final sealed in [false, true]) {
    test(
      'delete stops a selected preparation or unsent seal, sealed=$sealed',
      () async {
        final db = restartable.database;
        await echo(db);
        final transport = DriftPairwiseTransportStore(db);
        final sync = DriftSyncStore(db);
        await sync.beginNextSendPreparation(now: DateTime.utc(2026));
        if (sealed) {
          expect(
            await transport.commitPreparedSend(sealedSendFor(commit)),
            isA<Success<void>>(),
          );
          // A local policy deferral increments the counter before handoff.
          await db.customStatement(
            'UPDATE outbox_operations SET attempt_state=2, attempt_count=1',
          );
        }
        expect(
          await DriftConversationDomainRepository(
            db,
          ).deleteConversationForMe(chat),
          isA<Success<void>>(),
        );
        if (!sealed) {
          expect(
            await transport.commitPreparedSend(sealedSendFor(commit)),
            isA<FailureResult<void>>(),
          );
        }
        final reopened = await restartable.restart();
        final store = DriftSyncStore(reopened);
        final batch = await store.beginNextOutboxBatch(now: DateTime.utc(2026));
        expect((batch as Success<OutboxBatch?>).value, isNull);
        expect(
          await reopened.select(reopened.pendingSendPreparations).get(),
          isEmpty,
        );
        expect(
          await reopened.select(reopened.storedApplicationEvents).get(),
          hasLength(1),
        );
        expect(
          await DriftPairwiseTransportStore(
            reopened,
          ).rearmFailedSend(operationId),
          isA<FailureResult<bool>>(),
        );
      },
    );
  }

  test(
    'delete retains uncertain bytes across restart and acceptance',
    () async {
      final db = restartable.database;
      await echo(db);
      await DriftPairwiseTransportStore(
        db,
      ).commitPreparedSend(sealedSendFor(commit));
      final store = DriftSyncStore(db);
      final now = DateTime.utc(2026);
      final first =
          (await store.beginNextOutboxBatch(now: now) as Success<OutboxBatch?>)
              .value!;
      await DriftConversationDomainRepository(db).deleteConversationForMe(chat);
      expect(
        await store.recordOutboxRetry(batch: first, retryAt: now),
        isA<Success<void>>(),
      );
      // A second deletion during backoff must distinguish this lost response
      // from a policy deferral with the same attempt count.
      expect(
        await DriftConversationDomainRepository(
          db,
        ).deleteConversationForMe(chat),
        isA<Success<void>>(),
      );
      final reopened = await restartable.restart();
      final sync = DriftSyncStore(reopened);
      final again =
          (await sync.beginNextOutboxBatch(now: now) as Success<OutboxBatch?>)
              .value!;
      expect(again.operationId, operationId);
      expect(
        await sync.recordOutboxAcceptance(
          batch: again,
          acceptance: OutboxAcceptance(accepted: 1, staleDeviceIds: {}),
          now: now,
          retryFullAt: now,
        ),
        isA<Success<void>>(),
      );
      await DriftConversationDomainRepository(
        reopened,
      ).deleteConversationForMe(chat);
      expect(
        (await reopened.select(reopened.outboxOperations).getSingle())
            .attemptState,
        OutboxAttemptState.accepted.index,
      );
      expect(
        (await sync.beginNextOutboxBatch(now: now) as Success<OutboxBatch?>)
            .value,
        isNull,
      );
      expect(
        again.targets.single.exactCiphertext,
        first.targets.single.exactCiphertext,
      );
      expect(
        (await reopened.select(reopened.conversations).getSingle()).tombstoned,
        isTrue,
      );
    },
  );

  test(
    'failed delete rolls back history, debt, versions and upload cancellation',
    () async {
      final db = restartable.database;
      await echo(db);
      var cancelled = false;
      final repo = DriftConversationDomainRepository(
        db,
        onDirectDeleted: (_, _) => cancelled = true,
      );
      await repo.saveDraft(conversationId: chat, text: 'keep');
      await faults.failOn('pending_send_preparations', InjectedWrite.delete);
      expect(
        await repo.deleteConversationForMe(chat),
        isA<FailureResult<void>>(),
      );
      expect(cancelled, isFalse);
      final reopened = await restartable.restart();
      await expectOwedAndVisible(reopened);
      final restored = await DriftConversationDomainRepository(
        reopened,
      ).watchLocalHistory(chat).first;
      expect(restored, (draft: 'keep', deleteVersion: 0, historyVersion: 0));
      expect(
        (await reopened.select(reopened.conversations).getSingle()).tombstoned,
        isFalse,
      );
    },
  );

  for (final single in [false, true]) {
    test('local hiding leaves send debt intact, single=$single', () async {
      final db = restartable.database;
      await echo(db);
      final repo = DriftConversationDomainRepository(db);
      expect(
        single
            ? await repo.deleteForMe(eventId)
            : await repo.clearHistory(chat),
        isA<Success<void>>(),
      );
      expect(
        await DriftPairwiseTransportStore(
          db,
        ).commitPreparedSend(sealedSendFor(commit)),
        isA<Success<void>>(),
      );
      final batch = await DriftSyncStore(
        db,
      ).beginNextOutboxBatch(now: DateTime.utc(2026));
      expect((batch as Success<OutboxBatch?>).value?.operationId, operationId);
      expect(
        (await repo.watchConversations(localUserId).first).single.lastMessage,
        isNull,
      );
    });
  }

  for (final initial in [true, false]) {
    test(
      'cancel a seal and send again without rolling back the chain, initial=$initial',
      () async {
        final db = restartable.database;
        final transport = DriftPairwiseTransportStore(db);
        await echo(db);
        final sealed = sealedSendFor(commit);
        final first = sealed.targets.single;
        final sid = first.sessionTransition.sessionId;
        first.exactCiphertext.setAll(0, [
          1,
          1,
          0,
          58,
          1,
          if (initial) 1 else 0,
          ...sid,
        ]);
        expect(
          await transport.commitPreparedSend(sealed),
          isA<Success<void>>(),
        );
        final repo = DriftConversationDomainRepository(db);
        final other = applicationCommit(
          eventId: sequentialId(500),
          kind: ApplicationEventKind.messageCreate,
          senderUser: localUserId,
          senderDevice: localDeviceId,
          localOrigin: true,
          counter: 2,
          conversationId: seededBytes(70, 32),
          peer: '00000000-0000-0000-0000-000000000003',
          body: MessageCreateBody(messageId: sequentialId(500), text: 'other'),
        );
        Future<void> stage(ApplicationEventCommit item) async {
          final id = protocolBytesToHex(item.event.eventId);
          expect(
            await transport.commitLocalEcho(
              operationId: 'application:$id',
              eventId: id,
              currentUserId: localUserId,
              currentDeviceId: localDeviceId,
              peerUserId: item.peerUserId!,
              openedLocalPayload: item.canonicalBytes,
              applicationEvent: item,
            ),
            isA<Success<void>>(),
          );
        }

        await stage(other);
        expect(await repo.deleteConversationForMe(chat), isA<Success<void>>());
        expect(
          (await db.select(db.pendingSendPreparations).getSingle()).eventId,
          protocolBytesToHex(other.event.eventId),
        );
        expect(
          (await repo.watchConversations(localUserId).first).single.lastMessage,
          'other',
        );
        final session = await db.select(db.pairwiseSessions).getSingleOrNull();
        if (initial) {
          expect(session, isNull);
        } else {
          expect(session!.stateVersion, 1);
          expect(
            session.opaqueCryptoStateHandle,
            first.sessionTransition.nextOpaqueState,
          );
        }
        final later = localMessageCommit(seed: 61, counter: 3, text: 'later');
        await stage(later);
        final id = protocolBytesToHex(later.event.eventId);
        final sessionId = initial ? seededBytes(19, 16) : sid;
        final next = PairwiseSendCommit(
          operationId: 'application:$id',
          eventId: id,
          currentDeviceId: localDeviceId,
          expectedDeviceStateVersion: 1,
          openedLocalPayload: later.canonicalBytes,
          targets: [
            PreparedPairwiseSendTarget(
              recipientUserId: peerUserId,
              recipientDeviceId: peerDeviceId,
              exactCiphertext: seededBytes(9, 1024)
                ..setAll(0, [
                  1,
                  1,
                  0,
                  58,
                  1,
                  if (initial) 1 else 0,
                  ...sessionId,
                ]),
              sessionTransition: PairwiseSessionTransition(
                localDeviceId: localDeviceId,
                remoteUserId: peerUserId,
                remoteDeviceId: peerDeviceId,
                sessionId: sessionId,
                nextOpaqueState: seededBytes(44, 32),
                expectedStateVersion: initial ? null : 1,
                nextStateVersion: initial ? 1 : 2,
                nextSkippedKeyCount: 0,
                disposition: PairwiseSessionDisposition.primaryBidirectional,
                repairState: PairwiseRepairState.ready,
              ),
            ),
          ],
        );
        expect(await transport.commitPreparedSend(next), isA<Success<void>>());
        final open = await restartable.restart();
        final sync = DriftSyncStore(open);
        final batch =
            (await sync.beginNextOutboxBatch(now: DateTime.utc(2026))
                    as Success<OutboxBatch?>)
                .value!;
        expect(batch.eventId, id);
        expect(
          (await open.select(open.pairwiseSessions).getSingle()).stateVersion,
          initial ? 1 : 2,
        );
        final list = await DriftConversationDomainRepository(
          open,
        ).watchConversations(localUserId).first;
        expect(list.map((c) => c.lastMessage), ['later', 'other']);
      },
    );
  }

  test('a death while sealing leaves the message owed, not stranded', () async {
    await echo(restartable.database);
    await faults.failOn('outbox_operations', InjectedWrite.insert);

    final sealed = await DriftPairwiseTransportStore(
      restartable.database,
    ).commitPreparedSend(sealedSendFor(commit));

    expect(sealed, isA<FailureResult<void>>());
    // Nothing the failed attempt touched survived it: no ciphertext, and no
    // ratchet step either, because both were in the transaction that aborted.
    expect(
      await restartable.database
          .select(restartable.database.pairwiseSessions)
          .get(),
      isEmpty,
    );

    final database = await restartable.restart();
    await expectOwedAndVisible(database);

    // And the delivery cycle asks for it again, unprompted, as the work it is.
    final owed = await DriftSyncStore(
      database,
    ).beginNextSendPreparation(now: DateTime.utc(2026));
    final work = (owed as Success<PendingSendPreparation?>).value;
    expect(work, isNotNull);
    expect(work!.operationId, operationId);
    expect(work.peerUserId, peerUserId);
    expect(work.attempt, 1);
  });

  test('a death while retiring the request leaves nothing half done', () async {
    await echo(restartable.database);
    await faults.failOn('pending_send_preparations', InjectedWrite.delete);

    final sealed = await DriftPairwiseTransportStore(
      restartable.database,
    ).commitPreparedSend(sealedSendFor(commit));

    expect(sealed, isA<FailureResult<void>>());

    final database = await restartable.restart();
    // Never both: the ciphertext went back with the request that owed it, so
    // the retry cannot queue a second copy of this message.
    await expectOwedAndVisible(database);
  });

  test(
    'the sealed commit and the retired request are one transaction',
    () async {
      await echo(restartable.database);

      expect(
        await DriftPairwiseTransportStore(
          restartable.database,
        ).commitPreparedSend(sealedSendFor(commit)),
        isA<Success<void>>(),
      );

      final database = await restartable.restart();
      expect(
        await database.select(database.pendingSendPreparations).get(),
        isEmpty,
      );
      expect(
        await database.select(database.outboxOperations).get(),
        hasLength(1),
      );
      final message = await database.select(database.messages).getSingle();
      expect(message.status, MessageTransportState.queued.index);

      // And nothing is owed any more, so the cycle stops asking.
      final owed = await DriftSyncStore(
        database,
      ).beginNextSendPreparation(now: DateTime.utc(2026));
      expect((owed as Success<PendingSendPreparation?>).value, isNull);
    },
  );

  test('a death while projecting leaves no message and no request', () async {
    await faults.failOn('messages', InjectedWrite.insert);

    final echoed = await DriftPairwiseTransportStore(restartable.database)
        .commitLocalEcho(
          operationId: operationId,
          eventId: eventId,
          currentUserId: localUserId,
          currentDeviceId: localDeviceId,
          peerUserId: peerUserId,
          openedLocalPayload: commit.canonicalBytes,
          applicationEvent: commit,
        );

    expect(echoed, isA<FailureResult<void>>());

    final database = await restartable.restart();
    // Never neither, from the other side: a request is only owed for a message
    // that exists, so a failed echo leaves nothing for the cycle to send.
    expect(await database.select(database.messages).get(), isEmpty);
    expect(
      await database.select(database.pendingSendPreparations).get(),
      isEmpty,
    );
    expect(
      await database.select(database.storedApplicationEvents).get(),
      isEmpty,
    );
    expect(
      await database.select(database.pairwiseLocalApplications).get(),
      isEmpty,
    );
  });
}
