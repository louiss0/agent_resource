import 'dart:convert';

import 'package:mamba/mamba.dart';

import '../mcp/mcp_types.dart';
import 'plugin_creation_validation.dart';
import 'plugin_package_paths.dart';
import 'plugin_package_source.dart';
import 'plugin_target.dart';

/// One file in an emitted plugin package.
final class PluginPackageFile {
  const PluginPackageFile({required this.path, required this.bytes});

  /// The package-relative path using `/` separators.
  final String path;

  /// The exact file content.
  final List<int> bytes;
}

/// The deterministic file tree emitted for one [PluginTarget].
final class PluginEmittedPackage {
  new({required this.target, required List<PluginPackageFile> files})
    : files = List<PluginPackageFile>.unmodifiable(files);

  /// The target the tree was emitted for.
  final PluginTarget target;

  /// Every emitted file, sorted by package-relative path.
  final List<PluginPackageFile> files;
}

/// Turns the authored core ([PluginPackageSource]) into one target's exact
/// package file tree.
///
/// JSON documents are serialized with two-space indentation, a trailing
/// newline, and fixed key order: the manifest carries `$schema` first, then
/// the metadata keys in authored order with unset keys absent; the MCP file
/// carries `$schema` (portable only) then `mcpServers`. The same authored
/// Skills and MCP entries produce identical `skills/` bytes for every
/// target, while the manifest and MCP envelopes follow each target's
/// documented shape.
///
/// Emission refuses — with [MambaException] exit code 2 — anything the
/// selected target cannot express: a manifest name outside the target's
/// grammar, a `cwd` for `claude` (no documented `.mcp.json` equivalent),
/// transport-inconsistent server fields, missing required transport
/// fields, duplicate Skill or server names, a Skill without `SKILL.md`,
/// and any package path that could escape the package root.
final class const PluginPackageEmitter() {
  /// Emits the package tree for [source] under [target].
  PluginEmittedPackage emit(PluginPackageSource source, PluginTarget target) {
    final descriptor = PluginTargetDescriptor.of(target);
    final nameError = descriptor.nameError(source.metadata.name);
    if (nameError != null) {
      throw MambaException(nameError, exitCode: 2);
    }

    final files = <PluginPackageFile>[
      PluginPackageFile(
        path: descriptor.manifestPath,
        bytes: _manifestBytes(descriptor, source),
      ),
      ..._skillFiles(source.skills),
      ..._authoredSkillFiles(source),
      ..._agentFiles(descriptor, source.agents),
      if (source.mcpServers.isNotEmpty)
        PluginPackageFile(
          path: descriptor.mcpFileName,
          bytes: _mcpBytes(descriptor, source.mcpServers),
        ),
      ..._supportingFiles(source.supportingFiles),
      ..._presentationAssetFiles(descriptor, source.presentation),
    ]..sort((left, right) => left.path.compareTo(right.path));
    final seen = <String>{};
    for (final file in files) {
      if (!seen.add(file.path)) {
        throw _invalid('The package path "${file.path}" is emitted twice.');
      }
    }
    return PluginEmittedPackage(target: target, files: files);
  }

  // -------------------------------------------------------------------------
  // Manifest

  List<int> _manifestBytes(
    PluginTargetDescriptor descriptor,
    PluginPackageSource source,
  ) {
    final metadata = source.metadata;
    final presentation = source.presentation;
    final author = metadata.author;
    return _jsonBytes(<String, Object?>{
      r'$schema': descriptor.manifestSchema,
      'name': metadata.name,
      if (metadata.version != null) 'version': metadata.version,
      if (metadata.description != null) 'description': metadata.description,
      if (author != null)
        'author': <String, Object?>{
          'name': author.name,
          if (author.email != null) 'email': author.email,
          if (author.url != null) 'url': author.url,
        },
      if (metadata.homepage != null) 'homepage': metadata.homepage,
      if (metadata.repository != null) 'repository': metadata.repository,
      if (metadata.license != null) 'license': metadata.license,
      if (metadata.keywords != null) 'keywords': metadata.keywords,
      ...?_presentationFields(descriptor, presentation),
    });
  }

