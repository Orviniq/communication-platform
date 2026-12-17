import 'dart:async';

import 'package:communication_platform/app/app.dart';
import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/attachment_providers.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/dependencies/server_config_limits.dart';
import 'package:communication_platform/app/dependencies/signal_providers.dart';
import 'package:communication_platform/app/dependencies/sync_providers.dart';
import 'package:communication_platform/app/dependencies/voice_room_providers.dart';
import 'package:communication_platform/app/design_system/app_theme.dart';
import 'package:communication_platform/core/application/ports/time_source.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/groups/presentation/group_components.dart';
import 'package:communication_platform/features/local_storage/infrastructure/database/local_database.dart';
import 'package:communication_platform/features/messaging/application/conversation_timeline.dart';
import 'package:communication_platform/features/messaging/domain/conversation_model.dart';
import 'package:communication_platform/features/messaging/presentation/chat_list_row.dart';
import 'package:communication_platform/features/messaging/presentation/direct_chat_page.dart';
import 'package:communication_platform/features/server_config/domain/server_config_model.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/authentication_harness.dart';

const _narrow = Size(360, 800);
const _alice = '00000000-0000-0000-0000-0000000000a1';
const _stranger1 = '1a2b3c4d5e6f70818293a4b5-1';
const _stranger2 = '1a2b3c4d5e6f70818293a4b5-2';

