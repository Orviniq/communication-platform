import 'dart:async';
import 'dart:convert';

import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/networking/application/ports/realtime_gateway.dart';
import 'package:communication_platform/features/networking/application/ports/token_ports.dart';
import 'package:communication_platform/features/networking/domain/realtime_event.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';
import 'package:communication_platform/features/networking/infrastructure/realtime/dio_websocket_gateway.dart';
import 'package:communication_platform/features/networking/infrastructure/realtime/socket_connector.dart';
import 'package:communication_platform/features/server_config/application/server_config_snapshot.dart';
import 'package:communication_platform/features/server_config/domain/server_config_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('connect uses wss and sends nothing in band', () async {
    final connection = FakeSocketConnection();
    final connector = FakeSocketConnector(connection: connection);
    final gateway = gatewayFor(connector: connector);

    final result = await gateway.connect();
    expect(result, isA<Success<void>>());
    expect(connector.uri, Uri.parse('wss://chat.example.test/ws'));
    expect(connector.uri!.hasQuery, isFalse);
    expect(connector.accessToken, 'socket-access');
    expect(
      connection.sent,
      isEmpty,
      reason:
          'the token rides on the upgrade header and `auth` is not a frame '
          'type',
    );
    await gateway.close();
  });

  test('decodes transport events without retaining business state', () async {
    final connection = FakeSocketConnection();
    final gateway = gatewayFor(
      connector: FakeSocketConnector(connection: connection),
    );
    await gateway.connect();
    final eventFuture = gateway.events.first;
    connection.serverMessage(
      jsonEncode({
        'type': 'envelope',
        'id': 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b',
        'seq': 12,
        'blob': envelopeBlob(),
      }),
    );

    final event = await eventFuture;
    expect(event, isA<RealtimeEnvelope>());
    expect((event as RealtimeEnvelope).sequence, 12);
    await gateway.close();
  });

  test('a retired server frame decodes as unsupported', () async {
    const retired = <String>['presence', 'room_signal', 'room_presence'];
    for (final type in retired) {
      final connection = FakeSocketConnection();
      final gateway = gatewayFor(
        connector: FakeSocketConnector(connection: connection),
      );
      await gateway.connect();
      final eventFuture = gateway.events.first;
      connection.serverMessage(
        jsonEncode({
          'type': type,
          'room_id': 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b',
          'device_id': 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b',
          'state': 'online',
          'blob': 'opaque',
        }),
      );

      expect(
        await eventFuture,
        isA<UnsupportedRealtimeEvent>(),
        reason: '$type is no longer a frame the gateway emits',
      );
      expect(
        connection.closeCode,
        isNull,
        reason: 'an unknown type is ignored rather than a protocol violation',
      );
      await gateway.close();
    }
  });

  test('malformed or binary server frame opens the protocol circuit', () async {
    final connection = FakeSocketConnection();
    final hook = RecordingReconnectHook();
    final gateway = gatewayFor(
      connector: FakeSocketConnector(connection: connection),
      hook: hook,
    );
    await gateway.connect();
    connection.serverMessage(<int>[1, 2, 3]);
    await pumpEvents();

    expect(connection.closeCode, 4008);
    expect(hook.records.single, (
      RealtimeCloseReason.protocolViolation,
      ReconnectAction.openCircuit,
    ));
  });

  test('maps every backend close code to its reconnect hook', () async {
    const cases = <(int, RealtimeCloseReason, ReconnectAction)>[
      (4003, RealtimeCloseReason.revoked, ReconnectAction.stopRevoked),
      (
        4008,
        RealtimeCloseReason.protocolViolation,
        ReconnectAction.openCircuit,
      ),
      // A restart is a deploy, not a fault: it reconnects on the ordinary
      // backoff and reaches no stop action.
      (
        1012,
        RealtimeCloseReason.transportLost,
        ReconnectAction.reconnectWithBackoff,
      ),
      (1000, RealtimeCloseReason.normal, ReconnectAction.none),
    ];

    for (final entry in cases) {
      final connection = FakeSocketConnection();
      final hook = RecordingReconnectHook();
      final tokens = FakeSocketTokenCoordinator();
      final gateway = gatewayFor(
        connector: FakeSocketConnector(connection: connection),
        hook: hook,
        tokenCoordinator: tokens,
      );
      await gateway.connect();
      await connection.serverClose(entry.$1);
      await pumpEvents();

      expect(hook.records.single, (entry.$2, entry.$3));
      expect(tokens.revocations, entry.$1 == 4003 ? 1 : 0);
      expect(
        tokens.recoveries,
        0,
        reason:
            'authentication is decided before the accept, so no close code '
            'opens a token recovery',
      );
    }
  });

  test('a retired close code reconnects rather than stopping', () async {
    // 4001 and 4403 were an in-band authentication failure and an Origin
    // refusal. Neither can arrive now, and a server that sent one would be
    // sending an unexplained drop.
    for (final code in const <int>[4001, 4403]) {
      final connection = FakeSocketConnection();
      final hook = RecordingReconnectHook();
      final tokens = FakeSocketTokenCoordinator();
      final gateway = gatewayFor(
        connector: FakeSocketConnector(connection: connection),
        hook: hook,
        tokenCoordinator: tokens,
      );
      await gateway.connect();
      await connection.serverClose(code);
      await pumpEvents();

      expect(hook.records.single, (
        RealtimeCloseReason.transportLost,
        ReconnectAction.reconnectWithBackoff,
      ));
      expect(tokens.recoveries, 0);
      expect(tokens.revocations, 0);
    }
  });

  test('rejects non-HTTPS origins and oversized outbound frames', () async {
    expect(
      () => DioWebSocketGateway(
        serverOrigin: Uri.parse('http://chat.example.test'),
        connector: MultiSocketConnector(),
        tokenCoordinator: FakeSocketTokenCoordinator(),
        reconnectHook: RecordingReconnectHook(),
        config: const FixedServerConfig.fallback(),
      ),
      throwsArgumentError,
    );

    final connection = FakeSocketConnection();
    final gateway = gatewayFor(
      connector: FakeSocketConnector(connection: connection),
    );
    await gateway.connect();
    final result = await gateway.send({
      'type': 'signal',
      'blob': List<String>.filled(524289, 'x').join(),
    });
    expect(result, isA<FailureResult<void>>());
    expect(connection.sent, isEmpty, reason: 'nothing was sent');
    await gateway.close();
  });

  test('enforces documented outgoing frame field and count limits', () async {
    final connection = FakeSocketConnection();
    final gateway = gatewayFor(
      connector: FakeSocketConnector(connection: connection),
    );
    await gateway.connect();
    const id = 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b';

    final valid = await gateway.send({
      'type': 'ack',
      'ids': const <Object?>[id],
    });
    expect(valid, isA<Success<void>>());

    final tooManyAcks = await gateway.send({
      'type': 'ack',
      'ids': List<Object?>.filled(201, id),
    });
    final emptyAck = await gateway.send({
      'type': 'ack',
      'ids': const <Object?>[],
    });
    final extraField = await gateway.send({
      'type': 'signal',
      'to_device': id,
      'blob': 'opaque',
      'plaintext': 'must never be sent',
    });
    expect(tooManyAcks, isA<FailureResult<void>>());
    expect(emptyAck, isA<FailureResult<void>>());
    expect(extraField, isA<FailureResult<void>>());
    expect(connection.sent.length, 1, reason: 'one valid ack only');
    await gateway.close();
  });

  test('a signal blob is held to signal_buckets, not to a length', () async {
    final connection = FakeSocketConnection();
    final gateway = gatewayFor(
      connector: FakeSocketConnector(connection: connection),
    );
    await gateway.connect();
    const id = 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b';

    // The largest bucket is 21,848 characters of base64, which the old
    // 16,384-character bound refused outright.
    for (final bucket in const [1024, 4096, 16384]) {
      final sent = await gateway.send({
        'type': 'signal',
        'to_device': id,
        'blob': signalBlob(bucket),
      });
      expect(sent, isA<Success<void>>(), reason: '$bucket is a signal bucket');
    }
    expect(connection.sent, hasLength(3));

    final offBucket = <String, Object?>{
      'one byte short of a bucket': signalBlob(1023),
      'one byte over a bucket': signalBlob(1025),
      'an envelope bucket that is no signal bucket': signalBlob(65536),
      'the URL-safe alphabet': signalBlob(
        1024,
      ).replaceAll('+', '-').replaceAll('/', '_'),
      'no padding': signalBlob(1024).replaceAll('=', ''),
      'a line break inside':
          '${signalBlob(1024).substring(0, 4)}\n'
          '${signalBlob(1024).substring(4)}',
      'no string at all': 1024,
      'nothing': null,
    };
    for (final entry in offBucket.entries) {
      final refused = await gateway.send({
        'type': 'signal',
        'to_device': id,
        'blob': entry.value,
      });
      expect(
        (refused as FailureResult<void>).failure,
        isA<ValidationFailure>(),
        reason: '${entry.key} is refused in the client',
      );
    }
    expect(
      connection.sent,
      hasLength(3),
      reason: 'no off-bucket blob reached the socket',
    );
    await gateway.close();
  });

  test('the signal buckets are the published ones', () async {
    final connection = FakeSocketConnection();
    final gateway = DioWebSocketGateway(
      serverOrigin: Uri.parse('https://chat.example.test'),
      connector: FakeSocketConnector(connection: connection),
      tokenCoordinator: FakeSocketTokenCoordinator(),
      reconnectHook: RecordingReconnectHook(),
      config: FixedServerConfig(onlySignalBucket(1024)),
    );
    await gateway.connect();
    const id = 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b';

    final kept = await gateway.send({
      'type': 'signal',
      'to_device': id,
      'blob': signalBlob(1024),
    });
    final refused = await gateway.send({
      'type': 'signal',
      'to_device': id,
      'blob': signalBlob(4096),
    });

    expect(kept, isA<Success<void>>());
    expect(refused, isA<FailureResult<void>>());
    expect(connection.sent, hasLength(1));
    await gateway.close();
  });

  test('an off-bucket signal is dropped and the socket stays open', () async {
    final connection = FakeSocketConnection();
    final hook = RecordingReconnectHook();
    final gateway = gatewayFor(
      connector: FakeSocketConnector(connection: connection),
      hook: hook,
    );
    await gateway.connect();
    final events = <RealtimeEvent>[];
    final subscription = gateway.events.listen(events.add);

    for (final blob in <Object?>[
      signalBlob(1023),
      signalBlob(65536),
      signalBlob(1024).replaceAll('+', '-'),
      1024,
      null,
    ]) {
      connection.serverMessage(jsonEncode({'type': 'signal', 'blob': blob}));
    }
    connection.serverMessage(
      jsonEncode({'type': 'signal', 'blob': signalBlob(4096)}),
    );
    for (var turn = 0; turn < 10; turn += 1) {
      await pumpEvents();
    }

    expect(events, hasLength(1), reason: 'only the on-bucket signal arrives');
    expect((events.single as RealtimeSignal).blob, signalBlob(4096));
    expect(
      connection.closeCode,
      isNull,
      reason: 'a dropped signal is not a protocol violation',
    );
    expect(hook.records, isEmpty);
    await subscription.cancel();
    await gateway.close();
  });

  test('refuses every retired outgoing frame', () async {
    final connection = FakeSocketConnection();
    final gateway = gatewayFor(
      connector: FakeSocketConnector(connection: connection),
    );
    await gateway.connect();
    const id = 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b';

    final retired = <Map<String, Object?>>[
      {
        'type': 'subscribe_presence',
        'device_ids': const <Object?>[id],
      },
      {'type': 'room_subscribe', 'room_id': id},
      {'type': 'room_leave', 'room_id': id},
      {'type': 'room_signal', 'room_id': id, 'blob': 'opaque'},
      {'type': 'auth', 'access': 'socket-access'},
    ];
    for (final frame in retired) {
      expect(
        await gateway.send(frame),
        isA<FailureResult<void>>(),
        reason: '${frame['type']} is not a frame the gateway sends',
      );
    }
    expect(connection.sent, isEmpty);
    await gateway.close();
  });

  group('whether the connection is open', () {
    test('isOpen is false before connect, true after it, and false after '
        'close and after a loss of the transport', () async {
      final connector = MultiSocketConnector();
      final gateway = gatewayFor(connector: connector);

      expect(gateway.isOpen, isFalse);

      await gateway.connect();
      expect(gateway.isOpen, isTrue);

      await gateway.close();
      expect(gateway.isOpen, isFalse);

      await gateway.connect();
      expect(gateway.isOpen, isTrue);
      await connector.connections.last.serverClose(1012);
      await pumpEvents();
      expect(
        gateway.isOpen,
        isFalse,
        reason: 'the transport was lost, and nothing closed the gateway',
      );
    });

    test('one open event follows each successful connect and none follows a '
        'failed one', () async {
      final connector = MultiSocketConnector();
      final gateway = gatewayFor(connector: connector);
      final heardWhileOpen = <bool>[];
      final subscription = gateway.opens.listen(
        (_) => heardWhileOpen.add(gateway.isOpen),
      );

      await gateway.connect();
      await pumpEvents();
      expect(heardWhileOpen, [true], reason: 'isOpen is true by the event');

      // Already open: nothing connects, and nothing is emitted.
      await gateway.connect();
      await pumpEvents();
      expect(heardWhileOpen, [true]);

      await connector.connections.last.serverClose(1012);
      await pumpEvents();
      await gateway.connect();
      await pumpEvents();
      expect(heardWhileOpen, [true, true]);

      await gateway.close();
      final refused = gatewayFor(connector: _RefusingConnector());
      var refusedOpens = 0;
      final refusedSubscription = refused.opens.listen(
        (_) => refusedOpens += 1,
      );
      final result = await refused.connect();
      await pumpEvents();
      expect(result, isA<FailureResult<void>>());
      expect(refused.isOpen, isFalse);
      expect(refusedOpens, 0);

      await subscription.cancel();
      await refusedSubscription.cancel();
    });

    test(
      'stale 4003 close on displaced gateway never revokes or notifies new session',
      () async {
        final connectionA = FakeSocketConnection();
        var current = true;
        final tokens = FakeSocketTokenCoordinator();
        final hook = RecordingReconnectHook();
        final gatewayA = DioWebSocketGateway(
          serverOrigin: Uri.parse('https://chat.example.test'),
          connector: FakeSocketConnector(connection: connectionA),
          tokenCoordinator: tokens,
          reconnectHook: hook,
          config: const FixedServerConfig.fallback(),
          sessionIsCurrent: () => current,
        );
        expect(await gatewayA.connect(), isA<Success<void>>());

        final events = <RealtimeEvent>[];
        final sub = gatewayA.events.listen(events.add);
        addTearDown(sub.cancel);

        // Session switches to B before A's socket finishes closing with 4003.
        current = false;
        connectionA.serverMessage(
          jsonEncode({
            'type': 'envelope',
            'id': 'e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b',
            'seq': 1,
            'blob': envelopeBlob(),
          }),
        );
        await connectionA.serverClose(4003);
        await pumpEvents();

        expect(events, isEmpty);
        expect(tokens.revocations, 0);
        expect(hook.records, isEmpty);
        expect(
          (await gatewayA.send({
                    'type': 'ack',
                    'ids': ['e4f8a1c2-9b3d-4e5f-8a70-6c1d2e3f4a5b'],
                  })
                  as FailureResult<void>)
              .failure,
          const CancellationFailure(
            CancellationFailureKind.lifecycleInterrupted,
          ),
        );
      },
    );

    test(
      'stale close from an earlier socket connection cannot disrupt a newer connection',
      () async {
        final delayedError = Completer<void>();
        final channel1 = _DelayedErrorSocketConnection(delayedError.future);
        final channel2 = FakeSocketConnection();
        final connector = _OrderedSocketConnector([channel1, channel2]);
        final tokens = FakeSocketTokenCoordinator();
        final hook = RecordingReconnectHook();
        final gateway = gatewayFor(
          connector: connector,
          hook: hook,
          tokenCoordinator: tokens,
        );

        expect(await gateway.connect(), isA<Success<void>>());
        await gateway.close();

        expect(await gateway.connect(), isA<Success<void>>());
        delayedError.completeError(StateError('stale socket died'));
        await pumpEvents();

        expect(tokens.revocations, 0);
        expect(hook.records, isEmpty);
        expect(channel2.closeCode, isNull);
        await gateway.close();
      },
    );
  });
}

