import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_event_projector.dart';
import 'package:drift/drift.dart' show OrderingTerm, Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory temporaryDirectory;
  late File databaseFile;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'local-db-migration-',
    );
    databaseFile = File('${temporaryDirectory.path}/representative.sqlite');
    final legacy = sqlite3.open(databaseFile.path)
      ..execute('CREATE TABLE legacy_marker (value TEXT NOT NULL)')
      ..execute("INSERT INTO legacy_marker VALUES ('recoverable')")
      ..execute('PRAGMA user_version = 0');
    legacy.close();
  });

  tearDown(() async {
    if (temporaryDirectory.existsSync()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  test(
    'initial migration upgrades a representative version-zero database',
    () async {
      final database = LocalDatabase(NativeDatabase(databaseFile));

      await database.customSelect('SELECT 1').getSingle();

      expect(
        await database.customSelect('SELECT * FROM legacy_marker').get(),
        hasLength(1),
      );
      expect(
        await database
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await database.close();
    },
  );

  test(
    'version-one upgrade preserves data and adds the enrollment journal',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.customStatement(
        "INSERT INTO local_preferences "
        "(preference_key, value_ciphertext, value_version) "
        "VALUES ('preserved', X'010203', 1)",
      );
      await current.close();

      final versionOne = sqlite3.open(databaseFile.path)
        ..execute('DROP TABLE enrollment_intent')
        ..execute('DROP TABLE inbox_event_deduplication')
        ..execute('DROP TABLE stale_device_refresh_requests')
        ..execute('DROP TABLE pairwise_session_alternates')
        ..execute('DROP TABLE pairwise_replay_markers')
        ..execute('DROP TABLE pairwise_opened_payloads')
        ..execute('DROP TABLE pairwise_local_applications')
        ..execute('DROP TABLE pairwise_consumed_prekeys')
        ..execute('DROP TABLE prekey_maintenance_plans')
        ..execute('ALTER TABLE secure_secrets DROP COLUMN state_revision')
        ..execute(
          'ALTER TABLE devices DROP COLUMN last_signed_prekey_rotation_unix_day',
        )
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN remote_user_id')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN session_id')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN skipped_key_count')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN disposition')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN repair_state')
        ..execute(
          'ALTER TABLE pairwise_sessions DROP COLUMN repair_authorization',
        )
        ..execute(
          'ALTER TABLE pairwise_sessions DROP COLUMN last_authenticated_at',
        )
        ..execute('ALTER TABLE inbox_envelopes DROP COLUMN opaque_event_id')
        ..execute('ALTER TABLE inbox_envelopes DROP COLUMN dependency_class')
        ..execute('ALTER TABLE inbox_envelopes DROP COLUMN attempt_count')
        ..execute('ALTER TABLE inbox_envelopes DROP COLUMN next_attempt_at')
        ..execute('ALTER TABLE outbox_operations DROP COLUMN recipient_user_id')
        ..execute('ALTER TABLE outbox_operations DROP COLUMN next_attempt_at')
        ..execute('ALTER TABLE outbox_operations DROP COLUMN last_attempt_at')
        ..execute('ALTER TABLE outbox_operations DROP COLUMN terminal_at')
        ..execute('ALTER TABLE sync_checkpoint DROP COLUMN queue_gap_state')
        ..execute('ALTER TABLE sync_checkpoint DROP COLUMN drain_requested')
        ..execute('ALTER TABLE sync_checkpoint DROP COLUMN connection_phase')
        ..execute('ALTER TABLE sync_checkpoint DROP COLUMN reconnect_attempt')
        ..execute('ALTER TABLE sync_checkpoint DROP COLUMN reconnect_at')
        ..execute(
          'ALTER TABLE sync_checkpoint DROP COLUMN last_successful_sync_at',
        );
      _dropPieceFourteenSchema(versionOne);
      _dropPieceEighteenSchema(versionOne);
      versionOne.execute('PRAGMA user_version = 1');
      versionOne.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));
      await upgraded.customSelect('SELECT 1').getSingle();

      expect(
        await upgraded
            .customSelect(
              "SELECT preference_key FROM local_preferences "
              "WHERE preference_key = 'preserved'",
            )
            .getSingle(),
        isNotNull,
      );
      expect(
        await upgraded
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'table' "
              "AND name = 'inbox_event_deduplication'",
            )
            .getSingle(),
        isNotNull,
      );
      expect(
        await upgraded
            .customSelect(
              "SELECT name FROM sqlite_master "
              "WHERE type = 'table' AND name = 'enrollment_intent'",
            )
            .getSingle(),
        isNotNull,
      );
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  test(
    'version-three upgrade adds bounded pairwise transaction state',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.customStatement(
        "INSERT INTO pairwise_sessions "
        "(local_device_id, remote_device_id, opaque_crypto_state_handle, "
        "state_version) VALUES "
        "('00000000-0000-0000-0000-000000000001', "
        "'00000000-0000-0000-0000-000000000002', X'01', 1)",
      );
      await current.close();

      final versionThree = sqlite3.open(databaseFile.path)
        ..execute('DROP TABLE pairwise_session_alternates')
        ..execute('DROP TABLE pairwise_replay_markers')
        ..execute('DROP TABLE pairwise_opened_payloads')
        ..execute('DROP TABLE pairwise_local_applications')
        ..execute('DROP TABLE pairwise_consumed_prekeys')
        ..execute('DROP TABLE prekey_maintenance_plans')
        ..execute('ALTER TABLE secure_secrets DROP COLUMN state_revision')
        ..execute(
          'ALTER TABLE devices DROP COLUMN last_signed_prekey_rotation_unix_day',
        )
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN remote_user_id')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN session_id')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN skipped_key_count')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN disposition')
        ..execute('ALTER TABLE pairwise_sessions DROP COLUMN repair_state')
        ..execute(
          'ALTER TABLE pairwise_sessions DROP COLUMN repair_authorization',
        )
        ..execute(
          'ALTER TABLE pairwise_sessions DROP COLUMN last_authenticated_at',
        );
      _dropPieceFourteenSchema(versionThree);
      _dropPieceEighteenSchema(versionThree);
      versionThree.execute('PRAGMA user_version = 3');
      versionThree.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));
      await upgraded.customSelect('SELECT 1').getSingle();

      final legacy = await upgraded
          .customSelect(
            'SELECT session_id, skipped_key_count, repair_state '
            'FROM pairwise_sessions',
          )
          .getSingle();
      expect(legacy.data['session_id'], isNull);
      expect(legacy.read<int>('skipped_key_count'), 0);
      expect(legacy.read<int>('repair_state'), 0);
      for (final table in const [
        'pairwise_session_alternates',
        'pairwise_replay_markers',
        'pairwise_opened_payloads',
        'pairwise_local_applications',
        'pairwise_consumed_prekeys',
        'prekey_maintenance_plans',
      ]) {
        expect(
          await upgraded
              .customSelect(
                "SELECT name FROM sqlite_master WHERE type = 'table' "
                "AND name = '$table'",
              )
              .getSingle(),
          isNotNull,
        );
      }
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  test(
    'failed migration rolls back and leaves the old database recoverable',
    () async {
      final database = LocalDatabase(
        NativeDatabase(databaseFile),
        migrationHooks: _FailAfterSchemaCreation(),
      );

      await expectLater(
        database.customSelect('SELECT 1').getSingle(),
        throwsA(anything),
      );
      await database.close();

      final recovered = sqlite3.open(databaseFile.path);
      final marker = recovered
          .select('SELECT value FROM legacy_marker')
          .single['value'];
      final newTables = recovered.select(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'messages'",
      );
      final version = recovered
          .select('PRAGMA user_version')
          .single['user_version'];
      recovered.close();

      expect(marker, 'recoverable');
      expect(newTables, isEmpty);
      expect(version, 0);
    },
  );

  test('upgrade restores stranded DMs once and preserves local decisions', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();
    final old = sqlite3.open(databaseFile.path);
    for (final (id, kind) in [
      ('read', 0),
      ('unread', 0),
      ('gone', 0),
      ('group', 1),
      ('saved', 2),
    ]) {
      old.execute(
        "INSERT INTO conversations (conversation_id, kind, list_projection_ciphertext, sort_key, tombstoned, unread_count) VALUES (?, ?, X'01', 9, 1, 0)",
        [id, kind],
      );
      old.execute(
        "INSERT INTO messages (message_id,conversation_id,current_event_id,projection_ciphertext,status,revision,created_at,unread,alerted,delivered_receipt_sent,deleted_for_me,ordering_ms) VALUES (?,?,'event',X'02',0,0,0,?,?,1,?,8)",
        [
          id,
          id,
          id == 'unread' ? 1 : 0,
          id == 'read' ? 1 : 0,
          id == 'gone' ? 1 : 0,
        ],
      );
    }
    for (final column in ['history_version', 'delete_version']) {
      if (old
          .select('PRAGMA table_info(conversations)')
          .any((r) => r['name'] == column)) {
        old.execute('ALTER TABLE conversations DROP COLUMN $column');
      }
    }
    old
      ..execute('DROP INDEX messages_conversation_ordering')
      ..execute(
        'CREATE INDEX messages_conversation_ordering ON messages (conversation_id, ordering_ms, ordering_event_id, message_id)',
      )
      ..execute('PRAGMA user_version = 32')
      ..close();
    final failed = LocalDatabase(
      NativeDatabase(databaseFile),
      migrationHooks: _FailAfterSchemaCreation(),
    );
    await expectLater(
      failed.customSelect('SELECT 1').getSingle(),
      throwsA(anything),
    );
    await failed.close();
    final check = sqlite3.open(databaseFile.path);
    expect(check.select('PRAGMA user_version').single['user_version'], 32);
    expect(
      check.select('SELECT 1 FROM conversations WHERE NOT tombstoned'),
      isEmpty,
    );
    check.close();
    for (var pass = 0; pass < 2; pass++) {
      final upgraded = LocalDatabase(NativeDatabase(databaseFile));
      try {
        final index = await upgraded
            .customSelect('PRAGMA index_info(messages_conversation_ordering)')
            .get();
        expect(index.map((row) => row.read<String>('name')), [
          'conversation_id',
          'deleted_for_me',
          'ordering_ms',
          'ordering_event_id',
          'message_id',
        ]);
        final chats = await upgraded.select(upgraded.conversations).get();
        expect(
          chats.where((c) => !c.tombstoned).map((c) => c.conversationId),
          unorderedEquals(['read', 'unread']),
        );
        expect(
          chats.singleWhere((c) => c.conversationId == 'unread').unreadCount,
          1,
        );
        expect(
          chats.singleWhere((c) => c.conversationId == 'read').unreadCount,
          0,
        );
        expect(
          chats
              .singleWhere((c) => c.conversationId == 'gone')
              .listProjectionCiphertext,
          isEmpty,
        );
        final rows = await upgraded.select(upgraded.messages).get();
        expect(rows.singleWhere((m) => m.messageId == 'read').alerted, isTrue);
        expect(rows.every((m) => m.deliveredReceiptSent), isTrue);
        expect(
          await upgraded.select(upgraded.pendingApplicationReceipts).get(),
          isEmpty,
        );
        expect(
          await upgraded.select(upgraded.pendingSendPreparations).get(),
          isEmpty,
        );
      } finally {
        await upgraded.close();
      }
    }
  });

  test('schema 32 indexes queued copies atomically without changing retries', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();
    const indexes = [
      'inbox_pending_session',
      'outbox_session_start',
      'outbox_verification_notice',
    ];
    final old = sqlite3.open(databaseFile.path);
    for (final name in indexes) {
      old.execute('DROP INDEX $name');
    }
    final bytes = Uint8List(4096)..setAll(0, [1, 1, 6, 0, 1, 7]);
    old
      ..execute(
        "INSERT INTO inbox_envelopes (envelope_id,sequence,envelope_ciphertext,processing_state,next_attempt_at) VALUES ('e',1,?,0,123)",
        [bytes],
      )
      ..execute(
        "INSERT INTO outbox_operations (operation_id,event_id,recipient_device_id,batch_index,exact_recipient_ciphertext,attempt_state,next_attempt_at) VALUES ('verify-notice:n','n','device',0,?,2,456)",
        [bytes],
      )
      ..execute('PRAGMA user_version = 31')
      ..close();
    final failed = LocalDatabase(
      NativeDatabase(databaseFile),
      migrationHooks: _FailAfterSchemaCreation(),
    );
    await expectLater(
      failed.customSelect('SELECT 1').getSingle(),
      throwsA(anything),
    );
    await failed.close();
    final restored = sqlite3.open(databaseFile.path);
    expect(restored.select('PRAGMA user_version').single['user_version'], 31);
    for (final name in indexes) {
      expect(
        restored.select('SELECT 1 FROM sqlite_master WHERE name=?', [name]),
        isEmpty,
      );
    }
    restored.close();
    final upgraded = LocalDatabase(NativeDatabase(databaseFile));
    addTearDown(upgraded.close);
    final inbox = await upgraded.select(upgraded.inboxEnvelopes).getSingle();
    final outbox = await upgraded.select(upgraded.outboxOperations).getSingle();
    expect(inbox.envelopeCiphertext, bytes);
    expect(outbox.exactRecipientCiphertext, bytes);
    expect(inbox.nextAttemptAt!.millisecondsSinceEpoch, 123000);
    expect(outbox.nextAttemptAt!.millisecondsSinceEpoch, 456000);
    expect(outbox.attemptState, 2);
    for (final (name, query) in [
      (
        indexes[0],
        "SELECT sequence FROM inbox_envelopes WHERE processing_state IN (0, 1) AND substr(envelope_ciphertext,7,16)=zeroblob(16) AND sequence<2",
      ),
      (
        indexes[1],
        "SELECT 1 FROM outbox_operations WHERE recipient_device_id='device' AND attempt_state<>3 AND ${PairwiseQueueSql.initial('exact_recipient_ciphertext')} AND substr(exact_recipient_ciphertext,7,16)=zeroblob(16)",
      ),
      (
        indexes[2],
        "SELECT 1 FROM outbox_operations WHERE recipient_device_id='device' AND attempt_state IN (0,1,2) AND ${PairwiseQueueSql.notice('operation_id')}",
      ),
    ]) {
      final plan = await upgraded
          .customSelect('EXPLAIN QUERY PLAN $query')
          .get();
      expect(
        plan.map((r) => r.read<String>('detail')),
        contains(contains(name)),
      );
    }
  });

  test('version-five upgrade adds piece-fifteen local flags safely', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.customStatement(
      "INSERT INTO conversations "
      "(conversation_id, kind, list_projection_ciphertext, sort_key) "
      "VALUES ('conversation', 0, X'01', 1)",
    );
    await current.customStatement(
      "INSERT INTO messages "
      "(message_id, conversation_id, current_event_id, "
      "projection_ciphertext, status, revision, created_at) "
      "VALUES ('message', 'conversation', 'event', X'01', 0, 0, 0)",
    );
    await current.close();

    final versionFive = sqlite3.open(databaseFile.path)
      ..execute('ALTER TABLE conversations DROP COLUMN pinned')
      ..execute('ALTER TABLE messages DROP COLUMN starred');
    _dropPieceEighteenSchema(versionFive);
    versionFive.execute('PRAGMA user_version = 5');
    versionFive.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));
    final row = await upgraded
        .customSelect(
          "SELECT starred FROM messages WHERE message_id = 'message'",
        )
        .getSingle();
    expect(row.read<int>('starred'), 0);
    final conversation = await upgraded
        .customSelect(
          "SELECT pinned FROM conversations "
          "WHERE conversation_id = 'conversation'",
        )
        .getSingle();
    expect(conversation.read<int>('pinned'), 0);
    await upgraded.close();
  });

  test(
    'version-eight upgrade preserves data and adds no KeyPackage table',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.customStatement(
        "INSERT INTO local_preferences "
        "(preference_key, value_ciphertext, value_version) "
        "VALUES ('piece-19-preserved', X'09', 1)",
      );
      await current.close();

      // Schema 9 added only the KeyPackage maintenance table, and this build no
      // longer creates it, so nothing has to be taken away before the database
      // is stamped back to 8.
      final versionEight = sqlite3.open(databaseFile.path)
        ..execute('PRAGMA user_version = 8');
      versionEight.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));
      await upgraded.customSelect('SELECT 1').getSingle();

      expect(
        await upgraded
            .customSelect(
              "SELECT preference_key FROM local_preferences "
              "WHERE preference_key = 'piece-19-preserved'",
            )
            .getSingle(),
        isNotNull,
      );
      expect(
        await upgraded
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'table' "
              "AND name = 'mls_key_package_maintenance_states'",
            )
            .get(),
        isEmpty,
      );
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  // Schema 12 adds the durable one-shot alert marker. An upgrade must leave
  // every existing message unalerted rather than alerted: a marker fabricated
  // as spent would silence the first message an upgraded install receives,
  // while an unspent marker on an old message costs at most one alert saying
  // something is waiting, which is true.
  test('version-eleven upgrade adds an unspent alert marker', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    final versionEleven = sqlite3.open(databaseFile.path)
      ..execute('ALTER TABLE messages DROP COLUMN alerted')
      ..execute(
        'INSERT INTO conversations (conversation_id, kind, '
        'list_projection_ciphertext, sort_key) VALUES (?, ?, ?, ?)',
        <Object?>[
          'conversation-v11',
          0,
          Uint8List.fromList(const [1]),
          0,
        ],
      )
      ..execute(
        'INSERT INTO messages (message_id, conversation_id, current_event_id, '
        'projection_ciphertext, status, revision, created_at, unread) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          'message-v11',
          'conversation-v11',
          'event-v11',
          Uint8List.fromList(const [2]),
          4,
          0,
          0,
          1,
        ],
      )
      ..execute('PRAGMA user_version = 11');
    versionEleven.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));
    final row = await upgraded
        .customSelect("SELECT * FROM messages WHERE message_id = 'message-v11'")
        .getSingle();

    expect(row.read<int>('alerted'), 0);
    expect(
      row.read<int>('unread'),
      1,
      reason: 'the upgrade adds a column and rewrites no projection',
    );
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test(
    'version-fifteen upgrade adds the owed-send queue and nothing else',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.close();

      final versionFifteen = sqlite3.open(databaseFile.path)
        ..execute('DROP TABLE pending_send_preparations')
        ..execute(
          'INSERT INTO conversations (conversation_id, kind, '
          'list_projection_ciphertext, sort_key, tombstoned, pinned, '
          'unread_count) VALUES (?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            'conversation-v15',
            0,
            Uint8List.fromList(const [1]),
            0,
            0,
            0,
            0,
          ],
        )
        ..execute(
          'INSERT INTO messages (message_id, conversation_id, current_event_id, '
          'projection_ciphertext, status, revision, created_at, unread) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            'message-v15',
            'conversation-v15',
            'event-v15',
            Uint8List.fromList(const [2]),
            3,
            0,
            0,
            0,
          ],
        )
        ..execute('PRAGMA user_version = 15');
      versionFifteen.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));

      expect(
        await upgraded.select(upgraded.pendingSendPreparations).get(),
        isEmpty,
      );
      final message = await upgraded
          .customSelect(
            "SELECT * FROM messages WHERE message_id = 'message-v15'",
          )
          .getSingle();
      // Nothing is back-filled and nothing is repaired: every message already on
      // a device either has its outbox rows or has reached a terminal state, so
      // there is no send this table would have been holding.
      expect(message.read<int>('status'), 3);
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  test(
    'version-sixteen upgrade indexes a populated database without moving a row',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.close();

      final versionSixteen = sqlite3.open(databaseFile.path);
      _dropPhaseTwoIndexes(versionSixteen);
      versionSixteen
        ..execute(
          'INSERT INTO conversations (conversation_id, kind, '
          'list_projection_ciphertext, sort_key, tombstoned, pinned, '
          'unread_count) VALUES (?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            'conversation-v16',
            0,
            Uint8List.fromList(const [1]),
            42,
            0,
            0,
            1,
          ],
        )
        ..execute('PRAGMA user_version = 16');
      for (var index = 0; index < 64; index += 1) {
        versionSixteen
          ..execute(
            'INSERT INTO messages (message_id, conversation_id, '
            'current_event_id, projection_ciphertext, status, revision, '
            'created_at, ordering_ms, ordering_event_id, pinned, unread) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            <Object?>[
              'message-v16-$index',
              'conversation-v16',
              'event-v16-$index',
              Uint8List.fromList(const [2]),
              3,
              0,
              index,
              1700000000000 + index,
              'event-v16-$index',
              index == 7 ? 1 : 0,
              index == 63 ? 1 : 0,
            ],
          )
          ..execute(
            'INSERT INTO attachments (attachment_id, message_id, '
            'encrypted_descriptor, transfer_state) VALUES (?, ?, ?, ?)',
            <Object?>[
              'attachment-v16-$index',
              'message-v16-$index',
              Uint8List.fromList(const [3]),
              0,
            ],
          );
      }
      versionSixteen.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));
      await upgraded.customSelect('SELECT 1').getSingle();

      // Every index this schema declares now exists, by name, on the table it
      // names. `CREATE INDEX` is the whole of the upgrade: no table is dropped,
      // re-keyed or rewritten.
      final indexes = await upgraded
          .customSelect(
            "SELECT name, tbl_name FROM sqlite_master WHERE type = 'index' "
            "AND name NOT LIKE 'sqlite_autoindex%'",
          )
          .map(
            (row) =>
                '${row.read<String>('name')} on ${row.read<String>('tbl_name')}',
          )
          .get();
      expect(indexes, <String>{
        'messages_conversation_ordering on messages',
        'messages_pinned_by_conversation on messages',
        'messages_unread_by_conversation on messages',
        'application_events_conversation_apply_state on application_events',
        'application_events_sender_counter on application_events',
        'attachments_by_message on attachments',
        'outbox_operations_by_event on outbox_operations',
        'inbox_pending_session on inbox_envelopes',
        'outbox_session_start on outbox_operations',
        'outbox_verification_notice on outbox_operations',
        // The held envelopes' partial indexes, which the schema-25 step adds
        // on the way up (ADR-093 D11).
        'inbox_envelopes_held_by_sender on inbox_envelopes',
        'inbox_envelopes_held_by_session on inbox_envelopes',
      });

      // And every row is exactly the row it was.
      final messages = await upgraded
          .customSelect(
            "SELECT * FROM messages WHERE conversation_id = 'conversation-v16' "
            'ORDER BY ordering_ms ASC',
          )
          .get();
      expect(messages, hasLength(64));
      expect(messages.first.read<String>('message_id'), 'message-v16-0');
      expect(messages.last.read<int>('unread'), 1);
      expect(
        messages
            .where((row) => row.read<int>('pinned') == 1)
            .single
            .read<String>('message_id'),
        'message-v16-7',
      );
      expect(
        await upgraded
            .customSelect('SELECT COUNT(*) AS total FROM attachments')
            .map((row) => row.read<int>('total'))
            .getSingle(),
        64,
      );
      expect(
        await upgraded
            .customSelect(
              "SELECT sort_key FROM conversations "
              "WHERE conversation_id = 'conversation-v16'",
            )
            .map((row) => row.read<int>('sort_key'))
            .getSingle(),
        42,
      );
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      // Idempotent, because the declaration carries `IF NOT EXISTS`: a
      // database that already holds these indexes re-runs the step cleanly.
      expect(
        await upgraded.customSelect('PRAGMA quick_check').getSingle(),
        isNotNull,
      );
      await upgraded.close();
    },
  );

  test(
    'version-seventeen upgrade indexes the history a device already holds',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.close();

      final versionSeventeen = sqlite3.open(databaseFile.path);
      _dropPhaseThreeSchema(versionSeventeen);
      versionSeventeen
        ..execute(
          'INSERT INTO conversations (conversation_id, kind, '
          'list_projection_ciphertext, sort_key, tombstoned, pinned, '
          'peer_user_id, unread_count) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            _conversationV17,
            0,
            Uint8List.fromList(const [1]),
            1700000000002,
            0,
            0,
            _peerV17,
            0,
          ],
        )
        ..execute('PRAGMA user_version = 17');
      for (var index = 0; index < 3; index += 1) {
        final messageId = _messageV17(index);
        versionSeventeen
          ..execute(
            'INSERT INTO messages (message_id, conversation_id, '
            'current_event_id, projection_ciphertext, status, revision, '
            'created_at, sender_user_id, sender_device_id, ordering_ms, '
            'ordering_event_id, delivered_receipt_sent) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            <Object?>[
              messageId,
              _conversationV17,
              messageId,
              Uint8List.fromList('old $index'.codeUnits),
              5,
              0,
              1700000000,
              _peerV17,
              _peerDeviceV17,
              1700000000000 + index,
              messageId,
              1,
            ],
          )
          // The create, whose message id lives inside the projected body and
          // nowhere else. This is the row the back-fill has to decode: without
          // it, an edit arriving after the upgrade would fold the edit alone
          // and find no message to edit.
          ..execute(
            'INSERT INTO application_events (event_id, conversation_id, kind, '
            'sender_user_id, sender_device_id, sender_counter, created_ms, '
            'ordering_ms, canonical_event, body_projection, apply_state, '
            'local_origin, local_device_id) '
            'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
            <Object?>[
              messageId,
              _conversationV17,
              1,
              _peerV17,
              _peerDeviceV17,
              index + 1,
              1700000000000 + index,
              1700000000000 + index,
              Uint8List.fromList(const [9]),
              Uint8List.fromList(
                utf8.encode(
                  jsonEncode(<String, Object?>{
                    'message_id': messageId,
                    'text': 'old $index',
                    'content_type': 0,
                    'attachments': <Object?>[],
                    'reply_to': null,
                    'quote': null,
                    'references': <Object?>[],
                  }),
                ),
              ),
              0,
              0,
              '',
            ],
          );
      }
      // A pin, whose target is already a column, and a receipt naming all
      // three, whose targets are a list. The two shapes the back-fill has to
      // recognise, and the one kind it can read straight out of SQL.
      versionSeventeen
        ..execute(
          'INSERT INTO application_events (event_id, conversation_id, kind, '
          'sender_user_id, sender_device_id, sender_counter, created_ms, '
          'ordering_ms, canonical_event, body_projection, apply_state, '
          'target_message_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            'pin-v17',
            _conversationV17,
            5,
            _peerV17,
            _peerDeviceV17,
            4,
            1700000000010,
            1700000000010,
            Uint8List.fromList(const [9]),
            Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'target': _messageV17(0),
                  'pinned': true,
                  'references': <Object?>[_messageV17(0)],
                }),
              ),
            ),
            0,
            _messageV17(0),
          ],
        )
        ..execute(
          'INSERT INTO application_events (event_id, conversation_id, kind, '
          'sender_user_id, sender_device_id, sender_counter, created_ms, '
          'ordering_ms, canonical_event, body_projection, apply_state) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            'receipt-v17',
            _conversationV17,
            7,
            _localV17,
            _localDeviceV17,
            1,
            1700000000011,
            1700000000011,
            Uint8List.fromList(const [9]),
            Uint8List.fromList(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'message_ids': [
                    for (var index = 0; index < 3; index += 1)
                      _messageV17(index),
                  ],
                  'references': [
                    for (var index = 0; index < 3; index += 1)
                      _messageV17(index),
                  ],
                }),
              ),
            ),
            0,
          ],
        );
      versionSeventeen.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));
      await upgraded.customSelect('SELECT 1').getSingle();

      // Every stored event now has its targets beside it: one per create, one
      // for the pin, three for the receipt.
      final targets = await upgraded
          .customSelect(
            'SELECT message_id, event_id FROM application_event_targets '
            'ORDER BY event_id, message_id',
          )
          .map(
            (row) =>
                '${row.read<String>('event_id')} -> '
                '${row.read<String>('message_id')}',
          )
          .get();
      expect(targets, <String>{
        for (var index = 0; index < 3; index += 1)
          '${_messageV17(index)} -> ${_messageV17(index)}',
        'pin-v17 -> ${_messageV17(0)}',
        for (var index = 0; index < 3; index += 1)
          'receipt-v17 -> ${_messageV17(index)}',
      });
      expect(
        await upgraded
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'index' "
              "AND name = 'messages_unread_by_conversation'",
            )
            .get(),
        hasLength(1),
      );

      // And nothing else moved. The step adds a table and an index; it rewrites
      // no row and it does not project.
      final messages = await upgraded
          .customSelect('SELECT * FROM messages ORDER BY ordering_ms ASC')
          .get();
      expect(messages, hasLength(3));
      expect(
        messages.first.read<Uint8List>('projection_ciphertext'),
        Uint8List.fromList('old 0'.codeUnits),
      );
      expect(messages.first.read<int>('status'), 5);
      expect(messages.every((row) => row.read<int>('pinned') == 0), isTrue);
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      expect(
        await upgraded.customSelect('PRAGMA quick_check').getSingle(),
        isNotNull,
      );

      // The point of the back-fill, end to end: an edit arriving after the
      // upgrade folds against a create this device stored before it. Without
      // the index rows the fold would see the edit alone, find no message to
      // edit, and quietly drop it.
      await upgraded.writeTransaction(
        () => DriftApplicationEventProjector(upgraded).applyInsideTransaction(
          ApplicationEventCommit(
            event: ApplicationEventRecord(
              version: ApplicationMessageProtocolV1.version,
              eventId: _bytesV17('11111111111111111111111111111111'),
              conversationId: _bytesV17(_conversationV17),
              kindValue: ApplicationEventKind.messageEdit.wireValue,
              senderUserId: protocolUuidBytes(_peerV17),
              senderDeviceId: protocolUuidBytes(_peerDeviceV17),
              senderCounter: 5,
              createdMs: 1700000000020,
              references: [_bytesV17(_messageV17(0))],
              body: MessageEditBody(
                targetMessageId: _bytesV17(_messageV17(0)),
                replacementText: 'edited after the upgrade',
                revision: 2,
              ),
            ),
            canonicalBytes: Uint8List.fromList(const [7, 7, 7]),
            currentUserId: _localV17,
            currentDeviceId: _localDeviceV17,
            conversationKind: 0,
            peerUserId: _peerV17,
            localOrigin: false,
            authenticatedAt: DateTime.fromMillisecondsSinceEpoch(
              1700000100000,
              isUtc: true,
            ),
          ),
        ),
      );
      final edited = await upgraded
          .customSelect(
            'SELECT projection_ciphertext, pinned FROM messages '
            'WHERE message_id = ?',
            variables: [Variable<String>(_messageV17(0))],
          )
          .getSingle();
      expect(
        utf8.decode(edited.read<Uint8List>('projection_ciphertext')),
        'edited after the upgrade',
      );
      // And the pin stored before the upgrade came back with it, which is the
      // whole fact set for that message and not only the event just applied.
      expect(edited.read<int>('pinned'), 1);

      await upgraded.close();
    },
  );

  test('version-eighteen upgrade drops the activity day it stored', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    // A device at 18 has the column, because every build up to this one
    // created it. This build does not, so it has to be put back before the
    // step has anything to drop.
    final versionEighteen = sqlite3.open(databaseFile.path)
      ..execute('ALTER TABLE devices ADD COLUMN last_active_date TEXT NULL')
      ..execute(
        'INSERT INTO users (user_id, activated, '
        'directory_entry_ciphertext, local_state) VALUES (?, ?, ?, ?)',
        <Object?>[
          _userV19,
          1,
          Uint8List.fromList(const [1]),
          0,
        ],
      )
      ..execute(
        'INSERT INTO devices (device_id, user_id, public_bundle, '
        'revocation_state, created_date, last_active_date, is_current_device, '
        'owner_listing) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          _deviceV19,
          _userV19,
          Uint8List.fromList(const [2]),
          0,
          '2026-08-01',
          '2026-09-02',
          1,
          1,
        ],
      )
      ..execute('PRAGMA user_version = 18');
    versionEighteen.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));

    final columns = await upgraded
        .customSelect('PRAGMA table_info("devices")')
        .map((row) => row.read<String>('name'))
        .get();
    expect(columns, isNot(contains('last_active_date')));
    // The rest of the row is untouched: the drop is one column, not a rewrite
    // of what identifies a device.
    final device = await upgraded
        .customSelect(
          'SELECT * FROM devices WHERE device_id = ?',
          variables: [Variable<String>(_deviceV19)],
        )
        .getSingle();
    expect(device.read<String>('created_date'), '2026-08-01');
    expect(device.read<int>('is_current_device'), 1);
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test('the drop tolerates a database that never had the column', () async {
    // A development build that already took this change and was then stamped
    // back reaches the step with nothing to drop. `createAll` no longer makes
    // the column, so this is the shape the check exists for, and an upgrade
    // that failed here would leave the application unable to open its storage.
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    final stampedBack = sqlite3.open(databaseFile.path)
      ..execute('PRAGMA user_version = 18');
    stampedBack.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));

    final columns = await upgraded
        .customSelect('PRAGMA table_info("devices")')
        .map((row) => row.read<String>('name'))
        .get();
    expect(columns, isNot(contains('last_active_date')));
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test(
    'version-nineteen upgrade drops the KeyPackage maintenance table',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.customStatement(
        "INSERT INTO local_preferences "
        "(preference_key, value_ciphertext, value_version) "
        "VALUES ('schema-20-preserved', X'14', 1)",
      );
      await current.close();

      // A closed-beta device at 19 has the table and may hold a row in it.
      // This build no longer creates it, so it is put back the way schema 9
      // made it before the step has anything to drop.
      final versionNineteen = sqlite3.open(databaseFile.path)
        ..execute(_keyPackageMaintenanceTableV19)
        ..execute(
          'INSERT INTO mls_key_package_maintenance_states '
          '(device_id, stage, planned_kind, exact_upload_projection) '
          'VALUES (?, ?, ?, ?)',
          <Object?>[
            _deviceV19,
            1,
            0,
            Uint8List.fromList(const [4]),
          ],
        )
        ..execute('PRAGMA user_version = 19');
      versionNineteen.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));

      // The table and its primary-key index both go.
      expect(
        await upgraded
            .customSelect(
              "SELECT name FROM sqlite_master "
              "WHERE tbl_name = 'mls_key_package_maintenance_states'",
            )
            .get(),
        isEmpty,
      );
      // One table, not a rewrite of what sat beside it.
      expect(
        await upgraded
            .customSelect(
              "SELECT preference_key FROM local_preferences "
              "WHERE preference_key = 'schema-20-preserved'",
            )
            .get(),
        hasLength(1),
      );
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  test('the table drop tolerates a database that never had it', () async {
    // A database this build created and something stamped back to 19 has no
    // table, because `createAll` no longer makes one. An upgrade that failed
    // here would leave the application unable to open its storage.
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    final stampedBack = sqlite3.open(databaseFile.path)
      ..execute('PRAGMA user_version = 19');
    stampedBack.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));

    expect(
      await upgraded
          .customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE tbl_name = 'mls_key_package_maintenance_states'",
          )
          .get(),
      isEmpty,
    );
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test('version-twenty-one upgrade replaces the MLS group tables', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    // The group tables are put back the way schema 21 made them, holding a
    // group only the MLS stack could have written: a conversation, a queued
    // MLS object, and an envelope held back for a re-admission.
    final versionTwentyOne = sqlite3.open(databaseFile.path)
      ..execute('DROP TABLE group_state_requests')
      ..execute('DROP TABLE group_outbound_objects')
      ..execute('DROP TABLE group_control_events')
      ..execute('DROP TABLE group_states')
      ..execute(_mlsGroupsTableV21)
      ..execute(_groupControlEventsTableV21)
      ..execute(_groupOutboundObjectsTableV21)
      ..execute(_membershipsTableV21)
      ..execute(
        'INSERT INTO mls_groups (group_id, accepted_epoch, state_version, '
        'control_revision, lifecycle) VALUES (?, ?, ?, ?, ?)',
        <Object?>[_groupV21, 4, 2, 3, 0],
      )
      ..execute(
        'INSERT INTO group_outbound_objects (operation_id, group_id, '
        'event_id, epoch, mls_object, delivery_state) '
        'VALUES (?, ?, ?, ?, ?, ?)',
        <Object?>[
          'operation-v21',
          _groupV21,
          'event-v21',
          4,
          Uint8List.fromList(const [1]),
          1,
        ],
      )
      ..execute(
        'INSERT INTO conversations (conversation_id, kind, '
        "list_projection_ciphertext, sort_key) VALUES (?, 1, X'01', 1)",
        <Object?>[_groupV21],
      )
      ..execute(
        'INSERT INTO conversations (conversation_id, kind, '
        "list_projection_ciphertext, sort_key) "
        "VALUES ('direct-v21', 0, X'01', 1)",
      )
      ..execute(
        'INSERT INTO inbox_envelopes (envelope_id, sequence, '
        "envelope_ciphertext, processing_state) "
        "VALUES ('held-v21', 1, X'01', 5)",
      )
      ..execute('PRAGMA user_version = 21');
    versionTwentyOne.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));

    final tables = await upgraded
        .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
        .map((row) => row.read<String>('name'))
        .get();
    expect(tables, isNot(contains('mls_groups')));
    expect(tables, isNot(contains('memberships')));
    expect(
      tables,
      containsAll(<String>[
        'group_states',
        'group_control_events',
        'group_outbound_objects',
        'group_state_requests',
      ]),
    );
    expect(
      await upgraded.customSelect('SELECT * FROM group_outbound_objects').get(),
      isEmpty,
    );
    final controlColumns = await upgraded
        .customSelect('PRAGMA table_info(group_control_events)')
        .map((row) => row.read<String>('name'))
        .get();
    expect(controlColumns, isNot(contains('epoch')));
    expect(controlColumns, isNot(contains('mls_commit_hash')));
    expect(controlColumns, contains('canonical_control'));

    Future<int> tombstoned(String conversationId) => upgraded
        .customSelect(
          'SELECT tombstoned FROM conversations WHERE conversation_id = ?',
          variables: [Variable<String>(conversationId)],
        )
        .map((row) => row.read<int>('tombstoned'))
        .getSingle();
    expect(await tombstoned(_groupV21), 1);
    expect(await tombstoned('direct-v21'), 0);
    expect(
      await upgraded
          .customSelect(
            'SELECT processing_state FROM inbox_envelopes '
            "WHERE envelope_id = 'held-v21'",
          )
          .map((row) => row.read<int>('processing_state'))
          .getSingle(),
      0,
    );
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test(
    'the group table replacement tolerates a database this build made',
    () async {
      // A database this build created and something stamped back to 21 already
      // has the new group tables. An upgrade that failed on them would leave
      // the application unable to open its storage.
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.close();

      final stampedBack = sqlite3.open(databaseFile.path)
        ..execute('PRAGMA user_version = 21');
      stampedBack.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));

      final tables = await upgraded
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
          .map((row) => row.read<String>('name'))
          .get();
      expect(
        tables,
        containsAll(<String>['group_states', 'group_state_requests']),
      );
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  test('version-twenty-two upgrade replaces the server room table and leaves '
      'nothing of it behind', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    // `voice_rooms` is put back the way schema 22 made it, holding a row
    // nothing in any build ever wrote, and the room tables are taken away.
    final versionTwentyTwo = sqlite3.open(databaseFile.path)
      ..execute('DROP TABLE room_outbound_objects')
      ..execute('DROP TABLE room_control_events')
      ..execute('DROP TABLE room_state_requests')
      ..execute('DROP TABLE room_states')
      ..execute(_voiceRoomsTableV22)
      ..execute(
        'INSERT INTO voice_rooms (local_room_id, capability_ciphertext, '
        'metadata_ciphertext, live_state) VALUES (?, ?, ?, ?)',
        <Object?>[
          _voiceRoomMarkerV22,
          Uint8List.fromList(utf8.encode(_voiceRoomCapabilityV22)),
          Uint8List.fromList(utf8.encode(_voiceRoomNameV22)),
          2,
        ],
      )
      ..execute(
        'INSERT INTO conversations (conversation_id, kind, '
        "list_projection_ciphertext, sort_key) "
        "VALUES ('direct-v22', 0, X'01', 1)",
      )
      ..execute('PRAGMA user_version = 22');
    versionTwentyTwo.close();
    final before = await databaseFile.readAsBytes();
    expect(
      _containsBytes(before, utf8.encode(_voiceRoomNameV22)),
      isTrue,
      reason: 'the fixture must be on disk for its absence to mean anything',
    );

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));

    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    final objects = await upgraded
        .customSelect('SELECT name, tbl_name FROM sqlite_master')
        .map((row) => row.read<String>('tbl_name'))
        .get();
    expect(objects, isNot(contains('voice_rooms')));
    expect(
      objects,
      containsAll(<String>[
        'room_states',
        'room_control_events',
        'room_outbound_objects',
        'room_state_requests',
      ]),
    );
    for (final table in const [
      'room_states',
      'room_control_events',
      'room_outbound_objects',
      'room_state_requests',
    ]) {
      expect(
        await upgraded.customSelect('SELECT * FROM $table').get(),
        isEmpty,
      );
    }
    final roomColumns = await upgraded
        .customSelect('PRAGMA table_info(room_states)')
        .map((row) => row.read<String>('name'))
        .get();
    expect(roomColumns, contains('sessions_checked_at'));
    expect(
      await upgraded
          .customSelect(
            "SELECT * FROM conversations WHERE conversation_id = 'direct-v22'",
          )
          .get(),
      hasLength(1),
    );
    final fresh = sqlite3.openInMemory();
    final defaultSecureDelete =
        fresh.select('PRAGMA secure_delete').single['secure_delete'] as int;
    fresh.close();
    expect(
      await upgraded
          .customSelect('PRAGMA secure_delete')
          .map((row) => row.read<int>('secure_delete'))
          .getSingle(),
      defaultSecureDelete,
      reason: 'the connection keeps the setting it had',
    );
    await upgraded.close();

    final after = await databaseFile.readAsBytes();
    for (final marker in const [
      _voiceRoomMarkerV22,
      _voiceRoomCapabilityV22,
      _voiceRoomNameV22,
    ]) {
      expect(_containsBytes(after, utf8.encode(marker)), isFalse);
    }
  });

  test(
    'the room table replacement tolerates a database this build made',
    () async {
      // A database this build created and something stamped back to 22
      // already has the room tables and no `voice_rooms`. An upgrade that
      // failed on either would leave the application unable to open its
      // storage.
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.close();

      final stampedBack = sqlite3.open(databaseFile.path)
        ..execute('PRAGMA user_version = 22');
      stampedBack.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));

      final tables = await upgraded
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
          .map((row) => row.read<String>('name'))
          .get();
      expect(
        tables,
        containsAll(<String>['room_states', 'room_state_requests']),
      );
      expect(tables, isNot(contains('voice_rooms')));
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  test('version-twenty-three upgrade adds the read time of a receipt and '
      'keeps each row without one', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    final versionTwentyThree = sqlite3.open(databaseFile.path)
      ..execute('ALTER TABLE receipts DROP COLUMN read_at_ms')
      ..execute(
        'INSERT INTO conversations (conversation_id, kind, '
        'list_projection_ciphertext, sort_key) VALUES (?, ?, ?, ?)',
        <Object?>[
          'conversation-v23',
          1,
          Uint8List.fromList(const [1]),
          0,
        ],
      )
      ..execute(
        'INSERT INTO messages (message_id, conversation_id, current_event_id, '
        'projection_ciphertext, status, revision, created_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          'message-v23',
          'conversation-v23',
          'event-v23',
          Uint8List.fromList(const [2]),
          4,
          0,
          0,
        ],
      )
      ..execute(
        'INSERT INTO receipts (message_id, user_id, device_id, receipt_state, '
        'projection_ciphertext) VALUES (?, ?, ?, ?, ?)',
        <Object?>['message-v23', _userV19, _deviceV19, 2, Uint8List(0)],
      )
      ..execute('PRAGMA user_version = 23');
    versionTwentyThree.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));

    final columns = await upgraded
        .customSelect('PRAGMA table_info(receipts)')
        .map((row) => row.read<String>('name'))
        .get();
    expect(columns, contains('read_at_ms'));
    final rows = await upgraded.select(upgraded.receipts).get();
    expect(rows, hasLength(1));
    expect(rows.single.messageId, 'message-v23');
    expect(rows.single.receiptState, 2);
    expect(rows.single.readAtMs, isNull);
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test(
    'the read-time column tolerates a database that already has it',
    () async {
      final current = LocalDatabase(NativeDatabase(databaseFile));
      await current.customSelect('SELECT 1').getSingle();
      await current.close();

      final stampedBack = sqlite3.open(databaseFile.path)
        ..execute('PRAGMA user_version = 23');
      stampedBack.close();

      final upgraded = LocalDatabase(NativeDatabase(databaseFile));
      final columns = await upgraded
          .customSelect('PRAGMA table_info(receipts)')
          .map((row) => row.read<String>('name'))
          .get();
      expect(columns.where((name) => name == 'read_at_ms'), hasLength(1));
      expect(
        await upgraded
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle(),
        LocalDatabase.currentSchemaVersion,
      );
      await upgraded.close();
    },
  );

  test('a new database has the read time of a receipt', () async {
    final fresh = LocalDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    final columns = await fresh
        .customSelect('PRAGMA table_info(receipts)')
        .map((row) => (row.read<String>('name'), row.read<int>('notnull')))
        .get();
    expect(columns, contains(('read_at_ms', 0)));
  });

  test('version-twenty-four upgrade adds the held columns and indexes, returns '
      'a row in state 5 to 0, and keeps every other row', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    final versionTwentyFour = sqlite3.open(databaseFile.path)
      ..execute('DROP INDEX inbox_envelopes_held_by_sender')
      ..execute('DROP INDEX inbox_envelopes_held_by_session');
    for (final column in _heldColumnsV25) {
      versionTwentyFour.execute(
        'ALTER TABLE inbox_envelopes DROP COLUMN $column',
      );
    }
    // One row in each state a schema-24 device can hold.
    for (final (sequence, state) in const [
      (1, 0),
      (2, 1),
      (3, 2),
      (4, 3),
      (5, 4),
      (6, 5),
    ]) {
      versionTwentyFour.execute(
        'INSERT INTO inbox_envelopes (envelope_id, sequence, '
        'envelope_ciphertext, processing_state, ready_to_acknowledge, '
        'attempt_count, inspection_failures) VALUES (?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          'envelope-v24-$sequence',
          sequence,
          Uint8List.fromList([sequence]),
          state,
          state == 2 ? 1 : 0,
          sequence,
          sequence - 1,
        ],
      );
    }
    versionTwentyFour
      ..execute('PRAGMA user_version = 24')
      ..close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));

    final columns = await upgraded
        .customSelect('PRAGMA table_info(inbox_envelopes)')
        .map((row) => (row.read<String>('name'), row.read<int>('notnull')))
        .get();
    for (final column in _heldColumnsV25) {
      expect(columns, contains((column, 0)));
    }
    final indexes = await upgraded
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND tbl_name = 'inbox_envelopes'",
        )
        .map((row) => row.read<String>('name'))
        .get();
    expect(
      indexes,
      containsAll(<String>[
        'inbox_envelopes_held_by_sender',
        'inbox_envelopes_held_by_session',
      ]),
    );
    final rows = await (upgraded.select(
      upgraded.inboxEnvelopes,
    )..orderBy([(row) => OrderingTerm.asc(row.sequence)])).get();
    expect(
      [for (final row in rows) (row.sequence, row.processingState)],
      // The old state 5 never reaches its new meaning: it is inspected again.
      [(1, 0), (2, 1), (3, 2), (4, 3), (5, 4), (6, 0)],
    );
    for (final row in rows) {
      expect(row.envelopeCiphertext, [row.sequence]);
      expect(row.attemptCount, row.sequence);
      expect(row.inspectionFailures, row.sequence - 1);
      expect(row.readyToAcknowledge, row.sequence == 3);
      expect(row.heldSenderUserId, isNull);
      expect(row.heldSessionId, isNull);
      expect(row.heldInitial, isNull);
      expect(row.heldAt, isNull);
    }
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test('the held columns tolerate a database that already has them', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    final stampedBack = sqlite3.open(databaseFile.path)
      ..execute('PRAGMA user_version = 24');
    stampedBack.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));
    final columns = await upgraded
        .customSelect('PRAGMA table_info(inbox_envelopes)')
        .map((row) => row.read<String>('name'))
        .get();
    for (final column in _heldColumnsV25) {
      expect(columns.where((name) => name == column), hasLength(1));
    }
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test('a held session id is 16 bytes by the column check', () async {
    final fresh = LocalDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    Future<void> insert(int sequence, int length) => fresh
        .into(fresh.inboxEnvelopes)
        .insert(
          InboxEnvelopesCompanion.insert(
            envelopeId: 'envelope-$sequence',
            sequence: sequence,
            envelopeCiphertext: Uint8List(1),
            processingState: 2,
            heldSessionId: Value(Uint8List(length)),
          ),
        );
    await insert(1, 16);
    await expectLater(insert(2, 15), throwsA(anything));
  });

  test('version-twenty-five upgrade adds the presence table, empty, and '
      'keeps every other row', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current.customSelect('SELECT 1').getSingle();
    await current.close();

    final versionTwentyFive = sqlite3.open(databaseFile.path)
      ..execute('DROP TABLE presence_devices')
      ..execute(
        'INSERT INTO local_preferences (preference_key, value_ciphertext, '
        'value_version) VALUES (?, ?, ?)',
        <Object?>[
          'appearance.v25',
          Uint8List.fromList(const [7]),
          1,
        ],
      )
      ..execute('PRAGMA user_version = 25');
    versionTwentyFive.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));
    final columns = await upgraded
        .customSelect('PRAGMA table_info(presence_devices)')
        .map(
          (row) => (
            row.read<String>('name'),
            row.read<int>('notnull'),
            row.read<int>('pk'),
          ),
        )
        .get();
    expect(columns, <(String, int, int)>[
      ('peer_user_id', 1, 0),
      ('peer_device_id', 1, 1),
      ('probes_since_heard', 1, 0),
      ('tokens', 1, 0),
      ('tokens_at_ms', 1, 0),
      ('last_probe_ms', 0, 0),
      ('last_seen_ms', 0, 0),
    ]);
    expect(await upgraded.select(upgraded.presenceDevices).get(), isEmpty);
    final preferences = await upgraded.select(upgraded.localPreferences).get();
    expect(preferences.single.preferenceKey, 'appearance.v25');
    expect(preferences.single.valueCiphertext, [7]);
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  test('the presence table keeps its rows through a database stamped back '
      'to 25', () async {
    final current = LocalDatabase(NativeDatabase(databaseFile));
    await current
        .into(current.presenceDevices)
        .insert(
          PresenceDevicesCompanion.insert(
            peerUserId: _userV19,
            peerDeviceId: _deviceV19,
            probesSinceHeard: 2,
            tokens: 1,
            tokensAtMs: 1000,
            lastSeenMs: const Value(2000),
          ),
        );
    await current.close();

    final stampedBack = sqlite3.open(databaseFile.path)
      ..execute('PRAGMA user_version = 25');
    stampedBack.close();

    final upgraded = LocalDatabase(NativeDatabase(databaseFile));
    final row = await upgraded.select(upgraded.presenceDevices).getSingle();
    expect(row.probesSinceHeard, 2);
    expect(row.lastSeenMs, 2000);
    expect(
      await upgraded
          .customSelect('PRAGMA user_version')
          .map((row) => row.read<int>('user_version'))
          .getSingle(),
      LocalDatabase.currentSchemaVersion,
    );
    await upgraded.close();
  });

  for (final stampedBack in [false, true]) {
    test(
      'schema 27 preserves existing data on ${stampedBack ? 'stamp-back' : 'upgrade'}',
      () async {
        final current = LocalDatabase(NativeDatabase(databaseFile));
        await current
            .into(current.users)
            .insert(
              UsersCompanion.insert(
                userId: _userV19,
                activated: true,
                directoryEntryCiphertext: Uint8List.fromList([7]),
                localState: 0,
              ),
            );
        if (stampedBack) {
          await current
              .into(current.contactEntries)
              .insert(
                ContactEntriesCompanion.insert(
                  userId: _userV19,
                  revision: 7,
                  authorDeviceId: _deviceV19,
                  state: 1,
                  username: const Value('saved_name'),
                ),
              );
          await current
              .into(current.blockedPeers)
              .insert(
                BlockedPeersCompanion.insert(
                  userId: _userV19,
                  revision: 2,
                  authorDeviceId: _deviceV19,
                  blocked: true,
                ),
              );
          await current
              .into(current.coMemberNames)
              .insert(
                CoMemberNamesCompanion.insert(
                  userId: 'co_member',
                  username: 'kept_name',
                ),
              );
        }
        await current.close();

        final raw = sqlite3.open(databaseFile.path);
        if (!stampedBack) {
          raw
            ..execute('DROP TABLE contact_entries')
            ..execute('DROP TABLE blocked_peers')
            ..execute('DROP TABLE co_member_names');
        }
        raw.execute('PRAGMA user_version = 26');
        raw.close();

        final upgraded = LocalDatabase(NativeDatabase(databaseFile));
        addTearDown(upgraded.close);
        final legacy = await upgraded.select(upgraded.users).getSingle();
        expect(legacy.directoryEntryCiphertext, [7]);
        expect(legacy.activated, isTrue);
        final entries = await upgraded.select(upgraded.contactEntries).get();
        final blocks = await upgraded.select(upgraded.blockedPeers).get();
        final names = await upgraded.select(upgraded.coMemberNames).get();
        if (stampedBack) {
          expect(entries.single.username, 'saved_name');
          expect(entries.single.revision, 7);
          expect(blocks.single.blocked, isTrue);
          expect(names.single.username, 'kept_name');
        } else {
          expect(entries, isEmpty);
          expect(blocks, isEmpty);
          expect(names, isEmpty);
        }
        expect(
          await upgraded
              .customSelect('PRAGMA user_version')
              .map((row) => row.read<int>('user_version'))
              .getSingle(),
          LocalDatabase.currentSchemaVersion,
        );
      },
    );
  }

  for (final stampedBack in [false, true]) {
    test(
      'schema 28 preserves existing data on ${stampedBack ? 'stamp-back' : 'upgrade'}',
      () async {
        final current = LocalDatabase(NativeDatabase(databaseFile));
        await current
            .into(current.users)
            .insert(
              UsersCompanion.insert(
                userId: _userV19,
                activated: true,
                directoryEntryCiphertext: Uint8List.fromList([7]),
                localState: 0,
              ),
            );
        await current
            .into(current.contactEntries)
            .insert(
              ContactEntriesCompanion.insert(
                userId: _userV19,
                revision: 3,
                authorDeviceId: _deviceV19,
                state: 1,
                username: const Value('saved_peer'),
              ),
            );
        if (stampedBack) {
          const ownV30 = '11111111-1111-1111-1111-111111111111';
          final ownMaster = Uint8List(32)..[0] = 1;
          await current
              .into(current.accountSessions)
              .insert(
                AccountSessionsCompanion.insert(
                  singletonId: const Value(1),
                  userIdCiphertext: Uint8List.fromList(utf8.encode(ownV30)),
                  deviceIdCiphertext: Value(
                    Uint8List.fromList(utf8.encode(_deviceV19)),
                  ),
                  scope: 1,
                  tokenMetadataCiphertext: Uint8List(0),
                  serverProfileCiphertext: Uint8List.fromList(
                    utf8.encode('owner'),
                  ),
                ),
              );
          await current
              .into(current.secureSecrets)
              .insert(
                SecureSecretsCompanion.insert(
                  secretId: 'account-cross-signing-state-v1',
                  kind: 1,
                  wrappedCiphertextOrOpaqueHandle: _identityPackageForMigration(
                    userId: protocolUuidBytes(ownV30),
                    masterPub: ownMaster,
                  ),
                  formatVersion: 1,
                ),
              );
          final claimSig = Uint8List(64)..[0] = 2;
          await current
              .into(current.peerVerificationClaims)
              .insert(
                PeerVerificationClaimsCompanion.insert(
                  subjectUserId: ownV30,
                  peerUserId: _userV19,
                  signerUserId: _userV19,
                  subjectMasterPublic: ownMaster,
                  signature: claimSig,
                  rawNoticeBytes: encodeKind3VerificationNoticeBytes(
                    MasterVerificationNoticeRecord(
                      signerUserId: protocolUuidBytes(_userV19),
                      subjectUserId: protocolUuidBytes(ownV30),
                      subjectMasterPublic: ownMaster,
                      signature: claimSig,
                      replyRequested: true,
                    ),
                  ),
                  replyRequested: true,
                  receivedAtMs: 1700000000000,
                  fromSnapshot: const Value(true),
                ),
              );
          await current
              .into(current.carriedOverConfirmations)
              .insert(
                CarriedOverConfirmationsCompanion.insert(
                  peerUserId: _userV19,
                  peerMasterPublic: Uint8List(32)..[0] = 4,
                  ownMasterPublic: Uint8List(32)..[0] = 5,
                ),
              );
          await current
              .into(current.peerNoticeStates)
              .insert(
                PeerNoticeStatesCompanion.insert(
                  peerUserId: _userV19,
                  lastDailyNoticeUtcDay: const Value(20000),
                  protocolNoticeVersion: const Value(2),
                ),
              );
        }
        await current.close();

        final raw = sqlite3.open(databaseFile.path);
        if (!stampedBack) {
          raw
            ..execute('DROP TABLE peer_verification_claims')
            ..execute('DROP TABLE carried_over_confirmations')
            ..execute('DROP TABLE peer_notice_states');
        }
        raw.execute('PRAGMA user_version = 27');
        raw.close();

        final upgraded = LocalDatabase(NativeDatabase(databaseFile));
        addTearDown(upgraded.close);
        final savedEntries = await upgraded
            .select(upgraded.contactEntries)
            .get();
        expect(savedEntries.single.username, 'saved_peer');
        final claims = await upgraded
            .select(upgraded.peerVerificationClaims)
            .get();
        final carried = await upgraded
            .select(upgraded.carriedOverConfirmations)
            .get();
        final noticeStates = await upgraded
            .select(upgraded.peerNoticeStates)
            .get();
        if (stampedBack) {
          expect(claims.single.peerUserId, _userV19);
          expect(claims.single.replyRequested, isTrue);
          expect(claims.single.fromSnapshot, isTrue);
          expect(claims.single.receivedAtMs, 1700000000000);
          expect(carried.single.peerUserId, _userV19);
          expect(carried.single.peerMasterPublic.first, 4);
          expect(carried.single.ownMasterPublic.first, 5);
          expect(noticeStates.single.lastDailyNoticeUtcDay, 20000);
          expect(noticeStates.single.protocolNoticeVersion, 2);
        } else {
          expect(claims, isEmpty);
          expect(carried, isEmpty);
          expect(noticeStates, isEmpty);
        }
        expect(
          await upgraded
              .customSelect('PRAGMA user_version')
              .map((row) => row.read<int>('user_version'))
              .getSingle(),
          LocalDatabase.currentSchemaVersion,
        );
      },
    );
  }

  for (final stamped in [false, true]) {
    test(
      'schema 29 creates profile tables and preserves existing rows (stamp-back $stamped)',
      () async {
        final db = LocalDatabase(NativeDatabase(databaseFile));
        await db.ensureUserAnchor(_userV19);
        if (stamped) {
          await db
              .into(db.profileKeys)
              .insert(
                ProfileKeysCompanion.insert(
                  ownerUserId: _userV19,
                  profileVersion: 7,
                  keyBytes: Uint8List(32)..[0] = 11,
                ),
              );
          await db
              .into(db.ownProfileStates)
              .insert(
                OwnProfileStatesCompanion.insert(
                  profileVersion: 7,
                  recordHash: Uint8List(32)..[0] = 9,
                  displayName: 'test',
                  avatarSeed: 2,
                  convergenceCount: const Value(4),
                  pendingRotation: const Value(true),
                  pendingTargetVersion: const Value(8),
                ),
              );
        }
        await db.close();
        final raw = sqlite3.open(databaseFile.path);
        if (!stamped) {
          raw.execute('DROP TABLE profile_keys');
          raw.execute('DROP TABLE own_profile_states');
        }
        raw.execute('PRAGMA user_version = 28');
        raw.close();
        final migrated = LocalDatabase(NativeDatabase(databaseFile));
        addTearDown(migrated.close);
        expect((await migrated.select(migrated.users).get()).length, 1);
        final keys = await migrated.select(migrated.profileKeys).get();
        final heads = await migrated.select(migrated.ownProfileStates).get();
        if (stamped) {
          expect(keys.single.keyBytes.first, 11);
          expect(heads.single.recordHash.first, 9);
          expect(heads.single.convergenceCount, 4);
          expect(heads.single.pendingRotation, isTrue);
          expect(heads.single.pendingTargetVersion, 8);
        } else {
          expect(keys, isEmpty);
          expect(heads, isEmpty);
        }
        expect(
          (await migrated.customSelect('PRAGMA user_version').getSingle())
              .read<int>('user_version'),
          LocalDatabase.currentSchemaVersion,
        );
      },
    );
  }

  test('a presence row holds at most four tokens and never a negative '
      'probe count', () async {
    final fresh = LocalDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    Future<void> insert(String device, {int probes = 0, int tokens = 4}) =>
        fresh
            .into(fresh.presenceDevices)
            .insert(
              PresenceDevicesCompanion.insert(
                peerUserId: _userV19,
                peerDeviceId: device,
                probesSinceHeard: probes,
                tokens: tokens,
                tokensAtMs: 0,
              ),
            );
    await insert('device-a');
    await expectLater(insert('device-b', tokens: 5), throwsA(anything));
    await expectLater(insert('device-c', probes: -1), throwsA(anything));
  });

  group('schema 30 subject-bound peer verification claims', () {
    const ownerA = 'aaaaaaaa-1111-1111-1111-111111111111';
    const ownerB = 'bbbbbbbb-2222-2222-2222-222222222222';
    const peerOne = '33333333-3333-3333-3333-333333333333';
    const peerTwo = '44444444-4444-4444-4444-444444444444';
    const peerThree = '55555555-5555-5555-5555-555555555555';
    const peerFour = '66666666-6666-6666-6666-666666666666';

    Uint8List filled(int b, int n) => Uint8List.fromList(List.filled(n, b));

    Future<void> seedV29ClaimsSchema(
      Database raw, {
      String? ownershipRecordUserId,
      String? sessionUserId,
      String? secretPackageUserId,
      Uint8List? secretMasterPublic,
      bool includeSession = true,
      bool includeSecret = true,
    }) async {
      // Build a schema-29 table shape (without subject_user_id) and set version 29.
      raw.execute('DROP TABLE IF EXISTS peer_verification_claims');
      raw.execute(
        'CREATE TABLE "peer_verification_claims" ('
        '"peer_user_id" TEXT NOT NULL, '
        '"signer_user_id" TEXT NOT NULL, '
        '"subject_master_public" BLOB NOT NULL, '
        '"signature" BLOB NOT NULL, '
        '"raw_notice_bytes" BLOB NOT NULL, '
        '"reply_requested" INTEGER NOT NULL CHECK ("reply_requested" IN (0, 1)), '
        '"received_at_ms" INTEGER NOT NULL, '
        '"from_snapshot" INTEGER NOT NULL DEFAULT 0 CHECK ("from_snapshot" IN (0, 1)), '
        'PRIMARY KEY ("peer_user_id"))',
      );
      if (ownershipRecordUserId != null) {
        final payload = utf8.encode(
          jsonEncode(<String, Object?>{
            'version': 1,
            'user_id': ownershipRecordUserId,
            'device_id': _deviceV19,
          }),
        );
        raw.execute(
          'INSERT OR REPLACE INTO local_preferences '
          '(preference_key, value_ciphertext, value_version) VALUES (?, ?, ?)',
          ['protected_store.ownership.v1', payload, 1],
        );
      }
      if (includeSession && sessionUserId != null) {
        raw.execute(
          'INSERT OR REPLACE INTO account_session '
          '(singleton_id, user_id_ciphertext, device_id_ciphertext, scope, '
          'token_metadata_ciphertext, server_profile_ciphertext) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [
            1,
            utf8.encode(sessionUserId),
            utf8.encode(_deviceV19),
            1,
            Uint8List(0),
            utf8.encode('alice'),
          ],
        );
      }
      if (includeSecret && secretPackageUserId != null) {
        raw.execute(
          'INSERT OR REPLACE INTO secure_secrets '
          '(secret_id, kind, wrapped_ciphertext_or_opaque_handle, format_version) '
          'VALUES (?, ?, ?, ?)',
          [
            'account-cross-signing-state-v1',
            1,
            _identityPackageForMigration(
              userId: protocolUuidBytes(secretPackageUserId),
              masterPub: secretMasterPublic ?? filled(0x11, 32),
            ),
            1,
          ],
        );
      }
      raw.execute('PRAGMA user_version = 29');
    }

    void insertLegacyClaim(
      Database raw, {
      required String peerId,
      required String signerId,
      required Uint8List masterPub,
      required Uint8List signature,
      required Uint8List rawBytes,
      int replyRequested = 1,
      int receivedAtMs = 1000,
      int fromSnapshot = 0,
    }) {
      raw.execute(
        'INSERT INTO peer_verification_claims '
        '(peer_user_id, signer_user_id, subject_master_public, signature, '
        'raw_notice_bytes, reply_requested, received_at_ms, from_snapshot) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [
          peerId,
          signerId,
          masterPub,
          signature,
          rawBytes,
          replyRequested,
          receivedAtMs,
          fromSnapshot,
        ],
      );
    }

    test(
      'retains only rows matching active owner, current master key, and canonical kind-3 wire bytes; quarantines invalid, stale-key, and wrong-subject rows',
      () async {
        final masterA = filled(0x11, 32);
        final masterStale = filled(0x22, 32);
        final sigValid = filled(0x31, 64);
        final sigWrongSub = filled(0x32, 64);
        final sigStale = filled(0x33, 64);
        final sigCorrupt = filled(0x34, 64);

        final seeded = LocalDatabase(NativeDatabase(databaseFile));
        await seeded.customSelect('SELECT 1').get();
        await seeded.close();

        final raw = sqlite3.open(databaseFile.path);
        await seedV29ClaimsSchema(
          raw,
          ownershipRecordUserId: ownerA,
          sessionUserId: ownerA,
          secretPackageUserId: ownerA,
          secretMasterPublic: masterA,
        );
        // 1. Valid claim for ownerA and masterA.
        insertLegacyClaim(
          raw,
          peerId: peerOne.toUpperCase(),
          signerId: peerOne.toUpperCase(),
          masterPub: masterA,
          signature: sigValid,
          rawBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(peerOne),
              subjectUserId: protocolUuidBytes(ownerA),
              subjectMasterPublic: masterA,
              signature: sigValid,
              replyRequested: true,
            ),
          ),
          replyRequested: 1,
          receivedAtMs: 5000,
        );
        // 2. Wrong subject (signed for ownerB while store belongs to ownerA).
        insertLegacyClaim(
          raw,
          peerId: peerTwo,
          signerId: peerTwo,
          masterPub: masterA,
          signature: sigWrongSub,
          rawBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(peerTwo),
              subjectUserId: protocolUuidBytes(ownerB),
              subjectMasterPublic: masterA,
              signature: sigWrongSub,
              replyRequested: false,
            ),
          ),
          replyRequested: 0,
          receivedAtMs: 5001,
        );
        // 3. Stale master key.
        insertLegacyClaim(
          raw,
          peerId: peerThree,
          signerId: peerThree,
          masterPub: masterStale,
          signature: sigStale,
          rawBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(peerThree),
              subjectUserId: protocolUuidBytes(ownerA),
              subjectMasterPublic: masterStale,
              signature: sigStale,
              replyRequested: false,
            ),
          ),
          replyRequested: 0,
          receivedAtMs: 5002,
        );
        // 4. Corrupt non-CPCTV001 raw bytes.
        insertLegacyClaim(
          raw,
          peerId: peerFour,
          signerId: peerFour,
          masterPub: masterA,
          signature: sigCorrupt,
          rawBytes: filled(0x77, 140),
          replyRequested: 0,
          receivedAtMs: 5003,
        );
        raw.close();

        final upgraded = LocalDatabase(NativeDatabase(databaseFile));
        addTearDown(upgraded.close);

        final claims = await upgraded
            .select(upgraded.peerVerificationClaims)
            .get();
        expect(claims, hasLength(1));
        expect(claims.single.subjectUserId, ownerA);
        expect(claims.single.peerUserId, peerOne);
        expect(claims.single.signerUserId, peerOne);
        expect(claims.single.receivedAtMs, 5000);

        final quarantine = await upgraded
            .select(upgraded.quarantineRecords)
            .get();
        expect(quarantine.where((r) => r.reasonCode == 31), hasLength(3));
      },
    );

    test(
      'discards and quarantines all legacy claims when owner is ambiguous or local master key is missing',
      () async {
        final masterA = filled(0x11, 32);
        final sigValid = filled(0x31, 64);

        final seeded = LocalDatabase(NativeDatabase(databaseFile));
        await seeded.customSelect('SELECT 1').get();
        await seeded.close();

        final raw = sqlite3.open(databaseFile.path);
        // Ambiguous: ownership pref says ownerB while account_session says ownerA.
        await seedV29ClaimsSchema(
          raw,
          ownershipRecordUserId: ownerB,
          sessionUserId: ownerA,
          secretPackageUserId: ownerA,
          secretMasterPublic: masterA,
        );
        insertLegacyClaim(
          raw,
          peerId: peerOne,
          signerId: peerOne,
          masterPub: masterA,
          signature: sigValid,
          rawBytes: encodeKind3VerificationNoticeBytes(
            MasterVerificationNoticeRecord(
              signerUserId: protocolUuidBytes(peerOne),
              subjectUserId: protocolUuidBytes(ownerA),
              subjectMasterPublic: masterA,
              signature: sigValid,
              replyRequested: true,
            ),
          ),
        );
        raw.close();

        final upgraded = LocalDatabase(NativeDatabase(databaseFile));
        addTearDown(upgraded.close);
        expect(
          await upgraded.select(upgraded.peerVerificationClaims).get(),
          isEmpty,
        );
        final quarantine = await upgraded
            .select(upgraded.quarantineRecords)
            .get();
        expect(quarantine.where((r) => r.reasonCode == 31), hasLength(1));
      },
    );

    test(
      'schema 30 check constraints enforce canonical lowercase subject_user_id and evidence sizes',
      () async {
        final fresh = LocalDatabase(NativeDatabase.memory());
        addTearDown(fresh.close);
        final rawSig = filled(0x41, 64);
        final master = filled(0x11, 32);
        final validRaw = encodeKind3VerificationNoticeBytes(
          MasterVerificationNoticeRecord(
            signerUserId: protocolUuidBytes(peerOne),
            subjectUserId: protocolUuidBytes(ownerA),
            subjectMasterPublic: master,
            signature: rawSig,
            replyRequested: false,
          ),
        );

        await expectLater(
          fresh
              .into(fresh.peerVerificationClaims)
              .insert(
                PeerVerificationClaimsCompanion.insert(
                  subjectUserId: ownerA.toUpperCase(),
                  peerUserId: peerOne,
                  signerUserId: peerOne,
                  subjectMasterPublic: master,
                  signature: rawSig,
                  rawNoticeBytes: validRaw,
                  replyRequested: false,
                  receivedAtMs: 1000,
                ),
              ),
          throwsA(anything),
        );
        await expectLater(
          fresh
              .into(fresh.peerVerificationClaims)
              .insert(
                PeerVerificationClaimsCompanion.insert(
                  subjectUserId: ownerA,
                  peerUserId: ownerA,
                  signerUserId: ownerA,
                  subjectMasterPublic: master,
                  signature: rawSig,
                  rawNoticeBytes: validRaw,
                  replyRequested: false,
                  receivedAtMs: 1000,
                ),
              ),
          throwsA(anything),
        );
        await expectLater(
          fresh
              .into(fresh.peerVerificationClaims)
              .insert(
                PeerVerificationClaimsCompanion.insert(
                  subjectUserId: ownerA,
                  peerUserId: peerOne,
                  signerUserId: peerOne,
                  subjectMasterPublic: master,
                  signature: rawSig,
                  rawNoticeBytes: filled(0, 12),
                  replyRequested: false,
                  receivedAtMs: 1000,
                ),
              ),
          throwsA(anything),
        );
      },
    );
  });
}

