import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../authoring/authoring_inputs.dart';
import 'editor_interaction_service.dart';
import 'instruction_draft_service.dart';
import 'lifecycle_state_service.dart';

/// The plugin resource kinds whose bodies are authored through the editor.
enum PluginBodyResourceKind { skill, agent }

/// The edited body of one completed editing session, before validation.
final class PluginBodyCandidate {
  const PluginBodyCandidate({required this.text, required this.byteLength});

  /// The exact edited text. No trimming or newline normalization is applied.
  final String text;

  /// The exact UTF-8 byte length of the edited body.
  final int byteLength;
}

/// Validates one completed body.
///
/// Returns null when the body is acceptable and a human-readable problem
/// otherwise. Validation is application-owned: later resource forms supply
/// their own rules through this seam.
typedef PluginBodyValidator = String? Function(PluginBodyCandidate candidate);

/// The explanation of one invalid completed body.
final class PluginBodyProblem {
  const PluginBodyProblem({
    required this.draftId,
    required this.path,
    required this.message,
  });

  /// The protected draft that holds the invalid body.
  final String draftId;

  /// The editable working copy inside the protected draft storage.
  final String path;

  /// The human-readable explanation of the problem.
  final String message;
}

/// Asks the operator whether the editor should be reopened for one invalid
/// body. A true answer reopens the editor; a false answer discards only the
/// in-progress resource.
typedef PluginReeditConfirmation =
    Future<bool> Function(PluginBodyProblem problem);

/// The outcome of collecting one resource body through the editor.
sealed class PluginBodyOutcome {
  const PluginBodyOutcome({required this.draftId, required this.draftPath});

  /// The protected draft of the editing session.
  final String draftId;

  /// The protected storage directory of the draft.
  final String draftPath;
}

/// A body whose editing finished and whose validation succeeded.
final class PluginBodyCollected extends PluginBodyOutcome {
  const PluginBodyCollected({
    required super.draftId,
    required super.draftPath,
    required this.text,
    required this.byteLength,
    required this.sha256,
  });

  /// The exact edited body bytes as valid UTF-8 text.
  ///
  /// No trimming or newline normalization is ever applied.
  final String text;

  /// The exact UTF-8 byte length of the body.
  final int byteLength;

  /// The digest of the exact edited bytes.
  final String sha256;
}

/// A resource whose body was not collected.
///
/// The draft is retained in protected storage so the operator can recover
/// the work. A discard never cancels the surrounding plugin session.
final class PluginBodyDiscarded extends PluginBodyOutcome {
  const PluginBodyDiscarded({
    required super.draftId,
    required super.draftPath,
    required this.reason,
  });

  /// The human-readable reason the resource was discarded.
  final String reason;
}

/// One draft that could not be removed after a verified publication.
final class PluginDraftCleanupFailure {
  const PluginDraftCleanupFailure({required this.draftId, required this.reason});

  /// The retained draft.
  final String draftId;

  /// Why the cleanup failed.
  final String reason;
}

/// The report of cleaning the drafts of actually published resources.
///
/// A cleanup failure after a verified publication is publication success
/// plus a warning: the report carries the retained drafts instead of
/// throwing.
final class PluginDraftCleanupReport {
  const PluginDraftCleanupReport({
    required this.cleanedDraftIds,
    required this.failures,
  });

  /// The drafts that were removed.
  final List<String> cleanedDraftIds;

  /// The drafts that remain because their cleanup failed.
  final List<PluginDraftCleanupFailure> failures;

  /// Whether every published draft was cleaned.
  bool get success => failures.isEmpty;
}