  /// Validates the presentation core against the target and returns the
  /// manifest fields it contributes, or null when no presentation was
  /// authored. Fields a target cannot express are refused here, before
  /// any emission, never silently dropped.
  Map<String, Object?>? _presentationFields(
    PluginTargetDescriptor descriptor,
    PluginTargetPresentation? presentation,
  ) {
    if (presentation == null) return null;
    final target = descriptor.target;
    if (!target.supportsPresentation) {
      throw _invalid(
        'The generic target expresses no target presentation fields.',
      );
    }
    String requireStrictUrl(String value, String field) {
      final error = strictPluginHttpsUrlError(value);
      if (error != null) {
        throw _invalid('The presentation field "$field" is invalid: $error');
      }
      return value;
    }

    switch (target) {
      case PluginTarget.portable:
        throw StateError('unreachable: generic carries no presentation');
      case PluginTarget.claude:
        if (presentation.logo != null ||
            presentation.suggestedPrompts != null) {
          throw _invalid(
            'The claude target cannot express a logo or suggested prompts.',
          );
        }
        return <String, Object?>{
          if (presentation.displayName != null)
            'displayName': presentation.displayName,
          if (presentation.icon != null) 'icon': presentation.icon!.packagePath,
          if (presentation.documentationUrl != null)
            'documentationUrl': requireStrictUrl(
              presentation.documentationUrl!,
              'documentationUrl',
            ),
          if (presentation.supportUrl != null)
            'supportUrl': requireStrictUrl(
              presentation.supportUrl!,
              'supportUrl',
            ),
          if (presentation.privacyPolicyUrl != null)
            'privacyPolicyUrl': requireStrictUrl(
              presentation.privacyPolicyUrl!,
              'privacyPolicyUrl',
            ),
          if (presentation.termsOfServiceUrl != null)
            'termsOfServiceUrl': requireStrictUrl(
              presentation.termsOfServiceUrl!,
              'termsOfServiceUrl',
            ),
        };
      case PluginTarget.antigravity:
        if (presentation.icon != null ||
            presentation.documentationUrl != null ||
            presentation.supportUrl != null ||
            presentation.privacyPolicyUrl != null ||
            presentation.termsOfServiceUrl != null) {
          throw _invalid(
            'The antigravity target cannot express an icon or the Claude '
            'presentation URLs.',
          );
        }
        final prompts = presentation.suggestedPrompts;
        if (prompts != null) {
          if (prompts.length > 3) {
            throw _invalid('At most three suggested prompts may be declared.');
          }
          final seen = <String>{};
          for (final prompt in prompts) {
            if (prompt.trim().isEmpty) {
              throw _invalid('A suggested prompt must not be blank.');
            }
            if (!seen.add(prompt)) {
              throw _invalid(
                'The suggested prompt "$prompt" is declared twice.',
              );
            }
          }
        }
        return <String, Object?>{
          if (presentation.displayName != null)
            'displayName': presentation.displayName,
          if (presentation.logo != null) 'logo': presentation.logo!.packagePath,
          'suggestedPrompts': ?prompts,
        };
    }
  }

  /// Emits the icon/logo asset files referenced by target presentation.
  /// Each asset path must normalize to a safe package path under `assets/`.
  List<PluginPackageFile> _presentationAssetFiles(
    PluginTargetDescriptor descriptor,
    PluginTargetPresentation? presentation,
  ) {
    if (presentation == null) return const <PluginPackageFile>[];
    // Field/target validation already ran inside the manifest emission;
    // the asset copy is physically independent of the manifest reference.
    final files = <PluginPackageFile>[];
    for (final entry in <(PluginPresentationAsset?, bool)>[
      (presentation.icon, true),
      (presentation.logo, false),
    ]) {
      final asset = entry.$1;
      if (asset == null) continue;
      final requiresDotPrefix = entry.$2;
      if (requiresDotPrefix && !asset.packagePath.startsWith('./')) {
        throw _invalid(
          'The Claude presentation asset path "${asset.packagePath}" must '
          'start with ./.',
        );
      }
      final normalized = asset.packagePath.startsWith('./')
          ? asset.packagePath.substring(2)
          : asset.packagePath;
      if (!isSafePluginPackagePath(normalized) ||
          !normalized.startsWith('assets/')) {
        throw _invalid(
          'The presentation asset path "${asset.packagePath}" is not a '
          'safe package path under assets/.',
        );
      }
      if (!hasPluginPresentationAssetImageExtension(normalized)) {
        throw _invalid(
          'The presentation asset path "${asset.packagePath}" must end in '
          'png, svg, jpg, jpeg, or webp.',
        );
      }
      files.add(PluginPackageFile(path: normalized, bytes: asset.bytes));
    }
    return files;
  }

