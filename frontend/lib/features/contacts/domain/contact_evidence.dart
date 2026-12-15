import 'package:communication_platform/core/result/failure.dart';
import 'package:communication_platform/core/result/result.dart';

/// A local check did not finish. Never interpret this as a policy verdict.
final class ContactEvidenceUnavailable implements Exception {
  const ContactEvidenceUnavailable();
  static const failure = StorageFailure(StorageFailureKind.unavailable);
}

T requireContactEvidence<T>(Result<T> result) => switch (result) {
  Success(:final value) => value,
  FailureResult() => throw const ContactEvidenceUnavailable(),
};

/// An invalid signature is a completed check. Operational failures are not.
bool verificationUnavailable(Failure failure) => switch (failure) {
  StorageFailure() ||
  TransportFailure() ||
  CancellationFailure() ||
  UnsupportedProtocolFailure() => true,
  CryptoCoreFailure(:final code) => switch (code) {
    CryptoCoreFailureCode.authenticationFailed ||
    CryptoCoreFailureCode.invalidArgument ||
    CryptoCoreFailureCode.malformedInput ||
    CryptoCoreFailureCode.inputTooLarge => false,
    _ => true,
  },
  _ => false,
};

bool verifiedContactEvidence(Result<void> result) => switch (result) {
  Success() => true,
  FailureResult(:final failure) when verificationUnavailable(failure) =>
    throw const ContactEvidenceUnavailable(),
  FailureResult() => false,
};