/// The four columns schema 25 adds to `inbox_envelopes` (ADR-093 D11).
const _heldColumnsV25 = [
  'held_sender_user_id',
  'held_session_id',
  'held_initial',
  'held_at',
];

/// `voice_rooms` as schema 22 created it, before schema 23 deleted it.
const _voiceRoomsTableV22 =
    'CREATE TABLE "voice_rooms" ("local_room_id" TEXT NOT NULL, '
    '"capability_ciphertext" BLOB NOT NULL, '
    '"metadata_ciphertext" BLOB NOT NULL, '
    '"live_state" INTEGER NOT NULL CHECK ("live_state" BETWEEN 0 AND 4), '
    'PRIMARY KEY ("local_room_id"))';

const _voiceRoomMarkerV22 = 'voice-room-v22-reference-7c1e';
const _voiceRoomCapabilityV22 = 'voice-room-v22-capability-4b92';
const _voiceRoomNameV22 = 'voice-room-v22-name-e0d5';

bool _containsBytes(List<int> haystack, List<int> needle) {
  outer:
  for (var start = 0; start + needle.length <= haystack.length; start += 1) {
    for (var index = 0; index < needle.length; index += 1) {
      if (haystack[start + index] != needle[index]) continue outer;
    }
    return true;
  }
  return false;
}

