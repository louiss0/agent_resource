import 'dart:convert';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:logsmith/logsmith.dart';

import 'diagnostic_executor.dart';
import 'lifecycle.dart' show LifecycleOutputFormat;
import 'src/diagnostics/app_diagnostics.dart';
import 'src/manual_docs.dart';
import 'src/lifecycle/lifecycle_models.dart';
import 'src/lifecycle/lifecycle_validation.dart' show terminalSafe;
import 'src/plugin/plugin_package_detection.dart';
import 'src/plugin/plugin_package_report.dart';
import 'src/plugin/plugin_package_validator.dart';
import 'src/plugin/plugin_target.dart';

final _packageDirectory = NormalPositional(
  'package-directory',
  description: 'The plugin package root directory to validate.',
);
final _targetOption = ChoiceOption<PluginTarget>(
  'target',
  choices: PluginTarget.values,
  description: 'The package shape to validate against; detected when omitted.',
);
final _formatOption = ChoiceOption.withDefault(
  'format',
  choices: LifecycleOutputFormat.values,
  defaultValue: LifecycleOutputFormat.text,
);

/// The read-only `plugin validate` command.
///
/// Validates one plugin package directory against one target shape and
/// reports the static-shape verdict: manifest location, `$schema`, field
/// set, name constraint, Skills tree and frontmatter, the target's MCP
/// file, path safety and containment. Harness-exclusive content is
/// inventoried as not assessed, never an error and never silently
/// validated.
///
/// The verdict makes no runtime, loading, invocation or compatibility
/// claim about any harness, and nothing is executed or probed. The
/// command writes nothing, inside or outside the package.
///
/// Exit status: 0 for an intact package (advisory warnings may still be
/// listed), 2 for a package with error diagnostics — the full rendered
/// report travels on stderr inside the exception — 1 for usage failures
/// (malformed invocation, blank/missing/ineligible root, ambiguous or
/// undetectable target), and 4 for pre-mutation refusals.
final class PluginValidateCommand extends AppCommand {
  PluginValidateCommand({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    super.recordVerbosity,
    AppDiagnostics? diagnostics,
  }) : _fileSystem = fileSystem,
       _validator = PluginPackageValidator(fileSystem: fileSystem),
       _diagnostics = diagnostics ?? AppDiagnostics.sharedSilent,
       super(
         mandatoryPositionals: [_packageDirectory],
         options: [_targetOption, _formatOption],
         longDescription: '''
Check one plugin package directory against the shape of its target format.

The positional is the package root: the directory carrying the manifest
marker of its format. When --target is omitted the target is detected
from the package markers; an ambiguous or undetectable package is a
usage refusal naming --target.

Validation is read-only and enumerates every problem it finds: exit
status 0 means intact, 2 means invalid, 1 means the invocation itself
was malformed or could not select a target. Content owned exclusively by
one harness is reported as not assessed rather than silently validated.
Validation is a static shape check: it makes no runtime, loading, or
compatibility claim about any harness.''',
         examples: const [
           DocumentationExample(
             literal: 'agent_resource plugin validate ./demo',
             description: 'Validate a plugin package using target detection.',
           ),
           DocumentationExample(
             literal:
                 'agent_resource plugin validate ./demo --target generic '
                 '--format json',
             description: 'Validate against generic target and emit JSON.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status4Refused(),
         ],
         seeAlso: [
           ManualDocs.pluginRef,
           ManualDocs.commandRef(['plugin']),
           ManualDocs.commandRef(['plugin', 'scaffold']),
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.outputContract(
             'Text mode prints the validation verdict and diagnostics. JSON '
             'mode (`--format json`) emits the versioned envelope (`command`, '
             '`outcome` of `valid` or `invalid`, `data`, and `diagnostics`). '
             '`data` includes the report fields plus `targetSource` '
             '(`detected` or `selected`); `diagnostics` includes '
             '`STATIC_SHAPE_ONLY` and ordered findings, or an empty error list '
             'when the package is intact.',
           ),
         ],
       );

  final fslib.FileSystem _fileSystem;
  final PluginPackageValidator _validator;
  final AppDiagnostics _diagnostics;

  @override
  String get name => 'validate';

  @override
  String get shortDescription =>
      'Validate one plugin package directory against a target shape.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    final clock = Stopwatch()..start();
    _diagnostics.info(
      'plugin validation started',
      attrs: const <String, Object?>{'event': 'plugin.validation.started'},
    );
    try {
      final output = _run(valueOf, args);
      _diagnostics.success(
        'plugin validation completed',
        attrs: <String, Object?>{
          'event': 'plugin.validation.completed',
          'valid': true,
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
      return output;
    } on MambaException catch (error) {
      _diagnostics.warning(
        'plugin validation refused',
        attrs: <String, Object?>{
          'event': 'plugin.validation.refused',
          'failure_category': error.exitCode == 2
              ? 'invalid_package'
              : 'invalid_input',
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
      rethrow;
    } on Exception {
      _diagnostics.failure(
        'plugin validation failed',
        attrs: <String, Object?>{
          'event': 'plugin.validation.failed',
          'failure_category': 'operational',
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
      rethrow;
    }
  }

  String _run(ValueOf valueOf, List<String> args) {
    final root = valueOf(_packageDirectory);
    if (root.trim().isEmpty) {
      throw MambaException(
        'The plugin package directory must not be blank.',
        exitCode: 1,
      );
    }
    final status = pluginPackageRootStatus(root, fileSystem: _fileSystem);
    if (status != PluginPackageRootStatus.eligible) {
      throw MambaException(_ineligibleRootMessage(root, status), exitCode: 1);
    }

    final explicitTarget = valueOf(_targetOption);
    final PluginTarget target;
    final bool detected;
    if (explicitTarget != null) {
      target = explicitTarget;
      detected = false;
    } else {
      final detection = detectPluginPackageTarget(
        root,
        fileSystem: _fileSystem,
      );
      switch (detection.kind) {
        case PluginTargetDetectionKind.detected:
          target = detection.target!;
          detected = true;
        case PluginTargetDetectionKind.ambiguous:
          throw MambaException(
            'The package carries markers for more than one target; '
            'pass --target to select generic, claude, or antigravity.',
            exitCode: 1,
          );
        case PluginTargetDetectionKind.undetected:
          throw MambaException(
            'The package target could not be detected from its markers; '
            'pass --target to select generic, claude, or antigravity.',
            exitCode: 1,
          );
      }
    }

    final report = _validator.validate(root, target);
    final rendered = switch (valueOf(_formatOption)) {
      LifecycleOutputFormat.json => jsonEncode(_envelope(report, detected)),
      LifecycleOutputFormat.text => _renderText(report, detected),
    };
    if (!report.valid) {
      // The rendered report is the failure payload: it travels on stderr
      // inside the exception so stdout stays clean.
      throw MambaException(rendered, exitCode: 2);
    }
    return rendered;
  }

  static String _ineligibleRootMessage(
    String root,
    PluginPackageRootStatus status,
  ) => switch (status) {
    PluginPackageRootStatus.missing =>
      'The plugin package directory does not exist: $root',
    PluginPackageRootStatus.notDirectory =>
      'The plugin package path is not a directory: $root',
    PluginPackageRootStatus.linked =>
      'The plugin package root must be a real directory, not a link: $root',
    PluginPackageRootStatus.noMarker =>
      'The directory carries no plugin package marker '
          '(.claude-plugin/, plugin.json, or .antigravity-plugin/plugin.json): '
          '$root',
    PluginPackageRootStatus.eligible => throw StateError(
      'An eligible root is never an ineligible refusal.',
    ),
  };

  /// The versioned success/failure envelope: the report payload under
  /// `data`, plus one info diagnostic recording that the verdict is a
  /// static-shape check only.
  static Map<String, Object?> _envelope(
    PluginPackageReport report,
    bool detected,
  ) => LifecycleResult(
    command: 'plugin validate',
    outcome: report.valid ? 'valid' : 'invalid',
    data: <String, Object?>{
      ...report.toJson(),
      'targetSource': detected ? 'detected' : 'selected',
    },
    diagnostics: const <Map<String, Object?>>[
      <String, Object?>{
        'code': 'STATIC_SHAPE_ONLY',
        'severity': 'info',
        'message':
            'The verdict is a static-shape check of the documented '
            'package contract; nothing was executed or probed, and no '
            'runtime, loading, invocation or compatibility claim is made.',
      },
    ],
  ).envelope();

  /// The text verdict: root, target, manifest name, component inventory
  /// counts, the not-assessed inventory, and every diagnostic with its
  /// code and package-relative path.
  static String _renderText(PluginPackageReport report, bool detected) {
    final manifestPath = PluginTargetDescriptor.of(report.target).manifestPath;
    final buffer = StringBuffer()
      ..writeln('plugin validate: ${report.valid ? 'valid' : 'invalid'}')
      ..writeln('  root: ${terminalSafe(report.root)}')
      ..writeln(
        '  target: ${report.target.spelling}${detected ? ' (detected)' : ''}',
      )
      ..writeln('  manifestName: ${report.manifestName ?? '(none)'}')
      ..writeln('  skills: ${report.skills.length}')
      ..writeln('  agents: ${report.agents.length}')
      ..writeln('  mcpState: ${report.mcpState.name}')
      ..writeln('  mcpServers: ${report.mcpServerNames.length}')
      ..writeln('  notAssessed: ${report.notAssessed.length}');
    for (final skill in report.skills) {
      buffer.writeln('    - ${terminalSafe(skill.path)}');
    }
    for (final agent in report.agents) {
      buffer.writeln('    - ${terminalSafe(agent.path)}');
    }
    for (final name in report.mcpServerNames) {
      buffer.writeln('    - ${terminalSafe(name)}');
    }
    for (final entry in report.notAssessed) {
      buffer.writeln('    - ${terminalSafe(entry.path)}');
    }
    if (report.diagnostics.isEmpty) {
      buffer.writeln('  diagnostics: none');
    } else {
      buffer.writeln('  diagnostics:');
      for (final diagnostic in report.diagnostics) {
        // A null field marks a manifest-level finding; the manifest path
        // is its package-relative location.
        final path = diagnostic.field ?? manifestPath;
        buffer.writeln(
          '    [${diagnostic.severity.name}] ${diagnostic.code} '
          '${terminalSafe(path)}: ${terminalSafe(diagnostic.message)}',
        );
      }
    }
    return buffer.toString();
  }
}
