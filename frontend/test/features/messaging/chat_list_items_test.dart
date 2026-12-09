import 'dart:typed_data';

import 'package:communication_platform/app/design_system/app_theme.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/groups/presentation/group_components.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/presentation/chat_list_row.dart';
import 'package:communication_platform/features/synchronization/domain/sync_model.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _alice = '00000000-0000-0000-0000-0000000000a1';
const _bob = '00000000-0000-0000-0000-0000000000b2';
const _stranger1 = 'u-stranger-1';
const _stranger2 = 'u-stranger-2';

void main() {
  final strings = lookupAppLocalizations(const Locale('en'));
  final now = DateTime.utc(2026, 11, 1, 12);

  group('chatListItems', () {
    test('names contacts by presentationName, unknown peers by "Unknown user", '
        'and seeds only unknown peer avatars', () {
      final items = chatListItems(
        [
          _summary('c-alice', peer: _alice, minutesAgo: 1),
          _summary('c-bob', peer: _bob, minutesAgo: 2),
          _summary('c-s1', peer: _stranger1, minutesAgo: 3),
          _summary('c-s2', peer: _stranger2, minutesAgo: 4),
          _summary('c-group', kind: ConversationKind.group, title: 'Team'),
          _summary('c-saved', kind: ConversationKind.saved, minutesAgo: 5),
        ],
        contacts: const [
          ContactProjection(
            userId: _alice,
            username: 'alice_u',
            trustState: ContactTrustState.verified,
            authenticatedProfile: AuthenticatedProfile(
              displayName: 'Alice Smith',
              avatarSeed: 42,
              version: 1,
              authorDeviceId: 'd1',
            ),
          ),
          ContactProjection(
            userId: _bob,
            username: 'bob_u',
            trustState: ContactTrustState.unverified,
          ),
        ],
        now: now,
        strings: strings,
      );

      final byId = {for (final item in items) item.conversationId: item};
      expect(byId['c-alice']!.title, 'Alice Smith');
      expect(byId['c-alice']!.avatarSeed, 42);
      expect(byId['c-bob']!.title, 'bob_u');
      expect(byId['c-bob']!.avatarSeed, isNull);
      expect(byId['c-s1']!.title, 'Unknown user');
      expect(byId['c-s1']!.avatarSeed, groupAvatarSeed(_stranger1));
      expect(byId['c-s2']!.title, 'Unknown user');
      expect(byId['c-s2']!.avatarSeed, groupAvatarSeed(_stranger2));
      expect(byId['c-s1']!.avatarSeed, isNot(byId['c-s2']!.avatarSeed));
      expect(byId['c-group']!.title, 'Team');
      expect(byId['c-group']!.avatarSeed, isNull);
      expect(byId['c-saved']!.title, strings.savedMessagesTitle);
      expect(byId['c-saved']!.avatarSeed, isNull);
    });

    testWidgets('two unknown peers draw different avatar colors while a named '
        'contact keeps its avatar', (tester) async {
      final items = chatListItems(
        [
          _summary('c-alice', peer: _alice, minutesAgo: 1),
          _summary('c-s1', peer: _stranger1, minutesAgo: 2),
          _summary('c-s2', peer: _stranger2, minutesAgo: 3),
        ],
        contacts: const [
          ContactProjection(
            userId: _alice,
            username: 'alice_u',
            trustState: ContactTrustState.verified,
            authenticatedProfile: AuthenticatedProfile(
              displayName: 'Alice Smith',
              avatarSeed: 42,
              version: 1,
              authorDeviceId: 'd1',
            ),
          ),
        ],
        now: now,
        strings: strings,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                for (final item in items)
                  ChatListRow(
                    key: ValueKey('row-${item.conversationId}'),
                    item: item,
                    onTap: () {},
                  ),
              ],
            ),
          ),
        ),
      );

      ContactAvatar avatarFor(String conversationId) => tester.widget(
        find.descendant(
          of: find.byKey(ValueKey('row-$conversationId')),
          matching: find.byType(ContactAvatar),
        ),
      );

      Color colorFor(String conversationId) => tester
          .widget<CircleAvatar>(
            find.descendant(
              of: find.byKey(ValueKey('row-$conversationId')),
              matching: find.byType(CircleAvatar),
            ),
          )
          .backgroundColor!;

      expect(avatarFor('c-alice').authenticatedSeed, 42);
      expect(avatarFor('c-s1').authenticatedSeed, groupAvatarSeed(_stranger1));
      expect(avatarFor('c-s2').authenticatedSeed, groupAvatarSeed(_stranger2));
      expect(colorFor('c-s1'), isNot(colorFor('c-s2')));
    });
  });

  group('chatHeldSenderItems', () {
    testWidgets('two unknown held senders draw different avatar colors while '
        'a known sender keeps its username avatar', (tester) async {
      final held = chatHeldSenderItems(
        [
          HeldSender(userId: _alice, count: 1, latestHeldAt: now),
          HeldSender(userId: _stranger1, count: 1, latestHeldAt: now),
          HeldSender(userId: _stranger2, count: 2, latestHeldAt: now),
        ],
        contacts: const [
          ContactProjection(
            userId: _alice,
            username: 'alice_u',
            trustState: ContactTrustState.unverified,
          ),
        ],
        unknownUser: strings.userUnknown,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                for (final sender in held)
                  ChatHeldSenderRow(
                    key: ValueKey('held-${sender.userId}'),
                    sender: sender,
                    onTap: () {},
                  ),
              ],
            ),
          ),
        ),
      );

      Color colorFor(String userId) => tester
          .widget<CircleAvatar>(
            find.descendant(
              of: find.byKey(ValueKey('held-$userId')),
              matching: find.byType(CircleAvatar),
            ),
          )
          .backgroundColor!;

      expect(held[0].sender, '@alice_u');
      expect(held[0].avatarSeed, isNull);
      expect(held[1].sender, 'Unknown user');
      expect(held[1].avatarSeed, groupAvatarSeed(_stranger1));
      expect(held[2].sender, 'Unknown user');
      expect(held[2].avatarSeed, groupAvatarSeed(_stranger2));
      expect(colorFor(_stranger1), isNot(colorFor(_stranger2)));
    });

    test('filters snapshot, blocked, verified, expired claims and merges '
        'live claims cleanly', () {
      final items = chatHeldSenderItems(
        [HeldSender(userId: _alice, count: 3, latestHeldAt: now)],
        contacts: const [
          ContactProjection(
            userId: _alice,
            username: 'alice_u',
            trustState: ContactTrustState.unverified,
          ),
          ContactProjection(
            userId: _bob,
            username: 'bob_u',
            trustState: ContactTrustState.verified,
            directTrustState: DirectConversationTrustState.mutual,
          ),
        ],
        claims: [
          _claim(_alice, receivedAtMs: nowMs + 1000),
          _claim(_bob, receivedAtMs: nowMs + 1000),
          _claim(_stranger1, receivedAtMs: nowMs + 1000, fromSnapshot: true),
          _claim(
            _stranger2,
            receivedAtMs: nowMs - const Duration(days: 31).inMilliseconds,
          ),
        ],
        unknownUser: strings.userUnknown,
        now: now,
      );

      expect(items, hasLength(1));
      expect(items.single.userId, _alice);
      expect(items.single.hasLiveClaim, isTrue);
      expect(items.single.count, 3);
    });

    test(
      'replaces direct previews outside MUTUAL and isolates rtl awaiting',
      () {
        final rtlStrings = lookupAppLocalizations(const Locale('fa'));
        final items = chatListItems(
          [
            _summary('c-mutual', peer: 'u-m', minutesAgo: 1),
            _summary('c-wait', peer: 'u-w', minutesAgo: 2),
          ],
          contacts: const [
            ContactProjection(
              userId: 'u-m',
              username: 'm',
              trustState: ContactTrustState.verified,
              directTrustState: DirectConversationTrustState.mutual,
            ),
            ContactProjection(
              userId: 'u-w',
              username: 'w',
              trustState: ContactTrustState.verified,
              directTrustState: DirectConversationTrustState.awaitingPeer,
            ),
          ],
          now: now,
          strings: rtlStrings,
          rtl: true,
        );
        expect(items[0].preview, 'hello');
        expect(items[1].preview, contains('\u2066@w\u2069'));
      },
    );
  });
}

ConversationSummary _summary(
  String id, {
  String? peer,
  ConversationKind kind = ConversationKind.direct,
  String? title,
  int minutesAgo = 0,
}) => ConversationSummary(
  conversationId: id,
  kind: kind,
  peerUserId: peer,
  lastMessage: 'hello',
  lastActivityMs: nowMs - minutesAgo * 60000,
  unreadCount: 0,
  mutedUntil: null,
  draft: null,
  pinnedMessageIds: const {},
  displayTitle: title,
);

PeerVerificationClaim _claim(
  String peerUserId, {
  String subjectUserId = 'own-id',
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

final nowMs = DateTime.utc(2026, 11, 1, 12).millisecondsSinceEpoch;
