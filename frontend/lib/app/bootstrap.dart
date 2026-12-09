import 'dart:async';

import 'package:communication_platform/app/app.dart';
import 'package:communication_platform/app/config/app_environment.dart';
import 'package:communication_platform/app/dependencies/application_runtime.dart';
import 'package:communication_platform/features/bootstrap/application/bootstrap_flow.dart';
import 'package:communication_platform/features/bootstrap/application/ports/bootstrap_ports.dart';
import 'package:communication_platform/features/bootstrap/domain/bootstrap_model.dart';
import 'package:communication_platform/features/bootstrap/infrastructure/dio_health_reachability_port.dart';
import 'package:communication_platform/features/bootstrap/infrastructure/provisioned_trust_port.dart';
import 'package:communication_platform/features/local_storage/infrastructure/protected_storage_bootstrap_adapter.dart';
import 'package:communication_platform/features/synchronization/infrastructure/platform_deferred_delivery_scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

Future<void> bootstrap(AppEnvironment environment) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Before the runtime exists, and therefore before protected storage is
  // opened or a token is read.
  //
  // Those are the operations a second delivery owner makes unsafe — not the
  // delivery session, which composes long afterwards and behind session
  // restoration. A deferred catch-up the platform started a moment ago is
  // exactly such an owner; asking here is both how this entry point waits for
  // it and how the platform learns a foreground engine now exists, which is
  // what makes that catch-up stand down instead of running to completion
  // (ADR-050). It returns immediately in the ordinary case, where nothing else
  // is running, and fails closed if ownership cannot be established before the
  // gate deadline.
  try {
    await const DeliveryOwnershipGate().awaitExclusiveOwnership();
  } on Object catch (error) {
    if (error is! TimeoutException && error is! PlatformException) {
      rethrow;
    }
    runApp(
      OwnershipSerializedBootstrapHost(
        environment: environment,
        createFlow: (runtime) => _createBootstrapFlow(runtime),
      ),
    );
    return;
  }
  final runtime = await ApplicationRuntime.create(
    environment,
    platform: BootstrapPlatform.android,
  );
  final flow = _createBootstrapFlow(runtime);
  runApp(
    runtime.scope(
      child: CommunicationPlatformApp(
        environment: environment,
        bootstrapFlow: flow,
        bootstrapPlatform: runtime.platform,
        authenticationEnabled: runtime.isAuthenticated,
      ),
    ),
  );
}

BootstrapFlow _createBootstrapFlow(ApplicationRuntime runtime) => BootstrapFlow(
  configuration: _ResolvedBootstrapConfiguration(runtime.configuration),
  storage: ProtectedStorageBootstrapAdapter(runtime.localStorage),
  trust: const ProvisionedTrustPort(),
  health: DioHealthReachabilityPort(
    transportSecurity: runtime.transportSecurity,
    diagnostics: runtime.networkDiagnostics,
  ),
  platform: runtime.platform,
);

/// Keeps startup serialized behind [DeliveryOwnershipGate] when the initial
/// wait times out or fails: no [ApplicationRuntime], storage key, database, or
/// session token is opened until a retry acquires exclusive ownership.
final class OwnershipSerializedBootstrapHost extends StatefulWidget {
  const OwnershipSerializedBootstrapHost({
    required this.environment,
    required this.createFlow,
    this.ownershipGate = const DeliveryOwnershipGate(),
    this.createRuntime,
    this.readyBuilder,
    super.key,
  });

  final AppEnvironment environment;
  final BootstrapFlow Function(ApplicationRuntime runtime) createFlow;
  final DeliveryOwnershipGate ownershipGate;
  final Future<ApplicationRuntime> Function(AppEnvironment environment)?
  createRuntime;
  final Widget Function(
    BuildContext context,
    ApplicationRuntime runtime,
    BootstrapFlow flow,
  )?
  readyBuilder;

  @override
  State<OwnershipSerializedBootstrapHost> createState() =>
      _OwnershipSerializedBootstrapHostState();
}