final class _RefusingConnector implements SocketConnector {
  @override
  Future<SocketConnection> connect({
    required Uri uri,
    required String accessToken,
    required Duration timeout,
    Duration? keepAlive,
  }) => Future<SocketConnection>.error(StateError('refused'));
}

DioWebSocketGateway gatewayFor({
  required SocketConnector connector,
  RecordingReconnectHook? hook,
  FakeSocketTokenCoordinator? tokenCoordinator,
}) => DioWebSocketGateway(
  serverOrigin: Uri.parse('https://chat.example.test'),
  connector: connector,
  tokenCoordinator: tokenCoordinator ?? FakeSocketTokenCoordinator(),
  reconnectHook: hook ?? RecordingReconnectHook(),
  config: const FixedServerConfig.fallback(),
);

final class FakeSocketConnection implements SocketConnection {
  final StreamController<Object?> controller = StreamController<Object?>();
  final List<Object> sent = [];

  @override
  int? closeCode;

  @override
  Stream<Object?> get messages => controller.stream;

  @override
  void add(Object message) => sent.add(message);

  void serverMessage(Object message) => controller.add(message);

  Future<void> serverClose(int code) async {
    closeCode = code;
    await controller.close();
  }

  @override
  Future<void> close([int? code]) async {
    closeCode = code;
    if (!controller.isClosed) {
      await controller.close();
    }
  }
}

