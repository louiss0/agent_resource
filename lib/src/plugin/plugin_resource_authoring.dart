import 'dart:convert';
import 'dart:io' show FileSystemEntityType, FileSystemException;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import '../mcp/mcp_types.dart';
import 'newline_list_parser.dart';
import 'plugin_creation_setup.dart';
import 'plugin_creation_validation.dart';
import 'plugin_package_paths.dart';
import 'plugin_package_source.dart';
import 'plugin_target.dart';

export 'plugin_package_source.dart'
    show PluginAuthoredAgent, PluginAuthoredSkill, PluginMcpServer;

/// The per-file copy budget for fresh supporting files.
const defaultPluginResourceFileBytes = 64 * 1024 * 1024;

/// The aggregate copy budget for one fresh Skill's supporting files.
const defaultPluginResourceAggregateBytes = 256 * 1024 * 1024;

/// The instruction-body byte boundary shared with protected draft authoring.
const defaultPluginInstructionBodyBytes = 1024 * 1024;

/// The documented Unicode scalar boundary of a Skill description.
const defaultPluginSkillDescriptionRunes = 1024;

/// Stable generated labels for Skill authoring fields.
String pluginSkillDescriptionLabel(String name) => 'skill_${name}_description';
String pluginSkillBodyLabel(String name) => 'skill_${name}_instruction_body';
String pluginSkillScriptsLabel(String name) => 'skill_${name}_script_files';
String pluginSkillReferencesLabel(String name) =>
    'skill_${name}_reference_files';
String pluginSkillAssetsLabel(String name) => 'skill_${name}_asset_files';
String pluginSkillModelInvocableLabel(String name) =>
    'skill_${name}_model_invocable';

/// Stable generated labels for Agent authoring fields.
String pluginAgentDescriptionLabel(String name) => 'agent_${name}_description';
String pluginAgentToolsLabel(String name) => 'agent_${name}_tools';
String pluginAgentBodyLabel(String name) => 'agent_${name}_instruction_body';

/// Stable generated labels for MCP authoring fields.
String pluginMcpTransportLabel(String name) => 'mcp_${name}_transport';
String pluginMcpCommandLabel(String name) => 'mcp_${name}_command';
String pluginMcpArgsLabel(String name) => 'mcp_${name}_args';
String pluginMcpEnvLabel(String name) => 'mcp_${name}_env';
String pluginMcpCwdLabel(String name) => 'mcp_${name}_cwd';
String pluginMcpUrlLabel(String name) => 'mcp_${name}_url';
String pluginMcpHeadersLabel(String name) => 'mcp_${name}_headers';

/// A value-conscious representation of one MCP server for review or
/// diagnostics.
///
/// Environment and header keys may be counted or displayed when a calling
/// surface chooses to do so, but every value is always replaced. Unlike the
/// older native-MCP redaction policy, even substitution-looking values are
/// redacted here because creation review must never disclose typed env or
/// header answers.
Map<String, Object?> redactedPluginMcpServerFields(PluginMcpServer server) {
  Map<String, String> redactMap(Map<String, String> values) => <String, String>{
    for (final key in values.keys) key: '<redacted>',
  };
  return <String, Object?>{
    'name': server.name,
    'transport': server.transport.wireName,
    if (server.command != null) 'command': server.command,
    if (server.args.isNotEmpty) 'args': server.args,
    if (server.env.isNotEmpty) 'env': redactMap(server.env),
    if (server.cwd != null) 'cwd': server.cwd,
    if (server.url != null) 'url': server.url,
    if (server.headers.isNotEmpty) 'headers': redactMap(server.headers),
  };
}

/// UI-independent answers of one generated Skill field set.
final class PluginSkillAuthoringAnswers {
  const PluginSkillAuthoringAnswers({
    this.description = '',
    this.body = '',
    this.scriptFilePaths = const <String>[],
    this.referenceFilePaths = const <String>[],
    this.assetFilePaths = const <String>[],
    this.modelInvocable = false,
  });

  /// Raw required description answer.
  final String description;

  /// Raw required multiline instruction body answer.
  final String body;

  /// Exact local source paths selected for `scripts/`.
  final List<String> scriptFilePaths;

  /// Exact local source paths selected for `references/`.
  final List<String> referenceFilePaths;

  /// Exact local source paths selected for `assets/`.
  final List<String> assetFilePaths;

  /// Whether the model-invocable checkbox was checked. False is the default.
  final bool modelInvocable;
}

/// UI-independent answers of one generated Agent field set.
final class PluginAgentAuthoringAnswers {
  const PluginAgentAuthoringAnswers({
    this.description = '',
    this.tools = '',
    this.body = '',
  });

  /// Raw required description answer.
  final String description;

  /// Raw newline-delimited optional tool list.
  final String tools;

  /// Raw required multiline instruction body answer.
  final String body;
}