final class _OwnershipSerializedBootstrapHostState
    extends State<OwnershipSerializedBootstrapHost> {
  ApplicationRuntime? _runtime;
  BootstrapFlow? _readyFlow;
  late final BootstrapFlow _blockedFlow;
  var _initialFailureDelivered = false;

  @override
  void initState() {
    super.initState();
    _blockedFlow = BootstrapFlow(
      configuration: const _PendingOwnershipConfiguration(),
      storage: _GatedBootstrapStoragePort(tryAcquire: _acquireAndInitialize),
      trust: const _UnusedPlatformTrustPort(),
      health: const _UnusedHealthPort(),
      platform: BootstrapPlatform.android,
    );
  }

  Future<bool> _acquireAndInitialize() async {
    if (!_initialFailureDelivered) {
      _initialFailureDelivered = true;
      return false;
    }
    try {
      await widget.ownershipGate.awaitExclusiveOwnership();
    } on TimeoutException {
      return false;
    } on PlatformException {
      return false;
    }
    final runtime = await (widget.createRuntime != null
        ? widget.createRuntime!(widget.environment)
        : ApplicationRuntime.create(
            widget.environment,
            platform: BootstrapPlatform.android,
          ));
    if (!mounted) {
      await runtime.close();
      return false;
    }
    setState(() {
      _runtime = runtime;
      _readyFlow = widget.createFlow(runtime);
    });
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final runtime = _runtime;
    final readyFlow = _readyFlow;
    if (runtime != null && readyFlow != null) {
      final readyBuilder = widget.readyBuilder;
      if (readyBuilder != null) {
        return readyBuilder(context, runtime, readyFlow);
      }
      return runtime.scope(
        child: CommunicationPlatformApp(
          environment: widget.environment,
          bootstrapFlow: readyFlow,
          bootstrapPlatform: runtime.platform,
          authenticationEnabled: runtime.isAuthenticated,
        ),
      );
    }
    return CommunicationPlatformApp(
      environment: widget.environment,
      bootstrapFlow: _blockedFlow,
      bootstrapPlatform: BootstrapPlatform.android,
      authenticationEnabled: false,
    );
  }
}

final class _PendingOwnershipConfiguration
    implements BootstrapConfigurationPort {
  const _PendingOwnershipConfiguration();

  @override
  Future<ConfigurationLoadResult> load() async => ConfigurationLoaded(
    ProvisionedBootstrapConfiguration(
      serverOrigin: ServerOrigin.parse('https://localhost')!,
      trustMaterial: const WebTrustMaterial(privateCaSha256: ''),
    ),
  );
}

final class _GatedBootstrapStoragePort
    implements ProtectedStorageBootstrapPort {
  const _GatedBootstrapStoragePort({required this.tryAcquire});

  final Future<bool> Function() tryAcquire;

  @override
  Future<ProtectedStorageAvailability> checkAvailability() async =>
      await tryAcquire()
      ? ProtectedStorageAvailability.available
      : ProtectedStorageAvailability.unavailable;

  @override
  Future<LocalStateDiscoveryResult> discoverLocalState() async =>
      const LocalStateDiscoveryUnavailable();
}

final class _UnusedPlatformTrustPort implements PlatformTrustPort {
  const _UnusedPlatformTrustPort();

  @override
  Future<TrustValidationResult> validate(
    ProvisionedBootstrapConfiguration configuration,
    BootstrapPlatform platform,
  ) async => const TrustValidated();
}

final class _UnusedHealthPort implements HealthReachabilityPort {
  const _UnusedHealthPort();

  @override
  Future<HealthReachabilityResult> check(
    ProvisionedBootstrapConfiguration configuration,
  ) async => const HealthUnreachable();
}

final class _ResolvedBootstrapConfiguration
    implements BootstrapConfigurationPort {
  const _ResolvedBootstrapConfiguration(this.result);

  final ConfigurationLoadResult result;

  @override
  Future<ConfigurationLoadResult> load() async => result;
}
