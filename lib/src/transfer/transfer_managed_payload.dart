import 'dart:io' show FileSystemEntityType;

import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';
import 'package:yaml/yaml.dart';

import '../harness/harness_catalog.dart';
import '../prompt_resource_path_scanner.dart';
import '../services/lifecycle_state_service.dart';
import '../services/prompt_inspection_service.dart';
import 'transfer_conversion.dart';
import 'transfer_profile.dart';

/// The largest instruction document read for one managed conversion.
const int _maxManagedInstructionBytes = 1024 * 1024;

/// One parsed instruction document used by a managed conversion.
final class TransferInstructionDocument {
  const TransferInstructionDocument(this.fields, this.body);

  final Map<String, Object?> fields;
  final String body;
}

/// Reads the native frontmatter fields and body of one managed source.
///
/// Skill and skill-backed Prompt sources read `SKILL.md` below the source
/// directory; a Pi Prompt template reads the source file itself. Returns null
/// when the document is absent, oversized, or malformed.
TransferInstructionDocument? readTransferInstructionDocument({
  required fslib.FileSystem fs,
  required String path,
  required String nativeForm,
}) {
  final documentPath = nativeForm == 'prompt-template'
      ? path
      : fs.path.join(path, 'SKILL.md');
  if (fs.typeSync(documentPath, followLinks: false) !=
      FileSystemEntityType.file) {
    return null;
  }
  final file = fs.file(documentPath);
  final String text;
  try {
    if (file.lengthSync() > _maxManagedInstructionBytes) return null;
    text = file.readAsStringSync();
  } on Exception {
    return null;
  }
  var fields = <String, Object?>{};
  var body = text;
  final lines = text.split('\n');
  final hasFrontmatter = lines.isNotEmpty && lines.first.trimRight() == '---';
  if (!hasFrontmatter && nativeForm != 'prompt-template') return null;
  if (hasFrontmatter) {
    var end = 1;
    while (end < lines.length && lines[end].trimRight() != '---') {
      end++;
    }
    if (end == lines.length) return null;
    final yamlText = lines.sublist(1, end).join('\n');
    try {
      final loaded = loadYaml(yamlText);
      if (loaded is! YamlMap) return null;
      fields = <String, Object?>{
        for (final entry in loaded.entries)
          entry.key.toString(): _freezeYaml(entry.value),
      };
    } on Exception {
      return null;
    }
    body = lines.sublist(end + 1).join('\n');
  }
  return TransferInstructionDocument(fields, body);
}

/// Inspects the native invocation semantics of one managed source.
Future<TransferSourceSemantics> inspectTransferSourceSemantics({
  required fslib.FileSystem fs,
  required String path,
  required String nativeForm,
  required TransferResourceKind kind,
  required HarnessId harness,
  required String body,
}) async {
  TransferSourceSemantics semantics = const TransferSourceSemantics();
  List<String> extraEntries = const <String>[];
  final isTemplate = nativeForm == 'prompt-template';
  try {
    final consumer = PromptConsumer.values.byName(harness.wireName);
    final report = await PromptInspectionService(fs: fs).inspect(
      path,
      form: isTemplate ? PromptForm.template : PromptForm.skill,
      consumer: consumer,
    );
    final view = report.views[consumer];
    if (view != null) {
      semantics = TransferSourceSemantics(
        argumentExpressions: view.argumentExpressions,
        dynamicShell: view.dynamicShell,
        resourceReferences: PromptResourcePathScanner.scan(body).isNotEmpty,
      );
    }
    if (!isTemplate) {
      extraEntries = await extraTransferInstructionEntries(fs: fs, path: path);
    }
  } on Exception {
    // Missing inspection evidence is not fatal for a verbatim copy; the
    // conversion engine still scans the body below for resource references.
  }
  return TransferSourceSemantics(
    argumentExpressions: semantics.argumentExpressions,
    dynamicShell: semantics.dynamicShell,
    resourceReferences:
        semantics.resourceReferences ||
        PromptResourcePathScanner.scan(body).isNotEmpty,
    extraEntries: extraEntries,
  );
}