/// Collects fresh Skill and Agent bodies through the protected
/// instruction-draft/editor machinery.
///
/// The service is the narrow seam the plugin resource forms and the later
/// publication wiring compose. It owns the empty working-file seed, the
/// editor session, the exactness of the edited bytes, the re-edit loop of an
/// invalid completed body, the discard of one in-progress resource and the
/// published-only draft cleanup. It never renders anything itself: the
/// interaction adapter owns guidance output and the re-edit confirmation.
interface class PluginBodyCollectionService {
  factory PluginBodyCollectionService({
    required InstructionDraftService drafts,
    EditorInteractionService? editor,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) => PluginBodyCollectionService._(
    drafts,
    editor ??
        EditorInteractionService(drafts: drafts, fileSystem: fileSystem),
  );

  PluginBodyCollectionService._(this._drafts, this._editor);

  final InstructionDraftService _drafts;
  final EditorInteractionService _editor;

  /// Collects the body of one fresh Skill or Agent.
  ///
  /// The editor opens an empty working file; resource-specific guidance must
  /// be printed by the caller before the launch so template text can never
  /// become package content. [editorChoice] participates in the existing
  /// editor-selection chain; when it is absent the environment/platform
  /// fallback applies.
  ///
  /// A completed body is validated by [validateBody]. An invalid body is
  /// explained and [confirmReedit] decides whether the editor is reopened.
  /// Declining the re-edit discards only this in-progress resource; the
  /// protected draft is retained and its identity and path are reported.
  Future<PluginBodyOutcome> collectBody(
    LifecycleOptions options, {
    required PluginBodyResourceKind kind,
    required String name,
    required AuthoringProfile profile,
    String? editorChoice,
    PluginBodyValidator? validateBody,
    PluginReeditConfirmation? confirmReedit,
  }) async {
    final inputs = parseAuthoringInputs(
      operation: AuthoringOperation.create,
      kind: switch (kind) {
        PluginBodyResourceKind.skill => AuthoringKind.skill,
        PluginBodyResourceKind.agent => AuthoringKind.agent,
      },
      profile: profile,
      scope: options.scope,
      fields: <String, Object?>{'name': name},
      allowDeferredBody: true,
    );
    // The editor-led seed is deliberately empty: guidance lives in the
    // terminal, never in the working file, so it cannot become content.
    final draft = await _drafts.prepare(
      options,
      inputs,
      body: const AuthoringBodySelection(kind: BodyInputKind.literal, text: ''),
    );
    final draftId = draft.draftId;
    final draftPath = draft.path;

    while (true) {
      final EditorEditOutcome outcome;
      try {
        outcome = await _editor.edit(options, draftId, editorChoice: editorChoice);
      } on MambaException catch (error) {
        // An edited working copy that is not valid UTF-8 or exceeds the
        // instruction-size boundary fails the protected read inside the
        // session. That is a body problem the operator can fix, not an
        // operational failure of the session.
        final bodyProblem = _bodyProblemOf(error);
        if (bodyProblem == null) rethrow;
        final decision = await _askReedit(
          confirmReedit,
          draftId,
          draftPath,
          bodyProblem,
        );
        if (decision) {
          // An unreadable working copy fails the pre-launch confirmation of
          // every later session, so the re-edit cannot reopen it in place.
          // The copy is set aside inside the protected storage — its bytes
          // are preserved for recovery — and the next session prepares a
          // fresh empty working copy from the immutable snapshot.
          await _drafts.setWorkingCopyAside(options, draftId);
          continue;
        }
        return PluginBodyDiscarded(
          draftId: draftId,
          draftPath: draftPath,
          reason: bodyProblem,
        );
      }

      switch (outcome) {
        case EditorEditCompleted(:final body, :final path):
          final candidate = PluginBodyCandidate(
            text: body.text,
            byteLength: body.byteLength,
          );
          final problem = validateBody?.call(candidate);
          if (problem == null) {
            return PluginBodyCollected(
              draftId: draftId,
              draftPath: draftPath,
              text: body.text,
              byteLength: body.byteLength,
              sha256: body.sha256,
            );
          }
          final decision = await _askReedit(
            confirmReedit,
            draftId,
            path,
            problem,
          );
          if (decision) continue;
          return PluginBodyDiscarded(
            draftId: draftId,
            draftPath: draftPath,
            reason: problem,
          );
        case EditorEditNotFinished(:final reason):
          return PluginBodyDiscarded(
            draftId: draftId,
            draftPath: draftPath,
            reason: reason,
          );
        case EditorEditBodyFile():
          return PluginBodyDiscarded(
            draftId: draftId,
            draftPath: draftPath,
            reason:
                'The editing session handed the working copy over as a body '
                'file; the resource was not completed in the editor.',
          );
        case EditorEditCancelled(:final reason):
          return PluginBodyDiscarded(
            draftId: draftId,
            draftPath: draftPath,
            reason: reason,
          );
      }
    }
  }

  /// Cleans only the drafts whose bodies actually became published resources.
  ///
  /// The caller invokes this after a verified publication with exactly the
  /// draft identities of the published resources. Discarded or unpublished
  /// drafts are never passed here, so they remain available for recovery.
  /// A cleanup failure is reported, never thrown: the publication is already
  /// verified, so the failure is success plus a warning naming the retained
  /// drafts.
  Future<PluginDraftCleanupReport> cleanupPublished(
    LifecycleOptions options,
    Iterable<String> draftIds,
  ) async {
    final cleaned = <String>[];
    final failures = <PluginDraftCleanupFailure>[];
    for (final draftId in draftIds) {
      final cleanup = await _drafts.cleanupOwned(options, draftId);
      if (cleanup.cleaned) {
        cleaned.add(draftId);
      } else {
        failures.add(
          PluginDraftCleanupFailure(
            draftId: draftId,
            reason: cleanup.reason ?? 'The draft cleanup failed.',
          ),
        );
      }
    }
    return PluginDraftCleanupReport(
      cleanedDraftIds: List<String>.unmodifiable(cleaned),
      failures: List<PluginDraftCleanupFailure>.unmodifiable(failures),
    );
  }

  Future<bool> _askReedit(
    PluginReeditConfirmation? confirmReedit,
    String draftId,
    String path,
    String problem,
  ) async {
    final ask = confirmReedit;
    if (ask == null) return false;
    try {
      return await ask(
        PluginBodyProblem(draftId: draftId, path: path, message: problem),
      );
    } on Exception {
      return false;
    }
  }

  /// Whether one session failure is an invalid-body problem the operator can
  /// fix in the editor: invalid UTF-8 bytes or an oversized body.
  String? _bodyProblemOf(MambaException error) {
    if (error.exitCode == 3) {
      return 'The edited body exceeds the instruction-size limit. ${error.message}';
    }
    if (error.exitCode == 2 && error.message.contains('UTF-8')) {
      return 'The edited body is not valid UTF-8. ${error.message}';
    }
    return null;
  }
}
