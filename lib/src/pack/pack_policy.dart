import 'package:file/file.dart';
import 'package:mamba/mamba.dart';

import 'pack_configuration.dart';
import 'pack_models.dart';
import 'pack_requests.dart';

/// The inapplicable-option warnings of one lifecycle request. Options that
/// do not apply to the requested operation or source track are ignored and
/// reported rather than rejected.
List<PackWarning> packModeWarnings(
  PackLifecycleRequest request,
  PackDefinition pack,
) {
  final warnings = <PackWarning>[
    if (request.operation == PackOperation.install && request.savePolicy)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--save-policy applies to updates and was ignored.',
      ),
    if (request.operation == PackOperation.update &&
        pack.update.track is! ReleaseTrack &&
        request.savePolicy)
      const PackWarning(
        id: 'inapplicable-option',
        message:
            '--save-policy applies only to release tracks and was ignored.',
      ),
    if (request.operation != PackOperation.install && request.method != null)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--method applies to install and was ignored.',
      ),
    if (request.operation != PackOperation.update && request.skipNew)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--skip-new applies to update and was ignored.',
      ),
    if (request.operation != PackOperation.update &&
        request.approveRemoval.isNotEmpty)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--approve-removal applies to update and was ignored.',
      ),
    if (request.operation != PackOperation.sourceChange && request.to != null)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--to applies to source change and was ignored.',
      ),
    if (request.operation != PackOperation.rollback && request.snapshot != null)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--snapshot applies to rollback and was ignored.',
      ),
    if (request.operation != PackOperation.cleanup && request.localEdits)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--local-edits applies to cleanup and was ignored.',
      ),
    if (request.operation != PackOperation.update &&
        request.keepLocal.isNotEmpty)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--keep-local applies to update and was ignored.',
      ),
    if (request.operation != PackOperation.update &&
        request.replaceLocal.isNotEmpty)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--replace-local applies to update and was ignored.',
      ),
    if (request.operation != PackOperation.install &&
        request.operation != PackOperation.update &&
        request.allowFolder.isNotEmpty)
      const PackWarning(
        id: 'inapplicable-option',
        message:
            '--allow-folder applies to install and update and was ignored.',
      ),
  ];
  if (pack.update.track is ReleaseTrack) return warnings;
  return [
    ...warnings,
    if (request.bump != null)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--bump is inapplicable to this source track and was ignored.',
      ),
    if (request.release != null)
      const PackWarning(
        id: 'inapplicable-option',
        message:
            '--release is inapplicable to this source track and was ignored.',
      ),
    if (request.includePrerelease)
      const PackWarning(
        id: 'inapplicable-option',
        message: '--include-prerelease is inapplicable and was ignored.',
      ),
  ];
}

/// The release-eligibility policy change an update request asks to persist,
/// or null when the request does not change the stored policy.
PackPolicyChange? packPolicyChange(
  PackLifecycleRequest request,
  PackDefinition pack,
) {
  if (request.operation != PackOperation.update ||
      !request.savePolicy ||
      request.noSave ||
      pack.update.track is! ReleaseTrack) {
    return null;
  }
  if (request.bump == null && !request.includePrerelease) return null;
  return PackPolicyChange(
    bump: request.bump,
    includePrerelease: request.includePrerelease,
    save: true,
  );
}

/// Persists the release-eligibility policy of [packKey] into the `update`
/// table of the configuration at [configPath].
///
/// The update section must exist in table form; the surgery rewrites the
/// key values in place, preserving every other line of the file, and
/// replaces the file atomically through a temporary sibling.
void savePackPolicy({
  required FileSystem fileSystem,
  required String configPath,
  required String packKey,
  String? bump,
  bool includePrerelease = false,
}) {
  if (bump == null && !includePrerelease) return;
  final file = fileSystem.file(configPath);
  final source = file.readAsStringSync();
  final lines = source.split('\n');
  final escaped = packKey.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
  final headers = {'[packs."$escaped".update]', "[packs.'$escaped'.update]"};
  final start = lines.indexWhere((line) => headers.contains(line.trim()));
  if (start < 0) {
    throw MambaException(
      'Cannot safely save policy without a table-form update section for '
      '$packKey; edit $configPath manually.',
      exitCode: PackProcessStatus.failure.code,
    );
  }
  var end = lines.length;
  for (var index = start + 1; index < lines.length; index++) {
    if (lines[index].trim().startsWith('[')) {
      end = index;
      break;
    }
  }
  final section = lines.sublist(start + 1, end);
  void setValue(String key, String value) {
    final pattern = RegExp('^(\\s*)${RegExp.escape(key)}\\s*=');
    final index = section.indexWhere((line) => pattern.hasMatch(line));
    if (index >= 0) {
      final indentation = pattern.firstMatch(section[index])!.group(1)!;
      section[index] = '$indentation$key = $value';
    } else {
      section.add('$key = $value');
    }
  }

  if (bump != null) setValue('bump', '"$bump"');
  if (includePrerelease) setValue('include_prerelease', 'true');
  final updated = [
    ...lines.sublist(0, start + 1),
    ...section,
    ...lines.sublist(end),
  ];
  final temporary = fileSystem.file('${file.path}.policy.tmp');
  try {
    temporary.writeAsStringSync(updated.join('\n'), flush: true);
    temporary.renameSync(file.path);
  } finally {
    if (temporary.existsSync()) temporary.deleteSync();
  }
}
