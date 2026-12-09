import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/contact_services.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

Future<bool> runContactAction(
  BuildContext context,
  Future<ContactManagementService> Function() service,
  Future<Result<void>> Function(ContactManagementService) action,
) async {
  try {
    if (await action(await service()) case Success()) return true;
  } on Object {
    // A session can end while a dialog is open.
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context).contactActionFailed)),
    );
  }
  return false;
}

Future<bool> confirmAddMutualContact(BuildContext context, String name) async {
  final strings = AppLocalizations.of(context);
  var dismissed = false;
  void close(BuildContext dialogContext, {required bool save}) {
    if (dismissed || ModalRoute.of(dialogContext)?.isCurrent != true) return;
    dismissed = true;
    popAppModal<bool>(dialogContext, save);
  }

  return await showAppContentDialog<bool>(
        context: context,
        title: strings.contactAddAction,
        content: Text(
          strings.contactAddMutualConfirmation('\u2068$name\u2069'),
        ),
        actions: [
          Builder(
            builder: (dialogContext) => AppButton(
              label: strings.chatCancelAction,
              kind: AppButtonKind.ghost,
              onPressed: () => close(dialogContext, save: false),
            ),
          ),
          Builder(
            builder: (dialogContext) => AppButton(
              key: const ValueKey('contact-action-confirm'),
              label: strings.contactAddConfirmAction,
              onPressed: () => close(dialogContext, save: true),
            ),
          ),
        ],
      ) ??
      false;
}

Future<bool> confirmRemoveContact(BuildContext context, String name) {
  final strings = AppLocalizations.of(context);
  return _confirm(
    context,
    title: strings.contactRemoveAction,
    body: strings.contactRemoveConfirmation(name),
    action: strings.contactRemoveAction,
  );
}

Future<bool> confirmBlockContact(BuildContext context) {
  final strings = AppLocalizations.of(context);
  return _confirm(
    context,
    title: strings.contactBlockAction,
    body: strings.contactBlockConfirmation,
    action: strings.contactBlockAction,
  );
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async {
  final strings = AppLocalizations.of(context);
  return await showAppDialog<bool>(
        context: context,
        title: title,
        body: body,
        actions: [
          AppButton(
            label: strings.chatCancelAction,
            kind: AppButtonKind.ghost,
            onPressed: () => popAppModal<bool>(context, false),
          ),
          AppButton(
            key: const ValueKey('contact-action-confirm'),
            label: action,
            kind: AppButtonKind.danger,
            onPressed: () => popAppModal<bool>(context, true),
          ),
        ],
      ) ??
      false;
}
