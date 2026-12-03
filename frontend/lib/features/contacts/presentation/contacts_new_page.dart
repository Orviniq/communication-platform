import 'dart:async';

import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/voice_screen_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/app/design_system/app_icons.dart';
import 'package:communication_platform/app/design_system/app_tokens.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/domain/contact_search.dart';
import 'package:communication_platform/features/contacts/presentation/contact_actions.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/contacts/presentation/contact_components.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

class ContactsNewPage extends ConsumerStatefulWidget {
  const ContactsNewPage({
    this.ownUserId,
    this.localDeviceId,
    this.contacts,
    this.directoryService,
    super.key,
  });

  final String? ownUserId;
  final String? localDeviceId;
  final Stream<List<ContactProjection>>? contacts;
  final DirectoryService? directoryService;

  @override
  ConsumerState<ContactsNewPage> createState() => _ContactsNewPageState();
}

class _ContactsNewPageState extends ConsumerState<ContactsNewPage> {
  static const _pageSize = 20;
  final _lookup = TextEditingController();
  final _search = TextEditingController();
  var _visible = _pageSize;
  var _lookingUp = false;
  var _saving = false;
  var _lookupValidationError = false;
  DirectoryUser? _matchedUser;
  Failure? _lookupFailure;

  @override
  void dispose() {
    _lookup.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _submitLookup() async {
    if (_lookingUp) {
      return;
    }
    final normalized = ContactUsernamePolicy.normalize(_lookup.text);
    if (!ContactUsernamePolicy.isValid(normalized)) {
      setState(() {
        _lookupValidationError = true;
        _matchedUser = null;
        _lookupFailure = null;
      });
      return;
    }
    setState(() {
      _lookingUp = true;
      _lookupValidationError = false;
      _matchedUser = null;
      _lookupFailure = null;
    });
    final DirectoryService service =
        widget.directoryService ??
        await ref.read(directoryServiceProvider.future);
    final result = await service.lookupByUsername(normalized);
    if (!mounted) {
      return;
    }
    setState(() {
      _lookingUp = false;
      switch (result) {
        case Success(value: final user):
          _matchedUser = user;
        case FailureResult(
          failure: ValidationFailure(kind: ValidationFailureKind.invalidInput),
        ):
        case FailureResult(
          failure: BackendFailure(code: BackendFailureCode.invalidRequest),
        ):
          _lookupValidationError = true;
        case FailureResult(failure: final failure):
          _lookupFailure = failure;
      }
    });
  }

  Future<void> _useLookup(
    DirectoryUser user, {
    required bool openChat,
    required bool saved,
  }) async {
    if (_saving) return;
    setState(() => _saving = true);
    final scoped = widget.ownUserId != null && widget.localDeviceId != null;
    final success =
        saved ||
        await runContactAction(
          context,
          () => scoped
              ? ref.read(
                  contactManagementProvider((
                    userId: widget.ownUserId!,
                    deviceId: widget.localDeviceId!,
                  )).future,
                )
              : ref.read(sessionContactManagementProvider.future),
          (service) =>
              service.addContact(userId: user.userId, username: user.username),
        );
    if (!mounted) return;
    setState(() => _saving = false);
    if (success && openChat) {
      unawaited(context.push('/chats/direct/${user.userId}'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final ownUserId =
        widget.ownUserId ?? ref.watch(authenticationControllerProvider).userId;
    final injected = widget.contacts;
    if (injected != null) {
      return StreamBuilder<List<ContactProjection>>(
        stream: injected,
        builder: (context, snapshot) => _scaffold(
          context,
          snapshot.data,
          waiting: !snapshot.hasData,
          ownUserId: ownUserId,
        ),
      );
    }
    if (ownUserId == null) {
      return _scaffold(context, const [], waiting: false, ownUserId: null);
    }
    final contacts = ref.watch(contactListProvider(ownUserId));
    return contacts.when(
      data: (value) =>
          _scaffold(context, value, waiting: false, ownUserId: ownUserId),
      loading: () =>
          _scaffold(context, null, waiting: true, ownUserId: ownUserId),
      error: (_, _) =>
          _scaffold(context, const [], waiting: false, ownUserId: ownUserId),
    );
  }

  Widget _scaffold(
    BuildContext context,
    List<ContactProjection>? contacts, {
    required bool waiting,
    required String? ownUserId,
  }) {
    final strings = AppLocalizations.of(context);
    // A server that serves no voice offers no room to create: the row stays,
    // disabled, with the reason beside it.
    final voiceAvailable = ref.watch(voiceAvailabilityProvider);
    final normalized = _search.text.trim().toLowerCase();
    final filtered = (contacts ?? const <ContactProjection>[])
        .where(
          (contact) =>
              contact.isSavedContact &&
              contactMatchesSearch(contact, normalized),
        )
        .toList(growable: false);
    final shown = filtered.take(_visible).toList(growable: false);
    final match = _matchedUser;
    final matchContact = match == null
        ? null
        : ref.watch(contactProvider(match.userId)).value;
    final matchSaved =
        matchContact?.isSavedContact ??
        (contacts?.any(
              (contact) =>
                  contact.userId == match?.userId && contact.isSavedContact,
            ) ??
            false);
    return Scaffold(
      appBar: AppBar(
        leading: AppIconButton(
          icon: AppIcons.back,
          semanticLabel: strings.authBackAction,
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/chats'),
          kind: AppButtonKind.ghost,
        ),
        title: Text(strings.contactsNewTitle),
      ),
      body: ListView(
        key: const PageStorageKey('contacts-new-list'),
        padding: AppInsets.belowAppBar(context, AppSpacing.x4),
        children: [
          ActionRow(
            label: strings.contactsNewGroup,
            icon: AppIcons.add,
            onTap: () => context.push('/groups/new'),
          ),
          ActionRow(
            key: const ValueKey('contacts-new-voice-room'),
            label: strings.contactsNewVoiceRoom,
            icon: AppIcons.voiceRooms,
            subtitle: voiceAvailable
                ? null
                : strings.contactsNewVoiceRoomUnavailable,
            onTap: voiceAvailable ? () => context.go('/voice-rooms/new') : null,
          ),
          const SizedBox(height: AppSpacing.x4),
          AppField(
            key: const ValueKey('contacts-lookup-field'),
            label: strings.contactsLookupLabel,
            hint: strings.contactsLookupHint,
            controller: _lookup,
            enabled: !_lookingUp,
            error: _lookupValidationError
                ? strings.contactsLookupInvalidUsername
                : null,
            textInputAction: TextInputAction.search,
            onChanged: (_) {
              if (_lookupValidationError ||
                  _matchedUser != null ||
                  _lookupFailure != null) {
                setState(() {
                  _lookupValidationError = false;
                  _matchedUser = null;
                  _lookupFailure = null;
                });
              }
            },
            onSubmitted: (_) => unawaited(_submitLookup()),
          ),
          const SizedBox(height: AppSpacing.x2),
          AppButton(
            key: const ValueKey('contacts-lookup-submit'),
            label: _lookingUp
                ? strings.contactsLookupLoadingAction
                : strings.contactsLookupAction,
            leading: _lookingUp ? null : AppIcons.search,
            onPressed: _lookingUp ? null : () => unawaited(_submitLookup()),
          ),
          if (_lookupFailure case final failure?) ...[
            const SizedBox(height: AppSpacing.x3),
            _LookupFailureNotice(
              failure: failure,
              lookingUp: _lookingUp,
              onRetry: () => unawaited(_submitLookup()),
            ),
          ],
          if (_matchedUser case final user?) ...[
            const SizedBox(height: AppSpacing.x3),
            _LookupMatchCard(
              user: user,
              isOwnAccount:
                  user.userId.toLowerCase() == ownUserId?.toLowerCase(),
              isSaved: matchSaved,
              isBlocked: matchContact?.isBlocked ?? false,
              onAdd: _saving
                  ? null
                  : () => unawaited(
                      _useLookup(user, openChat: false, saved: matchSaved),
                    ),
              onOpen: _saving
                  ? null
                  : () => unawaited(
                      _useLookup(user, openChat: true, saved: matchSaved),
                    ),
            ),
          ],
          const SizedBox(height: AppSpacing.x4),
          AppField(
            key: const ValueKey('contacts-search-field'),
            label: strings.contactsSearchLabel,
            controller: _search,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() => _visible = _pageSize),
          ),
          const SizedBox(height: AppSpacing.x4),
          if (waiting && contacts == null)
            AppStatePanel.loading(title: strings.contactsLoadingTitle)
          else if (filtered.isEmpty)
            AppStatePanel.empty(
              title: strings.contactsEmptyTitle,
              message: strings.contactsEmptyMessage,
            )
          else ...[
            for (final contact in shown)
              _ContactRow(
                contact: contact,
                onTap: () => context.push('/chats/direct/${contact.userId}'),
              ),
            if (shown.length < filtered.length)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.x4),
                child: AppButton(
                  key: const ValueKey('contacts-load-more'),
                  label: strings.contactsLoadMore,
                  onPressed: () => setState(() => _visible += _pageSize),
                  kind: AppButtonKind.outline,
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _LookupFailureNotice extends StatelessWidget {
  const _LookupFailureNotice({
    required this.failure,
    required this.lookingUp,
    required this.onRetry,
  });

  final Failure failure;
  final bool lookingUp;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    if (failure case BackendFailure(code: BackendFailureCode.notFound)) {
      return Notice(
        key: const ValueKey('contacts-lookup-not-found'),
        kind: AppStatusKind.warning,
        message: strings.contactsLookupNotFound,
      );
    }
    if (failure case BackendFailure(
      code: BackendFailureCode.throttled,
      retryAfter: final retryAfter,
    )) {
      return Notice(
        key: const ValueKey('contacts-lookup-throttled'),
        kind: AppStatusKind.warning,
        message: _throttledMessage(strings, retryAfter),
      );
    }
    final message = switch (failure) {
      BackendFailure(code: BackendFailureCode.unavailable) =>
        strings.contactsLookupUnavailable,
      TransportFailure(kind: TransportFailureKind.offline) =>
        strings.contactsLookupOffline,
      _ => strings.contactsLookupError,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Notice(
          key: const ValueKey('contacts-lookup-error'),
          kind: AppStatusKind.danger,
          message: message,
        ),
        const SizedBox(height: AppSpacing.x2),
        AppButton(
          key: const ValueKey('contacts-lookup-retry'),
          label: strings.retryAction,
          leading: AppIcons.retry,
          kind: AppButtonKind.outline,
          onPressed: lookingUp ? null : onRetry,
        ),
      ],
    );
  }

  static String _throttledMessage(
    AppLocalizations strings,
    Duration? retryAfter,
  ) {
    if (retryAfter == null) {
      return strings.contactsLookupThrottledUnknownWait;
    }
    final totalSeconds = retryAfter.inMicroseconds <= 0
        ? 1
        : (retryAfter.inMicroseconds + Duration.microsecondsPerSecond - 1) ~/
              Duration.microsecondsPerSecond;
    final String wait;
    if (totalSeconds >= Duration.secondsPerHour) {
      final hours =
          (totalSeconds + Duration.secondsPerHour - 1) ~/
          Duration.secondsPerHour;
      wait = strings.contactsLookupWaitHours(hours);
    } else if (totalSeconds >= Duration.secondsPerMinute) {
      final minutes =
          (totalSeconds + Duration.secondsPerMinute - 1) ~/
          Duration.secondsPerMinute;
      wait = strings.contactsLookupWaitMinutes(minutes);
    } else {
      wait = strings.contactsLookupWaitSeconds(totalSeconds);
    }
    return strings.contactsLookupThrottled(wait);
  }
}

class _LookupMatchCard extends StatelessWidget {
  const _LookupMatchCard({
    required this.user,
    required this.isOwnAccount,
    required this.isSaved,
    required this.isBlocked,
    required this.onAdd,
    required this.onOpen,
  });

  final DirectoryUser user;
  final bool isOwnAccount;
  final bool isSaved;
  final bool isBlocked;
  final VoidCallback? onAdd;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return Card(
      key: const ValueKey('contacts-lookup-match'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.x3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ContactAvatar(
                username: user.username,
                semanticLabel: user.username,
              ),
              title: Text(
                '@${user.username}',
                textDirection: TextDirection.ltr,
              ),
              subtitle: Text(strings.contactsLookupUnverifiedNote),
            ),
            const SizedBox(height: AppSpacing.x2),
            Wrap(
              spacing: AppSpacing.x2,
              runSpacing: AppSpacing.x2,
              children: [
                if (isBlocked)
                  AppStatusBadge(
                    kind: AppStatusKind.danger,
                    label: strings.contactBlocked,
                  ),
                if (!isOwnAccount && isSaved)
                  AppStatusBadge(
                    kind: AppStatusKind.success,
                    label: strings.contactAlreadySaved,
                  ),
                if (!isOwnAccount && !isSaved)
                  AppButton(
                    key: const ValueKey('contacts-lookup-add'),
                    label: strings.contactAddAction,
                    onPressed: onAdd,
                  ),
                if (!isOwnAccount)
                  AppButton(
                    key: const ValueKey('contacts-lookup-open-chat'),
                    label: strings.contactsLookupOpenChat,
                    onPressed: onOpen,
                  ),
                AppButton(
                  key: const ValueKey('contacts-lookup-open-profile'),
                  label: strings.contactsLookupViewProfile,
                  kind: AppButtonKind.outline,
                  onPressed: () =>
                      context.push('/contacts/${user.userId}', extra: user),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactRow extends StatelessWidget {
  const _ContactRow({required this.contact, required this.onTap});

  final ContactProjection contact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final name = contact.presentationNameOr(strings.userUnknown);
    return Semantics(
      button: true,
      label:
          '$name, ${contact.isVerified ? strings.contactsVerified : strings.contactsUnverified}',
      child: ListTile(
        minTileHeight: 64,
        contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
        leading: ContactAvatar(
          username: contact.username,
          placeholderUserId: contact.userId,
          authenticatedSeed: contact.authenticatedAvatarSeed,
          semanticLabel: name,
        ),
        title: Text(name),
        subtitle: contact.username.isEmpty
            ? null
            : name == contact.username
            ? Text(strings.contactsUsernameFallback)
            : Text('@${contact.username}', textDirection: TextDirection.ltr),
        trailing: contact.isBlocked
            ? AppStatusBadge(
                kind: AppStatusKind.danger,
                label: strings.contactBlocked,
              )
            : contact.isVerified
            ? AppIcon(
                AppIcons.security,
                decorative: false,
                semanticLabel: strings.contactsVerified,
                color: context.tokens.colors.success,
              )
            : null,
        onTap: onTap,
      ),
    );
  }
}
