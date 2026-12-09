@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/protocol/crypto_core_model.dart';
import 'package:communication_platform/core/protocol/enrollment_crypto_model.dart';
import 'package:communication_platform/core/protocol/identity_protocol_model.dart';
import 'package:communication_platform/core/protocol/pairwise_crypto_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';
import 'package:communication_platform/shared/infrastructure/crypto/crypto_core_runtime.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/application_protocol_ffi.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/application_protocol_native_session.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/enrollment_crypto_ffi.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/pairwise_crypto_ffi.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/pairwise_crypto_native_session.dart';
import 'package:communication_platform/shared/infrastructure/crypto/native/pairwise_session_crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../features/contacts/infrastructure/profile_adapter_cases.dart';

Uint8List _hex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

bool _matches(List<int> actual, List<int> expected) {
  if (actual.length != expected.length) return false;
  for (var i = 0; i < actual.length; i++) {
    if (actual[i] != expected[i]) return false;
  }
  return true;
}

T _success<T>(Result<T> response) {
  expect(response, isA<Success<T>>());
  return (response as Success<T>).value;
}

void main() {
  late _HostWorker worker;
  late CryptoCoreRuntime runtime;
  late DynamicEnrollmentCryptoNativeApi enrollment;
  late Map<String, String> frames;
  late Map<String, String> inputs;
  setUpAll(() async {
    const root = 'native/crypto_core';
    final build = await Process.run('cargo', [
      'build',
      '--locked',
      '--manifest-path',
      '$root/Cargo.toml',
      '--target-dir',
      '$root/target',
    ]);
    if (build.exitCode != 0) {
      fail('Host crypto core build failed: ${build.stderr}');
    }
    final name = Platform.isWindows
        ? 'communication_crypto_core.dll'
        : Platform.isMacOS
        ? 'libcommunication_crypto_core.dylib'
        : 'libcommunication_crypto_core.so';
    final lib = DynamicLibrary.open(
      File('$root/target/debug/$name').absolute.path,
    );
    enrollment = DynamicEnrollmentCryptoNativeApi.fromLibrary(lib);
    worker = _HostWorker(lib);
    runtime = CryptoCoreRuntime(
      worker: worker,
      applicationWorker: worker,
      pairwiseWorker: worker,
    );
    final fixture =
        jsonDecode(
              File('$root/vectors/contact-control-v1.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    frames = (fixture['frames'] as Map<String, dynamic>).cast<String, String>();
    inputs = (fixture['inputs'] as Map<String, dynamic>).cast<String, String>();
  });
  tearDownAll(() => runtime.close());
  group('profile adapters', () {
    registerProfileAdapterTests(
      () => runtime,
      (owner) =>
          DeviceKeyPackage.fromNative(enrollment.prepareDevice(owner).bytes!),
    );
  });

  test('section 6.6 wire vectors decode and encode through FFI', () async {
    Uint8List input(String key) => _hex(inputs[key]!);
    final entries = ContactEntries([
      ContactEntryRecord(
        targetUserId: input('bob_user'),
        revision: 1,
        authorDeviceId: input('phone'),
        present: true,
        username: 'bob',
      ),
      ContactEntryRecord(
        targetUserId: input('removed'),
        revision: 4,
        authorDeviceId: input('tablet'),
        present: false,
      ),
    ]);
    final block = BlockedPeers([
      BlockedPeerRecord(
        targetUserId: input('removed'),
        revision: 2,
        authorDeviceId: input('phone'),
        blocked: true,
      ),
    ]);
    final carried = CarriedOverConfirmations([
      CarriedOverConfirmationRecord(
        peerUserId: input('bob_user'),
        peerMasterPublic: input('bob_master'),
        ownMasterPublic: input('alice_master'),
      ),
    ]);
    for (final (key, model) in [
      ('entries', entries),
      ('block', block),
      ('protocol', ProtocolNoticeRecord(1)),
      ('carried_over', carried),
    ]) {
      expect(
        _matches(
          _success(await runtime.encodeContactControl(model)),
          _hex(frames[key]!),
        ),
        isTrue,
      );
    }
    for (final entry in frames.entries) {
      final wire = _hex(entry.value);
      final model = _success(await runtime.decodeContactControl(wire));
      expect(
        _matches(_success(await runtime.encodeContactControl(model)), wire),
        isTrue,
        reason: entry.key,
      );
      if (model is MasterVerificationNoticeRecord) {
        final bob = entry.key == 'bob_notice';
        expect(
          _matches(model.signerUserId, input(bob ? 'bob_user' : 'alice_user')),
          isTrue,
        );
        expect(
          _matches(
            model.subjectMasterPublic,
            input(bob ? 'alice_master' : 'bob_master'),
          ),
          isTrue,
        );
        expect(model.replyRequested, bob);
      }
    }
    final privacy = PrivacySettingsRecord(
      revision: 0xffffffff,
      authorDeviceId: input('phone'),
      presenceAudience: 2,
      readReceipts: true,
    );
    final wire = _success(await runtime.encodeContactControl(privacy));
    final decoded =
        _success(await runtime.decodeContactControl(wire))
            as PrivacySettingsRecord;
    expect(
      (decoded.revision, decoded.presenceAudience, decoded.readReceipts),
      (0xffffffff, 2, true),
    );
    expect(
      compareContactOrderKeys(1, input('phone'), 1, input('tablet')),
      greaterThan(0),
    );
    expect(
      compareContactOrderKeys(1, input('phone'), 2, input('tablet')),
      lessThan(0),
    );
  });

  test('both native validators reject malformed contact records', () async {
    final entries = _hex(frames['entries']!);
    final notice = _hex(frames['bob_notice']!);
    final protocol = _hex(frames['protocol']!);
    final invalid = [
      Uint8List.fromList(entries)..[47] = 0,
      Uint8List.fromList(entries)..[49] = 65,
      Uint8List.fromList(entries)..fillRange(27, 31, 0),
      Uint8List.fromList(notice)..[139] = 2,
      Uint8List.fromList([...notice, 0]),
      Uint8List.sublistView(notice, 0, 139),
      Uint8List.fromList(protocol)..[11] = 0,
      Uint8List.fromList(protocol)
        ..[9] = 1
        ..[10] = 1,
      Uint8List.fromList(protocol)..[8] = 8,
    ];
    for (final wire in invalid) {
      expect(
        worker.application.operation(15, wire),
        isA<FailureResult<Uint8List>>(),
      );
      expect(
        worker.application.operation(
          14,
          Uint8List.fromList([...ascii.encode('CPCCR001'), ...wire]),
        ),
        isA<FailureResult<Uint8List>>(),
      );
    }
    final reserved = await runtime.decodeContactControl(
      Uint8List.fromList(protocol)..[8] = 5,
    );
    expect(
      (reserved as FailureResult<ContactControlPayload>).failure,
      isA<UnsupportedProtocolFailure>(),
    );
    for (var op = 10; op <= 13; op++) {
      expect(
        worker.application.operation(op, protocol),
        isA<FailureResult<Uint8List>>(),
      );
    }
  });

  test('initial notices and nameless own-device sync round-trip', () async {
    final sessions = NativePairwiseSessionCrypto(runtime);
    final recipientId = _hex(inputs['alice_user']!);
    final bob = _hex(inputs['bob_user']!);
    final recipientDevice = _hex(inputs['phone']!);
    final senderDevice = _hex(inputs['tablet']!);
    final publicKey = _hex(inputs['bob_user_signing']!);
    final device = DeviceKeyPackage.fromNative(
      enrollment.prepareDevice(recipientId).bytes!,
    );
    final original = Uint8List.fromList(device.opaqueBytes);
    final identity = IdentityKeyPackage.fromNative(
      enrollment.prepareFirstIdentity(recipientId).bytes!,
    );
    final peer = device.public;
    final cross = enrollment
        .crossSignDevice(
          device.opaqueBytes,
          identity.opaqueBytes,
          recipientDevice,
          1,
        )
        .bytes!;
    final bundle = ClaimedPrekeyBundle(
      deviceId: 'b3a91c77-2e5d-4f28-a1c9-8d64e0f3b522',
      registrationId: peer.registrationId,
      identityPublic: peer.ikPub,
      signedPrekeyId: peer.spkId,
      signedPrekeyPublic: peer.spkPub,
      signedPrekeySignature: peer.spkSig,
      crossSignature: cross,
      bundleVersion: 1,
      pqSignedPrekeyId: peer.pqSpkId,
      pqSignedPrekeyPublic: peer.pqSpkPub,
      pqSignedPrekeySignature: peer.pqSpkSig,
      oneTimePrekeyId: peer.otpks.first.keyId,
      oneTimePrekeyPublic: peer.otpks.first.publicKey,
      pqOneTimePrekeyId: peer.pqOtpks.first.keyId,
      pqOneTimePrekeyPublic: peer.pqOtpks.first.publicKey,
    );
    final senders = <String, (DeviceKeyPackage, PeerPublicDevice)>{};
    for (final id in [bob, _hex(inputs['removed']!), recipientId]) {
      final package = DeviceKeyPackage.fromNative(
        enrollment.prepareDevice(id).bytes!,
      );
      final signerIdentity = id == recipientId
          ? identity.opaqueBytes
          : enrollment.prepareFirstIdentity(id).bytes!;
      final crossSignature = enrollment
          .crossSignDevice(package.opaqueBytes, signerIdentity, senderDevice, 1)
          .bytes!;
      senders[base64Encode(id)] = (
        package,
        PeerPublicDevice(
          deviceId: '0d4c8e2a-5b7f-4c1d-9e3a-7f2b6c8d1e40',
          identityPublic: package.public.ikPub,
          registrationId: package.public.registrationId,
          bundleVersion: 1,
          crossSignature: crossSignature,
        ),
      );
    }
    final notice = _hex(frames['bob_notice']!);
    final nameless = _success(
      await runtime.encodeContactControl(
        ContactEntries([
          ContactEntryRecord(
            targetUserId: bob,
            revision: 1,
            authorDeviceId: senderDevice,
            present: true,
          ),
        ]),
      ),
    );
    for (final (wire, senderId, present) in [
      (nameless, recipientId, false),
      (notice, bob, true),
      (notice, _hex(inputs['removed']!), false),
      (Uint8List.fromList(notice)..[75] ^= 1, bob, false),
      (Uint8List.fromList([...notice, 0]), bob, false),
      (Uint8List.sublistView(notice, 0, 139), bob, false),
      (
        Uint8List.fromList(ascii.encode('CPAEV001 ordinary message')),
        bob,
        false,
      ),
      (Uint8List.fromList(ascii.encode('CPGSV001 group control')), bob, false),
    ]) {
      final (sender, served) = senders[base64Encode(senderId)]!;
      final initiation = _success(
        await sessions.initiate(
          deviceState: sender.opaqueBytes,
          unixDay: 20302,
          senderDeviceId: senderDevice,
          recipientUserId: recipientId,
          recipientDeviceId: recipientDevice,
          recipientSelfSigningPublic: identity.selfSigningPub,
          verifiedBundle: bundle,
          innerPayload: wire,
          otherSessionsSkippedKeys: 0,
        ),
      );
      final envelope = initiation.prepared.ciphertext;
      final probe = _success(
        await sessions.probeInitial(
          deviceState: device.opaqueBytes,
          unixDay: 20302,
          recipientDeviceId: recipientDevice,
          envelope: envelope,
        ),
      );
      final result = _success(
        await sessions.inspectUnverifiedInitialNotice(
          deviceState: device.opaqueBytes,
          unixDay: 20302,
          recipientDeviceId: recipientDevice,
          recipientUserId: recipientId,
          envelope: envelope,
          probe: probe,
          senderUserId: senderId,
          senderDevice: served,
          senderUserSigningPublic: publicKey,
        ),
      );
      expect(result.noticeBytes != null, present);
      if (present) expect(_matches(result.noticeBytes!, notice), isTrue);
      expect(_matches(device.opaqueBytes, original), isTrue);
      final accepted = _success(
        await sessions.acceptVerifiedInitial(
          deviceState: device.opaqueBytes,
          unixDay: 20302,
          recipientDeviceId: recipientDevice,
          envelope: envelope,
          probe: probe,
          authenticatedSenderDevice: served,
          otherSessionsSkippedKeys: 0,
        ),
      );
      expect(
        accepted.consumedOneTimePrekeyId == peer.otpks.first.keyId,
        isTrue,
      );
      expect(
        accepted.consumedPqOneTimePrekeyId == peer.pqOtpks.first.keyId,
        isTrue,
      );
      expect(_matches(accepted.openedPayload, wire), isTrue);
      if (senderId == recipientId) {
        final decoded =
            _success(await runtime.decodeContactControl(accepted.openedPayload))
                as ContactEntries;
        final entry = decoded.records.single;
        expect(entry.present, isTrue);
        expect(entry.username, isEmpty);
        expect(_matches(entry.targetUserId, bob), isTrue);
      }
    }
  });
}

final class _HostWorker
    implements
        CryptoCoreWorker,
        ApplicationProtocolWorker,
        PairwiseCryptoWorker {
  _HostWorker(DynamicLibrary library)
    : application = ApplicationProtocolNativeSession(
        api: DynamicApplicationProtocolNativeApi.fromLibrary(library),
      ),
      pairwise = PairwiseCryptoNativeSession(
        api: DynamicPairwiseCryptoNativeApi.fromLibrary(library),
      );
  final ApplicationProtocolNativeSession application;
  final PairwiseCryptoNativeSession pairwise;

  @override
  Future<Result<Uint8List>> applicationOperation({
    required int operation,
    required Uint8List payload,
  }) async => application.operation(operation, payload);
  @override
  Future<Result<PairwiseCryptoResponse>> pairwiseOperation({
    required PairwiseCryptoOperation operation,
    required Uint8List payload,
  }) async => pairwise.operation(operation, payload);
  @override
  Future<Result<CryptoCoreCapabilities>> capabilities() async => Result.success(
    CryptoCoreCapabilities(
      abiVersion: 1,
      featureBits: CryptoCoreProtocolV1.knownFeatureBits,
      maxInputBytes: 262144,
      maxCborDepth: 8,
      maxCborItems: 1024,
    ),
  );
  @override
  Future<Result<void>> selfTest() async => const Result.success(null);
  @override
  Future<void> close() async {}
}
