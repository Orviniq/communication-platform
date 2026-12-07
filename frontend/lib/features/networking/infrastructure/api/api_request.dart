import 'package:communication_platform/features/networking/infrastructure/diagnostics/network_diagnostics.dart';

enum RestMethod { get, post, put, delete, head }

enum AuthenticationRequirement { none, registerOrFull, full }

/// Automatic replay is disabled unless the caller proves the operation is safe.
enum ReplaySafety { never, readOnly, contractIdempotent }

/// How [DioRestClient] handles authentication lifecycle and recovery for a request.
enum RequestLifecyclePolicy {
  /// Standard request: acquires tokens from the coordinator, participates in
  /// 401 recovery/revocation callbacks, and honors [ReplaySafety].
  standard,

  /// Terminal request (e.g. `POST /api/v1/auth/logout`): presents its captured
  /// access token once without token acquisition, renewal, replay, or
  /// revocation callbacks, and enforces a bounded remote wait.
  terminal,
}

final class NetworkTimeouts {
  const NetworkTimeouts({
    this.connect = const Duration(seconds: 10),
    this.send = const Duration(seconds: 30),
    this.receive = const Duration(seconds: 30),
    this.overall,
  });

  final Duration connect;
  final Duration send;
  final Duration receive;
  final Duration? overall;
}

final class PayloadLimits {
  const PayloadLimits({
    required this.maximumRequestBytes,
    required this.maximumResponseBytes,
  }) : assert(maximumRequestBytes >= 0),
       assert(maximumResponseBytes > 0);

  final int maximumRequestBytes;
  final int maximumResponseBytes;
}

/// Wire constants copied from the authoritative backend API documents.
///
/// What is left here is what `GET /api/v1/config` does not publish. The batch
/// ceilings, the envelope buckets and the attachment buckets it *does* publish
/// have gone: an operator may move any of them between two restarts, and a
/// client holding a copy would disagree with the deployment it is talking to.
/// `ServerConfig` is where those live now, read through
/// `ServerConfigSnapshot`. That includes a `signal` blob, which is held to the
/// published `signal_buckets` and to no character count.
abstract final class ApiContractLimits {
  static const maximumDeviceLogRecords = 50;
  static const maximumWebSocketFrameBytes = 524288;

  /// Peers in one `POST /api/v1/peers` body. A larger set is several calls.
  static const maximumPeerStateUsers = 64;

  /// The longest tag `POST /api/v1/peers` takes back for one peer.
  static const maximumPeerStateEtagCharacters = 64;

  static const profileBuckets = {1024, 4096};
  static const labelBuckets = {256, 1024};
  static const nameBuckets = {256, 1024};
  static const deviceLogBuckets = {256, 1024};
  static const backupBuckets = {4096, 16384, 65536, 262144, 1048576};

  static const smallJson = PayloadLimits(
    maximumRequestBytes: 64 * 1024,
    maximumResponseBytes: 64 * 1024,
  );
  static const backupJson = PayloadLimits(
    maximumRequestBytes: 1500 * 1024,
    maximumResponseBytes: 1500 * 1024,
  );
  static const prekeyJson = PayloadLimits(
    maximumRequestBytes: 256 * 1024,
    maximumResponseBytes: 64 * 1024,
  );

  /// `POST /api/v1/peers`. The request is 64 ids and their tags under the
  /// route's 16 KiB body cap. The answer is at most 64 full items, each an
  /// identity and up to the 100 devices one peer's list may carry, every
  /// device under 512 bytes of JSON: about 3.2 MiB.
  static const peerStateJson = PayloadLimits(
    maximumRequestBytes: 16 * 1024,
    maximumResponseBytes: 4 * 1024 * 1024,
  );
  static const envelopeBatchJson = PayloadLimits(
    maximumRequestBytes: 90 * 1024 * 1024,
    maximumResponseBytes: 64 * 1024,
  );
  static const envelopeDrainJson = PayloadLimits(
    maximumRequestBytes: 0,
    maximumResponseBytes: 40 * 1024 * 1024,
  );
}

final class ApiRequest<T> {
  ApiRequest({
    required this.method,
    required this.path,
    required this.decode,
    required this.acceptedStatusCodes,
    required this.authentication,
    required this.limits,
    this.operation = NetworkOperation.api,
    this.replaySafety = ReplaySafety.never,
    this.lifecyclePolicy = RequestLifecyclePolicy.standard,
    this.capturedAccessToken,
    this.onResponseLost,
    this.queryParameters = const {},
    this.headers = const {},
    this.body,
    this.timeouts = const NetworkTimeouts(),
    this.decodeWithHeaders,
  }) {
    if (!path.startsWith('/api/v1/') || Uri.parse(path).hasQuery) {
      throw ArgumentError.value(path, 'path', 'must be an /api/v1/ path');
    }
    if (replaySafety == ReplaySafety.readOnly &&
        method != RestMethod.get &&
        method != RestMethod.head) {
      throw ArgumentError('readOnly replay safety requires GET or HEAD');
    }
    if (lifecyclePolicy == RequestLifecyclePolicy.terminal) {
      if (capturedAccessToken == null || capturedAccessToken!.isEmpty) {
        throw ArgumentError.value(
          capturedAccessToken,
          'capturedAccessToken',
          'terminal requests require a non-empty captured access token',
        );
      }
      if (replaySafety != ReplaySafety.never) {
        throw ArgumentError(
          'terminal requests must not enable automatic replay',
        );
      }
    } else if (capturedAccessToken != null) {
      throw ArgumentError.value(
        capturedAccessToken,
        'capturedAccessToken',
        'only terminal requests may supply a captured access token',
      );
    }
    if (headers.keys.any((name) => name.toLowerCase() != 'if-none-match')) {
      throw ArgumentError.value(
        headers,
        'headers',
        'contains an unsafe header',
      );
    }
  }

  final RestMethod method;
  final String path;
  final T Function(Object? json) decode;
  final Set<int> acceptedStatusCodes;
  final AuthenticationRequirement authentication;
  final PayloadLimits limits;
  final NetworkOperation operation;
  final ReplaySafety replaySafety;
  final RequestLifecyclePolicy lifecyclePolicy;
  final String? capturedAccessToken;

  /// Observes a transport failure after the adapter consumed the request body
  /// and before a response was available. Used by a terminal caller that
  /// supports an explicit retry after an ambiguous result.
  final void Function()? onResponseLost;
  final Map<String, Object?> queryParameters;
  final Map<String, String> headers;
  final Object? body;
  final NetworkTimeouts timeouts;
  final T Function(Object? json, Map<String, List<String>> headers)?
  decodeWithHeaders;

  bool get isTerminal => lifecyclePolicy == RequestLifecyclePolicy.terminal;

  bool get canReplay => !isTerminal && replaySafety != ReplaySafety.never;
}
