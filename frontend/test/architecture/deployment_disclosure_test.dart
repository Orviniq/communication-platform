import 'dart:convert';
import 'dart:io';

import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/config/deployment_disclosure.dart';
import 'package:communication_platform/app/config/sustained_delivery_gate.dart';
import 'package:communication_platform/features/devices/application/acknowledge_deployment_disclosure.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _catalogue(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

/// The user-facing side of ADR-045 and ADR-052: what a build says it is, to
/// whom, what must move before that statement may change, and what is owed to
/// somebody who accepted an older one.
void main() {
  test('only a build that is handed to someone else carries a disclosure', () {
    // ADR-076 hands production builds to named people, so production states
    // what it is. The development flavor is never distributed and names itself
    // in its own banner, so it carries no statement that could reach a build
    // nobody is handed.
    expect(
      AppEnvironment.production.deploymentDisclosure,
      same(DeploymentDisclosure.distributed),
    );
    expect(AppEnvironment.development.deploymentDisclosure, isNull);
    // And there is no third build for the statement to reach: the beta
    // environment went with the flavor that carried it (ADR-075, ADR-076).
    expect(AppEnvironment.values, const [
      AppEnvironment.development,
      AppEnvironment.production,
    ]);
  });

  test('the disclosure states every fact ADR-052 requires, in order', () {
    expect(DeploymentDisclosure.distributed.points, const [
      DisclosurePoint.noIndependentReview,
      DisclosurePoint.bestEffortDelivery,
      DisclosurePoint.messagesExpireUnread,
      DisclosurePoint.deviceOnlyHistory,
      DisclosurePoint.recoveryExcludesHistory,
      DisclosurePoint.pairwiseGroups,
      DisclosurePoint.onlineStatus,
      DisclosurePoint.unbuiltSurfaces,
      DisclosurePoint.intendedUse,
    ]);
    expect(
      DisclosurePoint.values.toSet(),
      DeploymentDisclosure.distributed.points.toSet(),
      reason:
          'A point that exists but is never shown is a fact the decision '
          'recorded and the app withholds.',
    );
  });

  test('the revision cannot be raised, or forgotten, by hand', () {
    // This is the anti-skip rule ADR-052 added, and it closes the hole that let
    // revisions 2, 3 and 4 ship without anything checking that the number had
    // moved with the words. Editing any pinned string below fails the next
    // test; the only way to make that pass is to raise the point's `since`; and
    // raising `since` past the revision fails here. The bump is therefore
    // forced by the edit rather than remembered by a person.
    final disclosure = DeploymentDisclosure.distributed;
    final highest = disclosure.points
        .map((point) => point.since)
        .reduce((a, b) => a > b ? a : b);
    expect(
      disclosure.revision,
      highest,
      reason: 'the revision is the highest point revision, never a free number',
    );
    for (final point in DisclosurePoint.values) {
      expect(
        point.since,
        greaterThanOrEqualTo(1),
        reason: '${point.name} must say when it last moved',
      );
      expect(
        point.since,
        lessThanOrEqualTo(disclosure.revision),
        reason: '${point.name} claims to be newer than the statement it is in',
      );
    }
  });

  test('the disclosure revision moves whenever the disclosure moves', () {
    // ADR-045 rejects periodic re-consent - repetition of an unchanged warning
    // measurably destroys it - and makes re-consent content-triggered instead.
    expect(DeploymentDisclosure.distributed.revision, 12);

    final english = _catalogue('lib/l10n/app_en.arb');

    expect(english['disclosureBuildTitle'], 'What this build is');
    expect(
      english['disclosureNoIndependentReview'],
      contains('Nobody outside'),
    );
    expect(
      english['disclosureBestEffortDelivery'],
      'While this app is open, messages arrive as they are sent. While it is '
      'closed, your phone looks for new ones on its own schedule — fifteen '
      'minutes apart at best, usually far less often, and not at all while it '
      'is saving battery, while Data Saver is on and you are using mobile '
      'data, if you have not opened the app for several days, or if you have '
      'force-stopped it. In Settings you can turn on receiving while closed, '
      'which keeps the app running in the background so a message does not '
      'have to wait for that schedule. It uses more battery and puts a '
      'permanent notice on your phone while it is on. It has not been tested '
      'on phones like yours, and some phones stop it without telling you. '
      'Nothing about any of this is guaranteed, so do not rely on it for '
      'anything urgent.',
    );
    // Two wordings for one point, and both are pinned. The second states the
    // deployment's own retention window; the first is what a reader is shown
    // until `GET /api/v1/config` has answered, because `ENVELOPE_TTL_DAYS` has
    // no other observable and this build's default would be a guess stated as
    // fact (revision 8).
    expect(
      english['disclosureMessagesExpireUnread'],
      'A message waits on the server only until your phone collects it. After '
      'a time set by whoever runs the server, whatever is still waiting is '
      'deleted and never arrives, and you will not be told which messages '
      'those were. If you go a long time without opening the app, assume you '
      'have missed some.',
    );
    expect(
      english['disclosureMessagesExpireUnreadDays'],
      'A message waits on the server only until your phone collects it. '
      'Anything still waiting after {days} days is deleted and never arrives, '
      'and you will not be told which messages those were. If you go a long '
      'time without opening the app, assume you have missed some.',
    );
    expect(
      english['disclosureDeviceOnlyHistory'],
      'Your messages are stored only on this phone. The server keeps no copy '
      'of your history and no backup exists, so uninstalling the app destroys '
      'it permanently.',
    );
    expect(
      english['disclosureRecoveryExcludesHistory'],
      'Your recovery secret restores your account identity on a new device. '
      'It never restores messages; those can only come from another device of '
      'yours that still works.',
    );
    expect(
      english['disclosurePairwiseGroups'],
      'Group messages use the same encryption as direct messages. The signed '
      'changes that add and remove members are built on top of it, and nobody '
      'outside the project has reviewed them. Each group message is sent as '
      'one encrypted copy for each device of each member. If this phone loses '
      "a group's current state, only another member's app can send it again, "
      'and until then you cannot send messages in that group.',
    );
    expect(
      english['disclosureOnlineStatus'],
      'While this app is open on your screen, verified contacts you share a '
      'chat with can see that you are online and when you are typing, and '
      'they learn when you open your chat with them or a group you share. '
      'After you leave the app, they see when they last saw you online. The '
      'server cannot read any of this, but it can see that your phone sends '
      'short signals to theirs while a chat is open. You can turn this off '
      'for this phone in Settings, under Show my online status. While it is '
      "off, you do not see anyone else's either.",
    );
    expect(
      english['disclosureUnbuiltSurfaces'],
      'You can share a display name and choose an avatar style. '
      'Profile photos and file sharing in group chats are unavailable.',
    );
    expect(
      english['disclosureIntendedUse'],
      'This build is for trying out among people who already trust each '
      'other. It is not suitable if your safety depends on your messages '
      'staying private.',
    );
  });

  test('the group point makes no claim the deleted MLS track made', () {
    // Revisions 6 and 7 described the closed-beta MLS track: experimental
    // encryption, a group an update could reset, and groups switched off on an
    // unmeasured processor. ADR-075 deleted that track and opened groups on
    // every build, so none of it may return in either language (ADR-076).
    const retracted = {
      'lib/l10n/app_en.arb': [
        'experimental',
        'reset',
        'switched off',
        'processor',
      ],
      // "Experimental", "reset", "switched off" and "processor".
      'lib/l10n/app_fa.arb': ['آزمایشی', 'بازنشانی', 'خاموش', 'پردازنده'],
    };
    for (final entry in retracted.entries) {
      final strings = _catalogue(entry.key);
      expect(strings.containsKey('disclosureExperimentalGroups'), isFalse);
      final group = (strings['disclosurePairwiseGroups']! as String)
          .toLowerCase();
      for (final claim in entry.value) {
        expect(
          group.contains(claim),
          isFalse,
          reason: '${entry.key} still says "$claim" about groups',
        );
      }
    }
    // And the Persian text says what replaced it: "direct" messages.
    expect(
      _catalogue('lib/l10n/app_fa.arb')['disclosurePairwiseGroups'],
      contains('مستقیم'),
    );
  });

  test('the disclosure and the composed delivery path agree', () {
    // Revision 2 exists because revision 1 said "There are no notifications",
    // and this build posts them. Revision 3 exists because revision 2 said
    // nothing runs in the background, and this build schedules a deferred
    // catch-up. Revision 4 exists because revision 3 described the deferred
    // catch-up as the whole of what happens while the app is closed, and this
    // build carries an opt-in capability that does better. The text and the
    // composition must move together in both directions: a build that composes
    // a background path may not carry text denying it, and text promising
    // catch-up may not ship without the path.
    final english = _catalogue('lib/l10n/app_en.arb');
    final delivery = english['disclosureBestEffortDelivery']! as String;

    expect(
      File('lib/app/app.dart').readAsStringSync(),
      contains('messageAlertControllerProvider'),
      reason: 'the application root is what makes an alert possible at all',
    );
    expect(
      delivery.toLowerCase(),
      isNot(contains('there are no notifications')),
      reason: 'the artifact posts them',
    );
    expect(
      delivery.toLowerCase(),
      isNot(contains('nothing runs in the background')),
      reason: 'the artifact schedules a deferred catch-up',
    );
    // The three things the text promises, and the three things the artifact
    // must therefore contain: a periodic job at the platform floor, a network
    // constraint, and persistence across a restart.
    final scheduler = File(
      'android/app/src/main/kotlin/com/example/communication_platform/'
      'BackgroundDelivery.kt',
    ).readAsStringSync();
    expect(scheduler, contains('setPeriodic('));
    expect(scheduler, contains('JobInfo.NETWORK_TYPE_ANY'));
    expect(scheduler, contains('setPersisted(true)'));
    // And the limits it must keep stating, because no design removes them.
    // Data Saver joined them at revision 5: `NETWORK_TYPE_ANY` asks for any
    // network and gets none when Data Saver is on and the connection is
    // metered, which is the connection most of these users pay for.
    for (final promise in const [
      'fifteen minutes apart at best',
      'force-stopped',
      'Data Saver',
    ]) {
      expect(delivery, contains(promise));
    }
    // Revision 4 added the opt-in tier with the three things it may not omit:
    // that the tier exists, that it costs something the user can see, and that
    // it is still not a guarantee. Revision 9 took the offer out while
    // ADR-053's gate withheld the tier from the build that carries this text,
    // and a disclosure may not promise a switch its reader cannot find
    // (ADR-076). Revision 10 puts it back, because ADR-094 offers the tier in
    // production as best effort. So the offer follows the gate in both
    // languages: a build that offers the tier may not describe it without its
    // cost, and no build that carries the text may withhold it again without
    // the text moving with it.
    final sustained = File(
      'lib/features/synchronization/presentation/sustained_delivery_page.dart',
    );
    expect(sustained.existsSync(), isTrue);
    final persian =
        _catalogue('lib/l10n/app_fa.arb')['disclosureBestEffortDelivery']!
            as String;
    final carriers = AppEnvironment.values.where(
      (environment) => environment.deploymentDisclosure != null,
    );
    expect(carriers, isNotEmpty);
    for (final environment in carriers) {
      // Every availability offers the tier; the text offers it too, and says
      // that nobody has tested it while the ledger is incomplete.
      final availability = SustainedDeliveryGate.availabilityIn(environment);
      expect(
        availability,
        isNot(SustainedDeliveryAvailability.measurementOnly),
      );
      for (final promise in const [
        'In Settings you can turn on receiving while closed',
        'uses more battery',
        'permanent notice',
      ]) {
        expect(
          delivery,
          contains(promise),
          reason: '$environment offers the tier',
        );
      }
      if (availability == SustainedDeliveryAvailability.bestEffort) {
        expect(
          delivery,
          contains('It has not been tested on phones like yours'),
          reason: '$environment offers the tier on no field evidence',
        );
      }
      // "In Settings", and the tier's name in Settings, in Persian.
      expect(
        persian,
        contains('در تنظیمات'),
        reason: '$environment: the Persian text offers it too',
      );
      expect(persian, contains('دریافت هنگام بسته بودن'));
      expect(persian, contains('اعلان دائمی'));
    }
    expect(delivery, contains('Nothing about any of this is guaranteed'));
    // And no time is promised: nobody has measured one. "Seconds" in Persian.
    expect(delivery.toLowerCase(), isNot(contains('within seconds')));
    expect(delivery.toLowerCase(), isNot(contains('instantly')));
    expect(persian, isNot(contains('ثانیه')));
  });

  test('an alert surface may not deny a delivery path the build composes', () {
    // The Settings row is a claim about delivery in its own right, and until
    // ADR-052 it contradicted the two headless paths beside it. Both of these
    // reconcile alerts with no activity in the process, so no user-facing
    // string may say alerts need one.
    for (final path in const [
      'lib/app/dependencies/deferred_delivery_catch_up.dart',
      'lib/app/dependencies/sustained_delivery_run.dart',
    ]) {
      expect(
        File(path).readAsStringSync(),
        contains('ReconcileMessageAlerts('),
        reason: '$path is why an alert can reach a closed application',
      );
    }
    // The exact retracted claim, in both catalogues. "Only" itself is fine and
    // load-bearing elsewhere in the sentence - what may not return is the
    // clause tying an alert to a running application.
    const retracted = {
      'lib/l10n/app_en.arb': 'while this app is running',
      'lib/l10n/app_fa.arb': 'این برنامه در حال اجرا باشد',
    };
    for (final entry in retracted.entries) {
      final row = _catalogue(entry.key)['settingsNotificationsOn']! as String;
      expect(
        row.toLowerCase().contains(entry.value.toLowerCase()),
        isFalse,
        reason: '${entry.key} still restricts alerts to a running application',
      );
    }
    expect(
      _catalogue('lib/l10n/app_en.arb')['settingsNotificationsOn'],
      contains('while the app is closed'),
    );
  });

  test('the disclosure may not call a built surface unbuilt', () {
    // Revision 5 removed "search" from the unbuilt list. Search is composed:
    // the Chats search page, which the Chats list opens, filters on chat
    // name and latest message, and a conversation's own search reads that
    // conversation's whole local history. If either filter is still here,
    // the disclosure may not deny it.
    final chatsSearch = File(
      'lib/features/messaging/presentation/chats_search.dart',
    ).readAsStringSync();
    expect(chatsSearch, contains('chat.title.toLowerCase().contains(needle)'));
    final chats = File(
      'lib/features/messaging/presentation/chats_list_page.dart',
    ).readAsStringSync();
    expect(chats, contains("context.push('/chats/search')"));
    // The in-conversation filter moved into one shared surface after
    // ADR-052, so that a group conversation gets the same search rather
    // than a disabled button offering one. It is still the same filter
    // over the same unbounded projection, and it is now reached from more
    // screens, not fewer.
    final search = File(
      'lib/features/messaging/presentation/conversation_search.dart',
    ).readAsStringSync();
    expect(search, contains('text.toLowerCase().contains(needle)'));
    for (final path in const [
      'lib/features/messaging/presentation/chat_conversation_view.dart',
      'lib/features/groups/presentation/group_chat_page.dart',
    ]) {
      expect(
        File(path).readAsStringSync(),
        contains('showConversationSearch('),
        reason: '\$path offers the search the disclosure does not deny',
      );
    }

    final unbuilt =
        _catalogue('lib/l10n/app_en.arb')['disclosureUnbuiltSurfaces']!
            as String;
    expect(
      unbuilt.toLowerCase(),
      isNot(contains('search')),
      reason: 'the artifact searches; the claim was the thing that was wrong',
    );
    // Voice rooms are built since phase 6, attachments work in a direct chat
    // and in Saved Messages (ADR-089), and profiles (display name and avatar
    // style) publish over pairwise sessions (ADR-107). Neither voice rooms,
    // direct attachments, nor profiles may be named as unbuilt. What revision
    // 12 still names — profile photos and file sharing in group chats — must
    // still be unbuilt.
    expect(unbuilt.toLowerCase(), isNot(contains('voice')));
    expect(unbuilt, isNot(contains('file attachments')));
    expect(unbuilt, isNot(contains('are not published')));
    expect(unbuilt, contains('file sharing in group chats are unavailable'));
    expect(
      File(
        'lib/features/voice/presentation/voice_rooms_page.dart',
      ).existsSync(),
      isTrue,
      reason: 'the voice room list is built',
    );
    expect(
      File(
        'lib/features/attachments/presentation/attachment_send_flow.dart',
      ).readAsStringSync(),
      contains('AttachmentSheet.choose()'),
      reason: 'a direct chat sends files',
    );
    expect(
      File(
        'lib/features/groups/presentation/group_chat_page.dart',
      ).readAsStringSync(),
      contains('AttachmentSheet.notBuilt()'),
      reason: 'a group chat still opens the not-built sheet',
    );
    expect(
      File(
        'lib/features/attachments/presentation/attachment_sheet.dart',
      ).readAsStringSync(),
      contains('attachmentsNotBuiltNotice'),
    );
    expect(
      File(
        'lib/features/contacts/presentation/edit_profile_page.dart',
      ).readAsStringSync(),
      contains('ProfilePublishing.'),
      reason: 'the edit profile screen gates on ProfilePublishing capability',
    );
  });

  test('the Chats search page states the scope it actually searches', () {
    // It matches chat names, each chat's latest message, and contact names
    // and usernames (`chats_search.dart`), and nothing older, so its words
    // say exactly that. It may not borrow the in-conversation notice, which
    // promises this device's history (ADR-052). The Chats list no longer
    // searches, so it states no search scope at all.
    final page = File(
      'lib/features/messaging/presentation/chats_search_page.dart',
    ).readAsStringSync();
    expect(page, contains('chatsSearchFieldHint'));
    expect(page, contains('chatsSearchScopeNotice'));
    expect(page, isNot(contains('chatsDeviceSearchScopeNotice')));
    final chats = File(
      'lib/features/messaging/presentation/chats_list_page.dart',
    ).readAsStringSync();
    expect(chats, isNot(contains('SearchScopeNotice')));
    expect(chats, isNot(contains('SearchFieldHint')));

    final english = _catalogue('lib/l10n/app_en.arb');
    expect(
      english['chatsSearchFieldHint'],
      'Search names, usernames and latest messages',
    );
    expect(
      english['chatsSearchScopeNotice'],
      'This searches chat names, the latest message of each chat, and your '
      "contacts' names and usernames. To search older messages, open a "
      'conversation and search inside it. Your search stays on this phone.',
    );
    final persian = _catalogue('lib/l10n/app_fa.arb');
    expect(
      persian['chatsSearchFieldHint'],
      'جست‌وجو در نام‌ها، نام‌های کاربری و آخرین پیام‌ها',
    );
    expect(
      persian['chatsSearchScopeNotice'],
      'نام گفت‌وگوها، آخرین پیام هر گفت‌وگو و نام و نام کاربری مخاطبانتان '
      'جست‌وجو می‌شود. برای جست‌وجو در پیام‌های قدیمی‌تر، گفت‌وگو را باز '
      'کنید و داخل آن جست‌وجو کنید. جست‌وجوی شما روی همین گوشی می‌ماند.',
    );
  });

  test('the permanent sections name no feature this build cannot do', () {
    // These two sections outlive the deployment disclosure, so a capability
    // named in them goes stale every time the feature set moves. Until ADR-052
    // the first promised that "files" and "voice audio" were unreadable to the
    // server, in an artifact that can send neither.
    for (final path in const ['lib/l10n/app_en.arb', 'lib/l10n/app_fa.arb']) {
      final strings = _catalogue(path);
      final protects = (strings['enrollmentProtectsBody']! as String)
          .toLowerCase();
      for (final feature in const ['file', 'voice', 'audio', 'فایل', 'صدا']) {
        expect(
          protects.contains(feature),
          isFalse,
          reason: '$path promises "$feature" in a permanent section',
        );
      }
    }
    // And the limitation section must point at the screen by the name that
    // screen actually carries, rather than at "fingerprints".
    final english = _catalogue('lib/l10n/app_en.arb');
    expect(english['enrollmentDoesNotProtectBody'], contains('safety number'));
    expect(english['safetyTitle'], 'Safety number');
    expect(
      (english['enrollmentDoesNotProtectBody']! as String).toLowerCase(),
      isNot(contains('fingerprint')),
    );
    expect(
      (english['enrollmentDoesNotProtectBody']! as String).toLowerCase(),
      isNot(contains('social graph')),
    );
  });

  group('what a changed statement owes an earlier reader', () {
    const disclosure = DeploymentDisclosure.distributed;

    test('a current reader is asked nothing', () {
      expect(disclosure.requiresReacknowledgement(12), isFalse);
      expect(disclosure.changedSince(12), isEmpty);
    });

    test('a reader from revision 11 sees the surface point alone', () {
      // Revision 12 moved the unbuilt surfaces point when profile publishing
      // shipped (ADR-107). Nothing else moved.
      expect(disclosure.requiresReacknowledgement(11), isTrue);
      expect(disclosure.changedSince(11), {DisclosurePoint.unbuiltSurfaces});
    });

    test('a reader from revision 10 sees the online status and surface '
        'points', () {
      // Revision 11 added onlineStatus and revision 12 updated
      // unbuiltSurfaces.
      expect(disclosure.requiresReacknowledgement(10), isTrue);
      expect(disclosure.changedSince(10), {
        DisclosurePoint.onlineStatus,
        DisclosurePoint.unbuiltSurfaces,
      });
    });

    test('a reader from revision 9 sees the delivery and surface points', () {
      // Revision 10 rewrote the two points that were out of date: the
      // delivery point offers the switch ADR-094 puts back, and the surface
      // point named voice rooms and every attachment as unbuilt. Nothing else
      // moved, so nothing else is re-shown - repeating an unchanged warning is
      // what ADR-045 rejects.
      expect(disclosure.requiresReacknowledgement(9), isTrue);
      expect(disclosure.changedSince(9), {
        DisclosurePoint.bestEffortDelivery,
        DisclosurePoint.onlineStatus,
        DisclosurePoint.unbuiltSurfaces,
      });
    });

    test('a reader from revision 8 also sees the group point', () {
      // Revision 9 rewrote the two points that were false for the build that
      // carries the statement: the delivery point offered a switch ADR-053
      // withheld, and the group point described the deleted MLS track.
      expect(disclosure.requiresReacknowledgement(8), isTrue);
      expect(disclosure.changedSince(8), {
        DisclosurePoint.bestEffortDelivery,
        DisclosurePoint.pairwiseGroups,
        DisclosurePoint.onlineStatus,
        DisclosurePoint.unbuiltSurfaces,
      });
    });

    test('a reader from revision 5, 6 or 7 also sees the retention point', () {
      // Revision 8 let the retention point state the deployment's own window.
      // Nothing else they accepted has changed.
      for (final accepted in const [5, 6, 7]) {
        expect(disclosure.requiresReacknowledgement(accepted), isTrue);
        expect(
          disclosure.changedSince(accepted),
          {
            DisclosurePoint.bestEffortDelivery,
            DisclosurePoint.messagesExpireUnread,
            DisclosurePoint.pairwiseGroups,
            DisclosurePoint.onlineStatus,
            DisclosurePoint.unbuiltSurfaces,
          },
          reason: 'a reader from revision $accepted',
        );
      }
    });

    test('a reader from revision 4 sees exactly what moved', () {
      expect(disclosure.requiresReacknowledgement(4), isTrue);
      expect(disclosure.changedSince(4), {
        DisclosurePoint.bestEffortDelivery,
        DisclosurePoint.messagesExpireUnread,
        DisclosurePoint.deviceOnlyHistory,
        DisclosurePoint.pairwiseGroups,
        DisclosurePoint.onlineStatus,
        DisclosurePoint.unbuiltSurfaces,
      });
    });

    test('a reader with no record is owed the whole statement', () {
      // Everyone who enrolled before ADR-052 is here. Nothing is known about
      // what they were shown, so nothing may be assumed read.
      expect(disclosure.requiresReacknowledgement(0), isTrue);
      expect(disclosure.changedSince(0), disclosure.points.toSet());
    });

    test('the record is durable, encrypted, and never lowered', () {
      final store = File(
        'lib/features/devices/infrastructure/'
        'drift_disclosure_acknowledgement_store.dart',
      ).readAsStringSync();
      expect(
        store,
        contains('database.localPreferences'),
        reason: 'the encrypted preference table, not a plaintext file',
      );
      expect(
        store,
        contains('if (existing >= revision)'),
        reason: 'a downgrade must not re-present an answered statement',
      );
      // And nothing about a person beyond the integer itself.
      for (final leak in const ['DateTime', 'deviceId', 'userId']) {
        expect(
          store.contains(leak),
          isFalse,
          reason: 'the acceptance record must not carry $leak',
        );
      }
    });

    test('enrollment records what was accepted, not merely that it was', () {
      final page = File(
        'lib/features/devices/presentation/device_enrollment_page.dart',
      ).readAsStringSync();
      expect(page, contains('_recordDisclosureAcceptance()'));
      expect(page, contains('acknowledgement.accept(revision:'));
      expect(
        page.indexOf('_recordDisclosureAcceptance()'),
        lessThan(page.indexOf('secureSetupCompleted()')),
        reason:
            'a fresh install must never meet the gate for a statement it has '
            'just answered',
      );
    });

    test('the gate sits above the router and cannot be routed past', () {
      final app = File('lib/app/app.dart').readAsStringSync();
      expect(app, contains('DisclosureChangeGate('));
      expect(
        app.indexOf('DisclosureChangeGate('),
        greaterThan(app.indexOf('routerConfig: _router')),
        reason: 'it wraps the routed child rather than being one of the routes',
      );
      final router = File('lib/app/routing/app_router.dart').readAsStringSync();
      expect(
        router.contains('DisclosureChangePage'),
        isFalse,
        reason: 'a route would be a route somebody can deep-link past',
      );
    });

    test('it never blocks a user who has not finished enrollment', () {
      final gate = File(
        'lib/features/devices/presentation/disclosure_change_gate.dart',
      ).readAsStringSync();
      expect(gate, contains('AuthenticationRouteAccess.fullScope'));
      expect(gate, contains('AuthenticationRouteAccess.offlineFullScope'));
      expect(gate, contains('if (!enrolled)'));
    });

    test('an unreadable record withholds the gate rather than the app', () {
      final useCase = File(
        'lib/features/devices/application/'
        'acknowledge_deployment_disclosure.dart',
      ).readAsStringSync();
      expect(
        useCase,
        contains('onFailure: (_) => DisclosureAcknowledgementState.unknown'),
        reason:
            'an honesty mechanism may not become a denial of service over a '
            'preference row',
      );
      expect(DisclosureAcknowledgementState.unknown.outstanding, isFalse);
    });
  });

  test('every string exists in both catalogues and neither is empty', () {
    // Catalogue-wide, not a hand-maintained key list. Before ADR-052 three
    // separate tests each pinned their own feature's keys, so a key added to
    // English alone passed every gate in the repository and shipped a screen
    // that fell back to English for the right-to-left half of the audience.
    final english = _catalogue('lib/l10n/app_en.arb');
    final persian = _catalogue('lib/l10n/app_fa.arb');
    String? Function(String) valueOf(Map<String, dynamic> catalogue) =>
        (key) => catalogue[key] is String ? catalogue[key] as String : null;

    final englishKeys = english.keys.where((key) => !key.startsWith('@'));
    final persianKeys = persian.keys
        .where((key) => !key.startsWith('@'))
        .toSet();

    for (final key in englishKeys) {
      expect(
        valueOf(english)(key),
        isNotNull,
        reason: 'English $key is not a string',
      );
      expect(
        persianKeys.contains(key),
        isTrue,
        reason: 'Persian is missing $key',
      );
      expect(
        valueOf(persian)(key)?.trim(),
        isNotNull,
        reason: 'Persian $key is not a string',
      );
      expect(
        valueOf(persian)(key)!.trim(),
        isNotEmpty,
        reason: 'Persian $key is empty',
      );
    }
    expect(
      persianKeys.difference(englishKeys.toSet()),
      isEmpty,
      reason: 'Persian carries keys English does not, so one of them is stale',
    );
  });

  test(
    'no user-facing string calls this build a beta or claims assessment',
    () {
      // ADR-044 held that "beta" promises a feature-complete, reviewed
      // pre-release, and no build here is one; the flavor and the environment
      // value that carried the word are deleted. ADR-045 adds the assessment
      // words: no surface may label itself audited, reviewed, verified,
      // supported, stable or production-ready.
      const forbidden = [
        'beta',
        'audited',
        'stable release',
        'production ready',
        'production-ready',
      ];
      for (final path in ['lib/l10n/app_en.arb', 'lib/l10n/app_fa.arb']) {
        final strings = _catalogue(path);
        for (final entry in strings.entries) {
          if (entry.key.startsWith('@') || entry.value is! String) {
            continue;
          }
          final value = (entry.value as String).toLowerCase();
          for (final word in forbidden) {
            expect(
              value.contains(word),
              isFalse,
              reason: '$path/${entry.key} says "$word" to a user',
            );
          }
        }
      }
    },
  );

  test('the composed environment cannot disagree with the rendered one', () {
    // The disclosure is chosen by `appEnvironmentProvider`, while the shell
    // banner and the router take the environment as an argument. Both come from
    // one parameter of `bootstrap()`, and they must keep coming from it: if
    // they ever diverged, one build could render another build's statement.
    //
    // Since ADR-049 both entry points - the activity and the headless
    // catch-up - build that scope from `ApplicationRuntime`, so the
    // environment, the provisioned trust and the crypto core cannot differ
    // between them either.
    final runtime = File(
      'lib/app/dependencies/application_runtime.dart',
    ).readAsStringSync();
    final source = File('lib/app/bootstrap.dart').readAsStringSync();
    expect(
      runtime,
      contains('appEnvironmentProvider.overrideWithValue(environment)'),
    );
    expect(source, contains('ApplicationRuntime.create('));
    expect(source, contains('CommunicationPlatformApp('));
    expect(source, contains('environment: environment,'));
  });

  test('the maturity vocabulary only ever reads down from the app label', () {
    // Adding a value here that means "assessed", "supported" or "stable" would
    // let a surface claim more than the application-level Experimental label,
    // which no evidence in this repository supports.
    expect(SurfaceMaturity.values, const [
      SurfaceMaturity.experimental,
      SurfaceMaturity.notBuilt,
    ]);
  });

  test('the maturity badge is rendered from one place only', () {
    // A screen that hard-codes its own maturity wording is how four different
    // vocabularies reached users before ADR-045.
    final rendered = <String>[
      'lib/features/app_shell/presentation/structural_placeholder_page.dart',
      'lib/features/attachments/presentation/attachment_sheet.dart',
      'lib/features/contacts/presentation/edit_profile_page.dart',
      'lib/features/devices/presentation/security_notice_sections.dart',
    ];
    for (final path in rendered) {
      expect(
        File(path).readAsStringSync(),
        contains('SurfaceMaturity.'),
        reason: '$path renders a maturity label without the shared vocabulary',
      );
    }
  });
}
