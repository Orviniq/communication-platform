import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/app/app.dart';
import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/sync_providers.dart';
import 'package:communication_platform/app/dependencies/voice_room_providers.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/domain/authentication_model.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/safety_number_page.dart';
import 'package:communication_platform/features/groups/presentation/group_components.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/presentation/chat_list_row.dart';
import 'package:communication_platform/features/messaging/presentation/chat_view_models.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../support/authentication_harness.dart';

const _narrow = Size(360, 800);

/// A claimed sender this phone has a contact row for, and one it has none for.
const _alice = 'u-alice';
const _stranger = '1a2b3c4d5e6f70818293a4b5';

/// The instant the summaries below are dated from; the held senders are dated
/// against it.
final _base = DateTime.utc(2026, 10, 9);

void main() {
  group('the order of the rows', () {
    final older = _conversation('older', at: _base.subtract(_minutes(60)));
    final newer = _conversation('newer', at: _base.subtract(_minutes(10)));
    final pinned = _conversation(
      'pinned',
      at: _base.subtract(_minutes(500)),
      pinned: true,
    );

    List<String> order(
      List<ChatListItemViewModel> items,
      List<ChatHeldSenderViewModel> held,
    ) => [
      for (final entry in chatListEntries(items, held))
        switch (entry) {
          ChatListConversationEntry(:final item) => item.conversationId,
          ChatListHeldSenderEntry(:final sender) => 'held:${sender.userId}',
        },
    ];

    test('with nothing held the rows are the conversations as given', () {
      expect(order([pinned, newer, older], const []), [
        'pinned',
        'newer',
        'older',
      ]);
    });

    test('a held sender sorts among the conversations by its latest hold, '
        'and a pinned one stays first', () {
      final held = [
        _held('u-between', at: _base.subtract(_minutes(30))),
        _held('u-newest', at: _base.subtract(_minutes(1))),
        _held('u-oldest', at: _base.subtract(_minutes(900))),
      ];
      expect(order([pinned, newer, older], held), [
        'pinned',
        'held:u-newest',
        'newer',
        'held:u-between',
        'older',
        'held:u-oldest',
      ]);
    });

    test('a held sender newer than everything never pushes a pinned row '
        'down', () {
      final held = [_held('u-now', at: _base)];
      expect(order([pinned, older], held), ['pinned', 'held:u-now', 'older']);
    });

    test('with no conversation a held sender is the whole list', () {
      expect(order(const [], [_held('u-only', at: _base)]), ['held:u-only']);
    });

    test('two senders held at the same moment keep a stable order', () {
      final held = [_held('u-b', at: _base), _held('u-a', at: _base)];
      expect(order(const [], held), ['held:u-a', 'held:u-b']);
    });
  });

  group('the names of the senders', () {
    test('a known sender is "@username" and an unknown one "Unknown user" '
        'without the "@"', () {
      final items = chatHeldSenderItems(
        [
          HeldSender(userId: _alice, count: 2, latestHeldAt: _base),
          HeldSender(userId: _stranger, count: 1, latestHeldAt: _base),
        ],
        contacts: [_contact(_alice, 'alice')],
        unknownUser: 'Unknown user',
      );
      expect(items.map((item) => item.sender), ['@alice', 'Unknown user']);
      expect(items[0].avatarSeed, isNull);
      expect(items[1].avatarSeed, groupAvatarSeed(_stranger));
    });

    test('a sender with no held envelope has no row', () {
      expect(
        chatHeldSenderItems(
          [HeldSender(userId: _alice, count: 0, latestHeldAt: _base)],
          contacts: const [],
          unknownUser: 'Unknown user',
        ),
        isEmpty,
      );
    });

    test('the name is the username, and a verified display name never '
        'replaces it', () {
      final items = chatHeldSenderItems(
        [HeldSender(userId: _alice, count: 1, latestHeldAt: _base)],
        contacts: [_contact(_alice, 'alice', displayName: 'Alice Smith')],
        unknownUser: 'Unknown user',
      );
      expect(items.single.sender, '@alice');
    });
  });

  group('the Chats list', () {
    testWidgets(
      'a blocked non-contact has no held alert and a blocked preview',
      (tester) async {
        final app = await _pumpApp(
          tester,
          blocked: {_stranger},
          summaries: [
            ConversationSummary(
              conversationId: 'blocked-chat',
              kind: ConversationKind.direct,
              peerUserId: _stranger,
              lastMessage: 'Previous message',
              lastActivityMs: _base.millisecondsSinceEpoch,
              unreadCount: 0,
              mutedUntil: null,
              draft: null,
              pinnedMessageIds: const {},
            ),
          ],
        );
        app.held.add([
          HeldSender(userId: _stranger, count: 1, latestHeldAt: _base),
        ]);
        await tester.pumpAndSettle();
        expect(find.byType(ChatHeldSenderRow), findsNothing);
        expect(find.text('Previous message'), findsNothing);
        expect(find.text('Blocked'), findsOneWidget);
      },
    );

    testWidgets('with no held envelope there is no row', (tester) async {
      await _pumpApp(tester, summaries: _summaries());
      expect(find.text('Weekend plans'), findsOneWidget);
      expect(find.textContaining('Verify to read'), findsNothing);
      expect(
        find.byWidgetPredicate((widget) => widget is ChatHeldSenderRow),
        findsNothing,
      );
    });

    testWidgets('a sender with no held envelope has no row', (tester) async {
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
      );

      app.held.add([HeldSender(userId: _alice, count: 0, latestHeldAt: _base)]);
      await _settle(tester);

      expect(find.byType(ChatHeldSenderRow), findsNothing);
      expect(find.textContaining('Verify to read'), findsNothing);
    });

    testWidgets('one row for each sender, with its count, and the unknown '
        'sender as "Unknown user"', (tester) async {
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
      );

      app.held.add([
        HeldSender(
          userId: _alice,
          count: 3,
          latestHeldAt: _base.subtract(_minutes(5)),
        ),
        HeldSender(
          userId: _stranger,
          count: 1,
          latestHeldAt: _base.subtract(_minutes(6)),
        ),
      ]);
      await _settle(tester);

      expect(
        find.text('@alice sent you 3 messages. Verify to read them.'),
        findsOneWidget,
      );
      expect(
        find.text('Unknown user sent you 1 message. Verify to read it.'),
        findsOneWidget,
      );
      expect(find.byType(ChatHeldSenderRow), findsNWidgets(2));
      // The conversations are still there.
      expect(find.text('Weekend plans'), findsOneWidget);
    });

    testWidgets('a count that moves updates the row, and an emptied stream '
        'takes the row away', (tester) async {
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
      );

      app.held.add([HeldSender(userId: _alice, count: 2, latestHeldAt: _base)]);
      await _settle(tester);
      expect(
        find.text('@alice sent you 2 messages. Verify to read them.'),
        findsOneWidget,
      );

      app.held.add([HeldSender(userId: _alice, count: 5, latestHeldAt: _base)]);
      await _settle(tester);
      expect(
        find.text('@alice sent you 5 messages. Verify to read them.'),
        findsOneWidget,
      );

      app.held.add(const []);
      await _settle(tester);
      expect(find.byType(ChatHeldSenderRow), findsNothing);
      expect(find.textContaining('Verify to read'), findsNothing);
      expect(find.text('Weekend plans'), findsOneWidget);
    });

    testWidgets('a held sender alone fills the list: the empty state does '
        'not hide it', (tester) async {
      final app = await _pumpApp(tester, contacts: [_contact(_alice, 'alice')]);
      expect(find.text('No chats yet'), findsOneWidget);

      app.held.add([HeldSender(userId: _alice, count: 1, latestHeldAt: _base)]);
      await _settle(tester);
      expect(find.text('No chats yet'), findsNothing);
      expect(find.byType(ChatHeldSenderRow), findsOneWidget);

      app.held.add(const []);
      await _settle(tester);
      expect(find.text('No chats yet'), findsOneWidget);
    });

    testWidgets('a tap opens the safety number of the claimed sender', (
      tester,
    ) async {
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
      );
      app.held.add([HeldSender(userId: _alice, count: 2, latestHeldAt: _base)]);
      await _settle(tester);

      await tester.tap(find.byKey(const ValueKey('chats-held-sender-$_alice')));
      await _settle(tester);

      expect(find.byType(SafetyNumberPage), findsOneWidget);
      expect(
        GoRouterState.of(
          tester.element(find.byType(SafetyNumberPage)),
        ).uri.path,
        '/contacts/$_alice/safety',
      );
    });

    testWidgets('the row shows no preview, no time, no badge and no menu', (
      tester,
    ) async {
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
      );
      app.held.add([HeldSender(userId: _alice, count: 2, latestHeldAt: _base)]);
      await _settle(tester);

      final row = find.byKey(const ValueKey('chats-held-sender-$_alice'));
      // Its only text is the line.
      expect(
        find.descendant(of: row, matching: find.byType(Text)),
        findsNWidgets(2),
        reason: 'the line, and the initials of the avatar',
      );
      expect(
        find.descendant(
          of: row,
          matching: find.text(
            '@alice sent you 2 messages. Verify to read them.',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('No messages yet')),
        findsNothing,
      );
      // A long press opens no menu: there is no conversation to pin or mute.
      await tester.longPress(row);
      await _settle(tester);
      expect(find.text('Pin'), findsNothing);
      expect(find.text('Mute'), findsNothing);
      expect(find.text('Delete'), findsNothing);
    });

    testWidgets('a screen reader meets one button with the line and where it '
        'leads', (tester) async {
      final semantics = tester.ensureSemantics();
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
      );
      app.held.add([HeldSender(userId: _alice, count: 2, latestHeldAt: _base)]);
      await _settle(tester);

      final node = tester.getSemantics(
        find.byKey(const ValueKey('chats-held-sender-$_alice')),
      );
      expect(
        node,
        isSemantics(
          label: '@alice sent you 2 messages. Verify to read them.',
          hint: 'Open the safety number',
          isButton: true,
          hasTapAction: true,
        ),
      );
      semantics.dispose();
    });

    for (final scale in const [1.0, 2.0]) {
      testWidgets('in Persian at ${(scale * 100).round()} % text the rows '
          'fit', (tester) async {
        final app = await _pumpApp(
          tester,
          summaries: _summaries(),
          contacts: [_contact(_alice, 'alice')],
          locale: const Locale('fa'),
          textScale: scale,
        );
        app.held.add([
          HeldSender(userId: _alice, count: 12, latestHeldAt: _base),
          HeldSender(userId: _stranger, count: 1, latestHeldAt: _base),
        ]);
        await _settle(tester);

        expect(find.byType(ChatHeldSenderRow), findsNWidgets(2));
        expect(find.textContaining('پیام برای شما فرستاده است'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('in English at 200 % text the row fits', (tester) async {
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
        textScale: 2,
      );
      app.held.add([
        HeldSender(userId: _stranger, count: 128, latestHeldAt: _base),
      ]);
      await _settle(tester);

      expect(find.byType(ChatHeldSenderRow), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the search page lists no held sender', (tester) async {
      final app = await _pumpApp(
        tester,
        summaries: _summaries(),
        contacts: [_contact(_alice, 'alice')],
      );
      app.held.add([HeldSender(userId: _alice, count: 2, latestHeldAt: _base)]);
      await _settle(tester);

      await tester.tap(find.byKey(const ValueKey('chats-search-action')));
      await _settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('chats-search-field')),
        'alice',
      );
      await _settle(tester);

      expect(find.byType(ChatHeldSenderRow), findsNothing);
      expect(find.textContaining('Verify to read'), findsNothing);
    });

    testWidgets(
      'live unauthenticated claim renders banner and taps to safety',
      (tester) async {
        final recent = DateTime.now().toUtc().millisecondsSinceEpoch;
        final app = await _pumpApp(
          tester,
          summaries: _summaries(),
          contacts: [_contact(_alice, 'alice')],
        );
        app.claims.add([_claim(_alice, receivedAtMs: recent)]);
        await _settle(tester);

        expect(find.byType(ChatHeldSenderRow), findsOneWidget);
        expect(
          find.text(
            '@alice says they verified you. Verify them to start messaging.',
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('chats-held-sender-$_alice')),
        );
        await _settle(tester);
        expect(find.byType(SafetyNumberPage), findsOneWidget);
      },
    );

    testWidgets(
      'merges held sender and live claim into one row and shows keyChanged claim',
      (tester) async {
        final recent = DateTime.now().toUtc().millisecondsSinceEpoch;
        final app = await _pumpApp(
          tester,
          summaries: _summaries(),
          contacts: [
            _contact(_alice, 'alice'),
            const ContactProjection(
              userId: 'u-bob',
              username: 'bob',
              trustState: ContactTrustState.masterKeyChanged,
              hasUnauthenticatedClaim: true,
              directTrustState: DirectConversationTrustState.keyChanged,
            ),
          ],
        );
        app.held.add([
          HeldSender(userId: _alice, count: 2, latestHeldAt: _base),
        ]);
        app.claims.add([
          _claim(_alice, receivedAtMs: recent - 3000),
          _claim('u-bob', receivedAtMs: recent - 2000),
          // Snapshot claims never render a claim banner row.
          _claim(_stranger, receivedAtMs: recent - 1000, fromSnapshot: true),
        ]);
        await _settle(tester);

        expect(find.byType(ChatHeldSenderRow), findsNWidgets(2));
        expect(
          find.byKey(const ValueKey('chats-held-sender-$_alice')),
          findsOneWidget,
        );
        expect(
          find.text(
            '@alice says they verified you. Verify them to start messaging.',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            "@bob's safety number changed. @bob says they verified you again.",
          ),
          findsOneWidget,
        );
        expect(find.textContaining('Unknown user'), findsNothing);
      },
    );

    testWidgets(
      'blocked peer claim is hidden and stranger live claim uses Unknown user without @',
      (tester) async {
        final recent = DateTime.now().toUtc().millisecondsSinceEpoch;
        final app = await _pumpApp(
          tester,
          summaries: _summaries(),
          contacts: [_contact(_alice, 'alice')],
          blocked: const {_alice},
        );
        app.claims.add([
          _claim(_alice, receivedAtMs: recent - 2000),
          _claim(_stranger, receivedAtMs: recent - 1000),
        ]);
        await _settle(tester);

        expect(find.byType(ChatHeldSenderRow), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chats-held-sender-$_alice')),
          findsNothing,
        );
        expect(
          find.text(
            'Unknown user says they verified you. Verify them to start messaging.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('@Unknown user'), findsNothing);
      },
    );

    for (final locale in const [Locale('en'), Locale('fa')]) {
      testWidgets(
        'non-MUTUAL direct previews replace plaintext in ${locale.languageCode}',
        (tester) async {
          final ts = _base.millisecondsSinceEpoch;
          await _pumpApp(
            tester,
            locale: locale,
            summaries: [
              ConversationSummary(
                conversationId: 'c-mutual',
                kind: ConversationKind.direct,
                peerUserId: 'u-mutual',
                lastMessage: 'Mutual secret',
                lastActivityMs: ts - 1000,
                unreadCount: 0,
                mutedUntil: null,
                draft: null,
                pinnedMessageIds: const {},
                displayTitle: null,
              ),
              ConversationSummary(
                conversationId: 'c-unverified',
                kind: ConversationKind.direct,
                peerUserId: 'u-unverified',
                lastMessage: 'Should hide 1',
                lastActivityMs: ts - 2000,
                unreadCount: 0,
                mutedUntil: null,
                draft: null,
                pinnedMessageIds: const {},
                displayTitle: null,
              ),
              ConversationSummary(
                conversationId: 'c-awaiting',
                kind: ConversationKind.direct,
                peerUserId: 'u-awaiting',
                lastMessage: 'Should hide 2',
                lastActivityMs: ts - 3000,
                unreadCount: 0,
                mutedUntil: null,
                draft: null,
                pinnedMessageIds: const {},
                displayTitle: null,
              ),
              ConversationSummary(
                conversationId: 'c-changed',
                kind: ConversationKind.direct,
                peerUserId: 'u-changed',
                lastMessage: 'Should hide 3',
                lastActivityMs: ts - 4000,
                unreadCount: 0,
                mutedUntil: null,
                draft: null,
                pinnedMessageIds: const {},
                displayTitle: null,
              ),
              ConversationSummary(
                conversationId: 'c-blocked',
                kind: ConversationKind.direct,
                peerUserId: 'u-blocked',
                lastMessage: 'Should hide 4',
                lastActivityMs: ts - 5000,
                unreadCount: 0,
                mutedUntil: null,
                draft: null,
                pinnedMessageIds: const {},
                displayTitle: null,
              ),
            ],
            contacts: const [
              ContactProjection(
                userId: 'u-mutual',
                username: 'mutual_u',
                trustState: ContactTrustState.verified,
                directTrustState: DirectConversationTrustState.mutual,
              ),
              ContactProjection(
                userId: 'u-unverified',
                username: 'unv_u',
                trustState: ContactTrustState.unverified,
                directTrustState: DirectConversationTrustState.unverified,
              ),
              ContactProjection(
                userId: 'u-awaiting',
                username: 'wait_u',
                trustState: ContactTrustState.verified,
                directTrustState: DirectConversationTrustState.awaitingPeer,
              ),
              ContactProjection(
                userId: 'u-changed',
                username: 'chg_u',
                trustState: ContactTrustState.masterKeyChanged,
                directTrustState: DirectConversationTrustState.keyChanged,
              ),
              ContactProjection(
                userId: 'u-blocked',
                username: 'blk_u',
                trustState: ContactTrustState.verified,
                isBlocked: true,
                directTrustState: DirectConversationTrustState.blocked,
              ),
            ],
          );
          await _settle(tester);

          expect(find.text('Mutual secret'), findsOneWidget);
          expect(find.textContaining('Should hide'), findsNothing);
          if (locale.languageCode == 'en') {
            expect(find.text('Not verified yet'), findsOneWidget);
            expect(
              find.text('Waiting for @wait_u to verify you'),
              findsOneWidget,
            );
            expect(find.text('Safety number changed'), findsOneWidget);
            expect(find.text('Blocked'), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('mixed-subject database Chats banner isolation', () {
    testWidgets(
      'real peerVerificationClaimsProvider renders only the active subject banner and never leaks foreign subject claims',
      (tester) async {
        const subjectA = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
        const subjectB = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
        const deviceB = 'dddddddd-dddd-dddd-dddd-dddddddddddd';
        const peerForA = '11111111-1111-1111-1111-111111111111';
        const peerForB = '22222222-2222-2222-2222-222222222222';
        final masterA = Uint8List(32)..[0] = 0xa1;
        final masterB = Uint8List(32)..[0] = 0xb1;
        final sigA = Uint8List(64)..[0] = 0xa2;
        final sigB = Uint8List(64)..[0] = 0xb2;

        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = _narrow;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        final db = LocalDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        // Seed active owner/session/identity for subjectB.
        await db
            .into(db.accountSessions)
            .insert(
              AccountSessionsCompanion.insert(
                singletonId: const Value(1),
                userIdCiphertext: Uint8List.fromList(utf8.encode(subjectB)),
                deviceIdCiphertext: Value(
                  Uint8List.fromList(utf8.encode(deviceB)),
                ),
                scope: 1,
                tokenMetadataCiphertext: Uint8List(0),
                serverProfileCiphertext: Uint8List.fromList(
                  utf8.encode('bob_owner'),
                ),
              ),
            );
        final pkgB = BytesBuilder(copy: false)
          ..add('CPIDV001'.codeUnits)
          ..addByte(0)
          ..add(protocolUuidBytes(subjectB))
          ..add(masterB)
          ..add(List<int>.filled(32, 0x21))
          ..add(List<int>.filled(32, 0x22))
          ..add(List<int>.filled(64, 0x23))
          ..add([0, 0])
          ..add([0, 0, 0, 0])
          ..add(List<int>.filled(96, 0x24));
        await db
            .into(db.secureSecrets)
            .insert(
              SecureSecretsCompanion.insert(
                secretId: 'account-cross-signing-state-v1',
                kind: 1,
                wrappedCiphertextOrOpaqueHandle: pkgB.toBytes(),
                formatVersion: 1,
              ),
            );

        // Seed both peer contacts and a mixed-subject claim table containing claims for BOTH A and B.
        for (final entry in const [
          (peerForA, 'peer_from_a'),
          (peerForB, 'peer_from_b'),
        ]) {
          await db
              .into(db.users)
              .insert(
                UsersCompanion.insert(
                  userId: entry.$1,
                  activated: true,
                  directoryEntryCiphertext: Uint8List(0),
                  localState: 0,
                ),
              );
          await db
              .into(db.contactEntries)
              .insert(
                ContactEntriesCompanion.insert(
                  userId: entry.$1,
                  revision: 1,
                  authorDeviceId: deviceB,
                  state: 1,
                  username: Value(entry.$2),
                ),
              );
        }
        final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
        await db
            .into(db.peerVerificationClaims)
            .insert(
              PeerVerificationClaimsCompanion.insert(
                subjectUserId: subjectA,
                peerUserId: peerForA,
                signerUserId: peerForA,
                subjectMasterPublic: masterA,
                signature: sigA,
                rawNoticeBytes: encodeKind3VerificationNoticeBytes(
                  MasterVerificationNoticeRecord(
                    signerUserId: protocolUuidBytes(peerForA),
                    subjectUserId: protocolUuidBytes(subjectA),
                    subjectMasterPublic: masterA,
                    signature: sigA,
                    replyRequested: false,
                  ),
                ),
                replyRequested: false,
                receivedAtMs: nowMs,
                fromSnapshot: const Value(false),
              ),
            );
        await db
            .into(db.peerVerificationClaims)
            .insert(
              PeerVerificationClaimsCompanion.insert(
                subjectUserId: subjectB,
                peerUserId: peerForB,
                signerUserId: peerForB,
                subjectMasterPublic: masterB,
                signature: sigB,
                rawNoticeBytes: encodeKind3VerificationNoticeBytes(
                  MasterVerificationNoticeRecord(
                    signerUserId: protocolUuidBytes(peerForB),
                    subjectUserId: protocolUuidBytes(subjectB),
                    subjectMasterPublic: masterB,
                    signature: sigB,
                    replyRequested: false,
                  ),
                ),
                replyRequested: false,
                receivedAtMs: nowMs,
                fromSnapshot: const Value(false),
              ),
            );

        final harness = AuthenticationHarness(
          loginResult: Result.success(
            AccountSessionGrant(
              accessToken: 'full-b',
              accessExpiresAt: DateTime.utc(2026, 12, 31),
              accessLifetime: const Duration(minutes: 10),
              userId: subjectB,
              scope: AccountSessionScope.full,
            ),
          ),
        );
        addTearDown(harness.close);

        final container = ProviderContainer(
          overrides: [
            authenticationUseCasesProvider.overrideWithValue(harness.useCases),
            localDatabaseProvider.overrideWith(
              (ref) => Future<LocalDatabase>.value(db),
            ),
            conversationSummariesProvider.overrideWith(
              (ref, userId) => Stream.value(const <ConversationSummary>[]),
            ),
            heldSendersProvider.overrideWith(
              (ref) => Stream.value(const <HeldSender>[]),
            ),
            voiceRoomsProvider.overrideWith((ref) => Stream.value(const [])),
          ],
        );
        addTearDown(container.dispose);

        final signedIn = await container
            .read(authenticationControllerProvider.notifier)
            .login(username: 'bob_owner', password: 'correct horse battery');
        expect(signedIn, isTrue);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const CommunicationPlatformApp(
              environment: AppEnvironment.production,
              locale: Locale('en'),
              themeMode: ThemeMode.light,
            ),
          ),
        );
        await _settle(tester);

        expect(
          container
              .read(peerVerificationClaimsProvider)
              .value
              ?.map((c) => (c.subjectUserId, c.peerUserId)),
          [(subjectB, peerForB)],
        );
        expect(
          find.text(
            '@peer_from_b says they verified you. Verify them to start messaging.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('peer_from_a'), findsNothing);
        expect(find.byType(ChatHeldSenderRow), findsOneWidget);
      },
    );
  });
}

Duration _minutes(int count) => Duration(minutes: count);

ChatListItemViewModel _conversation(
  String id, {
  required DateTime at,
  bool pinned = false,
}) => ChatListItemViewModel(
  conversationId: id,
  title: id,
  preview: '',
  timestamp: at,
  unreadCount: 0,
  muted: false,
  pinned: pinned,
  savedMessages: false,
  peerUserId: 'peer-$id',
);

ChatHeldSenderViewModel _held(String userId, {required DateTime at}) =>
    ChatHeldSenderViewModel(
      userId: userId,
      sender: userId,
      avatarName: userId,
      count: 1,
      latestHeldAt: at,
    );

ContactProjection _contact(
  String userId,
  String username, {
  String? displayName,
}) => ContactProjection(
  userId: userId,
  username: username,
  trustState: ContactTrustState.unverified,
  authenticatedProfile: displayName == null
      ? null
      : AuthenticatedProfile(
          displayName: displayName,
          avatarSeed: 2,
          version: 1,
          authorDeviceId: 'device',
        ),
);

List<ConversationSummary> _summaries() => [
  ConversationSummary(
    conversationId: 'c-group',
    kind: ConversationKind.group,
    peerUserId: null,
    lastMessage: 'Who brings the ball?',
    lastActivityMs: _base.millisecondsSinceEpoch - 2 * 60000,
    unreadCount: 0,
    mutedUntil: null,
    draft: null,
    pinnedMessageIds: const {},
    displayTitle: 'Weekend plans',
  ),
];

/// The application over the held-senders stream this test drives.
final class _App {
  _App(this.container, this.held, this.claims);

  final ProviderContainer container;
  final StreamController<List<HeldSender>> held;
  final StreamController<List<PeerVerificationClaim>> claims;
}

/// Mounts the application signed in, on the real router, over providers that
/// never reach storage, as `chats_search_page_test.dart` does. The held
/// senders are whatever [_App.held] last emitted.
Future<_App> _pumpApp(
  WidgetTester tester, {
  List<ConversationSummary> summaries = const [],
  List<ContactProjection> contacts = const [],
  Set<String> blocked = const {},
  Locale locale = const Locale('en'),
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _narrow;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final harness = AuthenticationHarness();
  addTearDown(harness.close);
  final held = StreamController<List<HeldSender>>.broadcast();
  addTearDown(held.close);
  final claims = StreamController<List<PeerVerificationClaim>>.broadcast();
  addTearDown(claims.close);
  final container = ProviderContainer(
    overrides: [
      authenticationUseCasesProvider.overrideWithValue(harness.useCases),
      localDatabaseProvider.overrideWith(
        (ref) => Completer<LocalDatabase>().future,
      ),
      conversationSummariesProvider.overrideWith(
        (ref, userId) => Stream.value(summaries),
      ),
      contactListProvider.overrideWith((ref, userId) => Stream.value(contacts)),
      contactProvider.overrideWith(
        (ref, userId) => Stream.value(
          ContactProjection(
            userId: userId,
            username: userId,
            trustState: ContactTrustState.unverified,
          ),
        ),
      ),
      heldSendersProvider.overrideWith((ref) => held.stream),
      peerVerificationClaimsProvider.overrideWith((ref) => claims.stream),
      blockedPeerIdsProvider.overrideWith((ref) => Stream.value(blocked)),
      voiceRoomsProvider.overrideWith((ref) => Stream.value(const [])),
    ],
  );
  addTearDown(container.dispose);
  final signedIn = await container
      .read(authenticationControllerProvider.notifier)
      .login(username: 'reader', password: 'correct horse battery');
  expect(signedIn, isTrue);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: CommunicationPlatformApp(
        environment: AppEnvironment.production,
        locale: locale,
        themeMode: ThemeMode.light,
      ),
    ),
  );
  await _settle(tester);
  return _App(container, held, claims);
}

/// Long enough for a route transition and for the projections to answer.
Future<void> _settle(WidgetTester tester) async {
  for (var frame = 0; frame < 3; frame += 1) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

PeerVerificationClaim _claim(
  String peerUserId, {
  String subjectUserId = userId,
  required int receivedAtMs,
  bool fromSnapshot = false,
}) => PeerVerificationClaim(
  subjectUserId: subjectUserId,
  peerUserId: peerUserId,
  signerUserId: peerUserId,
  subjectMasterPublic: Uint8List(32),
  signature: Uint8List(64),
  rawNoticeBytes: Uint8List(8),
  replyRequested: true,
  receivedAtMs: receivedAtMs,
  fromSnapshot: fromSnapshot,
);
