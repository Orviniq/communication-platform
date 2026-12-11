import 'dart:async';
import 'dart:typed_data';

import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/core_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/app/design_system/app_theme.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/fake_profile_ports.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/contacts/presentation/contact_components.dart';
import 'package:communication_platform/features/contacts/presentation/contact_profile_page.dart';
import 'package:communication_platform/features/contacts/presentation/contacts_new_page.dart';
import 'package:communication_platform/features/contacts/presentation/edit_profile_page.dart';
import 'package:communication_platform/features/contacts/presentation/safety_number_page.dart';
import 'package:communication_platform/features/settings/presentation/safety_numbers_page.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../support/authentication_harness.dart';

void main() {
  testWidgets('profile confirms remove and private block in Persian RTL', (
    tester,
  ) async {
    final local = _RecordingContactLocal();
    await _pump(
      tester,
      const ContactProfilePage(
        userId: _peerId,
        contact: ContactProjection(
          userId: _peerId,
          username: 'peer_name',
          trustState: ContactTrustState.verified,
        ),
      ),
      locale: const Locale('fa'),
      contactManagement: ContactManagementService(
        local: local,
        sync: const _TestContactSync(),
        userId: 'self',
        deviceId: 'self-device',
      ),
    );
    final strings = AppLocalizations.of(
      tester.element(find.byType(ContactProfilePage)),
    );
    expect(
      Directionality.of(tester.element(find.byType(ContactProfilePage))),
      TextDirection.rtl,
    );
    final remove = find.text(strings.contactRemoveAction);
    await tester.scrollUntilVisible(remove, 150);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(
      find.text(strings.contactRemoveConfirmation('@peer_name')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('contact-action-confirm')));
    await tester.pumpAndSettle();
    expect(local.removed, [_peerId]);

    final block = find.text(strings.contactBlockAction);
    await tester.scrollUntilVisible(block, 120);
    await tester.tap(block);
    await tester.pumpAndSettle();
    expect(find.text(strings.contactBlockConfirmation), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('contact-action-confirm')));
    await tester.pumpAndSettle();
    expect(local.blocked, [(_peerId, true)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('chat profile confirms a nameless mutual contact in Persian', (
    tester,
  ) async {
    final local = _RecordingContactLocal();
    final router = _contactRouter();
    addTearDown(router.dispose);
    await _pump(
      tester,
      const SizedBox.shrink(),
      router: router,
      projection: const ContactProjection(
        userId: _peerId,
        username: '',
        trustState: ContactTrustState.verified,
        directTrustState: DirectConversationTrustState.mutual,
        isSavedContact: false,
      ),
      locale: const Locale('fa'),
      textScale: 2,
      contactManagement: ContactManagementService(
        local: local,
        sync: const _TestContactSync(),
        userId: _selfUserId,
        deviceId: _selfDeviceId,
        isSessionActive: () => true,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open-profile-by-id')));
    await tester.pumpAndSettle();
    final strings = AppLocalizations.of(
      tester.element(find.byType(ContactProfilePage)),
    );
    final add = find.text(strings.contactAddAction);
    await tester.scrollUntilVisible(add, 200);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.textContaining(strings.userUnknown), findsOneWidget);
    expect(find.textContaining(_peerId), findsNothing);
    expect(local.upserted, isEmpty);
    await tester.tap(find.text(strings.chatCancelAction));
    await tester.pumpAndSettle();
    expect(local.upserted, isEmpty);

    await tester.tap(add);
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('contact-action-confirm'));
    await tester.tap(save);
    await tester.tap(save, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(local.upserted, [(userId: _peerId, username: null)]);
    expect(find.byType(ContactProfilePage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final matches in [true, false]) {
    testWidgets('lookup route accepts matching extra only ($matches)', (
      tester,
    ) async {
      final local = _RecordingContactLocal();
      final router = _contactRouter(
        lookup: DirectoryUser(
          userId: matches ? _peerId : _selfUserId,
          username: 'exact_peer',
        ),
      );
      addTearDown(router.dispose);
      await _pump(
        tester,
        const SizedBox.shrink(),
        router: router,
        projection: const ContactProjection(
          userId: _peerId,
          username: '',
          trustState: ContactTrustState.unverified,
          isSavedContact: false,
        ),
        contactManagement: ContactManagementService(
          local: local,
          sync: const _TestContactSync(),
          userId: _selfUserId,
          deviceId: _selfDeviceId,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open-profile-by-id')));
      await tester.pumpAndSettle();
      final strings = AppLocalizations.of(
        tester.element(find.byType(ContactProfilePage)),
      );
      final verify = find.byKey(const ValueKey('contact-verify-action'));
      expect(tester.widget<ActionRow>(verify).onTap, isNotNull);
      final action = find.text(
        matches ? strings.contactAddAction : strings.contactFindByUsername,
      );
      expect(find.text('exact_peer'), matches ? findsOneWidget : findsNothing);
      await tester.scrollUntilVisible(action, 180);
      await tester.tap(action);
      await tester.pumpAndSettle();
      if (matches) {
        expect(local.upserted, [(userId: _peerId, username: 'exact_peer')]);
      } else {
        expect(local.upserted, isEmpty);
        expect(find.byType(ContactsNewPage), findsOneWidget);
        final field = find.byKey(const ValueKey('contacts-lookup-field'));
        expect(
          tester
              .widget<EditableText>(
                find.descendant(of: field, matching: find.byType(EditableText)),
              )
              .controller
              .text,
          isEmpty,
        );
      }
    });
  }

  testWidgets('Contacts/New pages cached rows, searches, and loads more', (
    tester,
  ) async {
    final contacts = List<ContactProjection>.generate(
      45,
      (index) => ContactProjection(
        userId: '$index',
        username: 'person_${index.toString().padLeft(2, '0')}',
        trustState: ContactTrustState.unverified,
      ),
    );
    final remote = _FakeLookupRemote();
    final service = DirectoryService(
      remote: remote,
      local: _RecordingContactLocal(),
    );

    await _pump(
      tester,
      ContactsNewPage(
        ownUserId: 'self',
        localDeviceId: 'self-device',
        contacts: Stream.value(contacts),
        directoryService: service,
      ),
    );

    expect(remote.calls, isEmpty);
    expect(find.text('person_00'), findsOneWidget);
    expect(find.text('person_20'), findsNothing);
    await tester.dragUntilVisible(
      find.byKey(const ValueKey('contacts-load-more')),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await tester.tap(find.byKey(const ValueKey('contacts-load-more')));
    await tester.pump();
    expect(find.text('person_20'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 2000));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('contacts-search-field')),
      'person_44',
    );
    await tester.pump();
    expect(find.text('person_44'), findsWidgets);
    expect(find.text('person_00'), findsNothing);
    expect(remote.calls, isEmpty);
  });

  testWidgets('Contacts/New finds a display name only on a verified contact', (
    tester,
  ) async {
    const profile = AuthenticatedProfile(
      displayName: 'Maryam',
      avatarSeed: 3,
      version: 1,
      authorDeviceId: 'device',
    );
    await _pump(
      tester,
      ContactsNewPage(
        ownUserId: 'self',
        localDeviceId: 'self-device',
        contacts: Stream.value(const [
          ContactProjection(
            userId: 'verified',
            username: 'first_friend',
            trustState: ContactTrustState.verified,
            authenticatedProfile: profile,
          ),
          ContactProjection(
            userId: 'unverified',
            username: 'second_friend',
            trustState: ContactTrustState.unverified,
            authenticatedProfile: profile,
          ),
        ]),
        directoryService: DirectoryService(
          remote: _FakeLookupRemote(),
          local: _RecordingContactLocal(),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('contacts-search-field')),
      '  MARYAM ',
    );
    await tester.pump();
    expect(find.text('Maryam'), findsOneWidget);
    expect(find.text('@first_friend'), findsOneWidget);
    expect(find.text('second_friend'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('contacts-search-field')),
      'friend',
    );
    await tester.pump();
    expect(find.text('Maryam'), findsOneWidget);
    expect(find.text('second_friend'), findsOneWidget);
  });

  testWidgets(
    'Contacts/New exact lookup validates locally, submits explicitly, and warns unverified',
    (tester) async {
      final remote = _FakeLookupRemote();
      final local = _RecordingContactLocal();
      final page = ContactsNewPage(
        ownUserId: 'self',
        localDeviceId: 'self-device',
        contacts: Stream.value(const []),
        directoryService: DirectoryService(remote: remote, local: local),
      );
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => page),
          GoRoute(
            path: '/chats/direct/:userId',
            builder: (_, _) =>
                const Scaffold(body: Text('Direct conversation')),
          ),
        ],
      );
      addTearDown(router.dispose);
      await _pump(
        tester,
        page,
        router: router,
        contactManagement: ContactManagementService(
          local: local,
          sync: const _TestContactSync(),
          userId: 'self',
          deviceId: 'self-device',
        ),
      );

      final lookupField = find.byKey(const ValueKey('contacts-lookup-field'));
      final submitButton = find.byKey(const ValueKey('contacts-lookup-submit'));

      await tester.enterText(lookupField, 'ab');
      await tester.pump();
      expect(remote.calls, isEmpty);

      await tester.tap(submitButton);
      await tester.pumpAndSettle();
      expect(
        find.text('Enter 3 to 32 letters, digits, or underscores.'),
        findsOneWidget,
      );
      expect(remote.calls, isEmpty);

      await tester.enterText(lookupField, '  Alice_01 ');
      await tester.pump();
      expect(remote.calls, isEmpty);

      await tester.tap(submitButton);
      await tester.pumpAndSettle();

      expect(remote.calls, ['alice_01']);
      expect(local.upserted, isEmpty);
      expect(
        find.byKey(const ValueKey('contacts-lookup-match')),
        findsOneWidget,
      );
      expect(find.text('@alice_01'), findsOneWidget);
      expect(
        find.textContaining('verify safety number before trusting'),
        findsOneWidget,
      );
      final open = find.byKey(const ValueKey('contacts-lookup-open-chat'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.text('Direct conversation'), findsOneWidget);
      expect(local.upserted, isEmpty);
      router.pop();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('contacts-lookup-open-profile')),
        findsOneWidget,
      );
      final add = find.byKey(const ValueKey('contacts-lookup-add'));
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(local.upserted.single.username, 'alice_01');
    },
  );

  testWidgets(
    'Contacts/New exact lookup handles 404, 429 ceiling wait, and 503 retry',
    (tester) async {
      final remote = _FakeLookupRemote(
        responses: [
          const Result.failure(BackendFailure(BackendFailureCode.notFound)),
          const Result.failure(
            BackendFailure(
              BackendFailureCode.throttled,
              retryAfter: Duration(seconds: 3601),
            ),
          ),
          const Result.failure(
            BackendFailure(
              BackendFailureCode.throttled,
              retryAfter: Duration(seconds: 61),
            ),
          ),
          const Result.failure(BackendFailure(BackendFailureCode.unavailable)),
          const Result.success(
            DirectoryUser(userId: _peerId, username: 'alice'),
          ),
        ],
      );
      final local = _RecordingContactLocal();
      await _pump(
        tester,
        ContactsNewPage(
          ownUserId: 'self',
          localDeviceId: 'self-device',
          contacts: Stream.value(const []),
          directoryService: DirectoryService(remote: remote, local: local),
        ),
        contactManagement: ContactManagementService(
          local: local,
          sync: const _TestContactSync(),
          userId: 'self',
          deviceId: 'self-device',
        ),
      );

      final lookupField = find.byKey(const ValueKey('contacts-lookup-field'));
      final submitButton = find.byKey(const ValueKey('contacts-lookup-submit'));

      await tester.enterText(lookupField, 'alice');
      await tester.tap(submitButton);
      await tester.pumpAndSettle();
      expect(
        find.text('No account can be found by that name.'),
        findsOneWidget,
      );

      await tester.tap(submitButton);
      await tester.pumpAndSettle();
      expect(find.textContaining('2 hours'), findsOneWidget);

      await tester.tap(submitButton);
      await tester.pumpAndSettle();
      expect(find.textContaining('2 minutes'), findsOneWidget);

      await tester.tap(submitButton);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('contacts-lookup-error')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('contacts-lookup-retry')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('contacts-lookup-match')),
        findsOneWidget,
      );
      expect(remote.calls, hasLength(5));
    },
  );

  testWidgets('Contacts/New lookup renders in Persian RTL without overflow', (
    tester,
  ) async {
    final remote = _FakeLookupRemote();
    final local = _RecordingContactLocal();
    await _pump(
      tester,
      ContactsNewPage(
        ownUserId: 'self',
        localDeviceId: 'self-device',
        contacts: Stream.value(const []),
        directoryService: DirectoryService(remote: remote, local: local),
      ),
      locale: const Locale('fa'),
      textScale: 2,
    );

    expect(
      tester
          .widget<Directionality>(find.byType(Directionality).first)
          .textDirection,
      TextDirection.rtl,
    );
    await tester.enterText(
      find.byKey(const ValueKey('contacts-lookup-field')),
      'alice',
    );
    await tester.tap(find.byKey(const ValueKey('contacts-lookup-submit')));
    await tester.pumpAndSettle();
    expect(find.text('@alice'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'contact profile cannot enable messaging from cached profile data',
    (tester) async {
      const contact = ContactProjection(
        userId: 'peer',
        username: 'backend_name',
        trustState: ContactTrustState.invalidDevice,
        authenticatedProfile: AuthenticatedProfile(
          displayName: 'Forged Display Name',
          avatarSeed: 8,
          version: 1,
          authorDeviceId: 'device',
        ),
      );

      await _pump(
        tester,
        const ContactProfilePage(userId: 'peer', contact: contact),
      );

      expect(find.text('backend_name'), findsWidgets);
      expect(find.text('Forged Display Name'), findsNothing);
      final messageTile = tester.widget<ListTile>(
        find.widgetWithText(ListTile, 'Message'),
      );
      expect(messageTile.enabled, isFalse);
    },
  );

  testWidgets(
    'Safety Number uses exact master keys and explicit confirmation',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final identity = _identity();
      final trust = ContactTrustRecord(
        userId: _peerId,
        state: ContactTrustState.unverified,
        identity: identity,
        logHeadSequence: 0,
        logHeadHash: Uint8List(32),
      );
      final authentication = _SafetyAuthentication(trust);
      final local = _TrustLocal(trust);

      await _pump(
        tester,
        SafetyNumberPage(
          userId: _peerId,
          authentication: authentication,
          local: local,
        ),
        locale: const Locale('fa'),
      );

      expect(
        tester
            .widget<Directionality>(find.byType(Directionality).first)
            .textDirection,
        TextDirection.rtl,
      );
      expect(find.byType(QrImageView), findsOneWidget);
      expect(
        SafetyFingerprint(_bytes(32, 17)).qrValue,
        startsWith('CP-SAFETY-V1:'),
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('safety-qr')))
            .getSemanticsData()
            .flagsCollection
            .isImage,
        isTrue,
      );
      final confirm = find.byKey(const ValueKey('safety-confirm'));
      await tester.drag(find.byType(ListView), const Offset(0, -700));
      await tester.pumpAndSettle();
      expect(tester.widget<AppButton>(confirm).onPressed, isNull);

      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      expect(tester.widget<AppButton>(confirm).onPressed, isNotNull);
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(
        authentication.confirmedMaster,
        orderedEquals(identity.masterPublic),
      );
      expect(authentication.trust.state, ContactTrustState.verified);
      semantics.dispose();
    },
  );

  testWidgets('invalid device state exposes no confirmation bypass', (
    tester,
  ) async {
    final trust = ContactTrustRecord(
      userId: _peerId,
      state: ContactTrustState.invalidDevice,
      identity: _identity(),
    );

    await _pump(
      tester,
      SafetyNumberPage(
        userId: _peerId,
        authentication: _SafetyAuthentication(trust),
        local: _TrustLocal(trust),
      ),
    );

    expect(
      find.byKey(const ValueKey('safety-state-invalidDevice')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('safety-confirm')), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets(
    'Safety Number shows one-way awaiting message after confirm and hides confirm when blocked',
    (tester) async {
      final identity = _identity();
      final trust = ContactTrustRecord(
        userId: _peerId,
        state: ContactTrustState.unverified,
        identity: identity,
        logHeadSequence: 0,
        logHeadHash: Uint8List(32),
      );
      final authentication = _SafetyAuthentication(trust);
      final local = _TrustLocal(
        trust,
        username: 'peer_name',
        directTrustState: DirectConversationTrustState.awaitingPeer,
      );

      await _pump(
        tester,
        SafetyNumberPage(
          userId: _peerId,
          authentication: authentication,
          local: local,
        ),
      );

      final confirm = find.byKey(const ValueKey('safety-confirm'));
      await tester.drag(find.byType(ListView), const Offset(0, -700));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 700));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'You verified @peer_name. Messages start once @peer_name verifies you too.',
        ),
        findsOneWidget,
      );

      final mutualAuth = _SafetyAuthentication(trust);
      final mutualLocal = _TrustLocal(
        trust,
        username: 'peer_name',
        directTrustState: DirectConversationTrustState.mutual,
      );
      await _pump(
        tester,
        SafetyNumberPage(
          key: const ValueKey('safety-mutual'),
          userId: _peerId,
          authentication: mutualAuth,
          local: mutualLocal,
        ),
      );
      await tester.drag(find.byType(ListView), const Offset(0, -700));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('safety-confirm')));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 700));
      await tester.pumpAndSettle();
      expect(find.text('You verified @peer_name.'), findsOneWidget);

      final blockedLocal = _TrustLocal(
        trust,
        username: 'peer_name',
        blocked: true,
        directTrustState: DirectConversationTrustState.blocked,
      );
      await _pump(
        tester,
        SafetyNumberPage(
          key: const ValueKey('safety-blocked'),
          userId: _peerId,
          authentication: _SafetyAuthentication(trust),
          local: blockedLocal,
        ),
      );
      expect(
        find.text('You blocked this person. Unblock them to send messages.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('safety-confirm')), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
    },
  );

  testWidgets(
    'Safety Number shows localized error banner on confirmOutOfBand failure and clears it on retry success',
    (tester) async {
      final identity = _identity();
      final trust = ContactTrustRecord(
        userId: _peerId,
        state: ContactTrustState.unverified,
        identity: identity,
        logHeadSequence: 0,
        logHeadHash: Uint8List(32),
      );
      final authentication = _SafetyAuthentication(trust)
        ..nextConfirmResult = const Result.failure(
          TransportFailure(TransportFailureKind.offline),
        );
      final local = _TrustLocal(
        trust,
        username: 'peer_name',
        directTrustState: DirectConversationTrustState.awaitingPeer,
      );

      await _pump(
        tester,
        SafetyNumberPage(
          userId: _peerId,
          authentication: authentication,
          local: local,
        ),
      );
      final strings = AppLocalizations.of(
        tester.element(find.byType(SafetyNumberPage)),
      );

      final confirm = find.byKey(const ValueKey('safety-confirm'));
      await tester.drag(find.byType(ListView), const Offset(0, -700));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      // Displays inline danger Notice with localized contactActionFailed and does not show "You verified ...".
      expect(
        find.byKey(const ValueKey('safety-confirm-error')),
        findsOneWidget,
      );
      expect(find.text(strings.contactActionFailed), findsOneWidget);
      await tester.drag(find.byType(ListView), const Offset(0, 700));
      await tester.pumpAndSettle();
      expect(find.textContaining('You verified'), findsNothing);

      // Toggling checkbox clears the confirmation failure banner; confirming again succeeds.
      await tester.drag(find.byType(ListView), const Offset(0, -700));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('safety-confirm-error')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('safety-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('safety-confirm-error')), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, 700));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'You verified @peer_name. Messages start once @peer_name verifies you too.',
        ),
        findsOneWidget,
      );
    },
  );

  for (final locale in const [Locale('en'), Locale('fa')]) {
    testWidgets(
      '§5.11 contact trust status labels render on ContactsNew, ContactProfile, and SafetyNumbers (${locale.languageCode})',
      (tester) async {
        final contacts = const [
          ContactProjection(
            userId: 'u-mutual',
            username: 'u_mutual',
            trustState: ContactTrustState.verified,
            directTrustState: DirectConversationTrustState.mutual,
          ),
          ContactProjection(
            userId: 'u-awaiting',
            username: 'u_awaiting',
            trustState: ContactTrustState.verified,
            directTrustState: DirectConversationTrustState.awaitingPeer,
          ),
          ContactProjection(
            userId: 'u-claim',
            username: 'u_claim',
            trustState: ContactTrustState.unverified,
            hasUnauthenticatedClaim: true,
            directTrustState: DirectConversationTrustState.peerSaysVerified,
          ),
          ContactProjection(
            userId: 'u-unverified',
            username: 'u_unverified',
            trustState: ContactTrustState.unverified,
            directTrustState: DirectConversationTrustState.unverified,
          ),
          ContactProjection(
            userId: 'u-changed',
            username: 'u_changed',
            trustState: ContactTrustState.masterKeyChanged,
            directTrustState: DirectConversationTrustState.keyChanged,
          ),
          ContactProjection(
            userId: 'u-blocked',
            username: 'u_blocked',
            trustState: ContactTrustState.unverified,
            isBlocked: true,
            directTrustState: DirectConversationTrustState.blocked,
          ),
        ];

        final remote = _FakeLookupRemote();
        final service = DirectoryService(
          remote: remote,
          local: _RecordingContactLocal(),
        );

        await _pump(
          tester,
          ContactsNewPage(
            ownUserId: 'self',
            localDeviceId: 'self-device',
            contacts: Stream.value(contacts),
            directoryService: service,
          ),
          locale: locale,
          contactManagement: ContactManagementService(
            local: _RecordingContactLocal(),
            sync: const _TestContactSync(),
            userId: 'self',
            deviceId: 'self-device',
          ),
        );
        final strings = AppLocalizations.of(
          tester.element(find.byType(ContactsNewPage)),
        );
        for (final label in [
          strings.contactStatusMutual,
          strings.contactStatusAwaitingPeer,
          strings.contactStatusPeerSaysVerified,
          strings.contactStatusUnverified,
          strings.contactStatusKeyChanged,
          strings.contactBlocked,
        ]) {
          final target = find.text(label);
          await tester.scrollUntilVisible(
            target,
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(target, findsOneWidget);
        }
        expect(tester.takeException(), isNull);

        final harness = AuthenticationHarness();
        addTearDown(harness.close);
        final container = ProviderContainer(
          overrides: [
            authenticationUseCasesProvider.overrideWithValue(harness.useCases),
            contactListProvider.overrideWith(
              (ref, userId) => Stream.value(contacts),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container
            .read(authenticationControllerProvider.notifier)
            .login(username: 'reader', password: 'correct horse battery');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: locale,
              theme: AppTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) =>
                  AppDesignSystem(child: child ?? const SizedBox.shrink()),
              home: const SafetyNumbersPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        for (final label in [
          strings.contactStatusMutual,
          strings.contactStatusAwaitingPeer,
          strings.contactStatusPeerSaysVerified,
          strings.contactStatusUnverified,
          strings.contactStatusKeyChanged,
          strings.contactBlocked,
        ]) {
          final target = find.text(label);
          await tester.scrollUntilVisible(
            target,
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(target, findsOneWidget);
        }
        expect(
          tester
              .widget<ListTile>(
                find.byKey(const ValueKey('safety-number-u-blocked')),
              )
              .onTap,
          isNull,
        );
        expect(tester.takeException(), isNull);

        await _pump(
          tester,
          ContactProfilePage(userId: 'u-blocked', contact: contacts[5]),
          locale: locale,
        );
        expect(find.text(strings.contactBlocked), findsWidgets);
        final verifyRow = tester.widget<ActionRow>(
          find.byKey(const ValueKey('contact-verify-action')),
        );
        expect(verifyRow.onTap, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Edit Profile is localized and remains usable in RTL', (
    tester,
  ) async {
    await _pump(
      tester,
      EditProfilePage(
        service: ProfileService(
          remote: const _UnusedProfileRemote(),
          local: const _UnusedLocal(),
          authentication: const _UnusedAuthentication(),
          protection: const _UnusedProtection(),
          keyDistribution: const _UnusedDistribution(),
        ),
      ),
      locale: const Locale('fa'),
    );

    expect(
      tester
          .widget<Directionality>(find.byType(Directionality).first)
          .textDirection,
      TextDirection.rtl,
    );
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byType(AppButton), findsOneWidget);
  });

  testWidgets('a build with no profile adapter says so and offers no Save', (
    tester,
  ) async {
    // Every flavor but development composes the unsupported profile
    // ports, so a production build cannot publish a profile. It used to
    // claim a "development-only fake transport" instead and let the user
    // press Save into a generic error (ADR-045).
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(
      tester,
      const EditProfilePage(),
      environment: AppEnvironment.production,
    );

    expect(
      find.byKey(const ValueKey('profile-not-built-notice')),
      findsOneWidget,
    );
    expect(find.text('Not built yet'), findsOneWidget);
    expect(find.textContaining('cannot publish a profile yet'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('development-profile-transport-warning')),
      findsNothing,
    );
    expect(
      tester
          .widget<AppButton>(find.byKey(const ValueKey('profile-save')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('the development stand-in keeps its own distinct wording', (
    tester,
  ) async {
    await _pump(
      tester,
      const EditProfilePage(),
      publishing: ProfilePublishing.developmentStandIn,
    );

    expect(
      find.byKey(const ValueKey('development-profile-transport-warning')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('profile-not-built-notice')),
      findsNothing,
    );
  });

  test('publishing support is read from the composed adapters', () {
    expect(
      ProfilePublishing.fromPorts(
        const _ReadyProtection(),
        const _ReadyDistribution(),
      ),
      ProfilePublishing.available,
    );
    expect(
      ProfilePublishing.fromPorts(
        DevelopmentFakeProfileProtection(),
        DevelopmentFakeProfileKeyDistribution(),
      ),
      ProfilePublishing.developmentStandIn,
    );
    expect(
      ProfilePublishing.fromPorts(
        const _UnusedProtection(),
        const _UnusedDistribution(),
      ),
      ProfilePublishing.notBuilt,
    );

    for (final environment in AppEnvironment.values) {
      final container = ProviderContainer(
        overrides: [appEnvironmentProvider.overrideWithValue(environment)],
      );
      addTearDown(container.dispose);
      expect(
        container.read(profilePublishingProvider),
        ProfilePublishing.notBuilt,
      );
    }
    expect(ProfilePublishing.notBuilt.canPublish, isFalse);
  });

  testWidgets(
    'EditProfilePage pre-loads own profile, preserves unsaved edits across '
    'stream updates, validates, and publishes when available',
    (tester) async {
      final local = _RecordingProfileLocal();
      final remote = _RecordingProfileRemote();
      final service = ProfileService(
        remote: remote,
        local: local,
        authentication: const _UnusedAuthentication(),
        protection: _ReadyProfileProtection(DevelopmentFakeProfileProtection()),
        keyDistribution: _ReadyProfileKeyDistribution(
          DevelopmentFakeProfileKeyDistribution(),
        ),
      );
      final streamController =
          StreamController<AuthenticatedProfile?>.broadcast();
      addTearDown(streamController.close);

      await _pump(
        tester,
        EditProfilePage(
          service: service,
          initialProfile: const AuthenticatedProfile(
            displayName: 'Samira',
            avatarSeed: 2,
            version: 1,
            authorDeviceId: _selfDeviceId,
          ),
        ),
        ownProfileStream: streamController.stream,
      );

      expect(
        find.byKey(const ValueKey('development-profile-transport-warning')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('profile-not-built-notice')),
        findsNothing,
      );
      expect(find.text('Samira'), findsOneWidget);

      // Simulate an external stream update arriving after initial hydration while
      // user begins editing: unsaved display name and avatar selection must stay.
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.byKey(const ValueKey('profile-avatar-5')));
      streamController.add(
        const AuthenticatedProfile(
          displayName: 'RemoteOverwrite',
          avatarSeed: 0,
          version: 2,
          authorDeviceId: _selfDeviceId,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('RemoteOverwrite'), findsNothing);

      // Whitespace-only input fails validation and does not publish.
      await tester.ensureVisible(find.byKey(const ValueKey('profile-save')));
      await tester.tap(find.byKey(const ValueKey('profile-save')));
      await tester.pumpAndSettle();
      expect(remote.published, isEmpty);

      // Valid display name publishes selected avatar seed + trimmed name.
      await tester.enterText(find.byType(TextField), 'Samira Karimi');
      await tester.ensureVisible(find.byKey(const ValueKey('profile-save')));
      await tester.tap(find.byKey(const ValueKey('profile-save')));
      await tester.pumpAndSettle();
      expect(remote.published, hasLength(1));
      expect(local.writtenProfiles[_selfUserId]?.displayName, 'Samira Karimi');
      expect(local.writtenProfiles[_selfUserId]?.avatarSeed, 5);
    },
  );

  testWidgets(
    'EditProfilePage enforces max display name length in Persian RTL',
    (tester) async {
      final service = ProfileService(
        remote: _RecordingProfileRemote(),
        local: _RecordingProfileLocal(),
        authentication: const _UnusedAuthentication(),
        protection: _ReadyProfileProtection(DevelopmentFakeProfileProtection()),
        keyDistribution: _ReadyProfileKeyDistribution(
          DevelopmentFakeProfileKeyDistribution(),
        ),
      );
      await _pump(
        tester,
        EditProfilePage(service: service),
        locale: const Locale('fa'),
      );
      final strings = AppLocalizations.of(
        tester.element(find.byType(EditProfilePage)),
      );

      await tester.enterText(
        find.byType(TextField),
        List<String>.filled(65, 'س').join(),
      );
      expect(
        tester
            .widget<TextField>(find.byType(TextField))
            .controller
            ?.text
            .length,
        64,
      );

      await tester.enterText(find.byType(TextField), '   ');
      await tester.ensureVisible(find.byKey(const ValueKey('profile-save')));
      await tester.tap(find.byKey(const ValueKey('profile-save')));
      await tester.pumpAndSettle();

      expect(find.text(strings.profileInvalidName), findsOneWidget);
    },
  );

  testWidgets(
    'ContactProfilePage renders authenticated profile only for verified '
    'non-blocked peers',
    (tester) async {
      const profile = AuthenticatedProfile(
        displayName: 'Parisa Nouri',
        avatarSeed: 4,
        version: 1,
        authorDeviceId: 'dev-1',
      );

      await _pump(
        tester,
        const ContactProfilePage(
          userId: _peerId,
          contact: ContactProjection(
            userId: _peerId,
            username: 'parisa_u',
            trustState: ContactTrustState.verified,
            authenticatedProfile: profile,
          ),
        ),
      );
      expect(find.text('Parisa Nouri'), findsOneWidget);
      expect(find.textContaining('@parisa_u'), findsOneWidget);
      expect(
        tester
            .widget<ContactAvatar>(find.byType(ContactAvatar).first)
            .authenticatedSeed,
        4,
      );

      // Unverified peer must never show authenticated profile name or seed.
      await _pump(
        tester,
        const ContactProfilePage(
          userId: _peerId,
          contact: ContactProjection(
            userId: _peerId,
            username: 'parisa_u',
            trustState: ContactTrustState.unverified,
            authenticatedProfile: profile,
          ),
        ),
      );
      expect(find.text('Parisa Nouri'), findsNothing);
      expect(find.text('parisa_u'), findsWidgets);

      // Blocked peer must also suppress authenticated profile name and seed.
      await _pump(
        tester,
        const ContactProfilePage(
          userId: _peerId,
          contact: ContactProjection(
            userId: _peerId,
            username: 'parisa_u',
            trustState: ContactTrustState.verified,
            isBlocked: true,
            authenticatedProfile: profile,
          ),
        ),
      );
      expect(find.text('Parisa Nouri'), findsNothing);
    },
  );
}

GoRouter _contactRouter({DirectoryUser? lookup}) => GoRouter(
  initialLocation: '/chats/direct/$_peerId',
  routes: [
    GoRoute(
      path: '/chats/direct/:userId',
      builder: (context, state) => Scaffold(
        body: TextButton(
          key: const ValueKey('open-profile-by-id'),
          onPressed: () => context.push(
            '/contacts/${state.pathParameters['userId']}',
            extra: lookup,
          ),
          child: const Text('Open profile'),
        ),
      ),
    ),
    GoRoute(
      path: '/contacts/:userId',
      builder: (_, state) => ContactProfilePage(
        userId: state.pathParameters['userId']!,
        lookup: state.extra as DirectoryUser?,
      ),
    ),
    GoRoute(
      path: '/chats/new',
      builder: (_, _) => ContactsNewPage(
        ownUserId: _selfUserId,
        localDeviceId: _selfDeviceId,
        contacts: Stream.value(const []),
        directoryService: DirectoryService(
          local: const _UnusedLocal(),
          remote: _FakeLookupRemote(),
        ),
      ),
    ),
  ],
);

final class _ContactRouteAuth extends AuthenticationController {
  @override
  AuthenticationViewState build() => const AuthenticationViewState(
    access: AuthenticationRouteAccess.fullScope,
    operation: AuthenticationOperation.idle,
    userId: _selfUserId,
  );
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Locale locale = const Locale('en'),
  double textScale = 1,
  ContactManagementService? contactManagement,
  AppEnvironment environment = AppEnvironment.development,
  ProfilePublishing? publishing,
  Stream<AuthenticatedProfile?>? ownProfileStream,
  GoRouter? router,
  ContactProjection? projection,
}) async {
  Widget decorate(BuildContext context, Widget? child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: AppDesignSystem(child: child ?? const SizedBox.shrink()),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appEnvironmentProvider.overrideWithValue(environment),
        if (projection != null) ...[
          authenticationControllerProvider.overrideWith(_ContactRouteAuth.new),
          contactProvider.overrideWith((ref, id) => Stream.value(projection)),
          profileServiceProvider.overrideWith(
            (ref) => throw StateError('Offline'),
          ),
        ],
        if (publishing == ProfilePublishing.developmentStandIn) ...[
          profileProtectionProvider.overrideWith(
            (ref) => Future<ProfileProtectionPort>.value(
              DevelopmentFakeProfileProtection(),
            ),
          ),
          profileKeyDistributionProvider.overrideWith(
            (ref) => Future<ProfileKeyDistributionPort>.value(
              DevelopmentFakeProfileKeyDistribution(),
            ),
          ),
          profilePublishingProvider.overrideWithValue(
            ProfilePublishing.developmentStandIn,
          ),
        ],
        if (ownProfileStream != null)
          ownAuthenticatedProfileProvider.overrideWith(
            (ref) => ownProfileStream,
          ),
        if (contactManagement != null) ...[
          sessionContactManagementProvider.overrideWith(
            (ref) => contactManagement,
          ),
          contactManagementProvider((
            userId: 'self',
            deviceId: 'self-device',
          )).overrideWith((ref) => contactManagement),
        ],
      ],
      child: router == null
          ? MaterialApp(
              locale: locale,
              theme: AppTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: decorate,
              home: child,
            )
          : MaterialApp.router(
              locale: locale,
              theme: AppTheme.light(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: decorate,
              routerConfig: router,
            ),
    ),
  );
  await tester.pumpAndSettle();
}

const _peerId = '11111111-1111-4111-8111-111111111111';

Uint8List _bytes(int length, int value) =>
    Uint8List.fromList(List<int>.filled(length, value));

PeerIdentityPublic _identity() => PeerIdentityPublic(
  masterPublic: _bytes(32, 1),
  selfSigningPublic: _bytes(32, 2),
  userSigningPublic: _bytes(32, 3),
  masterSignature: _bytes(64, 4),
  version: 1,
);

final class _FakeLookupRemote implements UserLookupRemotePort {
  _FakeLookupRemote({List<Result<DirectoryUser>>? responses})
    : _responses = responses ?? const [];

  final List<Result<DirectoryUser>> _responses;
  final calls = <String>[];
  var _index = 0;

  @override
  Future<Result<DirectoryUser>> lookupUsername(String username) async {
    calls.add(username);
    if (_index < _responses.length) {
      return _responses[_index++];
    }
    return Result.success(DirectoryUser(userId: _peerId, username: username));
  }
}

final class _TestContactSync implements ContactSyncWritePort {
  const _TestContactSync();

  @override
  Future<Result<void>> write(
    Future<Result<ContactControlPayload?>> Function() mutation, {
    bool Function()? isSessionActive,
  }) async {
    if (isSessionActive?.call() == false) {
      return const Result.failure(
        CancellationFailure(CancellationFailureKind.lifecycleInterrupted),
      );
    }
    return (await mutation()).fold(
      onSuccess: (_) => const Result.success(null),
      onFailure: Result.failure,
    );
  }
}

final class _RecordingContactLocal extends _RecordingProfileLocal {
  final upserted = <({String userId, String? username})>[];
  final removed = <String>[];
  final blocked = <(String, bool)>[];

  @override
  Future<Result<ContactTrustRecord?>> readTrust(String userId) async =>
      Result.success(
        ContactTrustRecord(
          userId: userId,
          state: ContactTrustState.verified,
          identity: _identity(),
        ),
      );

  @override
  Future<DirectConversationTrustState> readDirectConversationTrustState(
    String userId,
  ) async => DirectConversationTrustState.mutual;

  @override
  Future<ContactEntryRecord?> readContactEntry(String userId) async => null;

  @override
  Future<String?> readKnownContactUsername(String userId) async => null;

  @override
  Future<Result<ContactEntryRecord>> removeLocalContact({
    required String userId,
    required String localDeviceId,
    required String ownUserId,
  }) async {
    removed.add(userId);
    return Result.success(
      ContactEntryRecord(
        targetUserId: Uint8List(16)..[15] = 1,
        authorDeviceId: Uint8List(16)..[15] = 2,
        revision: 2,
        present: false,
      ),
    );
  }

  @override
  Future<Result<BlockedPeerRecord>> setLocalBlock({
    required String userId,
    required bool blocked,
    required String localDeviceId,
    required String ownUserId,
  }) async {
    this.blocked.add((userId, blocked));
    return Result.success(
      BlockedPeerRecord(
        targetUserId: Uint8List(16)..[15] = 1,
        authorDeviceId: Uint8List(16)..[15] = 2,
        revision: 1,
        blocked: blocked,
      ),
    );
  }

  @override
  Future<Result<ContactEntryRecord>> saveLocalContact({
    required String userId,
    required String? username,
    required String localDeviceId,
    required String ownUserId,
  }) async {
    upserted.add((userId: userId, username: username));
    return Result.success(
      ContactEntryRecord(
        targetUserId: Uint8List(16)..[15] = 1,
        authorDeviceId: Uint8List(16)..[15] = 2,
        revision: 1,
        present: true,
        username: username ?? '',
      ),
    );
  }
}

final class _TrustLocal extends _UnusedLocal {
  const _TrustLocal(
    this.trust, {
    this.blocked = false,
    this.username,
    this.directTrustState = DirectConversationTrustState.awaitingPeer,
  });

  final ContactTrustRecord trust;
  final bool blocked;
  final String? username;
  final DirectConversationTrustState directTrustState;

  @override
  Future<Result<ContactTrustRecord?>> readTrust(String userId) async =>
      Result.success(trust);

  @override
  Future<BlockedPeerRecord?> readBlockedPeer(String userId) async => blocked
      ? BlockedPeerRecord(
          targetUserId: Uint8List(16)..[15] = 1,
          authorDeviceId: Uint8List(16)..[15] = 2,
          revision: 1,
          blocked: true,
        )
      : null;

  @override
  Future<ContactEntryRecord?> readContactEntry(String userId) async =>
      switch (username) {
        final name? => ContactEntryRecord(
          targetUserId: Uint8List(16)..[15] = 1,
          authorDeviceId: Uint8List(16)..[15] = 2,
          revision: 1,
          present: true,
          username: name,
        ),
        null => null,
      };

  @override
  Future<DirectConversationTrustState> readDirectConversationTrustState(
    String userId,
  ) async => blocked ? DirectConversationTrustState.blocked : directTrustState;
}

final class _SafetyAuthentication implements PeerAuthenticationService {
  _SafetyAuthentication(this.trust);

  ContactTrustRecord trust;
  Uint8List? confirmedMaster;
  Result<ContactTrustRecord>? nextConfirmResult;

  @override
  Future<Result<AuthenticatedPeer>> refreshPeer({
    required String userId,
    required bool requirePrekeys,
  }) async =>
      const Result.failure(SecurityFailure(SecurityFailureKind.policyBlocked));

  @override
  Future<Result<SafetyFingerprint>> safetyFingerprint(String userId) async =>
      Result.success(SafetyFingerprint(_bytes(32, 17)));

  @override
  Future<Result<ContactTrustRecord>> confirmOutOfBand({
    required String userId,
    required Uint8List exactMasterPublic,
  }) async {
    final next = nextConfirmResult;
    if (next != null) {
      nextConfirmResult = null;
      return next;
    }
    confirmedMaster = Uint8List.fromList(exactMasterPublic);
    trust = trust.copyWith(state: ContactTrustState.verified);
    return Result.success(trust);
  }

  @override
  Future<Result<void>> sendManualVerificationNotice(String userId) async =>
      const Result.success(null);
}

class _UnusedLocal implements ContactLocalPort {
  const _UnusedLocal();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnusedProfileRemote implements ProfileRemotePort {
  const _UnusedProfileRemote();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnusedAuthentication implements PeerAuthenticationService {
  const _UnusedAuthentication();

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnusedProtection implements ProfileProtectionPort {
  const _UnusedProtection();

  @override
  bool get isProductionReady => false;

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _UnusedDistribution implements ProfileKeyDistributionPort {
  const _UnusedDistribution();

  @override
  bool get isProductionReady => false;

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('unused');
}

final class _ReadyProtection extends _UnusedProtection {
  const _ReadyProtection();

  @override
  bool get isProductionReady => true;
}

final class _ReadyDistribution extends _UnusedDistribution {
  const _ReadyDistribution();

  @override
  bool get isProductionReady => true;
}

final class _ReadyProfileProtection implements ProfileProtectionPort {
  const _ReadyProfileProtection(this._inner);

  final ProfileProtectionPort _inner;

  @override
  bool get isProductionReady => true;

  @override
  Future<Result<(ProfileCiphertext, ProfileKeyMaterial, Uint8List)>> seal({
    required ProfileDraft profile,
    required String authorUserId,
    required String authorDeviceId,
    required int revision,
    Uint8List? previousHash,
  }) => _inner.seal(
    profile: profile,
    authorUserId: authorUserId,
    authorDeviceId: authorDeviceId,
    revision: revision,
    previousHash: previousHash,
  );

  @override
  Future<Result<OpenedProfile>> open({
    required ProfileCiphertext ciphertext,
    required String ownerUserId,
    required List<ProfileSigner> liveSigners,
    required ProfileKeyMaterial key,
  }) => _inner.open(
    ciphertext: ciphertext,
    ownerUserId: ownerUserId,
    liveSigners: liveSigners,
    key: key,
  );
}

final class _ReadyProfileKeyDistribution implements ProfileKeyDistributionPort {
  const _ReadyProfileKeyDistribution(this._inner);

  final ProfileKeyDistributionPort _inner;

  @override
  bool get isProductionReady => true;

  @override
  Future<Result<void>> publish({
    required String ownerUserId,
    required int profileVersion,
    required ProfileKeyMaterial key,
    required ProfileDraft draft,
    required Uint8List recordHash,
  }) => _inner.publish(
    ownerUserId: ownerUserId,
    profileVersion: profileVersion,
    key: key,
    draft: draft,
    recordHash: recordHash,
  );

  @override
  Future<Result<ProfileKeyMaterial?>> receive({
    required String ownerUserId,
    required int profileVersion,
  }) =>
      _inner.receive(ownerUserId: ownerUserId, profileVersion: profileVersion);
}

final class _RecordingProfileRemote implements ProfileRemotePort {
  final published = <ProfileCiphertext>[];

  @override
  Future<Result<ProfileCiphertext?>> fetchOwnProfile() async =>
      const Result.success(null);

  @override
  Future<Result<ProfileCiphertext?>> fetchProfile({
    required String userId,
  }) async => const Result.success(null);

  @override
  Future<Result<void>> publishOwnProfile(ProfileCiphertext profile) async {
    published.add(profile);
    return const Result.success(null);
  }
}

const _selfUserId = '10000000-0000-4000-8000-000000000001';
const _selfDeviceId = '10000000-0000-4000-8000-000000000002';

final class _RecordingProfileLocal extends _UnusedLocal {
  final writtenProfiles = <String, AuthenticatedProfile?>{};

  @override
  Future<Result<LocalAccountIdentity>> readLocalIdentity() async {
    final compact = _selfUserId.replaceAll('-', '');
    final identityPackage = BytesBuilder(copy: false)
      ..add('CPIDV001'.codeUnits)
      ..addByte(0)
      ..add([
        for (var index = 0; index < compact.length; index += 2)
          int.parse(compact.substring(index, index + 2), radix: 16),
      ])
      ..add(Uint8List(32))
      ..add(Uint8List(32))
      ..add(Uint8List(32))
      ..add(Uint8List(64))
      ..add([0, 0])
      ..add([0, 0, 0, 0])
      ..add(Uint8List(96));
    return Result.success(
      LocalAccountIdentity(
        userId: _selfUserId,
        deviceId: _selfDeviceId,
        username: 'samira_u',
        identityPackage: IdentityKeyPackage.fromNative(
          identityPackage.toBytes(),
        ),
      ),
    );
  }

  @override
  Future<Result<void>> writeProfile(
    String userId,
    ProfileCiphertext ciphertext,
    AuthenticatedProfile? authenticated,
  ) async {
    writtenProfiles[userId] = authenticated;
    return const Result.success(null);
  }
}