const _userV19 = '00000000-0000-0000-0000-0000000000a1';
const _deviceV19 = '00000000-0000-0000-0000-0000000000d1';
const _groupV21 = 'group-v21';

/// The group tables as schema 21 created them, before schema 22 replaced them.
const _mlsGroupsTableV21 =
    'CREATE TABLE "mls_groups" ("group_id" TEXT NOT NULL, '
    '"accepted_epoch" INTEGER NOT NULL CHECK("accepted_epoch" >= 0), '
    '"state_version" INTEGER NOT NULL CHECK("state_version" > 0), '
    '"queue_gap_recovery_state" INTEGER NOT NULL DEFAULT 0 '
    'CHECK("queue_gap_recovery_state" BETWEEN 0 AND 2), '
    '"control_projection_ciphertext" BLOB NULL, '
    '"control_revision" INTEGER NOT NULL DEFAULT 0 '
    'CHECK("control_revision" >= 0), '
    '"control_state_hash" BLOB NULL, '
    '"lifecycle" INTEGER NOT NULL DEFAULT 0 '
    'CHECK("lifecycle" BETWEEN 0 AND 6), '
    '"pending_mutation_id" TEXT NULL, '
    'PRIMARY KEY ("group_id"))';

const _groupControlEventsTableV21 =
    'CREATE TABLE "group_control_events" ("event_id" TEXT NOT NULL, '
    '"group_id" TEXT NOT NULL '
    'REFERENCES mls_groups (group_id) ON DELETE CASCADE, '
    '"revision" INTEGER NOT NULL CHECK("revision" > 0), '
    '"previous_control_state_hash" BLOB NULL, '
    '"control_state_hash" BLOB NOT NULL, '
    '"mls_commit_hash" BLOB NULL, '
    '"epoch" INTEGER NOT NULL CHECK("epoch" >= 0), '
    '"signer_user_id" TEXT NOT NULL, '
    '"signer_device_id" TEXT NOT NULL, '
    '"operation_kind" INTEGER NOT NULL '
    'CHECK("operation_kind" BETWEEN 1 AND 8), '
    '"deterministic_projection" TEXT NULL, '
    '"canonical_control" BLOB NOT NULL, '
    '"signature" BLOB NOT NULL, '
    '"signed_payload" BLOB NULL, '
    '"signer_authentication_proof" BLOB NULL, '
    '"apply_state" INTEGER NOT NULL CHECK("apply_state" BETWEEN 0 AND 2), '
    '"created_ms" INTEGER NOT NULL CHECK("created_ms" >= 0), '
    'PRIMARY KEY ("event_id"), UNIQUE ("group_id", "revision"))';

