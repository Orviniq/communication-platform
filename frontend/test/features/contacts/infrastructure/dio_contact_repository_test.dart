import 'dart:convert';
import 'dart:typed_data';

import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/features/contacts/infrastructure/dio_contact_repository.dart';
import 'package:communication_platform/features/networking/application/ports/token_ports.dart';
import 'package:communication_platform/features/networking/domain/session_tokens.dart';
import 'package:communication_platform/features/networking/infrastructure/api/dio_rest_client.dart';
import 'package:communication_platform/features/server_config/application/server_config_snapshot.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('fetchIdentity', () {
    test(
      'sends the tag it holds, and reads the new one from the body',
      () async {
        final adapter = _QueueAdapter([
          _jsonResponse(200, _identityBody(etag: '"new"')),
        ]);

        final result = await _repository(
          adapter,
        ).fetchIdentity(userId: _user(1), etag: '"held"');

        final request = adapter.requests.single;
        expect(request.method, 'GET');
        expect(request.path, '/api/v1/users/${_user(1)}/identity');
        expect(_ifNoneMatch(request), '"held"');
        final updated =
            (result as Success<PeerIdentityRefresh>).value
                as PeerIdentityUpdated;
        expect(updated.etag, '"new"');
        expect(updated.identity.version, 2);
      },
    );

    test('asks unconditionally when it holds no tag', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(200, _identityBody(etag: '"new"')),
      ]);

      await _repository(adapter).fetchIdentity(userId: _user(1));

      expect(_ifNoneMatch(adapter.requests.single), isNull);
    });

    test('a 304 with no body is not modified', () async {
      final adapter = _QueueAdapter([_jsonResponse(304, null)]);

      final result = await _repository(
        adapter,
      ).fetchIdentity(userId: _user(1), etag: '"held"');

      expect(
        (result as Success<PeerIdentityRefresh>).value,
        isA<PeerIdentityNotModified>(),
      );
    });

    test('a 404 is the failure it always was, whatever tag was sent', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(404, {
          'code': 'not_found',
          'detail': 'No published identity.',
        }),
      ]);

      final result = await _repository(
        adapter,
      ).fetchIdentity(userId: _user(1), etag: '"held"');

      expect(
        (result as FailureResult<PeerIdentityRefresh>).failure,
        isA<BackendFailure>().having(
          (failure) => failure.code,
          'code',
          BackendFailureCode.notFound,
        ),
      );
      expect(adapter.requests, hasLength(1));
    });
  });

  group('fetchPeerStates', () {
    test('names every peer with the tag it holds, in one call', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(200, {
          'peers': [
            {'user_id': _user(1), 'etag': '"held"', 'unchanged': true},
            {
              'user_id': _user(2),
              'etag': '"new"',
              'identity': null,
              'devices': <Object?>[],
              'log_head_seq': null,
            },
          ],
        }),
      ]);

      final result = await _repository(adapter).fetchPeerStates([
        PeerStateQuery(userId: _user(1), etag: '"held"'),
        PeerStateQuery(userId: _user(2)),
        PeerStateQuery(userId: _user(3)),
      ]);

      final request = adapter.requests.single;
      expect(request.method, 'POST');
      expect(request.path, '/api/v1/peers');
      // A peer this client holds no tag for is sent without one.
      expect(_body(request), {
        'peers': [
          {'user_id': _user(1), 'etag': '"held"'},
          {'user_id': _user(2)},
          {'user_id': _user(3)},
        ],
      });
      final peers = (result as Success<Map<String, PeerStateRead>>).value;
      expect(peers[_user(1)], isA<PeerStateUnchanged>());
      expect(peers[_user(2)], isA<PeerStateUpdated>());
      expect(peers[_user(3)], isA<PeerStateAbsent>());
    });

    test('a larger fan-out is several calls of at most 64', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(200, {'peers': <Object?>[]}),
        _jsonResponse(200, {'peers': <Object?>[]}),
      ]);

      final result = await _repository(adapter).fetchPeerStates([
        for (var index = 1; index <= 65; index += 1)
          PeerStateQuery(userId: _user(index)),
      ]);

      expect(adapter.requests.map((request) => _peersIn(request).length), [
        64,
        1,
      ]);
      expect(_peersIn(adapter.requests.last).single, {'user_id': _user(65)});
      final peers = (result as Success<Map<String, PeerStateRead>>).value;
      expect(peers, hasLength(65));
      expect(peers.values, everyElement(isA<PeerStateAbsent>()));
    });

    test(
      'a lost answer is asked for again, because the read is safe',
      () async {
        final adapter = _QueueAdapter([
          _jsonResponse(503, {'code': 'unavailable', 'detail': 'Busy.'}),
          _jsonResponse(200, {'peers': <Object?>[]}),
        ]);

        final result = await _repository(
          adapter,
        ).fetchPeerStates([PeerStateQuery(userId: _user(1))]);

        expect(result, isA<Success<Map<String, PeerStateRead>>>());
        expect(adapter.requests, hasLength(2));
      },
    );

    test('a repeated peer is refused before anything is sent', () async {
      final adapter = _QueueAdapter([]);

      final result = await _repository(adapter).fetchPeerStates([
        PeerStateQuery(userId: _user(10)),
        PeerStateQuery(userId: _user(10).toUpperCase()),
      ]);

      expect(
        (result as FailureResult<Map<String, PeerStateRead>>).failure,
        const ValidationFailure(ValidationFailureKind.invalidInput),
      );
      expect(adapter.requests, isEmpty);
    });

    test('an answer about a peer it did not name is refused whole', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(200, {
          'peers': [
            {'user_id': _user(9), 'etag': '"x"', 'unchanged': true},
          ],
        }),
      ]);

      final result = await _repository(
        adapter,
      ).fetchPeerStates([PeerStateQuery(userId: _user(1), etag: '"x"')]);

      expect(
        (result as FailureResult<Map<String, PeerStateRead>>).failure,
        const SecurityFailure(SecurityFailureKind.malformedServerResponse),
      );
    });
  });

  group('lookupUsername', () {
    test(
      'normalizes input, sends POST body only, and never calls /api/v1/users',
      () async {
        final adapter = _QueueAdapter([
          _jsonResponse(200, {
            'user_id': _user(4).toUpperCase(),
            'username': 'alice_01',
          }),
        ]);

        final result = await _repository(adapter).lookupUsername('  Alice_01 ');

        final request = adapter.requests.single;
        expect(request.method, 'POST');
        expect(request.path, '/api/v1/users/lookup');
        expect(request.path, isNot('/api/v1/users'));
        expect(request.queryParameters, isEmpty);
        expect(_body(request), {'username': 'alice_01'});
        final user = (result as Success<DirectoryUser>).value;
        expect(user.userId, _user(4));
        expect(user.username, 'alice_01');
      },
    );

    test(
      'rejects invalid usernames locally without making a request',
      () async {
        for (final candidate in ['', 'ab', 'a' * 33, 'alice-bob', 'al!ce']) {
          final adapter = _QueueAdapter([]);

          final result = await _repository(adapter).lookupUsername(candidate);

          expect(
            (result as FailureResult<DirectoryUser>).failure,
            const ValidationFailure(ValidationFailureKind.invalidInput),
            reason: candidate,
          );
          expect(adapter.requests, isEmpty);
        }
      },
    );

    test('maps 400 invalid_request and 404 not_found cleanly', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(400, {
          'code': 'invalid_request',
          'detail': {
            'username': ['3–32 chars'],
          },
        }),
        _jsonResponse(404, {
          'code': 'not_found',
          'detail': 'No account can be found by that name.',
        }),
      ]);
      final repository = _repository(adapter);

      final bad = await repository.lookupUsername('alice');
      final missing = await repository.lookupUsername('alice');

      expect(
        (bad as FailureResult<DirectoryUser>).failure,
        isA<BackendFailure>().having(
          (failure) => failure.code,
          'code',
          BackendFailureCode.invalidRequest,
        ),
      );
      expect(
        (missing as FailureResult<DirectoryUser>).failure,
        isA<BackendFailure>().having(
          (failure) => failure.code,
          'code',
          BackendFailureCode.notFound,
        ),
      );
    });

    test('preserves Retry-After on 429 throttled without retrying', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(
          429,
          {'code': 'throttled', 'detail': 'Request was throttled.'},
          headers: {
            'retry-after': ['7205'],
          },
        ),
      ]);

      final result = await _repository(adapter).lookupUsername('alice');

      expect(adapter.requests, hasLength(1));
      final failure = (result as FailureResult<DirectoryUser>).failure;
      expect(
        failure,
        isA<BackendFailure>()
            .having((f) => f.code, 'code', BackendFailureCode.throttled)
            .having(
              (f) => f.retryAfter,
              'retryAfter',
              const Duration(seconds: 7205),
            ),
      );
    });

    test(
      'retries once on 503 unavailable and surfaces unavailable if still down',
      () async {
        final adapter = _QueueAdapter([
          _jsonResponse(503, {'code': 'unavailable', 'detail': 'Unavailable.'}),
          _jsonResponse(503, {'code': 'unavailable', 'detail': 'Unavailable.'}),
        ]);

        final result = await _repository(adapter).lookupUsername('alice');

        expect(adapter.requests, hasLength(2));
        expect(
          (result as FailureResult<DirectoryUser>).failure,
          isA<BackendFailure>().having(
            (failure) => failure.code,
            'code',
            BackendFailureCode.unavailable,
          ),
        );
      },
    );
  });

  group('discoverability', () {
    test('GET /api/v1/me/discoverability reads boolean flag', () async {
      final adapter = _QueueAdapter([
        _jsonResponse(200, {'discoverable': false}),
      ]);

      final result = await _repository(adapter).fetchDiscoverability();

      final request = adapter.requests.single;
      expect(request.method, 'GET');
      expect(request.path, '/api/v1/me/discoverability');
      expect((result as Success<bool>).value, isFalse);
    });

    test(
      'PUT /api/v1/me/discoverability sends exact boolean key and is replay-safe',
      () async {
        final adapter = _QueueAdapter([
          _jsonResponse(503, {'code': 'unavailable', 'detail': 'Busy.'}),
          _jsonResponse(200, {'discoverable': false}),
        ]);

        final result = await _repository(
          adapter,
        ).updateDiscoverability(discoverable: false);

        expect(adapter.requests, hasLength(2));
        final request = adapter.requests.first;
        expect(request.method, 'PUT');
        expect(request.path, '/api/v1/me/discoverability');
        expect(_body(request), {'discoverable': false});
        expect((result as Success<bool>).value, isFalse);
      },
    );
  });
}

