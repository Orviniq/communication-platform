import 'dart:async';

import 'package:communication_platform/app/dependencies/contact_providers.dart';
import 'package:communication_platform/app/design_system/app_components.dart';
import 'package:communication_platform/app/design_system/app_icons.dart';
import 'package:communication_platform/app/design_system/app_tokens.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/application/ports/contact_ports.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/presentation/contact_components.dart';
import 'package:communication_platform/features/messaging/presentation/chat_components.dart';
import 'package:communication_platform/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';

class SafetyNumberPage extends ConsumerStatefulWidget {
  const SafetyNumberPage({
    required this.userId,
    this.authentication,
    this.local,
    super.key,
  });

  final String userId;
  final PeerAuthenticationService? authentication;
  final ContactLocalPort? local;

  @override
  ConsumerState<SafetyNumberPage> createState() => _SafetyNumberPageState();
}

class _SafetyNumberPageState extends ConsumerState<SafetyNumberPage> {
  ContactTrustRecord? _trust;
  SafetyFingerprint? _fingerprint;
  DirectConversationTrustState? _directTrustState;
  String? _peerUsername;
  var _isBlocked = false;
  var _justConfirmed = false;
  var _busy = true;
  var _confirmedOutOfBand = false;
  var _failed = false;
  var _confirmFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _failed = false;
      _confirmedOutOfBand = false;
    });
    final PeerAuthenticationService authentication =
        widget.authentication ??
        await ref.read(peerAuthenticationServiceProvider.future);
    final ContactLocalPort local =
        widget.local ?? await ref.read(contactLocalProvider.future);
    await authentication.refreshPeer(
      userId: widget.userId,
      requirePrekeys: false,
    );
    final trustResult = await local.readTrust(widget.userId);
    final blockedRecord = await local.readBlockedPeer(widget.userId);
    final contactEntry = await local.readContactEntry(widget.userId);
    final directState = await local.readDirectConversationTrustState(
      widget.userId,
    );
    final fingerprintResult = await authentication.safetyFingerprint(
      widget.userId,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _trust = switch (trustResult) {
        Success<ContactTrustRecord?>(:final value) => value,
        _ => null,
      };
      _isBlocked = blockedRecord?.blocked ?? false;
      _peerUsername = contactEntry != null && contactEntry.present
          ? contactEntry.username
          : null;
      _directTrustState = directState;
      _fingerprint = switch (fingerprintResult) {
        Success<SafetyFingerprint>(:final value) => value,
        _ => null,
      };
      _failed = _trust == null || _fingerprint == null;
    });
  }

  Future<void> _retryLoad() {
    setState(() => _confirmFailed = false);
    return _load();
  }

  Future<void> _confirm() async {
    final trust = _trust;
    final identity = trust?.identity;
    if (_isBlocked ||
        !_confirmedOutOfBand ||
        identity == null ||
        !_canConfirm(trust!.state)) {
      return;
    }
    setState(() {
      _busy = true;
      _confirmFailed = false;
    });
    final PeerAuthenticationService authentication =
        widget.authentication ??
        await ref.read(peerAuthenticationServiceProvider.future);
    final ContactLocalPort local =
        widget.local ?? await ref.read(contactLocalProvider.future);
    final result = await authentication.confirmOutOfBand(
      userId: widget.userId,
      exactMasterPublic: identity.masterPublic,
    );
    if (!mounted) return;
    switch (result) {
      case Success(value: final verified):
        final directState = await local.readDirectConversationTrustState(
          widget.userId,
        );
        if (!mounted) return;
        setState(() {
          _busy = false;
          _trust = verified;
          _directTrustState = directState;
          _justConfirmed = true;
          _confirmedOutOfBand = false;
          _failed = false;
          _confirmFailed = false;
        });
      case FailureResult():
        setState(() {
          _justConfirmed = false;
          _confirmFailed = true;
        });
        await _load();
    }
  }

  bool _canConfirm(ContactTrustState state) =>
      state == ContactTrustState.unverified ||
      state == ContactTrustState.masterKeyChanged;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final liveContact = widget.local == null
        ? ref.watch(contactProvider(widget.userId)).value
        : null;
    final blocked = _isBlocked || (liveContact?.isBlocked ?? false);
    final trustState = _trust?.state ?? ContactTrustState.identityUnavailable;
    final effectiveDirectState =
        liveContact?.directTrustState ?? _directTrustState;
    final fingerprint = _fingerprint;
    final canConfirm = !blocked && _canConfirm(trustState);
    final username = (liveContact?.username.isNotEmpty ?? false)
        ? liveContact!.username
        : (_peerUsername ?? '');
    final peerLabel = username.isEmpty ? strings.userUnknown : '@$username';
    return Scaffold(
      appBar: AppBar(
        leading: AppIconButton(
          icon: AppIcons.back,
          semanticLabel: strings.authBackAction,
          onPressed: () => context.pop(),
          kind: AppButtonKind.ghost,
        ),
        title: Text(strings.safetyTitle),
      ),
      body: _busy && fingerprint == null
          ? AppStatePanel.loading(title: strings.safetyRefreshing)
          : ListView(
              padding: AppInsets.belowAppBar(context, AppSpacing.x6),
              children: [
                Notice(
                  key: ValueKey('safety-state-${trustState.name}'),
                  kind: blocked
                      ? AppStatusKind.danger
                      : trustState == ContactTrustState.verified
                      ? AppStatusKind.success
                      : canConfirm
                      ? AppStatusKind.warning
                      : AppStatusKind.danger,
                  message: _trustMessage(
                    context,
                    strings,
                    trustState,
                    blocked: blocked,
                    directState: effectiveDirectState,
                    peerLabel: peerLabel,
                  ),
                ),
                const SizedBox(height: AppSpacing.x4),
                Text(strings.safetyInstructions),
                if (fingerprint != null) ...[
                  const SizedBox(height: AppSpacing.x6),
                  _SafetyValue(
                    label: strings.safetyEmojiLabel,
                    value: fingerprint.emojiCode,
                    textDirection: TextDirection.ltr,
                  ),
                  const SizedBox(height: AppSpacing.x4),
                  _SafetyValue(
                    label: strings.safetyNumberLabel,
                    value: fingerprint.numericCode,
                    textDirection: TextDirection.ltr,
                  ),
                  const SizedBox(height: AppSpacing.x6),
                  Semantics(
                    image: true,
                    label: strings.safetyQrLabel,
                    child: Center(
                      child: DecoratedBox(
                        decoration: const BoxDecoration(color: Colors.white),
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpacing.x3),
                          child: QrImageView(
                            key: const ValueKey('safety-qr'),
                            data: fingerprint.qrValue,
                            size: 220,
                            backgroundColor: Colors.white,
                            errorCorrectionLevel: QrErrorCorrectLevel.M,
                            semanticsLabel: strings.safetyQrLabel,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (_confirmFailed) ...[
                  const SizedBox(height: AppSpacing.x4),
                  Notice(
                    key: const ValueKey('safety-confirm-error'),
                    kind: AppStatusKind.danger,
                    message: strings.contactActionFailed,
                  ),
                ],
                if (canConfirm && fingerprint != null) ...[
                  const SizedBox(height: AppSpacing.x6),
                  AppCheckboxRow(
                    value: _confirmedOutOfBand,
                    label: strings.safetyOutOfBandCheck,
                    onChanged: _busy
                        ? null
                        : (value) => setState(() {
                            _confirmedOutOfBand = value;
                            _confirmFailed = false;
                          }),
                  ),
                  AppButton(
                    key: const ValueKey('safety-confirm'),
                    label: strings.safetyConfirmAction,
                    onPressed: _busy || !_confirmedOutOfBand ? null : _confirm,
                    leading: AppIcons.security,
                  ),
                ],
                if (_failed) ...[
                  const SizedBox(height: AppSpacing.x6),
                  AppButton(
                    label: strings.safetyRetryAction,
                    onPressed: _busy ? null : _retryLoad,
                    kind: AppButtonKind.outline,
                    leading: AppIcons.retry,
                  ),
                ],
              ],
            ),
    );
  }

  String _trustMessage(
    BuildContext context,
    AppLocalizations strings,
    ContactTrustState state, {
    required bool blocked,
    required DirectConversationTrustState? directState,
    required String peerLabel,
  }) {
    if (blocked) {
      return strings.chatBlockedBanner;
    }
    if (state == ContactTrustState.verified) {
      final peer = chatNameForSentence(context, peerLabel);
      if (directState == DirectConversationTrustState.awaitingPeer) {
        return strings.safetyVerifiedAwaitingPeer(peer);
      }
      if (_justConfirmed) {
        return strings.safetyVerifiedYouVerified(peer);
      }
      return strings.safetyVerifiedState;
    }
    return switch (state) {
      ContactTrustState.unverified => strings.safetyUnverifiedState,
      ContactTrustState.verified => strings.safetyVerifiedState,
      ContactTrustState.masterKeyChanged => strings.safetyMasterChangedState,
      ContactTrustState.invalidDevice => strings.safetyInvalidDeviceState,
      ContactTrustState.deviceLogFork => strings.safetyForkState,
      ContactTrustState.identityUnavailable =>
        strings.safetyIdentityUnavailableState,
    };
  }
}

class _SafetyValue extends StatelessWidget {
  const _SafetyValue({
    required this.label,
    required this.value,
    required this.textDirection,
  });

  final String label;
  final String value;
  final TextDirection textDirection;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label: $value',
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: context.tokens.colors.border),
        borderRadius: AppRadii.card,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.x4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: context.tokens.typography.label),
            const SizedBox(height: AppSpacing.x2),
            SelectableText(
              value,
              textDirection: textDirection,
              textAlign: TextAlign.center,
              style: context.tokens.typography.section,
            ),
          ],
        ),
      ),
    ),
  );
}