  // -------------------------------------------------------------------------
  // Skills

  List<PluginPackageFile> _skillFiles(List<PluginSkill> skills) {
    final files = <PluginPackageFile>[];
    final names = <String>{};
    for (final skill in skills) {
      _requireName(skill.name, 'skill name');
      // Path-derived resource names that differ only by letter case can
      // collide on case-insensitive filesystems, so they are duplicates.
      if (!names.add(skill.name.toLowerCase())) {
        throw _invalid('The skill name "${skill.name}" is declared twice.');
      }
      if (!skill.files.containsKey('SKILL.md')) {
        throw _invalid(
          'The skill "${skill.name}" has no SKILL.md at its root.',
        );
      }
      for (final MapEntry(:key, :value) in skill.files.entries) {
        _requirePath(key, 'skill file path');
        files.add(
          PluginPackageFile(path: 'skills/${skill.name}/$key', bytes: value),
        );
      }
    }
    return files;
  }

  // -------------------------------------------------------------------------
  // Authored skills and agents

  /// Emits fresh creation-form Skills: a generated `SKILL.md` frontmatter
  /// envelope around the exact body bytes, plus the flat supporting files
  /// under `scripts/`, `references/`, and `assets/`.
  List<PluginPackageFile> _authoredSkillFiles(PluginPackageSource source) {
    final files = <PluginPackageFile>[];
    final names = <String>{
      for (final skill in source.skills) skill.name.toLowerCase(),
    };
    for (final skill in source.authoredSkills) {
      _requireName(skill.name, 'skill name');
      if (!names.add(skill.name.toLowerCase())) {
        throw _invalid('The skill name "${skill.name}" is declared twice.');
      }
      files.add(
        PluginPackageFile(
          path: 'skills/${skill.name}/SKILL.md',
          bytes: _skillMarkdownBytes(skill),
        ),
      );
      for (final (directory, selections) in <(String, List<PluginSkillFile>)>[
        ('scripts', skill.scriptFiles),
        ('references', skill.referenceFiles),
        ('assets', skill.assetFiles),
      ]) {
        for (final file in selections) {
          _requireName(file.basename, 'supporting file basename');
          files.add(
            PluginPackageFile(
              path: 'skills/${skill.name}/$directory/${file.basename}',
              bytes: file.bytes,
            ),
          );
        }
      }
    }
    return files;
  }

  /// Renders one authored Skill's `SKILL.md`: frontmatter carrying the
  /// name, the required description, and the negative model-invocation
  /// extension when the Skill is not model-invocable, followed by the
  /// exact edited body bytes.
  List<int> _skillMarkdownBytes(PluginAuthoredSkill skill) {
    if (skill.description.trim().isEmpty) {
      throw _invalid('The skill "${skill.name}" has a blank description.');
    }
    _requireNonblankBody(skill.bodyBytes, 'skill "${skill.name}"');
    return _markdownDocument(<String, String>{
      'name': _yamlScalar(skill.name),
      'description': _yamlScalar(skill.description),
      if (!skill.modelInvocable) 'disable-model-invocation': 'true',
    }, skill.bodyBytes);
  }

  /// Emits fresh creation-form Agents as native Markdown definitions.
  ///
  /// Both supporting harnesses emit the flat `agents/<name>.md` layout:
  /// it is Claude's documented plugin component shape and Antigravity's
  /// canonical flat native form. The generic target cannot express native
  /// Agents at all and refuses them before emission.
  List<PluginPackageFile> _agentFiles(
    PluginTargetDescriptor descriptor,
    List<PluginAuthoredAgent> agents,
  ) {
    final files = <PluginPackageFile>[];
    if (agents.isEmpty) return files;
    if (!descriptor.target.supportsAgents) {
      throw _invalid('The generic target cannot express native Agents.');
    }
    final names = <String>{};
    for (final agent in agents) {
      _requireName(agent.name, 'agent name');
      if (!names.add(agent.name.toLowerCase())) {
        throw _invalid('The agent name "${agent.name}" is declared twice.');
      }
      files.add(
        PluginPackageFile(
          path: descriptor.agentDefinitionPath(agent.name),
          bytes: _agentMarkdownBytes(descriptor, agent),
        ),
      );
    }
    return files;
  }