final class _DelayedErrorSocketConnection implements SocketConnection {
  _DelayedErrorSocketConnection(Future<void> triggerError) {
    unawaited(_controller.addStream(Stream<Object?>.fromFuture(triggerError)));
  }

  final StreamController<Object?> _controller = StreamController<Object?>();

  @override
  int? closeCode = 4003;

  @override
  Stream<Object?> get messages => _controller.stream;

  @override
  void add(Object message) {}

  @override
  Future<void> close([int? code]) async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

final class _OrderedSocketConnector implements SocketConnector {
  _OrderedSocketConnector(this._connections);

  final List<SocketConnection> _connections;
  var _index = 0;

  @override
  Future<SocketConnection> connect({
    required Uri uri,
    required String accessToken,
    required Duration timeout,
    Duration? keepAlive,
  }) async => _connections[_index++];
}

final class FakeSocketConnector implements SocketConnector {
  FakeSocketConnector({required this.connection});

  final FakeSocketConnection connection;
  Uri? uri;
  String? accessToken;

  @override
  Future<SocketConnection> connect({
    required Uri uri,
    required String accessToken,
    required Duration timeout,
    Duration? keepAlive,
  }) async {
    this.uri = uri;
    this.accessToken = accessToken;
    return connection;
  }
}

final class MultiSocketConnector implements SocketConnector {
  final List<FakeSocketConnection> connections = [];

