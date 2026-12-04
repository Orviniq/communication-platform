import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/profile_crypto_port.dart';
import 'package:communication_platform/core/protocol/crypto_core_model.dart';
import 'package:communication_platform/core/protocol/profile_protocol_model.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/features/contacts/domain/contact_model.dart';
import 'package:communication_platform/shared/infrastructure/crypto/crypto_core_runtime.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/application_protocol_ffi.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/application_protocol_native_session.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/enrollment_crypto_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _bytes(Object? hex) {
  final s = hex! as String;
  return Uint8List.fromList([
    for (var i = 0; i < s.length; i += 2)
      int.parse(s.substring(i, i + 2), radix: 16),
  ]);
}

void main() {
  final vectors =
      jsonDecode(
            File(
              'native/crypto_core/vectors/profile-v1.json',
            ).readAsStringSync(),
          )
          as Map<String, Object?>;
  final sealRequest = _bytes(vectors['seal_request']);
  final openRequest = _bytes(vectors['open_request']);
  final owner = openRequest.sublist(8, 24);
  final device = openRequest.sublist(1086, 1102);
  final signer = ProfileSigner(
    deviceId: device,
    signingPublic: openRequest.sublist(1102),
  );
  final packageLength = ByteData.sublistView(sealRequest).getUint32(8);
  final package = sealRequest.sublist(12, 12 + packageLength);
  late _FixtureWorker worker;
  late ProfileCryptoPort port;

  setUp(() {
    worker = _FixtureWorker();
    port = CryptoCoreRuntime(worker: worker, applicationWorker: worker);
  });

  Future<Result<SealedAccountProfile>> seal() => port.sealProfile(
    localDevicePackage: package,
    ownerId: owner,
    deviceId: device,
    version: 1,
    previousHash: Uint8List(32),
    displayName: '\ufeff Ada\u0085',
    avatarSeed: 7,
  );

  Future<Result<VerifiedAccountProfile>> open({int cap = 1}) =>
      port.openProfile(
        ownerId: owner,
        version: 1,
        key: openRequest.sublist(28, 60),
        blob: _bytes(vectors['blob']),
        liveSigners: [signer],
        maxDevicesPerUser: cap,
      );

  test(
    'profile requests and responses match the frozen native frames',
    () async {
      worker.expectCall(10, sealRequest, _bytes(vectors['seal_response']));
      final sealed = ((await seal()) as Success<SealedAccountProfile>).value;
      expect(_same(sealed.blob, _bytes(vectors['blob'])), isTrue);
      expect(_same(sealed.key, openRequest.sublist(28, 60)), isTrue);
      worker.expectCall(11, openRequest, _bytes(vectors['open_response']));
      final record = ((await open()) as Success<VerifiedAccountProfile>).value;
      expect(_same(record.recordHash, sealed.recordHash), isTrue);
      expect(
        _same(record.ownerId, owner) && _same(record.deviceId, device),
        isTrue,
      );
      expect(record.version, 1);
      expect(record.previousHash.every((b) => b == 0), isTrue);
      expect(record.displayName == 'Ada' && record.avatarSeed == 7, isTrue);
    },
  );

  test(
    'own, direct and group key batches cross the native boundary exactly',
    () async {
      for (final scope in ProfileKeyScope.values) {
        final f =
            vectors[scope == ProfileKeyScope.groupOrRoom
                    ? 'group'
                    : scope.name]!
                as Map<String, Object?>;
        final wire = _bytes(f['wire']);
        worker.expectCall(13, wire, _bytes(f['decode_response']));
        final records =
            ((await port.decodeProfilePublish(wire))
                    as Success<List<ProfileKeyRecord>>)
                .value;
        final record = records.single;
        expect(record.scope, scope);
        expect(record.version, 7);
        expect(record.audience.length, scope == ProfileKeyScope.own ? 1 : 0);
        expect(
          record.groupOrRoomId?.length,
          scope == ProfileKeyScope.groupOrRoom ? 32 : null,
        );
        worker.expectCall(
          12,
          _bytes(f['encode_request']),
          _bytes(f['encode_response']),
        );
        final encoded =
            ((await port.encodeProfilePublish(records)) as Success<Uint8List>)
                .value;
        expect(_same(encoded, wire), isTrue);
      }
    },
  );

  test('deployment cap and malformed native projections fail closed', () async {
    expect(await open(cap: 0), isA<FailureResult<VerifiedAccountProfile>>());
    expect(worker.calls, 0);
    final valid = _bytes(vectors['open_response']);
    for (final bad in [
      valid.sublist(1),
      Uint8List.fromList([...valid, 0]),
      valid.sublist(0, 112),
      Uint8List.fromList(valid)..[108] = 8,
      Uint8List.fromList(valid)..[8] ^= 1,
    ]) {
      worker.expectCall(11, openRequest, bad);
      expect(await open(), isA<FailureResult<VerifiedAccountProfile>>());
    }
    final f = vectors['direct']! as Map<String, Object?>;
    final wire = _bytes(f['wire']);
    final badCount = _bytes(f['decode_response'])..[9] = 2;
    worker.expectCall(13, wire, badCount);
    expect(
      await port.decodeProfilePublish(wire),
      isA<FailureResult<List<ProfileKeyRecord>>>(),
    );
  });

  test(
    'draft validation counts scalars, preserves joining characters and enforces style range',
    () {
      bool valid(String text, [int seed = 0]) =>
          ProfileDraft(displayName: text, avatarSeed: seed).isValid;
      expect(valid('🙂' * 64, 7), isTrue);
      expect(valid('🙂' * 65), isFalse);
      expect(valid('می\u200cنویسم'), isTrue);
      expect(valid('Ada', 8), isFalse);
      expect(valid('a\u2028b'), isFalse);
      expect(valid('a\u0085b'), isFalse);
      expect(valid(String.fromCharCode(0xd800)), isFalse);
      expect(valid('\u205f\ufeff'), isFalse);
    },
  );
}

bool _same(Uint8List a, Uint8List b) =>
    a.length == b.length && a.indexed.every((entry) => entry.$2 == b[entry.$1]);

final class _FixtureWorker
    implements
        CryptoCoreWorker,
        ApplicationProtocolWorker,
        ApplicationProtocolNativeApi {
  late int expectedOp;
  late Uint8List expectedFrame;
  late Uint8List response;
  int calls = 0;

  void expectCall(int op, Uint8List frame, Uint8List result) {
    expectedOp = op;
    expectedFrame = frame;
    response = result;
  }

  @override
  NativeBufferResult operation(int operation, Uint8List input) {
    calls++;
    expect(operation, expectedOp);
    expect(_same(input, expectedFrame), isTrue);
    return NativeBufferResult(statusCode: 0, bytes: response);
  }

  @override
  Future<Result<Uint8List>> applicationOperation({
    required int operation,
    required Uint8List payload,
  }) async =>
      ApplicationProtocolNativeSession(api: this).operation(operation, payload);

  @override
  Future<Result<CryptoCoreCapabilities>> capabilities() async => Result.success(
    CryptoCoreCapabilities(
      abiVersion: 1,
      featureBits: CryptoCoreProtocolV1.knownFeatureBits,
      maxInputBytes: 1048576,
      maxCborDepth: 32,
      maxCborItems: 4096,
    ),
  );

  @override
  Future<void> close() async {}

  @override
  Future<Result<void>> selfTest() async => const Result.success(null);
}