/// UI-independent answers of generated MCP transport and detail field sets.
///
/// Null means the field was not part of the active conditional surface. Blank
/// optional newline/scalar answers mean absent. Nonblank values carried by a
/// transport-inactive or target-hidden field are cross-shape input and are
/// validated as invalid rather than silently dropped.
final class PluginMcpAuthoringAnswers {
  const PluginMcpAuthoringAnswers({
    this.transport,
    this.command,
    this.args,
    this.env,
    this.cwd,
    this.url,
    this.headers,
  });

  /// The selected transport, or null when unanswered.
  final McpTransport? transport;

  /// Raw stdio command answer.
  final String? command;

  /// Raw newline-delimited stdio args answer.
  final String? args;

  /// Raw newline-delimited stdio `KEY=VALUE` environment answer.
  final String? env;

  /// Raw target-permitted stdio working-directory answer.
  final String? cwd;

  /// Raw HTTP endpoint URL answer.
  final String? url;

  /// Raw newline-delimited HTTP `KEY=VALUE` headers answer.
  final String? headers;
}

/// A UI-independent generated-resource validation failure.
final class PluginResourceValidationIssue {
  const PluginResourceValidationIssue({
    required this.message,
    required this.code,
    this.label,
  });

  /// Human-readable problem text.
  final String message;

  /// Machine-readable validation category.
  final String code;

  /// Stable generated field label this issue targets, when one exists.
  final String? label;
}

/// Base type for generated-resource resolution results.
sealed class PluginResourceAuthoringResolution<T> {
  const PluginResourceAuthoringResolution();
}

/// The answers are valid and converted to one emitter-compatible value.
final class PluginResourceAuthoringAccepted<T>
    extends PluginResourceAuthoringResolution<T> {
  const PluginResourceAuthoringAccepted(this.value);

  /// The converted domain value.
  final T value;
}

/// The answers are invalid. The form remains the owner of every answer.
final class PluginResourceAuthoringRejected<T>
    extends PluginResourceAuthoringResolution<T> {
  PluginResourceAuthoringRejected(List<PluginResourceValidationIssue> issues)
    : issues = List<PluginResourceValidationIssue>.unmodifiable(issues);

  /// Validation issues in deterministic detection order.
  final List<PluginResourceValidationIssue> issues;
}

/// Validates and converts generated resource answers without importing UI
/// packages.
///
/// The service owns newline parsing, target/transport shape rules, file
/// admission and copy budgets, instruction-body validation, and conversion
/// to the emitter/model foundation types. Noctua composition code only
/// extracts fixed answers and maps [PluginResourceValidationIssue] to Noctua
/// issues, preserving form state after failures.
final class PluginResourceAuthoring {
  PluginResourceAuthoring({
    this.fileSystem = const local.LocalFileSystem(),
    this.maxFileBytes = defaultPluginResourceFileBytes,
    this.maxAggregateBytes = defaultPluginResourceAggregateBytes,
    this.maxInstructionBodyBytes = defaultPluginInstructionBodyBytes,
  });

  /// The filesystem supporting files are admitted and read through.
  final fslib.FileSystem fileSystem;

  /// Maximum bytes admitted for one copied supporting file.
  final int maxFileBytes;

  /// Maximum total bytes admitted for one Skill's copied supporting files.
  final int maxAggregateBytes;

  /// Maximum exact bytes admitted for one instruction body.
  final int maxInstructionBodyBytes;

