import 'dart:io' show stdout;

import 'package:nocterm/nocterm.dart';
import 'package:noctua/noctua.dart';

import '../../authoring/authoring_inputs.dart';
import '../../services/lifecycle_state_service.dart';
import '../../services/plugin_body_collection_service.dart';
import 'noctua_form_session_adapter.dart';

/// The stable label of the re-edit confirmation field.
const String pluginReeditConfirmLabel = 'Reopen the editor';

/// The interaction seam that collects fresh Skill and Agent bodies through
/// the protected editor handoff.
///
/// This is composition-layer code: it owns everything the UI-independent
/// [PluginBodyCollectionService] must never know — the resource-specific
/// guidance printed in the terminal before the launch, the re-edit
/// confirmation as a small Noctua `SingleForm`, and the notice that names
/// the protected draft of a discarded resource.
///
/// Terminal handoff discipline: the editor episode runs entirely outside any
/// Nocterm application. A Noctua form session always shuts the TUI down
/// before it returns, so the guidance output, the editor launch and the
/// re-edit confirmation never interleave with form rendering. The re-edit
/// confirmation itself is one small form episode that ends before the
/// editor is reopened.
final class PluginEditorHandoff {
  PluginEditorHandoff({
    required this._service,
    NoctuaFormSessionAdapter? forms,
    void Function(String line)? write,
    this._reeditConfirmation,
  }) : _forms = forms ?? NoctuaFormSessionAdapter(),
       _write = write ?? stdout.writeln;

  final PluginBodyCollectionService _service;
  final NoctuaFormSessionAdapter _forms;
  final void Function(String line) _write;
  final PluginReeditConfirmation? _reeditConfirmation;

  /// Collects the body of one fresh Skill or Agent.
  ///
  /// The resource-specific guidance is printed as ordinary terminal output
  /// before the editor launch. The working file itself is empty, so the
  /// guidance can never become package content. Callers invoke this at a
  /// resource boundary, outside any active form session.
  Future<PluginBodyOutcome> collectBody(
    LifecycleOptions options, {
    required PluginBodyResourceKind kind,
    required String name,
    required AuthoringProfile profile,
    String? editorChoice,
    PluginBodyValidator? validateBody,
  }) async {
    for (final line in guidanceFor(kind: kind, name: name)) {
      _write(line);
    }
    final outcome = await _service.collectBody(
      options,
      kind: kind,
      name: name,
      profile: profile,
      editorChoice: editorChoice,
      validateBody: validateBody,
      confirmReedit: _reeditConfirmation ?? confirmReeditWithForm,
    );
    if (outcome is PluginBodyDiscarded) {
      _write(
        'The $name ${kind.name} was discarded; only this resource is '
        'affected.',
      );
      _write(
        'Its protected draft is retained for recovery: '
        '${outcome.draftId} at ${outcome.draftPath}',
      );
    }
    return outcome;
  }

  /// The resource-specific guidance printed before the editor launch.
  ///
  /// The guidance lives outside the working file by design: the editor opens
  /// an empty file and template text can never accidentally become package
  /// content.
  List<String> guidanceFor({
    required PluginBodyResourceKind kind,
    required String name,
  }) {
    return <String>[
      'Authoring the body of the $name ${kind.name}.',
      'The editor opens an empty file: write only the Markdown instructions '
          'of the ${kind.name}.',
      'This guidance is never part of the file; nothing you read here '
          'becomes package content.',
      'Save the file and close the editor when the body is finished.',
    ];
  }

  /// Builds the small re-edit confirmation form for one invalid body.
  ///
  /// The form explains the problem in fixed text and asks whether the editor
  /// should be reopened. The confirmation defaults to yes.
  SingleForm buildReeditForm(
    PluginBodyProblem problem,
    SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  ) {
    return SingleForm(
      onSuccess: onSuccess,
      submitLabel: 'Continue',
      children: <Component>[
        FormNote('The edited body is invalid:', label: 'Body problem'),
        FormNote(problem.message),
        ConfirmField(
          label: pluginReeditConfirmLabel,
          initialValue: YesNo.yes.name,
        ),
      ],
    );
  }

  /// Interprets the fixed submission of the re-edit confirmation form.
  static bool interpretReeditSubmission(Map<String, Object?> submission) {
    return submission[pluginReeditConfirmLabel] == YesNo.yes.name;
  }

  /// Asks whether the editor should be reopened for one invalid body.
  ///
  /// The problem is first explained as ordinary terminal output — the editor
  /// episode has ended, so the output cannot interleave with anything — and
  /// the decision itself is one small Noctua `SingleForm` whose default is
  /// yes. A cancelled or incomplete confirmation declines the re-edit: only
  /// the in-progress resource is discarded, never the whole plugin session.
  Future<bool> confirmReeditWithForm(PluginBodyProblem problem) async {
    _write('The edited body is invalid: ${problem.message}');
    final result = await _forms.runPaginatedForm<bool>(
      buildForm: (onSuccess) => buildReeditForm(problem, onSuccess),
      interpret: interpretReeditSubmission,
    );
    return result.isComplete && result.value == true;
  }
}