void main() {
  group('Chats list on the real router', () {
    testWidgets('an unknown peer shows "Unknown user" and no text with "…", '
        'and waits for contacts before showing rows', (tester) async {
      final contacts = StreamController<List<ContactProjection>>();
      addTearDown(contacts.close);

      await _pumpRouterApp(
        tester,
        summaries: [
          _summary('c-alice', peer: _alice, minutesAgo: 1),
          _summary('c-s1', peer: _stranger1, minutesAgo: 2),
          _summary('c-s2', peer: _stranger2, minutesAgo: 3),
        ],
        contactsStream: contacts.stream,
      );

      // Before the contacts store answers, no row and no "Unknown user" flash.
      expect(find.byType(ChatListRow), findsNothing);
      expect(find.text('Unknown user'), findsNothing);
      expect(find.text('Loading chats'), findsOneWidget);

      contacts.add([
        const ContactProjection(
          userId: _alice,
          username: 'alice_u',
          trustState: ContactTrustState.verified,
          directTrustState: DirectConversationTrustState.mutual,
          authenticatedProfile: AuthenticatedProfile(
            displayName: 'Alice Smith',
            avatarSeed: 7,
            version: 1,
            authorDeviceId: 'd1',
          ),
        ),
      ]);
      await _settle(tester);

      expect(find.text('Alice Smith'), findsOneWidget);
      expect(find.text('Unknown user'), findsNWidgets(2));
      expect(find.textContaining('…'), findsNothing);

      final avatars = tester
          .widgetList<ContactAvatar>(find.byType(ContactAvatar))
          .toList();
      expect(avatars[0].authenticatedSeed, 7);
      expect(avatars[1].authenticatedSeed, groupAvatarSeed(_stranger1));
      expect(avatars[2].authenticatedSeed, groupAvatarSeed(_stranger2));
    });

    testWidgets('a contacts error counts as an empty store and shows "Unknown '
        'user"', (tester) async {
      final contacts = StreamController<List<ContactProjection>>();
      addTearDown(contacts.close);

      await _pumpRouterApp(
        tester,
        summaries: [_summary('c-s1', peer: _stranger1)],
        contactsStream: contacts.stream,
      );

      contacts.addError(StateError('contacts read failed'));
      await _settle(tester);

      expect(find.text('Unknown user'), findsOneWidget);
      expect(find.textContaining('…'), findsNothing);
    });

    testWidgets('in Persian a Chats row for an unknown peer shows '
        '"کاربر ناشناس"', (tester) async {
      await _pumpRouterApp(
        tester,
        summaries: [_summary('c-s1', peer: _stranger1)],
        contactsStream: Stream.value(const []),
        locale: const Locale('fa'),
      );

      expect(find.text('کاربر ناشناس'), findsOneWidget);
      expect(find.textContaining('…'), findsNothing);
    });

    testWidgets('Chats search shows "Unknown user" for an unknown peer', (
      tester,
    ) async {
      await _pumpRouterApp(
        tester,
        summaries: [_summary('c-s1', peer: _stranger1)],
        contactsStream: Stream.value(const []),
      );

      await tester.tap(find.byKey(const ValueKey('chats-search-action')));
      await _settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('chats-search-field')),
        'Unknown user',
      );
      await _settle(tester);

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chats-search-chat-c-s1')),
          matching: find.text('Unknown user'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('…'), findsNothing);
    });
  });

  group('Direct chat header and panel', () {
    testWidgets('waits for contact answer without showing "Unknown user", '
        'then shows "Unknown user" with an id-seeded avatar or the contact '
        'name', (tester) async {
      final contact = StreamController<ContactProjection?>();
      addTearDown(contact.close);

      final sentAt = DateTime.utc(2026, 10, 18, 9);
      final message = ConversationMessage(
        messageId: 'm-1',
        conversationId: 'c-s1',
        senderUserId: userId,
        senderDeviceId: 'd1',
        text: 'hello?',
        replyToMessageId: null,
        quoteFallback: null,
        createdMs: sentAt.millisecondsSinceEpoch,
        orderingMs: sentAt.millisecondsSinceEpoch,
        orderingEventId: 'e-1',
        timestampState: MessageTimestampState.plausible,
        revision: 0,
        edited: false,
        deletedForEveryone: false,
        deletedForMe: false,
        pinned: false,
        unread: false,
        transportState: MessageTransportState.relayAccepted,
        receiptState: MessageReceiptState.none,
        reactions: const [],
      );

      await _pumpDirectChat(
        tester,
        peerUserId: _stranger1,
        conversationId: 'c-s1',
        contactStream: contact.stream,
        messages: [message],
        now: sentAt.add(const Duration(hours: 2)),
      );

      // While contact read has not answered: no "Unknown user" word in header
      // or panel, and no withdrawn undelivered hint.
      expect(find.text('Unknown user'), findsNothing);
      expect(find.textContaining('Not delivered yet'), findsNothing);

      // Resolves as absent -> "Unknown user" in header and unverified panel
      // without "@", id-seeded avatar.
      contact.add(null);
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Unknown user'),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Messages start once you and Unknown user have verified each other. '
          'Compare safety numbers in person or on another trusted channel.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('@Unknown user'), findsNothing);
      final unknownAvatar = tester.widget<ContactAvatar>(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(ContactAvatar),
        ),
      );
      expect(unknownAvatar.authenticatedSeed, groupAvatarSeed(_stranger1));

      // Resolves as awaitingPeer -> "Samira" in header, @sam_u in panel.
      contact.add(
        const ContactProjection(
          userId: _stranger1,
          username: 'sam_u',
          trustState: ContactTrustState.verified,
          directTrustState: DirectConversationTrustState.awaitingPeer,
          authenticatedProfile: AuthenticatedProfile(
            displayName: 'Samira',
            avatarSeed: 9,
            version: 1,
            authorDeviceId: 'd2',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Samira')),
        findsOneWidget,
      );
      expect(find.textContaining('You verified @sam_u.'), findsOneWidget);
      final contactAvatar = tester.widget<ContactAvatar>(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(ContactAvatar),
        ),
      );
      expect(contactAvatar.authenticatedSeed, 9);

      // Resolves as mutual -> composer is shown.
      contact.add(
        const ContactProjection(
          userId: _stranger1,
          username: 'sam_u',
          trustState: ContactTrustState.verified,
          directTrustState: DirectConversationTrustState.mutual,
          authenticatedProfile: AuthenticatedProfile(
            displayName: 'Samira',
            avatarSeed: 9,
            version: 1,
            authorDeviceId: 'd2',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-composer-field')), findsOneWidget);
    });

    testWidgets('two unknown peers in direct chat draw different avatar '
        'colors, and a failed contact read counts as unknown', (tester) async {
      final first = StreamController<ContactProjection?>();
      addTearDown(first.close);
      await _pumpDirectChat(
        tester,
        peerUserId: _stranger1,
        conversationId: 'c-s1',
        contactStream: first.stream,
        messages: const [],
        now: DateTime.utc(2026, 10, 18, 9),
      );
      first.addError(StateError('contact read failed'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Unknown user'),
        ),
        findsOneWidget,
      );
      final firstColor = tester
          .widget<CircleAvatar>(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.byType(CircleAvatar),
            ),
          )
          .backgroundColor!;

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      await _pumpDirectChat(
        tester,
        peerUserId: _stranger2,
        conversationId: 'c-s2',
        contactStream: Stream.value(null),
        messages: const [],
        now: DateTime.utc(2026, 10, 18, 9),
      );
      await tester.pumpAndSettle();

      final secondColor = tester
          .widget<CircleAvatar>(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.byType(CircleAvatar),
            ),
          )
          .backgroundColor!;
      expect(firstColor, isNot(secondColor));
    });
  });
}

