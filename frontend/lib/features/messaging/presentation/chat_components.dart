import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/app/design_system/app_icons.dart';
import 'package:communication_platform/app/design_system/app_tokens.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

Future<bool> confirmClearHistory(BuildContext context) async {
  final strings = AppLocalizations.of(context);
  final confirmed = await showAppDialog<bool>(
    context: context,
    title: strings.chatClearHistoryTitle,
    body: strings.chatClearHistoryBody,
    actions: [
      AppButton(
        label: strings.chatCancelAction,
        kind: AppButtonKind.ghost,
        onPressed: () => popAppModal<bool>(context, false),
      ),
      AppButton(
        key: const ValueKey('chat-clear-history-confirm'),
        label: strings.chatClearHistoryAction,
        kind: AppButtonKind.danger,
        onPressed: () => popAppModal<bool>(context, true),
      ),
    ],
  );
  return confirmed ?? false;
}

class ChatMenuRow extends StatelessWidget {
  const ChatMenuRow({
    required this.label,
    required this.icon,
    required this.onTap,
    this.danger = false,
    super.key,
  });

  final String label;
  final AppIconData icon;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) => ListTile(
    minTileHeight: AppFocus.minimumTarget,
    leading: AppIcon(
      icon,
      color: danger
          ? context.tokens.colors.danger
          : context.tokens.colors.textPrimary,
    ),
    title: Text(
      label,
      style: context.tokens.typography.body.copyWith(
        color: danger
            ? context.tokens.colors.danger
            : context.tokens.colors.textPrimary,
      ),
    ),
    onTap: onTap,
  );
}

/// [name] as one left-to-right run inside a right-to-left sentence.
///
/// An `@username` is Latin text; between Persian words its `@` would drift to
/// the far side of the name. The isolate keeps the name whole and leaves the
/// left-to-right sentences alone.
String chatNameForSentence(BuildContext context, String name) =>
    Directionality.of(context) == TextDirection.rtl
    ? '\u2066$name\u2069'
    : name;
