import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/infrastructure/drift_contact_repository.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/infrastructure/drift_application_conversation_resolver.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

const _own = '00000000-0000-0000-0000-000000000001';
const _peer = '00000000-0000-0000-0000-000000000002';
const _device = '00000000-0000-0000-0000-000000000003';

void main() {
  late LocalDatabase database;
  late DriftContactRepository contacts;
  late DriftApplicationConversationResolver resolver;
  const protocol = _Protocol();

  setUp(() {
    database = LocalDatabase(NativeDatabase.memory());
    contacts = DriftContactRepository(database);
    resolver = DriftApplicationConversationResolver(
      database: database,
      protocol: protocol,
    );
  });
  tearDown(() => database.close());

  Future<ResolvedApplicationConversation> resolveCopy() async {
    final bytes = protocolUuidBytes(_peer);
    final id =
        (await protocol.deriveDirectConversationId(
                  firstUserId: protocolUuidBytes(_own),
                  secondUserId: bytes,
                )
                as Success<Uint8List>)
            .value;
    final result = await resolver.resolve(
      event: ApplicationEventRecord(
        version: 1,
        eventId: Uint8List(16),
        conversationId: id,
        kindValue: ApplicationEventKind.messageCreate.wireValue,
        senderUserId: protocolUuidBytes(_own),
        senderDeviceId: protocolUuidBytes(_device),
        senderCounter: 1,
        createdMs: 1,
        references: const [],
        body: MessageCreateBody(messageId: Uint8List(16), text: 'fixture'),
      ),
      currentUserId: _own,
    );
    expect(result, isA<Success<ResolvedApplicationConversation>>());
    return (result as Success<ResolvedApplicationConversation>).value;
  }

  test(
    'resolves own-device copies for both saved and removed contact entries',
    () async {
      await contacts.saveLocalContact(
        userId: _peer,
        username: 'saved_peer',
        localDeviceId: _device,
        ownUserId: _own,
      );
      expect((await resolveCopy()).peerUserId, _peer);
      await contacts.removeLocalContact(
        userId: _peer,
        localDeviceId: _device,
        ownUserId: _own,
      );
      expect((await resolveCopy()).peerUserId, _peer);
      expect(await database.select(database.users).get(), isEmpty);
    },
  );

  test(
    'resolves own-device copies for a non-contact with a direct conversation',
    () async {
      final id =
          (await protocol.deriveDirectConversationId(
                    firstUserId: protocolUuidBytes(_own),
                    secondUserId: protocolUuidBytes(_peer),
                  )
                  as Success<Uint8List>)
              .value;
      await database
          .into(database.conversations)
          .insert(
            ConversationsCompanion.insert(
              conversationId: protocolBytesToHex(id),
              kind: ConversationKind.direct.index,
              listProjectionCiphertext: Uint8List(0),
              sortKey: 0,
              peerUserId: const Value(_peer),
            ),
          );
      await database.ensureUserAnchor(_peer);
      expect(
        (await database.select(database.users).getSingle()).activated,
        isFalse,
      );
      expect(await contacts.readAllContactEntries(), isEmpty);
      final resolved = await resolveCopy();
      expect(resolved.kind, ConversationKind.direct);
      expect(resolved.peerUserId, _peer);
    },
  );
}

final class _Protocol implements ApplicationProtocolPort {
  const _Protocol();

  @override
  Future<Result<Uint8List>> deriveDirectConversationId({
    required Uint8List firstUserId,
    required Uint8List secondUserId,
  }) async =>
      Result.success(Uint8List.fromList([...firstUserId, ...secondUserId]));

  @override
  Future<Result<Uint8List>> deriveSavedConversationId(Uint8List userId) async =>
      Result.success(Uint8List(32));

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}