  /// Validates and converts one fresh Skill field-set submission.
  PluginResourceAuthoringResolution<PluginAuthoredSkill> resolveSkill(
    PluginCreationResourceName resource,
    PluginSkillAuthoringAnswers answers,
  ) {
    final issues = _skillDescriptionIssues(
      resource.name,
      answers.description,
    ).toList();
    final description = answers.description.trim();

    final bodyBytes = utf8.encode(answers.body);
    final bodyError = _bodyError(answers.body, bodyBytes);
    if (bodyError != null) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginSkillBodyLabel(resource.name),
          code: bodyError.code,
          message: bodyError.message,
        ),
      );
    }

    final admission = _admitSkillFiles(resource.name, answers);
    issues.addAll(admission.issues);
    if (issues.isNotEmpty) {
      return PluginResourceAuthoringRejected<PluginAuthoredSkill>(issues);
    }

    return PluginResourceAuthoringAccepted<PluginAuthoredSkill>(
      PluginAuthoredSkill(
        name: resource.name,
        description: description,
        bodyBytes: bodyBytes,
        modelInvocable: answers.modelInvocable,
        scriptFiles: admission.scriptFiles,
        referenceFiles: admission.referenceFiles,
        assetFiles: admission.assetFiles,
      ),
    );
  }

  /// Validates and converts one fresh Agent field-set submission.
  ///
  /// Tool entries are shape-only data. Their spelling is never checked
  /// against runtime availability or a guessed closed tool vocabulary.
  PluginResourceAuthoringResolution<PluginAuthoredAgent> resolveAgent(
    PluginCreationResourceName resource,
    PluginTarget target,
    PluginAgentAuthoringAnswers answers,
  ) {
    final issues = _agentFieldIssues(resource, target, answers);
    final description = answers.description.trim();
    final parsedTools = parseNewlineList(answers.tools);

    final bodyBytes = utf8.encode(answers.body);
    final bodyError = _bodyError(answers.body, bodyBytes);
    if (bodyError != null) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginAgentBodyLabel(resource.name),
          code: bodyError.code,
          message: bodyError.message,
        ),
      );
    }
    if (issues.isNotEmpty) {
      return PluginResourceAuthoringRejected<PluginAuthoredAgent>(issues);
    }
    return PluginResourceAuthoringAccepted<PluginAuthoredAgent>(
      PluginAuthoredAgent(
        name: resource.name,
        description: description,
        bodyBytes: bodyBytes,
        tools: parsedTools.entries.isEmpty ? null : parsedTools.entries,
      ),
    );
  }

  /// Validates and converts one structured Agent submission (e.g. schema mode).
  PluginResourceAuthoringResolution<PluginAuthoredAgent> resolveAgentStructured(
    PluginCreationResourceName resource,
    PluginTarget target, {
    required String description,
    required String body,
    List<String> tools = const <String>[],
  }) {
    final issues = <PluginResourceValidationIssue>[];
    if (!pluginCreationTargetSupportsAgents(target)) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginAgentDescriptionLabel(resource.name),
          code: 'unsupported-agent',
          message: 'The generic target does not support Agent resources.',
        ),
      );
    }
    final trimmedDescription = description.trim();
    if (trimmedDescription.isEmpty) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginAgentDescriptionLabel(resource.name),
          code: 'required-description',
          message: 'Describe the Agent.',
        ),
      );
    }
    final normalizedTools = tools.map((tool) => tool.trim()).toList();
    final seenTools = <String>{};
    for (final tool in normalizedTools) {
      if (tool.isEmpty) {
        issues.add(
          PluginResourceValidationIssue(
            label: pluginAgentToolsLabel(resource.name),
            code: 'blank-tool',
            message: 'Tool entries must not be blank.',
          ),
        );
        break;
      }
      if (!seenTools.add(tool)) {
        issues.add(
          PluginResourceValidationIssue(
            label: pluginAgentToolsLabel(resource.name),
            code: 'duplicate-tool',
            message: 'The tool "$tool" is declared twice.',
          ),
        );
        break;
      }
    }
    final bodyBytes = utf8.encode(body);
    final bodyError = _bodyError(body, bodyBytes);
    if (bodyError != null) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginAgentBodyLabel(resource.name),
          code: bodyError.code,
          message: bodyError.message,
        ),
      );
    }
    if (issues.isNotEmpty) {
      return PluginResourceAuthoringRejected<PluginAuthoredAgent>(issues);
    }
    return PluginResourceAuthoringAccepted<PluginAuthoredAgent>(
      PluginAuthoredAgent(
        name: resource.name,
        description: trimmedDescription,
        bodyBytes: bodyBytes,
        tools: normalizedTools.isEmpty ? null : normalizedTools,
      ),
    );
  }

  List<PluginResourceValidationIssue> _skillDescriptionIssues(
    String resourceName,
    String rawDescription,
  ) {
    final description = rawDescription.trim();
    if (description.isEmpty) {
      return <PluginResourceValidationIssue>[
        PluginResourceValidationIssue(
          label: pluginSkillDescriptionLabel(resourceName),
          code: 'required-description',
          message: 'Describe the Skill.',
        ),
      ];
    }
    if (description.runes.length > defaultPluginSkillDescriptionRunes) {
      return <PluginResourceValidationIssue>[
        PluginResourceValidationIssue(
          label: pluginSkillDescriptionLabel(resourceName),
          code: 'description-too-long',
          message: 'The Skill description must contain at most 1024 Unicode scalar values.',
        ),
      ];
    }
    return const <PluginResourceValidationIssue>[];
  }

  List<PluginResourceValidationIssue> _agentFieldIssues(
    PluginCreationResourceName resource,
    PluginTarget target,
    PluginAgentAuthoringAnswers answers,
  ) {
    final issues = <PluginResourceValidationIssue>[];
    if (!pluginCreationTargetSupportsAgents(target)) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginAgentDescriptionLabel(resource.name),
          code: 'unsupported-agent',
          message: 'The generic target does not support Agent resources.',
        ),
      );
    }
    if (answers.description.trim().isEmpty) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginAgentDescriptionLabel(resource.name),
          code: 'required-description',
          message: 'Describe the Agent.',
        ),
      );
    }
    final parsedTools = parseNewlineList(answers.tools);
    if (parsedTools.hasDuplicates) {
      issues.add(
        PluginResourceValidationIssue(
          label: pluginAgentToolsLabel(resource.name),
          code: 'duplicate-tool',
          message:
              'The tool "${parsedTools.duplicates.first}" is declared twice.',
        ),
      );
    }
    return issues;
  }

  /// Validates one MCP transport selection before a transport-specific form
  /// is constructed.
  PluginResourceAuthoringResolution<McpTransport> resolveMcpTransport(
    PluginCreationResourceName resource,
    McpTransport? transport,
  ) {
    if (transport != null) {
      return PluginResourceAuthoringAccepted<McpTransport>(transport);
    }
    return PluginResourceAuthoringRejected<McpTransport>(
      <PluginResourceValidationIssue>[
        PluginResourceValidationIssue(
          label: pluginMcpTransportLabel(resource.name),
          code: 'required-transport',
          message: 'Select the MCP server transport.',
        ),
      ],
    );
  }

  /// Validates and converts one MCP server's transport-specific answers.
  PluginResourceAuthoringResolution<PluginMcpServer> resolveMcp(
    PluginCreationResourceName resource,
    PluginTarget target,
    PluginMcpAuthoringAnswers answers,
  ) {
    final transport = answers.transport;
    if (transport == null) {
      return PluginResourceAuthoringRejected<PluginMcpServer>(
        <PluginResourceValidationIssue>[
          PluginResourceValidationIssue(
            label: pluginMcpTransportLabel(resource.name),
            code: 'required-transport',
            message: 'Select the MCP server transport.',
          ),
        ],
      );
    }
    return switch (transport) {
      McpTransport.stdio => _resolveStdioMcp(resource, target, answers),
      McpTransport.http => _resolveHttpMcp(resource, answers),
    };
  }

  /// Validates and converts one structured stdio MCP server (e.g. schema mode).
  PluginResourceAuthoringResolution<PluginMcpServer> resolveStdioMcpStructured(
    PluginCreationResourceName resource,
    PluginTarget target, {
    required String command,
    List<String> args = const <String>[],
    Map<String, String> env = const <String, String>{},
    String? cwd,
  }) {
    final issues = <PluginResourceValidationIssue>[];
    final trimmedCommand = command.trim();
    _addStdioCommandIssues(
      issues,
      label: pluginMcpCommandLabel(resource.name),
      command: trimmedCommand,
    );

    final normalizedEnv = _validateStructuredMap(
      env,
      label: pluginMcpEnvLabel(resource.name),
      issues: issues,
      headerNames: false,
      caseSensitiveKeys: true,
      noun: 'environment',
    );
    _addReservedPortableEnvIssue(
      issues,
      label: pluginMcpEnvLabel(resource.name),
      target: target,
      envKeys: normalizedEnv.keys,
    );

    final trimmedCwd = cwd?.trim() ?? '';
    _addStdioCwdIssues(
      issues,
      label: pluginMcpCwdLabel(resource.name),
      target: target,
      cwd: trimmedCwd,
    );

    if (issues.isNotEmpty) {
      return PluginResourceAuthoringRejected<PluginMcpServer>(issues);
    }
    return PluginResourceAuthoringAccepted<PluginMcpServer>(
      PluginMcpServer(
        name: resource.name,
        transport: McpTransport.stdio,
        command: trimmedCommand,
        args: args.map((arg) => arg.trim()).toList(),
        env: normalizedEnv,
        cwd: trimmedCwd.isEmpty ? null : trimmedCwd,
      ),
    );
  }

  /// Validates and converts one structured HTTP MCP server (e.g. schema mode).
  PluginResourceAuthoringResolution<PluginMcpServer> resolveHttpMcpStructured(
    PluginCreationResourceName resource, {
    required String url,
    Map<String, String> headers = const <String, String>{},
  }) {
    final issues = <PluginResourceValidationIssue>[];
    final trimmedUrl = url.trim();
    _addHttpUrlIssues(
      issues,
      label: pluginMcpUrlLabel(resource.name),
      url: trimmedUrl,
    );

    final normalizedHeaders = _validateStructuredMap(
      headers,
      label: pluginMcpHeadersLabel(resource.name),
      issues: issues,
      headerNames: true,
      caseSensitiveKeys: false,
      noun: 'header',
    );
    if (issues.isNotEmpty) {
      return PluginResourceAuthoringRejected<PluginMcpServer>(issues);
    }
    return PluginResourceAuthoringAccepted<PluginMcpServer>(
      PluginMcpServer(
        name: resource.name,
        transport: McpTransport.http,
        url: trimmedUrl,
        headers: normalizedHeaders,
      ),
    );
  }

  PluginResourceAuthoringResolution<PluginMcpServer> _resolveStdioMcp(
    PluginCreationResourceName resource,
    PluginTarget target,
    PluginMcpAuthoringAnswers answers,
  ) {
    final issues = <PluginResourceValidationIssue>[];
    _addCrossTransportIssue(
      issues,
      resource.name,
      label: pluginMcpUrlLabel(resource.name),
      present: _hasScalar(answers.url),
      message: 'A stdio MCP server cannot carry an HTTP URL.',
    );
    _addCrossTransportIssue(
      issues,
      resource.name,
      label: pluginMcpHeadersLabel(resource.name),
      present: _hasKeyValueContent(answers.headers),
      message: 'A stdio MCP server cannot carry HTTP headers.',
    );

    final command = answers.command?.trim() ?? '';
    _addStdioCommandIssues(
      issues,
      label: pluginMcpCommandLabel(resource.name),
      command: command,
    );

    final args = parseNewlineList(answers.args).entries;
    final env = _validateKeyValues(
      answers.env,
      label: pluginMcpEnvLabel(resource.name),
      issues: issues,
      headerNames: false,
      caseSensitiveKeys: true,
      noun: 'environment',
    );
    _addReservedPortableEnvIssue(
      issues,
      label: pluginMcpEnvLabel(resource.name),
      target: target,
      envKeys: env.keys,
    );

    final cwd = answers.cwd?.trim() ?? '';
    _addStdioCwdIssues(
      issues,
      label: pluginMcpCwdLabel(resource.name),
      target: target,
      cwd: cwd,
    );

    if (issues.isNotEmpty) {
      return PluginResourceAuthoringRejected<PluginMcpServer>(issues);
    }
    return PluginResourceAuthoringAccepted<PluginMcpServer>(
      PluginMcpServer(
        name: resource.name,
        transport: McpTransport.stdio,
        command: command,
        args: args,
        env: env,
        cwd: cwd.isEmpty ? null : cwd,
      ),
    );
  }

  PluginResourceAuthoringResolution<PluginMcpServer> _resolveHttpMcp(
    PluginCreationResourceName resource,
    PluginMcpAuthoringAnswers answers,
  ) {
    final issues = <PluginResourceValidationIssue>[];
    _addCrossTransportIssue(
      issues,
      resource.name,
      label: pluginMcpCommandLabel(resource.name),
      present: _hasScalar(answers.command),
      message: 'An HTTP MCP server cannot carry a stdio command.',
    );
    _addCrossTransportIssue(
      issues,
      resource.name,
      label: pluginMcpArgsLabel(resource.name),
      present: !parseNewlineList(answers.args).isBlank,
      message: 'An HTTP MCP server cannot carry stdio args.',
    );
    _addCrossTransportIssue(
      issues,
      resource.name,
      label: pluginMcpEnvLabel(resource.name),
      present: _hasKeyValueContent(answers.env),
      message: 'An HTTP MCP server cannot carry stdio environment entries.',
    );
    _addCrossTransportIssue(
      issues,
      resource.name,
      label: pluginMcpCwdLabel(resource.name),
      present: _hasScalar(answers.cwd),
      message: 'An HTTP MCP server cannot carry a stdio working directory.',
    );

    final url = answers.url?.trim() ?? '';
    _addHttpUrlIssues(
      issues,
      label: pluginMcpUrlLabel(resource.name),
      url: url,
    );

    final headers = _validateKeyValues(
      answers.headers,
      label: pluginMcpHeadersLabel(resource.name),
      issues: issues,
      headerNames: true,
      caseSensitiveKeys: false,
      noun: 'header',
    );
    if (issues.isNotEmpty) {
      return PluginResourceAuthoringRejected<PluginMcpServer>(issues);
    }
    return PluginResourceAuthoringAccepted<PluginMcpServer>(
      PluginMcpServer(
        name: resource.name,
        transport: McpTransport.http,
        url: url,
        headers: headers,
      ),
    );
  }

  void _addStdioCommandIssues(
    List<PluginResourceValidationIssue> issues, {
    required String label,
    required String command,
  }) {
    if (command.isEmpty) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'required-command',
          message: 'The stdio command must not be blank.',
        ),
      );
    } else if (!_isValidMcpCommand(command)) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'invalid-command',
          message:
              'The stdio command must be a bare executable name or a safe ./ package-relative path.',
        ),
      );
    }
  }

  void _addReservedPortableEnvIssue(
    List<PluginResourceValidationIssue> issues, {
    required String label,
    required PluginTarget target,
    required Iterable<String> envKeys,
  }) {
    if (target == PluginTarget.portable &&
        envKeys.any((key) => key == 'PLUGIN_ROOT' || key == 'PLUGIN_DATA')) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'reserved-environment-key',
          message:
              'The generic target reserves PLUGIN_ROOT and PLUGIN_DATA; '
              'MCP environment entries must not override them.',
        ),
      );
    }
  }

  /// Adds stdio `cwd` issues. An empty (blank) cwd means the field was
  /// omitted, matching the interactive form contract.
  void _addStdioCwdIssues(
    List<PluginResourceValidationIssue> issues, {
    required String label,
    required PluginTarget target,
    required String cwd,
  }) {
    if (cwd.isEmpty) return;
    if (target == PluginTarget.claude) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'unsupported-cwd',
          message:
              'The claude target cannot express a stdio working directory.',
        ),
      );
    } else if (target == PluginTarget.portable &&
        !_isValidPortableCwd(cwd)) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'invalid-cwd',
          message:
              'The generic target cwd must stay inside ./, '
              r'${PLUGIN_ROOT}, or ${PLUGIN_DATA}.',
        ),
      );
    }
  }

  void _addHttpUrlIssues(
    List<PluginResourceValidationIssue> issues, {
    required String label,
    required String url,
  }) {
    if (url.isEmpty) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'required-url',
          message: 'The streamable HTTP URL must not be blank.',
        ),
      );
      return;
    }
    final error = mcpHttpEndpointError(url);
    if (error != null) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'invalid-url',
          message: error,
        ),
      );
    }
  }

  static bool _hasScalar(String? value) =>
      value != null && value.trim().isNotEmpty;

  static bool _hasKeyValueContent(String? value) =>
      value != null && !parseNewlineKeyValueList(value).isBlank;

  void _addCrossTransportIssue(
    List<PluginResourceValidationIssue> issues,
    String resourceName, {
    required String label,
    required bool present,
    required String message,
  }) {
    if (!present) return;
    issues.add(
      PluginResourceValidationIssue(
        label: label,
        code: 'cross-transport-field',
        message: message,
      ),
    );
  }

  /// Whether [cwd] is rooted at the portable package root/data placeholders
  /// (or `./`) and remains inside that root after `.`/`..` normalization.
  static bool _isValidPortableCwd(String cwd) {
    const rootPlaceholder = r'${PLUGIN_ROOT}';
    const dataPlaceholder = r'${PLUGIN_DATA}';
    final String? relative;
    if (cwd == './') {
      relative = '';
    } else if (cwd.startsWith('./')) {
      relative = cwd.substring(2);
    } else if (cwd == rootPlaceholder || cwd == dataPlaceholder) {
      relative = '';
    } else if (cwd.startsWith('$rootPlaceholder/')) {
      relative = cwd.substring(rootPlaceholder.length + 1);
    } else if (cwd.startsWith('$dataPlaceholder/')) {
      relative = cwd.substring(dataPlaceholder.length + 1);
    } else {
      relative = null;
    }
    if (relative == null) return false;
    if (relative.isEmpty) return true;

    var depth = 0;
    final segments = relative.split('/');
    for (var index = 0; index < segments.length; index++) {
      final segment = segments[index];
      if (segment.isEmpty) {
        // A trailing slash is a harmless spelling of the same directory;
        // doubled or leading separators are not valid portable spellings.
        if (index == segments.length - 1 && segments.length > 1) continue;
        return false;
      }
      if (segment == '.') continue;
      if (segment == '..') {
        if (depth == 0) return false;
        depth--;
        continue;
      }
      if (!isSafePluginPackagePathSegment(segment)) return false;
      depth++;
    }
    return true;
  }

  static bool _isValidMcpCommand(String command) {
    if (command.contains('\n') || command.contains('\r')) return false;
    if (command.startsWith('/') ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(command)) {
      return false;
    }
    if (!command.contains('/') && !command.contains(r'\')) {
      // A bare command names one executable, not a shell fragment. Whitespace
      // and package-path-unsafe characters therefore make it invalid.
      return !RegExp(r'\s').hasMatch(command) &&
          isSafePluginPackagePathSegment(command);
    }
    if (!command.startsWith('./')) return false;
    final relative = command.substring(2);
    return relative.isNotEmpty && isSafePluginPackagePath(relative);
  }

  static bool _isCredentialLikeKey(String key) {
    // Follow the existing normalized MCP credential vocabulary, but apply it
    // token-wise as well as to the whole normalized key. This catches ordinary
    // environment/header spellings such as AWS_SECRET_ACCESS_KEY without
    // treating noncredential lookalikes such as TOKENIZER_PARALLELISM as
    // secrets. Values themselves are never inspected.
    const sensitiveVocabulary = <String>{
      'oauth',
      'auth',
      'token',
      'bearer',
      'bearertoken',
      'clientsecret',
      'clientid',
      'clientkey',
      'password',
      'secret',
      'apikey',
      'authorization',
      'credential',
      'credentials',
      'accesstoken',
      'refreshtoken',
      'privatekey',
    };
    final normalized = key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (sensitiveVocabulary.contains(normalized)) return true;

    final camelSeparated = key.replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (match) => '${match[1]} ${match[2]}',
    );
    final tokens = <String>[
      for (final token in camelSeparated.toLowerCase().split(
        RegExp(r'[^a-z0-9]+'),
      ))
        if (token.isNotEmpty) token,
    ];
    for (var index = 0; index < tokens.length; index++) {
      if (sensitiveVocabulary.contains(tokens[index])) return true;
      if (index + 1 < tokens.length &&
          sensitiveVocabulary.contains(tokens[index] + tokens[index + 1])) {
        return true;
      }
    }
    return false;
  }

  Map<String, String> _validateKeyValues(
    String? source, {
    required String label,
    required List<PluginResourceValidationIssue> issues,
    required bool headerNames,
    required bool caseSensitiveKeys,
    required String noun,
  }) {
    final parsed = parseNewlineKeyValueList(source);
    for (final error in parsed.errors) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'invalid-key-value-entry',
          message: 'Line ${error.lineNumber}: ${error.message}',
        ),
      );
    }

    final seen = <String>{};
    final duplicates = <String>[];
    final credentialKeys = <String>[];
    final invalidHeaderNames = <String>[];
    final values = <String, String>{};
    for (final entry in parsed.entries) {
      final duplicateKey = caseSensitiveKeys
          ? entry.key
          : entry.key.toLowerCase();
      if (!seen.add(duplicateKey) && !duplicates.contains(entry.key)) {
        duplicates.add(entry.key);
      }
      if (_isCredentialLikeKey(entry.key) &&
          !credentialKeys.contains(entry.key)) {
        credentialKeys.add(entry.key);
      }
      if (headerNames && !isValidHttpFieldName(entry.key)) {
        invalidHeaderNames.add(entry.key);
      }
      values.putIfAbsent(entry.key, () => entry.value);
    }
    _addKeyValueMapIssues(
      issues,
      label: label,
      noun: noun,
      caseSensitiveKeys: caseSensitiveKeys,
      duplicates: duplicates,
      credentialKeys: credentialKeys,
      invalidHeaderNames: invalidHeaderNames,
    );
    return values;
  }

  /// Validates one structured key/value map the same way the newline-list
  /// form does — edge-trimmed keys and values, duplicate detection on the
  /// trimmed (and case-folded for headers) key — and returns the normalized
  /// map to store. The normalized map is only consumed when no issues were
  /// recorded, so post-trim key collisions always surface as duplicates.
  Map<String, String> _validateStructuredMap(
    Map<String, String> map, {
    required String label,
    required List<PluginResourceValidationIssue> issues,
    required bool headerNames,
    required bool caseSensitiveKeys,
    required String noun,
  }) {
    final normalized = <String, String>{};
    final seen = <String>{};
    final duplicates = <String>[];
    final credentialKeys = <String>[];
    final invalidHeaderNames = <String>[];
    for (final entry in map.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) {
        issues.add(
          PluginResourceValidationIssue(
            label: label,
            code: 'invalid-key-value-entry',
            message: 'The $noun key must not be blank.',
          ),
        );
        continue;
      }
      final duplicateKey = caseSensitiveKeys ? key : key.toLowerCase();
      if (!seen.add(duplicateKey) && !duplicates.contains(key)) {
        duplicates.add(key);
      }
      if (_isCredentialLikeKey(key) && !credentialKeys.contains(key)) {
        credentialKeys.add(key);
      }
      if (headerNames && !isValidHttpFieldName(key)) {
        invalidHeaderNames.add(key);
      }
      normalized.putIfAbsent(key, () => entry.value.trim());
    }
    _addKeyValueMapIssues(
      issues,
      label: label,
      noun: noun,
      caseSensitiveKeys: caseSensitiveKeys,
      duplicates: duplicates,
      credentialKeys: credentialKeys,
      invalidHeaderNames: invalidHeaderNames,
    );
    return normalized;
  }

  void _addKeyValueMapIssues(
    List<PluginResourceValidationIssue> issues, {
    required String label,
    required String noun,
    required bool caseSensitiveKeys,
    required List<String> duplicates,
    required List<String> credentialKeys,
    required List<String> invalidHeaderNames,
  }) {
    if (duplicates.isNotEmpty) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'duplicate-key',
          message:
              'The $noun key "${duplicates.first}" is declared twice${caseSensitiveKeys ? '' : ' (case-insensitively)'}.',
        ),
      );
    }
    if (credentialKeys.isNotEmpty) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'credential-like-key',
          message:
              'Credential-like $noun keys such as "${credentialKeys.first}" are not allowed in a plugin package.',
        ),
      );
    }
    if (invalidHeaderNames.isNotEmpty) {
      issues.add(
        PluginResourceValidationIssue(
          label: label,
          code: 'invalid-header-name',
          message:
              'The header name "${invalidHeaderNames.first}" is not a valid HTTP field name.',
        ),
      );
    }
  }

  /// Whether a copied file basename is creatable across supported desktop
  /// filesystems. The shared path rule handles separators and reserved
  /// characters; Windows additionally reserves device basenames (including
  /// before an extension) and trailing spaces or dots.
  static bool _isSafeSupportingFileBasename(String basename) {
    if (!isSafePluginPackagePathSegment(basename)) return false;
    if (basename.endsWith(' ') || basename.endsWith('.')) return false;
    final deviceStem = basename.split('.').first.toUpperCase();
    return !<String>{
      'CON',
      'PRN',
      'AUX',
      'NUL',
      for (var index = 1; index <= 9; index++) 'COM$index',
      for (var index = 1; index <= 9; index++) 'LPT$index',
    }.contains(deviceStem);
  }

  ({String code, String message})? _bodyError(String body, List<int> bytes) {
    if (body.trim().isEmpty) {
      return (
        code: 'blank-instruction-body',
        message: 'The instruction body must not be blank.',
      );
    }
    // `String.runes` yields supplementary code points for valid surrogate
    // pairs, so a rune inside the surrogate range is necessarily unpaired
    // and cannot be encoded as UTF-8.
    if (body.runes.any((rune) => rune >= 0xD800 && rune <= 0xDFFF)) {
      return (
        code: 'invalid-instruction-body',
        message: 'The instruction body must be valid Unicode text.',
      );
    }
    if (bytes.length > maxInstructionBodyBytes) {
      return (
        code: 'instruction-body-over-limit',
        message: 'The instruction body exceeds the size limit.',
      );
    }
    return null;
  }

  _SkillFileAdmission _admitSkillFiles(
    String resourceName,
    PluginSkillAuthoringAnswers answers,
  ) {
    final issues = <PluginResourceValidationIssue>[];
    var aggregateBytes = 0;

    List<PluginSkillFile> admitKind(
      List<String> paths,
      String label,
      String kindNoun,
    ) {
      final files = <PluginSkillFile>[];
      final destinationBasenames = <String>{};
      for (final path in paths) {
        // File picker values are structured paths, not free-form scalar text;
        // preserve them exactly rather than trimming a meaningful leading or
        // trailing filename character away.
        if (path.isEmpty) continue;
        final basename = fileSystem.path.basename(path);
        if (!_isSafeSupportingFileBasename(basename)) {
          issues.add(
            PluginResourceValidationIssue(
              label: label,
              code: 'unsafe-file-basename',
              message:
                  'The $kindNoun file "$path" does not have a safe destination basename.',
            ),
          );
          continue;
        }
        // Destination basenames are path-derived. Rejecting case-insensitive
        // collisions keeps copied packages creatable on case-insensitive
        // filesystems even when the authoring host is case-sensitive.
        if (!destinationBasenames.add(basename.toLowerCase())) {
          issues.add(
            PluginResourceValidationIssue(
              label: label,
              code: 'duplicate-file-basename',
              message:
                  'The destination basename "$basename" is selected twice for $kindNoun files.',
            ),
          );
          continue;
        }

        final type = fileSystem.typeSync(path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          issues.add(
            PluginResourceValidationIssue(
              label: label,
              code: 'file-not-found',
              message: 'The $kindNoun file "$path" does not exist.',
            ),
          );
          continue;
        }
        if (type == FileSystemEntityType.link) {
          issues.add(
            PluginResourceValidationIssue(
              label: label,
              code: 'linked-file',
              message: 'The $kindNoun file "$path" is a link.',
            ),
          );
          continue;
        }
        if (type != FileSystemEntityType.file) {
          issues.add(
            PluginResourceValidationIssue(
              label: label,
              code: 'not-regular-file',
              message: 'The $kindNoun file "$path" is not a regular file.',
            ),
          );
          continue;
        }

        final file = fileSystem.file(path);
        final int length;
        final List<int> bytes;
        try {
          length = file.lengthSync();
          if (length > maxFileBytes) {
            issues.add(
              PluginResourceValidationIssue(
                label: label,
                code: 'file-over-budget',
                message:
                    'The $kindNoun file "$path" exceeds the per-file copy budget.',
              ),
            );
            continue;
          }
          bytes = file.readAsBytesSync();
          // Length is only a pre-read guard against unbounded allocation. The
          // exact bytes are checked as well so a changing file cannot race
          // past either budget.
          if (bytes.length > maxFileBytes) {
            issues.add(
              PluginResourceValidationIssue(
                label: label,
                code: 'file-over-budget',
                message:
                    'The $kindNoun file "$path" exceeds the per-file copy budget.',
              ),
            );
            continue;
          }
          aggregateBytes += bytes.length;
          if (aggregateBytes > maxAggregateBytes) {
            issues.add(
              PluginResourceValidationIssue(
                label: label,
                code: 'aggregate-file-over-budget',
                message: 'The selected supporting files exceed the aggregate copy budget.',
              ),
            );
            continue;
          }
        } on FileSystemException catch (error) {
          issues.add(
            PluginResourceValidationIssue(
              label: label,
              code: 'unreadable-file',
              message:
                  'The $kindNoun file "$path" could not be read: ${error.message}',
            ),
          );
          continue;
        }
        files.add(PluginSkillFile(basename: basename, bytes: bytes));
      }
      return files;
    }

    final scripts = admitKind(
      answers.scriptFilePaths,
      pluginSkillScriptsLabel(resourceName),
      'script',
    );
    final references = admitKind(
      answers.referenceFilePaths,
      pluginSkillReferencesLabel(resourceName),
      'reference',
    );
    final assets = admitKind(
      answers.assetFilePaths,
      pluginSkillAssetsLabel(resourceName),
      'asset',
    );
    return _SkillFileAdmission(
      scriptFiles: scripts,
      referenceFiles: references,
      assetFiles: assets,
      issues: issues,
    );
  }
}

final class _SkillFileAdmission {
  const _SkillFileAdmission({
    required this.scriptFiles,
    required this.referenceFiles,
    required this.assetFiles,
    required this.issues,
  });

  final List<PluginSkillFile> scriptFiles;
  final List<PluginSkillFile> referenceFiles;
  final List<PluginSkillFile> assetFiles;
  final List<PluginResourceValidationIssue> issues;
}
