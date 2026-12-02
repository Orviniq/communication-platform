import 'dart:async';

import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// "Let people find me by my username" (Settings 5e): account-wide switch,
/// on by default, backed by `GET`/`PUT /api/v1/me/discoverability`.
///
/// Route and shell harnesses render Settings without the production container
/// or authenticated REST client; in those harnesses this row stays omitted
/// rather than drawing a switch backed by nothing or faking a server state.
class DiscoverabilitySettingsEntry extends StatelessWidget {
  const DiscoverabilitySettingsEntry({super.key});

  @override
  Widget build(BuildContext context) {
    try {
      ProviderScope.containerOf(context);
    } on StateError {
      return const SizedBox.shrink();
    }
    return const _LiveDiscoverabilitySettingsEntry();
  }
}

class _LiveDiscoverabilitySettingsEntry extends ConsumerWidget {
  const _LiveDiscoverabilitySettingsEntry();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final view = ref.watch(discoverabilityControllerProvider);
    return switch (view.status) {
      DiscoverabilityLoadStatus.unconfigured => const SizedBox.shrink(),
      DiscoverabilityLoadStatus.loading => Card(
        child: ListTile(
          key: const ValueKey('settings-discoverability'),
          title: Text(l10n.settingsDiscoverabilityTitle),
          subtitle: Text(l10n.settingsDiscoverabilityLoading),
          trailing: const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
      DiscoverabilityLoadStatus.failed => Card(
        child: ListTile(
          key: const ValueKey('settings-discoverability'),
          title: Text(l10n.settingsDiscoverabilityTitle),
          subtitle: Text(l10n.settingsDiscoverabilityLoadFailed),
          trailing: TextButton(
            key: const ValueKey('settings-discoverability-retry'),
            onPressed: () => unawaited(
              ref.read(discoverabilityControllerProvider.notifier).retry(),
            ),
            child: Text(l10n.retryAction),
          ),
        ),
      ),
      DiscoverabilityLoadStatus.ready => AppSwitchRow(
        key: const ValueKey('settings-discoverability'),
        value: view.discoverable!,
        title: l10n.settingsDiscoverabilityTitle,
        summary: l10n.settingsDiscoverabilitySummary,
        onChanged: view.saving
            ? null
            : (next) => unawaited(_set(context, ref, next)),
      ),
    };
  }

  Future<void> _set(BuildContext context, WidgetRef ref, bool next) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = AppLocalizations.of(
      context,
    ).settingsDiscoverabilitySaveFailed;
    final result = await ref
        .read(discoverabilityControllerProvider.notifier)
        .setDiscoverable(next);
    if (result is FailureResult<bool>) {
      messenger?.showSnackBar(SnackBar(content: Text(failed)));
    }
  }
}
