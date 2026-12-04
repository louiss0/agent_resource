import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart';

import 'pack_configuration.dart';

/// Whether two pack sources name the same acquisition origin.
bool samePackSource(
  PackSource first,
  PackSource second, {
  required FileSystem fileSystem,
}) => switch ((first, second)) {
  (LocalPackSource a, LocalPackSource b) => fileSystem.path.equals(
    a.path,
    b.path,
  ),
  (GitHubPackSource a, GitHubPackSource b) =>
    a.host.toLowerCase() == b.host.toLowerCase() &&
        a.repository.toLowerCase() == b.repository.toLowerCase(),
  (GitPackSource a, GitPackSource b) => a.url == b.url,
  (DownloadPackSource a, DownloadPackSource b) => a.url == b.url,
  _ => false,
};

/// Whether [repository] has the `owner/repository` shape a GitHub source
/// declaration accepts.
bool validAdHocRepository(String repository) {
  final parts = repository.split('/');
  return parts.length == 2 &&
      parts.every(
        (part) =>
            part.isNotEmpty &&
            part != '.' &&
            part != '..' &&
            RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(part),
      );
}

/// The pack source an ad-hoc positional names, or null when it is not an
/// existing directory, GitHub repository, Git URL, or HTTPS download.
/// Remote classification mirrors the acquisition provider: a local
/// directory wins over the `owner/repository` GitHub shorthand.
PackSource? classifyAdHocSource(
  String source, {
  required String cwd,
  required FileSystem fileSystem,
}) {
  final candidate = fileSystem.path.isAbsolute(source)
      ? source
      : fileSystem.path.join(cwd, source);
  final normalized = fileSystem.path.normalize(candidate);
  if (fileSystem.typeSync(normalized) == FileSystemEntityType.directory) {
    return LocalPackSource(path: normalized);
  }
  final shorthand = RegExp(
    r'^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$',
  ).hasMatch(source);
  if (shorthand) {
    return GitHubPackSource(host: 'github.com', repository: source);
  }
  if (RegExp(r'^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+:.+$').hasMatch(source)) {
    return GitPackSource(url: source);
  }
  final uri = Uri.tryParse(source);
  if (uri == null) return null;
  if (uri.scheme == 'https' && uri.host.toLowerCase() == 'github.com') {
    final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    if (segments.length == 2 &&
        !uri.path.contains('//') &&
        !uri.hasQuery &&
        !uri.hasFragment) {
      final repository =
          '${segments[0]}/${segments[1].replaceAll(RegExp(r'\.git$'), '')}';
      if (validAdHocRepository(repository)) {
        return GitHubPackSource(host: 'github.com', repository: repository);
      }
    }
  }
  if (uri.scheme == 'git' ||
      uri.scheme == 'ssh' ||
      uri.scheme == 'git+https' ||
      (uri.scheme == 'https' && uri.path.endsWith('.git'))) {
    return GitPackSource(
      url: uri.scheme == 'git+https'
          ? uri.replace(scheme: 'https').toString()
          : source,
    );
  }
  if (uri.scheme == 'http' || uri.scheme == 'https') {
    return DownloadPackSource(url: source);
  }
  return null;
}

/// The update track an ad-hoc source tracks by default. Git sources follow
/// HEAD; downloads re-resolve the locator.
PackUpdate adHocUpdateTrack(PackSource source) => switch (source) {
  GitHubPackSource() ||
  GitPackSource() => const PackUpdate(track: BranchTrack('HEAD')),
  DownloadPackSource() => const PackUpdate(track: DownloadTrack()),
  _ => const PackUpdate(track: LocalTrack()),
};

/// The deterministic pack key of an ad-hoc source. The same source always
/// resolves to the same key, so later pack operations on the same source
/// find the recorded installations. A GitHub repository keeps its
/// `owner/repository` identity because source declarations must match the
/// pack key; other sources hash their canonical locator.
String adHocPackKey(PackSource source) => switch (source) {
  GitHubPackSource github =>
    github.host.toLowerCase() == 'github.com'
        ? github.repository.toLowerCase()
        : '${github.host}/${github.repository}'.toLowerCase(),
  LocalPackSource local => adHocHash(local.path),
  GitPackSource git => adHocHash(git.url),
  DownloadPackSource download => adHocHash(download.url),
};

