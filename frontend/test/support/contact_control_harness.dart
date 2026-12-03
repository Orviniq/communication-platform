import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/application_protocol_port.dart';
import 'package:communication_platform/core/application/ports/contact_control_crypto_port.dart';
import 'package:communication_platform/core/protocol/application_message_model.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';

/// Wire fixture for orchestration tests. Native format vectors live in the
/// crypto core tests.
final class RecordingContactCrypto implements ContactControlCryptoPort {
  final encoded = <String, ContactControlPayload>{};
  Failure? failure;

  @override
  Future<Result<Uint8List>> encodeContactControl(
    ContactControlPayload payload,
  ) async {
    if (failure case final failure?) return Result.failure(failure);
    final bytes = Uint8List.fromList([
      ...'CPCTV001'.codeUnits,
      payload is ContactEntries ? 1 : 2,
      encoded.length >> 8,
      encoded.length & 0xff,
    ]);
    encoded[protocolBytesToHex(bytes)] = payload;
    return Result.success(bytes);
  }

  @override
  Future<Result<ContactControlPayload>> decodeContactControl(
    Uint8List bytes,
  ) async => Result.success(encoded[protocolBytesToHex(bytes)]!);
}

final class SequentialEventIds implements ApplicationProtocolPort {
  var _next = 0;

  @override
  Future<Result<Uint8List>> generateEventId() async {
    final id = Uint8List(16);
    ByteData.sublistView(id).setUint32(12, ++_next);
    return Result.success(id);
  }

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected protocol call');
}
