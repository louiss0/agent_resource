import 'package:nocterm/nocterm.dart' show Component;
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
    final lists = <String, List<TransferOption<String>>>{};
    for (final namespace in _listOrder(inventory)) {
      lists[namespace] = <TransferOption<String>>[];
    }
    for (final occurrence in inventory.occurrences) {
      lists.putIfAbsent(occurrence.namespace, () => <TransferOption<String>>[]);
      lists[occurrence.namespace]!.add(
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

    return forms.runPaginatedForm<List<TransferMoveRequest>>(
      buildForm: (onSuccess) => PaginatedForm(
        onSuccess: onSuccess,
        review: const PaginatedFormReview(
          presentation: PaginatedFormReviewPresentation.editable,
          submitLabel: 'Review transfer',
        ),
        fieldSets: <FieldSet>[
          FieldSet(
            name: 'Resource transfer',
            children: <Component>[
              const FormNote(
                'Move rows between literal scope/harness/kind namespaces. '
                'Space marks rows, Enter chooses a destination, and mouse '
                'drag/drop is also supported. Submit only reviews the final '
                'partition; publication happens after the review is accepted.',
              ),
              TransferField<String>.modal(
                label: 'occurrences',
                lists: lists,
                explanation:
                    'Destination namespaces select both the consuming '
                    'harness and resulting Skill or Prompt kind.',
              ),
            ],
          ),
        ],
      ),
      interpret: (submission) {
        final partition = submission['occurrences'];
        if (partition is! Map) return const <TransferMoveRequest>[];
        final requests = <TransferMoveRequest>[];
        for (final entry in partition.entries) {
          final namespace = entry.key.toString();
          final values = entry.value;
          if (values is! List) continue;
          for (final value in values) {
            final occurrenceId = value.toString();
            if (initialNamespace[occurrenceId] == null ||
                initialNamespace[occurrenceId] == namespace) {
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