/// Lists the non-document entries bundled inside a Skill-shaped directory.
///
/// `SKILL.md` is the document itself and `agents/openai.yaml` is a native
/// policy sidecar; every other file is a bundled resource that a conversion
/// must account for instead of silently dropping.
Future<List<String>> extraTransferInstructionEntries({
  required fslib.FileSystem fs,
  required String path,
}) => _walkTransferInstructionEntries(
  fs: fs,
  path: path,
  skip: (child) => child == 'SKILL.md' || child == 'agents/openai.yaml',
);

/// Lists every file below a Skill-shaped directory except `SKILL.md`.
///
/// This stricter view includes the Codex `agents/openai.yaml` policy sidecar
/// because converting to an Agent file drops it.
Future<List<String>> allTransferInstructionEntries({
  required fslib.FileSystem fs,
  required String path,
}) => _walkTransferInstructionEntries(
  fs: fs,
  path: path,
  skip: (child) => child == 'SKILL.md',
);

Future<List<String>> _walkTransferInstructionEntries({
  required fslib.FileSystem fs,
  required String path,
  required bool Function(String child) skip,
}) async {
  final entries = <String>[];
  Future<void> visit(String directory, String relative) async {
    await for (final entity
        in fs.directory(directory).list(followLinks: false)) {
      final name = fs.path.basename(entity.path);
      final child = relative.isEmpty ? name : '$relative/$name';
      if (skip(child)) continue;
      final type = fs.typeSync(entity.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        await visit(entity.path, child);
      } else {
        entries.add(child);
      }
    }
  }

  try {
    final directory = fs.directory(path);
    if (directory.existsSync()) await visit(directory.path, '');
  } on Exception {
    entries.add('__unreadable_skill_tree__');
  }
  entries.sort();
  return entries;
}

/// Builds the complete rendered target payload of one managed conversion.
///
/// A file target receives the single rendered document under the empty key.
/// A directory target carries the source tree with removed entries dropped
/// and rendered files overlaid. The payload is pre-rendered before the mover
/// mutates anything.
Map<String, String> buildManagedConversionPayload({
  required fslib.FileSystem fs,
  required String sourcePath,
  required bool targetIsFile,
  required Map<String, String> renderedFiles,
  required List<String> removedEntries,
}) {
  if (targetIsFile) {
    return <String, String>{'': singleManagedFileTargetContent(renderedFiles)};
  }
  final payload = <String, String>{};
  final sourceType = fs.typeSync(sourcePath, followLinks: false);
  if (sourceType == FileSystemEntityType.directory) {
    void visit(String directory, String relative) {
      final children = fs.directory(directory).listSync(followLinks: false)
        ..sort((left, right) => left.path.compareTo(right.path));
      for (final entity in children) {
        final name = fs.path.basename(entity.path);
        final child = relative.isEmpty ? name : '$relative/$name';
        final type = fs.typeSync(entity.path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          visit(entity.path, child);
        } else if (type == FileSystemEntityType.file) {
          payload[child] = fs.file(entity.path).readAsStringSync();
        } else {
          throw MambaException(
            'The managed source contains an unsupported entity: $child',
            exitCode: 4,
          );
        }
      }
    }

    visit(sourcePath, '');
  } else if (sourceType != FileSystemEntityType.file) {
    throw MambaException(
      'The managed source is not a transferable entity: $sourcePath',
      exitCode: 4,
    );
  }
  for (final removed in removedEntries) {
    final normalized = removed.replaceAll('\\', '/');
    payload.removeWhere(
      (key, _) => key == normalized || key.startsWith('$normalized/'),
    );
  }
  payload.addAll(renderedFiles);
  return payload;
}

/// The single rendered document of a file-kind managed target.
String singleManagedFileTargetContent(Map<String, String> renderedFiles) {
  if (renderedFiles.length != 1) {
    throw MambaException(
      'A converted file target requires exactly one rendered file.',
      exitCode: 4,
    );
  }
  return renderedFiles.values.single;
}

