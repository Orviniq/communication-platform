import 'dart:async';

import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/app/design_system/app_icons.dart';
import 'package:communication_platform/app/design_system/app_tokens.dart';
import 'package:communication_platform/features/authentication/presentation/authentication_controller.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_actions.dart';
import 'package:communication_platform/features/contacts/presentation/contact_avatar.dart';
import 'package:communication_platform/features/contacts/presentation/contact_components.dart';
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

  Future<void> _changeContact(ContactProjection contact, String name) async {
    final saved = contact.isSavedContact;
    final lookup = widget.lookup;
    if (!saved && lookup?.userId != contact.userId) {
      await context.push('/chats/new');
      return;
    }
    if (saved && !await confirmRemoveContact(context, name)) return;
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    await runContactAction(
      context,
      () => ref.read(sessionContactManagementProvider.future),
      (service) => saved
          ? service.removeContact(userId: contact.userId)
          : service.addContact(
              userId: contact.userId,
              username: lookup!.username,
            ),
    );
    if (mounted) setState(() => _busy = false);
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
    final name = contact?.presentationNameOr(
      widget.lookup?.username ?? strings.userUnknown,
    );
    final ownUserId = widget.contact == null
        ? ref.watch(authenticationControllerProvider).userId
        : null;
    final isOwn = ownUserId?.toLowerCase() == widget.userId.toLowerCase();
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
                  onTap: null,
                ),
                if (!isOwn) ...[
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
                              contact.username.isEmpty
                                  ? name
                                  : '@${contact.username}',
                            ),
                          ),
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