  /// Renders one authored Agent's Markdown definition: frontmatter with
  /// the name, the required description, and — when present — the tool
  /// list in the target's native form, followed by the exact body bytes.
  List<int> _agentMarkdownBytes(
    PluginTargetDescriptor descriptor,
    PluginAuthoredAgent agent,
  ) {
    if (agent.description.trim().isEmpty) {
      throw _invalid('The agent "${agent.name}" has a blank description.');
    }
    _requireNonblankBody(agent.bodyBytes, 'agent "${agent.name}"');
    final tools = agent.tools;
    final hasTools = tools != null && tools.isNotEmpty;
    if (hasTools) {
      for (final tool in tools) {
        if (tool.trim().isEmpty) {
          throw _invalid('The agent "${agent.name}" declares a blank tool.');
        }
      }
    }
    final fields = <String, String>{
      'name': _yamlScalar(agent.name),
      'description': _yamlScalar(agent.description),
    };
    final buffer = StringBuffer('---\n');
    for (final MapEntry(:key, :value) in fields.entries) {
      buffer.writeln('$key: $value');
    }
    if (hasTools) {
      switch (descriptor.target) {
        case PluginTarget.portable:
          throw StateError('unreachable: generic carries no agents');
        case PluginTarget.claude:
          // Claude's native form is the comma-separated scalar.
          buffer.writeln('tools: ${_yamlScalar(tools.join(', '))}');
        case PluginTarget.antigravity:
          // Antigravity's native form is the YAML sequence.
          buffer.writeln('tools:');
          for (final tool in tools) {
            buffer.writeln('  - ${_yamlScalar(tool)}');
          }
      }
    }
    buffer.writeln('---');
    return <int>[...utf8.encode(buffer.toString()), ...agent.bodyBytes];
  }

  /// Validates that one instruction body is nonblank valid UTF-8, then
  /// lets the exact bytes pass through unmodified.
  static void _requireNonblankBody(List<int> bodyBytes, String what) {
    final String body;
    try {
      body = utf8.decode(bodyBytes);
    } on FormatException {
      throw _invalid('The $what body is not valid UTF-8.');
    }
    if (body.trim().isEmpty) {
      throw _invalid('The $what body is blank.');
    }
  }

  /// Renders frontmatter fields in declaration order followed by the exact
  /// body bytes. No trimming or newline normalization touches the body.
  static List<int> _markdownDocument(
    Map<String, String> fields,
    List<int> bodyBytes,
  ) {
    final buffer = StringBuffer('---\n');
    for (final MapEntry(:key, :value) in fields.entries) {
      buffer.writeln('$key: $value');
    }
    buffer.writeln('---');
    return <int>[...utf8.encode(buffer.toString()), ...bodyBytes];
  }

  /// Renders [value] as a double-quoted YAML scalar, escaping the
  /// characters YAML requires. Double-quoting is always correct regardless
  /// of the authored text, so no content-dependent bare-scalar rules are
  /// needed.
  static String _yamlScalar(String value) {
    final buffer = StringBuffer('"');
    for (final rune in value.runes) {
      switch (rune) {
        case 0x22:
          buffer.write(r'\"');
        case 0x5C:
          buffer.write(r'\\');
        case 0x0A:
          buffer.write(r'\n');
        case 0x0D:
          buffer.write(r'\r');
        case 0x09:
          buffer.write(r'\t');
        case < 0x20 || == 0x7F:
          buffer.write('\\x${rune.toRadixString(16).padLeft(2, '0')}');
        default:
          buffer.writeCharCode(rune);
      }
    }
    buffer.write('"');
    return buffer.toString();
  }

  // -------------------------------------------------------------------------
  // Supporting files

  /// Emits relocated supporting files at their package-relative paths. The
  /// same path safety rule as Skill files applies; the emitted-path
  /// uniqueness check in [emit] catches any collision.
  List<PluginPackageFile> _supportingFiles(
    List<PluginSupportingFile> supportingFiles,
  ) {
    final files = <PluginPackageFile>[];
    for (final file in supportingFiles) {
      _requirePath(file.path, 'supporting file path');
      files.add(PluginPackageFile(path: file.path, bytes: file.bytes));
    }
    return files;
  }