const _groupOutboundObjectsTableV21 =
    'CREATE TABLE "group_outbound_objects" ("operation_id" TEXT NOT NULL, '
    '"group_id" TEXT NOT NULL '
    'REFERENCES mls_groups (group_id) ON DELETE CASCADE, '
    '"event_id" TEXT NOT NULL, '
    '"epoch" INTEGER NOT NULL CHECK("epoch" >= 0), '
    '"mls_object" BLOB NOT NULL, '
    "\"recipient_user_ids_json\" TEXT NOT NULL DEFAULT '[]', "
    '"delivery_state" INTEGER NOT NULL '
    'CHECK("delivery_state" BETWEEN 0 AND 2), '
    '"created_at" INTEGER NOT NULL DEFAULT 0, '
    'PRIMARY KEY ("operation_id"))';

const _membershipsTableV21 =
    'CREATE TABLE "memberships" ("conversation_id" TEXT NOT NULL '
    'REFERENCES conversations (conversation_id) ON DELETE CASCADE, '
    '"user_id" TEXT NOT NULL REFERENCES users (user_id) ON DELETE CASCADE, '
    '"role_policy_projection_ciphertext" BLOB NOT NULL, '
    'PRIMARY KEY ("conversation_id", "user_id"))';

/// `mls_key_package_maintenance_states` as schema 9 created it, copied from
/// `sqlite_master` before its declaration was deleted.
const _keyPackageMaintenanceTableV19 =
    'CREATE TABLE "mls_key_package_maintenance_states" ('
    '"device_id" TEXT NOT NULL, '
    '"stage" INTEGER NOT NULL CHECK("stage" BETWEEN 0 AND 3), '
    '"expected_state_revision" INTEGER NOT NULL DEFAULT 0 '
    'CHECK("expected_state_revision" >= 0), '
    '"planned_kind" INTEGER NULL '
    'CHECK("planned_kind" IS NULL OR "planned_kind" BETWEEN 0 AND 1), '
    '"exact_upload_projection" BLOB NULL, '
    '"last_resort_uploaded" INTEGER NOT NULL DEFAULT 0 '
    'CHECK ("last_resort_uploaded" IN (0, 1)), '
    '"updated_at" INTEGER NOT NULL '
    "DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)), "
    'PRIMARY KEY ("device_id"))';

