import 'package:communication_platform/core/protocol/contact_control_model.dart';
import 'package:communication_platform/core/result/result.dart';

/// Runs the one-time local conversion with the writes it owes other devices.
final class LegacyDirectoryMigrationService {
  const LegacyDirectoryMigrationService({
    required this.migrate,
    required this.stageAtomically,
  });

  final Future<List<ContactEntryRecord>> Function() migrate;
  final Future<Result<void>> Function(
    Future<Iterable<ContactControlPayload>> Function(),
  )
  stageAtomically;

  Future<Result<void>> run() => stageAtomically(
    () async => contactControlBatches(await migrate(), ContactEntries.new),
  );
}