  @override
  Future<SocketConnection> connect({
    required Uri uri,
    required String accessToken,
    required Duration timeout,
    Duration? keepAlive,
  }) async {
    final connection = FakeSocketConnection();
    connections.add(connection);
    return connection;
  }
}

final class FakeSocketTokenCoordinator implements AccessTokenCoordinator {
  int recoveries = 0;
  int revocations = 0;

  @override
  Future<Result<AccessToken>> accessToken({bool forceRefresh = false}) async =>
      Result.success(
        AccessToken(
          value: 'socket-access',
          expiresAt: DateTime.utc(2100),
          scope: SessionScope.full,
        ),
      );

  @override
  Future<Result<AccessToken>> recoverAfterUnauthorized(String rejectedToken) {
    recoveries += 1;
    return accessToken();
  }

  @override
  Future<void> handleRevocation() {
    revocations += 1;
    return Future<void>.value();
  }

  @override
  Future<void> logout() async {}
}

final class RecordingReconnectHook implements RealtimeReconnectHook {
  final List<(RealtimeCloseReason, ReconnectAction)> records = [];

  @override
  Future<void> onDisconnected({
    required RealtimeCloseReason reason,
    required ReconnectAction action,
  }) async {
    records.add((reason, action));
  }
}

Future<void> pumpEvents() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

String envelopeBlob() => base64.encode(List<int>.filled(1024, 0));

/// Base64 of [bytes] bytes whose encoding uses `+` and `/`, so that an
/// alphabet swap shows.
String signalBlob(int bytes) => base64.encode(List<int>.filled(bytes, 0xfb));

/// The fallback configuration, publishing [bucket] as its one signal bucket.
ServerConfig onlySignalBucket(int bucket) {
  const fallback = ServerConfig.fallback;
  return ServerConfig(
    envelopeTtlDays: fallback.envelopeTtlDays,
    attachmentTtlDays: fallback.attachmentTtlDays,
    attachmentDailyBytes: fallback.attachmentDailyBytes,
    mailboxMaxBytes: fallback.mailboxMaxBytes,
    maxDevicesPerUser: fallback.maxDevicesPerUser,
    maxDeviceLogRecords: fallback.maxDeviceLogRecords,
    sessionTokenDays: fallback.sessionTokenDays,
    sendBatchMax: fallback.sendBatchMax,
    ackMax: fallback.ackMax,
    drainPageMax: fallback.drainPageMax,
    claimMax: fallback.claimMax,
    envelopeBuckets: fallback.envelopeBuckets,
    attachmentBuckets: fallback.attachmentBuckets,
    signalBuckets: {bucket},
    voiceConfigured: fallback.voiceConfigured,
  );
}