const _conversationV17 =
    '0909090909090909090909090909090909090909090909090909090909090909';
const _peerV17 = '00000000-0000-0000-0000-000000000002';
const _peerDeviceV17 = '00000000-0000-0000-0000-000000000022';
const _localV17 = '00000000-0000-0000-0000-000000000001';
const _localDeviceV17 = '00000000-0000-0000-0000-000000000011';

String _messageV17(int index) => '0000000${index}a5a5a5a5a5a5a5a5a5a5a5a5';

Uint8List _bytesV17(String hex) => Uint8List.fromList([
  for (var index = 0; index < hex.length; index += 2)
    int.parse(hex.substring(index, index + 2), radix: 16),
]);

/// The table and the index schema 18 adds, as a device at 17 does not have them.
void _dropPhaseThreeSchema(Database database) {
  database
    ..execute('DROP INDEX IF EXISTS messages_unread_by_conversation')
    ..execute('DROP TABLE IF EXISTS application_event_targets');
}

void _dropPieceFourteenSchema(Database database) {
  // Before the columns, because an index that names a column is what stops
  // SQLite dropping it. These arrived with schema 17, so every schema this
  // helper reconstructs predates all of them.
  _dropPhaseTwoIndexes(database);
  for (final table in const [
    'application_event_targets',
    'application_events',
    'unsupported_application_events',
    'application_sender_counters',
    'message_reactions',
    'pending_application_receipts',
  ]) {
    database.execute('DROP TABLE $table');
  }
  for (final column in const [
    'peer_user_id',
    'last_activity_event_id',
    'unread_count',
    'muted_until',
    'draft_ciphertext',
    'pinned',
  ]) {
    database.execute('ALTER TABLE conversations DROP COLUMN $column');
  }
  for (final column in const [
    'sender_user_id',
    'sender_device_id',
    'reply_to_message_id',
    'quote_fallback_ciphertext',
    'ordering_ms',
    'ordering_event_id',
    'timestamp_state',
    'deleted_for_everyone',
    'deleted_for_me',
    'pinned',
    'starred',
    'unread',
  ]) {
    database.execute('ALTER TABLE messages DROP COLUMN $column');
  }
}