/// The hash key of a non-GitHub ad-hoc source identity.
String adHocHash(String identity) =>
    'adhoc-${sha256.convert(utf8.encode(identity)).toString().substring(0, 16)}';

/// The synthesized definition of an ad-hoc pack source positional, or null
/// when [source] is neither an existing directory nor a supported remote
/// locator.
PackDefinition? adHocPack(
  String source, {
  required String cwd,
  required FileSystem fileSystem,
}) {
  final packSource = classifyAdHocSource(
    source,
    cwd: cwd,
    fileSystem: fileSystem,
  );
  if (packSource == null) return null;
  return adHocPackDefinition(packSource);
}

/// The synthesized definition of an ad-hoc pack source.
PackDefinition adHocPackDefinition(PackSource source) => PackDefinition(
  key: adHocPackKey(source),
  source: source,
  install: const PackInstall(targets: <String>[]),
  update: adHocUpdateTrack(source),
  resources: PackResources.empty,
  discovery: const PackDiscovery(
    skillsDirectory: '.',
    agentsDirectory: 'agents',
    promptsDirectory: 'prompts',
  ),
);

/// The full configuration content after registering [pack], composed from
/// the [existing] file content. Empty files gain the schema header; the
/// registration block is always separated from the preceding content by a
/// blank line.
String adHocRegistrationContent(
  PackDefinition pack, {
  required String existing,
  required String configDirectory,
  required FileSystem fileSystem,
}) {
  final header = existing.trim().isEmpty ? 'schema_version = 1\n\n' : '';
  final separator = existing.isNotEmpty && !existing.endsWith('\n')
      ? '\n\n'
      : '\n';
  return '$header$existing$separator${adHocRegistrationBlock(pack, configDirectory: configDirectory, fileSystem: fileSystem)}';
}

/// The configuration TOML block registering [pack] as a declared pack.
///
/// [configDirectory] is the directory containing the configuration file;
/// local source paths inside it are stored relative to keep the
/// configuration portable. The block is only the serialized declaration —
/// the caller composes it with the existing file content and validates the
/// result before writing.
String adHocRegistrationBlock(
  PackDefinition pack, {
  required String configDirectory,
  required FileSystem fileSystem,
}) {
  final source = pack.source;
  final storedPath = source is LocalPackSource
      ? fileSystem.path.isWithin(configDirectory, source.path)
            ? fileSystem.path.relative(source.path, from: configDirectory)
            : source.path
      : null;
  String table(String section) => '[packs.${jsonEncode(pack.key)}.$section]';
  final block = StringBuffer()
    ..writeln(table('source'))
    ..write(switch (source) {
      LocalPackSource() =>
        'kind = "local"\n'
            'path = ${jsonEncode(storedPath)}\n',
      GitHubPackSource github =>
        'kind = "github"\n'
            'host = ${jsonEncode(github.host)}\n'
            'repository = ${jsonEncode(github.repository)}\n',
      GitPackSource git =>
        'kind = "git"\n'
            'url = ${jsonEncode(git.url)}\n',
      DownloadPackSource download =>
        'kind = "download"\n'
            'url = ${jsonEncode(download.url)}\n',
    })
    ..writeln()
    ..writeln(table('discovery'))
    ..writeln(
      'skills_directory = ${jsonEncode(pack.discovery.skillsDirectory)}',
    )
    ..writeln(
      'agents_directory = ${jsonEncode(pack.discovery.agentsDirectory)}',
    )
    ..writeln(
      'prompts_directory = ${jsonEncode(pack.discovery.promptsDirectory)}',
    );
  if (source is GitHubPackSource || source is GitPackSource) {
    block
      ..writeln()
      ..writeln(table('update'))
      ..writeln('track = { kind = "branch", name = "HEAD" }');
  }
  return block.toString();
}
