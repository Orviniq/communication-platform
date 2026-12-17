import 'dart:async';

import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/dependencies/local_storage_providers.dart';
import 'package:communication_platform/app/dependencies/messaging_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/app/design_system/app_icons.dart';
import 'package:communication_platform/app/design_system/app_tokens.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_actions.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/contacts/presentation/contact_components.dart';
import 'package:communication_platform/features/messaging/presentation/chat_components.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

class ContactProfilePage extends ConsumerStatefulWidget {
  const ContactProfilePage({
    required this.userId,
    this.contact,
    this.lookup,
    super.key,
  });

  final String userId;
  final ContactProjection? contact;
  final DirectoryUser? lookup;

  @override
  ConsumerState<ContactProfilePage> createState() => _ContactProfilePageState();
}

class _ContactProfilePageState extends ConsumerState<ContactProfilePage> {
  var _busy = false;

  DirectoryUser? get _matchingLookup {
    final lookup = widget.lookup;
    if (lookup == null ||
        lookup.userId.toLowerCase() != widget.userId.toLowerCase() ||
        !ContactUsernamePolicy.isValid(lookup.username) ||
        lookup.username != ContactUsernamePolicy.normalize(lookup.username)) {
      return null;
    }
    return lookup;
  }

  Future<void> _changeContact(ContactProjection contact, String name) async {
    if (_busy) return;
    final peer = contact.userId;
    final saved = contact.isSavedContact;
    final lookup = _matchingLookup;
    final generation = ref.read(storageGenerationProvider);
    final routed = widget.contact == null;
    final owner = routed
        ? ref.read(authenticationControllerProvider).userId
        : null;

    bool stillSelected() {
      if (!mounted ||
          widget.userId.toLowerCase() != peer.toLowerCase() ||
          ref.read(storageGenerationProvider) != generation) {
        return false;
      }
      if (!routed) return true;
      final auth = ref.read(authenticationControllerProvider);
      return owner != null && owner == auth.userId && !auth.isTearingDown;
    }

    setState(() => _busy = true);
    try {
      if (saved && !await confirmRemoveContact(context, name)) return;
      if (!mounted || !stillSelected()) return;
      await runContactAction(
        context,
        () => ref.read(sessionContactManagementProvider.future),
        (service) async {
          if (!stillSelected()) return const Result.success(null);
          if (saved) return service.removeContact(userId: peer);
          if (lookup != null) {
            return service.addContact(userId: peer, username: lookup.username);
          }
          return service.addMutualContact(
            userId: peer,
            confirm: () async =>
                stillSelected() &&
                await confirmAddMutualContact(context, name) &&
                stillSelected(),
          );
        },
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearHistory(String owner, String peer) async {
    final generation = ref.read(storageGenerationProvider);
    bool active() =>
        mounted &&
        widget.userId == peer &&
        ref.read(storageGenerationProvider) == generation &&
        ref.read(authenticationControllerProvider).userId == owner &&
        !ref.read(authenticationControllerProvider).isTearingDown;
    if (!await confirmClearHistory(context) || !active()) return;
    setState(() => _busy = true);
    try {
      final id = await ref.read(
        conversationIdentityProvider((
          currentUserId: owner,
          peerUserId: peer,
          savedMessages: false,
        )).future,
      );
      if (!active()) return;
      final manager = await ref.read(
        manageLocalConversationStateProvider.future,
      );
      if (!active()) return;
      if (await manager.clearHistory(id) is Success<void>) return;
    } on Object {
      // Identity and local storage can become unavailable during the dialog.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && active()) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).chatActionFailedMessage),
        ),
      );
    }
  }

  Future<void> _toggleBlock(ContactProjection contact) async {
    if (!contact.isBlocked && !await confirmBlockContact(context)) return;
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    await runContactAction(
      context,
      () => ref.read(sessionContactManagementProvider.future),
      (service) => service.setBlocked(
        userId: contact.userId,
        blocked: !contact.isBlocked,
      ),
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  void initState() {
    super.initState();
    if (widget.contact == null) {
      unawaited(_refreshAuthenticatedProfile());
    }
  }

  Future<void> _refreshAuthenticatedProfile() async {
    try {
      final service = await ref.read(profileServiceProvider.future);
      await service.refreshPeer(widget.userId);
    } on Object {
      // Offline or stripped composition: cached projection remains shown.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.contact != null) return _body(context, widget.contact);
    final value = ref.watch(contactProvider(widget.userId));
    return value.when(
      skipLoadingOnRefresh: false,
      data: (contact) => _body(context, contact),
      loading: () => Scaffold(
        body: AppStatePanel.loading(
          title: AppLocalizations.of(context).contactsLoadingTitle,
        ),
      ),
      error: (_, _) => _body(context, null),
    );
  }

  Widget _body(BuildContext context, ContactProjection? contact) {
    final strings = AppLocalizations.of(context);
    final lookup = _matchingLookup;
    final name = contact?.presentationNameOr(
      lookup?.username ?? strings.userUnknown,
    );
    final auth = widget.contact == null
        ? ref.watch(authenticationControllerProvider)
        : null;
    final isOwn = auth?.userId?.toLowerCase() == widget.userId.toLowerCase();
    final canManage =
        !isOwn &&
        (widget.contact != null ||
            (auth?.userId != null && !auth!.isTearingDown)) &&
        contact?.userId.toLowerCase() == widget.userId.toLowerCase();
    final canAddOrFind =
        contact != null &&
        !contact.isBlocked &&
        contact.directTrustState != DirectConversationTrustState.blocked &&
        contact.directTrustState != DirectConversationTrustState.keyChanged &&
        contact.directTrustState != DirectConversationTrustState.deviceProblem;
    final canAdd = contact?.isMutual == true || lookup != null;
    return Scaffold(
      appBar: AppBar(
        leading: AppIconButton(
          icon: AppIcons.back,
          semanticLabel: strings.authBackAction,
          onPressed: () => context.pop(),
          kind: AppButtonKind.ghost,
        ),
        title: Text(strings.contactProfileTitle),
      ),
      body: contact == null
          ? AppStatePanel.empty(
              title: strings.contactsEmptyTitle,
              message: strings.contactsEmptyMessage,
            )
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.x6),
              children: [
                Center(
                  child: ContactAvatar(
                    username: contact.username,
                    placeholderUserId: contact.userId,
                    authenticatedSeed: contact.authenticatedAvatarSeed,
                    semanticLabel: name!,
                    radius: 48,
                  ),
                ),
                const SizedBox(height: AppSpacing.x4),
                Text(
                  name,
                  style: context.tokens.typography.title,
                  textAlign: TextAlign.center,
                ),
                if (contact.username.isNotEmpty && name != contact.username)
                  Text(
                    '@${contact.username}',
                    style: context.tokens.typography.body.copyWith(
                      color: context.tokens.colors.textMuted,
                    ),
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.center,
                  ),
                const SizedBox(height: AppSpacing.x3),
                Center(child: _TrustBadge(contact: contact)),
                if (contact.isBlocked) ...[
                  const SizedBox(height: AppSpacing.x4),
                  Notice(
                    kind: AppStatusKind.danger,
                    message: strings.chatBlockedBanner,
                  ),
                ] else if (contact.sensitiveActionsBlocked) ...[
                  const SizedBox(height: AppSpacing.x4),
                  Notice(
                    kind: AppStatusKind.danger,
                    message: strings.contactSensitiveBlocked,
                  ),
                ],
                const SizedBox(height: AppSpacing.x6),
                ActionRow(
                  label: strings.contactMessageAction,
                  icon: AppIcons.chats,
                  onTap:
                      contact.sensitiveActionsBlocked ||
                          contact.isBlocked ||
                          isOwn
                      ? null
                      : () => context.push('/chats/direct/${contact.userId}'),
                ),
                ActionRow(
                  label: strings.contactMuteAction,
                  icon: AppIcons.info,
                  onTap: null,
                ),
                ActionRow(
                  key: const ValueKey('contact-verify-action'),
                  label: strings.contactVerifyAction,
                  icon: AppIcons.security,
                  subtitle: contact.isBlocked ? strings.contactBlocked : null,
                  onTap: contact.isBlocked
                      ? null
                      : () => context.push('/contacts/${widget.userId}/safety'),
                ),
                ActionRow(
                  label: strings.contactSharedMediaAction,
                  icon: AppIcons.info,
                  onTap: null,
                ),
                ActionRow(
                  label: strings.contactClearHistoryAction,
                  icon: AppIcons.warning,
                  onTap: !_busy && canManage && auth?.userId != null
                      ? () => _clearHistory(auth!.userId!, contact.userId)
                      : null,
                ),
                if (canManage) ...[
                  if (contact.isSavedContact || (canAddOrFind && canAdd))
                    ActionRow(
                      label: contact.isSavedContact
                          ? strings.contactRemoveAction
                          : strings.contactAddAction,
                      icon: contact.isSavedContact
                          ? AppIcons.delete
                          : AppIcons.add,
                      onTap: _busy
                          ? null
                          : () => unawaited(
                              _changeContact(
                                contact,
                                contact.isSavedContact &&
                                        contact.username.isNotEmpty
                                    ? '@${contact.username}'
                                    : name,
                              ),
                            ),
                    )
                  else if (canAddOrFind)
                    ActionRow(
                      label: strings.contactFindByUsername,
                      subtitle: strings.contactFindByUsernameHint,
                      icon: AppIcons.search,
                      onTap: _busy ? null : () => context.push('/chats/new'),
                    ),
                  ActionRow(
                    label: contact.isBlocked
                        ? strings.contactUnblockAction
                        : strings.contactBlockAction,
                    icon: AppIcons.error,
                    onTap: _busy
                        ? null
                        : () => unawaited(_toggleBlock(contact)),
                  ),
                ],
              ],
            ),
    );
  }
}

class _TrustBadge extends StatelessWidget {
  const _TrustBadge({required this.contact});

  final ContactProjection contact;

  @override
  Widget build(BuildContext context) {
    final status = contactTrustStatus(AppLocalizations.of(context), contact);
    return AppStatusBadge(kind: status.kind, label: status.label);
  }
}