Future<void> _pumpRouterApp(
  WidgetTester tester, {
  required List<ConversationSummary> summaries,
  required Stream<List<ContactProjection>> contactsStream,
  Locale locale = const Locale('en'),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _narrow;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final harness = AuthenticationHarness();
  addTearDown(harness.close);
  final container = ProviderContainer(
    overrides: [
      appEnvironmentProvider.overrideWithValue(AppEnvironment.production),
      authenticationUseCasesProvider.overrideWithValue(harness.useCases),
      localDatabaseProvider.overrideWith(
        (ref) => Completer<LocalDatabase>().future,
      ),
      conversationSummariesProvider.overrideWith(
        (ref, userId) => Stream.value(summaries),
      ),
      contactListProvider.overrideWith((ref, userId) => contactsStream),
      heldSendersProvider.overrideWith((ref) => Stream.value(const [])),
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
}

Future<void> _pumpDirectChat(
  WidgetTester tester, {
  required String peerUserId,
  required String conversationId,
  required Stream<ContactProjection?> contactStream,
  required List<ConversationMessage> messages,
  required DateTime now,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _narrow;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final harness = AuthenticationHarness();
  addTearDown(harness.close);
  final container = ProviderContainer(
    overrides: [
      authenticationUseCasesProvider.overrideWithValue(harness.useCases),
      localDatabaseProvider.overrideWith(
        (ref) => Completer<LocalDatabase>().future,
      ),
      timeSourceProvider.overrideWithValue(_FixedClock(now)),
      conversationSummariesProvider.overrideWith(
        (ref, userId) => Stream.value(const []),
      ),
      contactListProvider.overrideWith((ref, userId) => Stream.value(const [])),
      contactProvider.overrideWith((ref, id) => contactStream),
      conversationMessagesProvider.overrideWith(
        (ref, request) => Stream.value(
          ConversationTimelineState(
            page: ConversationMessagePage(
              messages: messages,
              pinned: const [],
              hasMoreBefore: false,
            ),
            loadingBefore: false,
            olderLoadFailed: false,
          ),
        ),
      ),
      typingProjectionsProvider.overrideWith(
        (ref, id) => Stream.value(const []),
      ),
      localHistoryProvider.overrideWith(
        (ref, id) =>
            Stream.value((historyVersion: 0, deleteVersion: 0, draft: null)),
      ),
      conversationDraftProvider.overrideWith((ref, id) => null),
      peerStatusProvider.overrideWith((ref, id) => const Stream.empty()),
      attachmentCacheRootProvider.overrideWith(
        (ref) => Completer<Never>().future,
      ),
      publishedLimitsProvider.overrideWithValue(ServerConfig.fallback),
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
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        builder: (context, child) =>
            AppDesignSystem(child: child ?? const SizedBox.shrink()),
        home: DirectChatPage(
          peerUserId: peerUserId,
          conversationId: conversationId,
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

final class _FixedClock implements TimeSource {
  _FixedClock(this._now);

  final DateTime _now;

  @override
  DateTime now() => _now;
}

ConversationSummary _summary(
  String id, {
  required String peer,
  int minutesAgo = 0,
}) => ConversationSummary(
  conversationId: id,
  kind: ConversationKind.direct,
  peerUserId: peer,
  lastMessage: 'hello',
  lastActivityMs:
      DateTime.utc(2026, 10, 9).millisecondsSinceEpoch - minutesAgo * 60000,
  unreadCount: 0,
  mutedUntil: null,
  draft: null,
  pinnedMessageIds: const {},
);

Future<void> _settle(WidgetTester tester) async {
  for (var frame = 0; frame < 3; frame += 1) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}