void _dropPhaseTwoIndexes(Database database) {
  for (final index in const [
    'messages_conversation_ordering',
    'messages_pinned_by_conversation',
    'messages_unread_by_conversation',
    'application_events_conversation_apply_state',
    'application_events_sender_counter',
    'attachments_by_message',
    'outbox_operations_by_event',
  ]) {
    database.execute('DROP INDEX IF EXISTS $index');
  }
}

void _dropPieceEighteenSchema(Database database) {
  // The group tables piece 18 reshaped are replaced whole by schema 22, so an
  // older database needs only the conversation column taken back.
  database.execute(
    'ALTER TABLE conversations DROP COLUMN display_title_ciphertext',
  );
}

final class _FailAfterSchemaCreation extends StorageMigrationHooks {
  @override
  Future<void> afterUpgrade(int from, int to) {
    throw StateError('fault-injected migration failure');
  }
}

Uint8List _identityPackageForMigration({
  required Uint8List userId,
  required Uint8List masterPub,
}) {
  final builder = BytesBuilder(copy: false)
    ..add('CPIDV001'.codeUnits)
    ..addByte(0)
    ..add(userId)
    ..add(masterPub)
    ..add(List<int>.filled(32, 0x31))
    ..add(List<int>.filled(32, 0x32))
    ..add(List<int>.filled(64, 0x41))
    ..add([0, 0])
    ..add([0, 0, 0, 0])
    ..add(List<int>.filled(96, 0x51));
  return builder.toBytes();
}
