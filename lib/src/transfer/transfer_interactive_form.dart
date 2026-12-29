import 'package:nocterm/nocterm.dart'
    show Column, Component, CrossAxisAlignment;
import 'package:noctua/noctua.dart';

import '../plugin/interaction/noctua_form_session_adapter.dart';
import 'transfer_discovery.dart';
import 'transfer_orchestration_service.dart';

/// The terminal composition boundary for the Resource Transfer workflow.
///
/// The form owns only Noctua widgets and extracts the final partition. It does
/// not inspect or mutate the filesystem; the orchestration service receives
/// the resulting move requests and performs the reviewed preflight and commit.
final class TransferInteractiveForm {
  TransferInteractiveForm({NoctuaFormSessionAdapter? forms})
    : forms = forms ?? NoctuaFormSessionAdapter();

  final NoctuaFormSessionAdapter forms;

  Future<FormSessionResult<List<TransferMoveRequest>>> run(
    TransferInventory inventory,
  ) {
    final transferableInstructionNamespaces =
        <String, List<TransferOption<String>>>{};
    final mcpNamespaces = <String, List<TransferOption<String>>>{};
    for (final namespace in _listOrder(inventory)) {
      final kind = namespace.split('/').last;
      if (kind == 'mcp') {
        mcpNamespaces[namespace] = <TransferOption<String>>[];
      } else {
        transferableInstructionNamespaces[namespace] =
            <TransferOption<String>>[];
      }
    }
    for (final occurrence in inventory.occurrences) {
      final target = occurrence.kind.name == 'mcp'
          ? mcpNamespaces
          : transferableInstructionNamespaces;
      target.putIfAbsent(
        occurrence.namespace,
        () => <TransferOption<String>>[],
      );
      target[occurrence.namespace]!.add(
        TransferOption<String>(
          value: occurrence.occurrenceId,
          label: '${occurrence.name} (${occurrence.kind.name})',
          description: '${occurrence.nativeForm} · ${occurrence.path}',
        ),
      );
    }

    final initialNamespace = <String, String>{
      for (final occurrence in inventory.occurrences)
        occurrence.occurrenceId: occurrence.namespace,
    };

    final fieldSets = <FieldSet>[
      if (transferableInstructionNamespaces.isNotEmpty)
        FieldSet(
          name: 'Transferable instruction resources',
          children: <Component>[
            const FormNote(
              'Skills, Prompts, and Agent definitions are Transferable '
              'instruction resources. Each exact resource kind is partitioned '
              'into its own transaction; mixed kinds are never one atomic batch.',
            ),
            TransferField<String>.modal(
              label: 'occurrences',
              lists: transferableInstructionNamespaces,
              explanation:
                  'Move rows between literal scope/harness/kind namespaces. '
                  'Destination namespaces select the consuming harness and '
                  'resulting Skill, Prompt, or Agent kind.',
            ),
          ],
        ),
      if (mcpNamespaces.isNotEmpty)
        FieldSet(
          name: 'MCP registrations',
          children: <Component>[
            const FormNote(
              'MCP registrations are named entries in shared native '
              'configuration files. They are presented separately from '
              'Transferable instruction resources and always form a separate '
              'transaction.',
            ),
            TransferField<String>.modal(
              label: 'mcpRegistrations',
              lists: mcpNamespaces,
              explanation:
                  'Move named MCP entries between explicit harness and '
                  'scope namespaces. Literal credentials are never copied.',
            ),
          ],
        ),
    ];

    return forms.runPaginatedForm<List<TransferMoveRequest>>(
      buildForm: (onSuccess) => PaginatedForm(
        onSuccess: onSuccess,
        review: const PaginatedFormReview(
          presentation: PaginatedFormReviewPresentation.editable,
          submitLabel: 'Review selection',
        ),
        fieldSets: fieldSets,
      ),
      interpret: (submission) {
        final requests = <TransferMoveRequest>[];
        final seen = <String>{};
        void collect(String key) {
          final partition = submission[key];
          if (partition is! Map) return;
          for (final entry in partition.entries) {
            final namespace = entry.key.toString();
            final values = entry.value;
            if (values is! List) continue;
            for (final value in values) {
              final occurrenceId = value.toString();
              if (initialNamespace[occurrenceId] == null ||
                  initialNamespace[occurrenceId] == namespace ||
                  !seen.add(occurrenceId)) {
                continue;
              }
              requests.add(
                TransferMoveRequest(
                  occurrenceId: occurrenceId,
                  destinationNamespace: namespace,
                ),
              );
            }
          }
        }

        collect('occurrences');
        collect('mcpRegistrations');
        return List<TransferMoveRequest>.unmodifiable(requests);
      },
    );
  }

  List<String> _listOrder(TransferInventory inventory) {
    final order = <String>[];
    for (final namespace in inventory.namespaces) {
      final id = namespace.namespace.wire;
      if (namespace.available ||
          inventory.occurrences.any((view) => view.namespace == id)) {
        order.add(id);
      }
    }
    return order;
  }
}

/// The stable label of the final transfer submission confirmation.
const transferSubmitConfirmLabel = 'Submit transfer';

/// A value-conscious fixed review followed by an isolated default-no submit
/// confirmation. Conversion preview facts are rendered outside the live form,
/// while the only captured value is the explicit final submit decision.
final class TransferReviewForm {
  const TransferReviewForm({required this.values});

  /// Redacted, value-conscious review facts keyed by row label.
  final Map<String, Object?> values;

  Component build({
    required SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Component>[
      FormReview.fixed(values: values, heading: 'Review transfer'),
      SingleForm(
        onSuccess: onSuccess,
        submitLabel: 'Finish review',
        children: <Component>[
          ConfirmField(
            label: transferSubmitConfirmLabel,
            initialValue: YesNo.no.name,
          ),
        ],
      ),
    ],
  );

  Future<FormSessionResult<bool>> run(NoctuaFormSessionAdapter adapter) =>
      adapter.runPaginatedForm<bool>(
        buildForm: (onSuccess) => build(onSuccess: onSuccess),
        interpret: (submission) =>
            submission[transferSubmitConfirmLabel] == YesNo.yes.name,
      );
}