String _user(int number) =>
    '00000000-0000-4000-8000-${number.toRadixString(16).padLeft(12, '0')}';

DioContactRepository _repository(_QueueAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  final client = DioRestClient(
    serverOrigin: Uri.parse('https://chat.example.test'),
    dio: dio,
  )..bindTokenCoordinator(const _TokenCoordinator());
  return DioContactRepository(client, const FixedServerConfig.fallback());
}

Map<String, Object?> _body(RequestOptions request) =>
    jsonDecode(request.data as String) as Map<String, Object?>;

/// The `If-None-Match` a request carried, whatever case it was written in.
Object? _ifNoneMatch(RequestOptions request) => request.headers.entries
    .where((header) => header.key.toLowerCase() == 'if-none-match')
    .map((header) => header.value)
    .firstOrNull;

Map<String, Object?> _identityBody({required String etag}) => {
  'master_pub': base64Encode(Uint8List(32)),
  'self_signing_pub': base64Encode(Uint8List(32)),
  'user_signing_pub': base64Encode(Uint8List(32)),
  'master_sig': base64Encode(Uint8List(64)),
  'version': 2,
  'etag': etag,
};

List<Object?> _peersIn(RequestOptions request) =>
    _body(request)['peers']! as List<Object?>;

typedef _Handler =
    Future<ResponseBody> Function(
      RequestOptions options,
      Stream<Uint8List>? requestStream,
      Future<void>? cancelFuture,
    );

final class _QueueAdapter implements HttpClientAdapter {
  _QueueAdapter(this.handlers);

  final List<_Handler> handlers;
  final requests = <RequestOptions>[];
  var index = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handlers[index++](options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}

_Handler _jsonResponse(
  int status,
  Object? body, {
  Map<String, List<String>> headers = const {},
}) =>
    (options, requestStream, cancelFuture) => Future.value(
      ResponseBody.fromString(
        body == null ? '' : jsonEncode(body),
        status,
        headers: {
          'content-type': ['application/json'],
          ...headers,
        },
      ),
    );

final class _TokenCoordinator implements AccessTokenCoordinator {
  const _TokenCoordinator();

  @override
  Future<Result<AccessToken>> accessToken({bool forceRefresh = false}) async =>
      Result.success(
        AccessToken(
          value: 'access-token',
          expiresAt: DateTime.utc(2100),
          scope: SessionScope.full,
        ),
      );

  @override
  Future<void> handleRevocation() async {}

  @override
  Future<void> logout() async {}

  @override
  Future<Result<AccessToken>> recoverAfterUnauthorized(String rejectedToken) =>
      accessToken(forceRefresh: true);
}