  // -------------------------------------------------------------------------
  // MCP

  List<int> _mcpBytes(
    PluginTargetDescriptor descriptor,
    List<PluginMcpServer> servers,
  ) {
    final entries = <String, Object?>{};
    for (final server in servers) {
      if (server.name.isEmpty) {
        throw _invalid('An MCP server name must not be empty.');
      }
      if (entries.containsKey(server.name)) {
        throw _invalid(
          'The MCP server name "${server.name}" is declared twice.',
        );
      }
      entries[server.name] = _mcpEntry(descriptor, server);
    }
    return _jsonBytes(<String, Object?>{
      if (descriptor.mcpSchema != null) r'$schema': descriptor.mcpSchema,
      'mcpServers': entries,
    });
  }

  Map<String, Object?> _mcpEntry(
    PluginTargetDescriptor descriptor,
    PluginMcpServer server,
  ) => switch (server.transport) {
    McpTransport.stdio => _stdioEntry(descriptor, server),
    McpTransport.http => _httpEntry(descriptor, server),
  };

  Map<String, Object?> _stdioEntry(
    PluginTargetDescriptor descriptor,
    PluginMcpServer server,
  ) {
    if (server.url != null || server.headers.isNotEmpty) {
      throw _invalid(
        'The stdio server "${server.name}" carries remote-only fields.',
      );
    }
    final command = server.command;
    if (command == null || command.isEmpty) {
      throw _invalid('The stdio server "${server.name}" has no command.');
    }
    final entry = <String, Object?>{};
    // Antigravity entries carry no `type` member; transport is inferred
    // from the transport keys.
    if (descriptor.target != PluginTarget.antigravity) {
      entry['type'] = 'stdio';
    }
    entry['command'] = command;
    if (server.args.isNotEmpty) entry['args'] = server.args;
    if (server.env.isNotEmpty) entry['env'] = server.env;
    final cwd = server.cwd;
    if (cwd != null) {
      if (descriptor.target == PluginTarget.claude) {
        throw _invalid(
          'The stdio server "${server.name}" sets cwd, which has no '
          'documented .mcp.json equivalent for claude.',
        );
      }
      entry['cwd'] = cwd;
    }
    return entry;
  }

  Map<String, Object?> _httpEntry(
    PluginTargetDescriptor descriptor,
    PluginMcpServer server,
  ) {
    if (server.command != null ||
        server.args.isNotEmpty ||
        server.env.isNotEmpty ||
        server.cwd != null) {
      throw _invalid(
        'The http server "${server.name}" carries stdio-only fields.',
      );
    }
    final url = server.url;
    if (url == null || url.isEmpty) {
      throw _invalid('The http server "${server.name}" has no url.');
    }
    final entry = <String, Object?>{};
    switch (descriptor.target) {
      case PluginTarget.portable:
        // `streamable-http` is the portable contract's modern remote
        // transport; `sse` is its legacy variant.
        entry['type'] = 'streamable-http';
        entry['url'] = url;
      case PluginTarget.claude:
        // Claude's generic remote type, which may fall back to SSE.
        entry['type'] = 'http';
        entry['url'] = url;
      case PluginTarget.antigravity:
        // The harness's canonical endpoint key; `type` is not a recognized
        // mcp_config.json member.
        entry['serverUrl'] = url;
    }
    if (server.headers.isNotEmpty) entry['headers'] = server.headers;
    return entry;
  }

  // -------------------------------------------------------------------------
  // Shared helpers

  static List<int> _jsonBytes(Object? value) =>
      utf8.encode('${const JsonEncoder.withIndent('  ').convert(value)}\n');

  static MambaException _invalid(String message) =>
      MambaException(message, exitCode: 2);

  /// Rejects [name] when it is not a single safe package path segment.
  static void _requireName(String name, String what) {
    if (!isSafePluginPackagePathSegment(name)) {
      throw _invalid('$what is not a safe package path segment.');
    }
  }

  /// Rejects [path] unless every `/`-separated segment is a safe, creatable
  /// package path component that cannot escape the package root.
  static void _requirePath(String path, String what) {
    if (!isSafePluginPackagePath(path)) {
      throw _invalid('$what is not a safe package path.');
    }
  }
}