/// The resolved native geometry of one converted Skill or Prompt target.
final class ManagedInstructionTarget {
  const ManagedInstructionTarget({
    required this.kind,
    required this.location,
    required this.nativeRoot,
    required this.nativeDestination,
    required this.nativeForm,
    required this.nativeProfile,
    required this.validatedProfiles,
    required this.knownConsumers,
    required this.isFile,
  });

  final ArtifactKind kind;
  final String location;
  final String nativeRoot;
  final String nativeDestination;
  final String nativeForm;
  final String? nativeProfile;
  final List<String> validatedProfiles;
  final List<String> knownConsumers;
  final bool isFile;
}

/// Resolves the native target geometry for a converted Skill or Prompt.
///
/// A Skill and a skill-backed Prompt share the harness's Skill root and are
/// stored as managed Skill copies. A Pi Prompt template is a managed
/// `prompt-template` file under the template root.
ManagedInstructionTarget resolveManagedInstructionTarget({
  required fslib.FileSystem fs,
  required LifecycleContext context,
  required HarnessId harness,
  required LifecycleScope scope,
  required TransferResourceKind targetKind,
  required String name,
}) {
  final profile = TransferProfileCatalog.profileFor(harness);
  final skillBackedPrompt =
      targetKind == TransferResourceKind.prompt &&
      profile.promptForm == TransferPromptForm.skillBacked;
  if (targetKind == TransferResourceKind.skill || skillBackedPrompt) {
    final spec = HarnessCatalog.instance.requireFacet(
      harness,
      HarnessFacet.skill,
    ) as SkillHarnessSpec;
    final root = fs.path.normalize(
      spec.root(context, userScope: scope == LifecycleScope.user),
    );
    final sharedRoot = fs.path.normalize(context.sharedSkillsRoot());
    final destination = fs.path.equals(root, sharedRoot)
        ? 'shared'
        : harness.wireName;
    final knownConsumers = switch (harness) {
      HarnessId.antigravity =>
        scope == LifecycleScope.project
            ? const <String>['codex', 'antigravity']
            : const <String>['antigravity'],
      HarnessId.pi => const <String>['pi'],
      _ => const <String>['claude', 'codex'],
    };
    return ManagedInstructionTarget(
      kind: ArtifactKind.skillCopy,
      location: fs.path.join(root, name),
      nativeRoot: root,
      nativeDestination: destination,
      nativeForm: ArtifactKind.skillCopy.wireName,
      nativeProfile: null,
      validatedProfiles: <String>[harness.wireName],
      knownConsumers: knownConsumers,
      isFile: false,
    );
  }
  final spec = HarnessCatalog.instance.facet(harness, HarnessFacet.prompt);
  if (spec is! PromptHarnessSpec) {
    throw MambaException(
      'The ${harness.wireName} target has no Prompt template root.',
      exitCode: 4,
    );
  }
  final root = spec.templateRoot(context);
  if (root == null) {
    throw MambaException(
      'The ${harness.wireName} target has no Prompt template root.',
      exitCode: 4,
    );
  }
  final normalizedRoot = fs.path.normalize(root);
  return ManagedInstructionTarget(
    kind: ArtifactKind.promptTemplate,
    location: fs.path.join(normalizedRoot, '$name.md'),
    nativeRoot: normalizedRoot,
    nativeDestination: harness.wireName,
    nativeForm: 'prompt-template',
    nativeProfile: harness.wireName,
    validatedProfiles: <String>[harness.wireName],
    knownConsumers: <String>[harness.wireName],
    isFile: true,
  );
}

Object? _freezeYaml(Object? value) {
  if (value is YamlMap) {
    return <String, Object?>{
      for (final entry in value.entries)
        entry.key.toString(): _freezeYaml(entry.value),
    };
  }
  if (value is YamlList) {
    return <Object?>[for (final item in value) _freezeYaml(item)];
  }
  return value;
}
