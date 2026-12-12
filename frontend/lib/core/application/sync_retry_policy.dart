import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/result/failure.dart';

/// Supplies jitter without binding a retry policy to platform randomness.
abstract interface class JitterSource implements Port {
  int nextInt(int upperBoundExclusive);
}

/// Shared retry delays for durable delivery work.
final class SyncRetryPolicy {
  const SyncRetryPolicy({
    this.baseDelay = const Duration(seconds: 1),
    this.maximumDelay = const Duration(minutes: 15),
  });

  final Duration baseDelay;
  final Duration maximumDelay;

  Duration delayFor({
    required int attempt,
    required Failure failure,
    JitterSource? jitter,
  }) {
    if (failure case BackendFailure(
      code: BackendFailureCode.throttled,
      retryAfter: final retryAfter?,
    )) {
      return retryAfter;
    }
    final exponent = (attempt - 1).clamp(0, 20);
    final multiplier = 1 << exponent;
    final uncapped = baseDelay.inMilliseconds * multiplier;
    final capMilliseconds = uncapped > maximumDelay.inMilliseconds
        ? maximumDelay.inMilliseconds
        : uncapped;
    if (capMilliseconds <= 0) {
      return Duration.zero;
    }
    return Duration(
      milliseconds: jitter?.nextInt(capMilliseconds + 1) ?? capMilliseconds,
    );
  }
}
