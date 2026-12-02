import 'dart:typed_data';

import 'package:communication_platform/core/application/ports/port.dart';
import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/result.dart';

abstract interface class ContactControlCryptoPort implements Port {
  Future<Result<Uint8List>> encodeContactControl(ContactControlPayload payload);
  Future<Result<ContactControlPayload>> decodeContactControl(Uint8List bytes);
}
