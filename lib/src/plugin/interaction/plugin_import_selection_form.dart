import 'package:nocterm/nocterm.dart' show Component;
import 'package:noctua/noctua.dart';

import '../plugin_import_inventory.dart';
import 'noctua_form_session_adapter.dart';

/// Runs the explicit multi-select form for one container's inventory.
///
/// Every candidate gets an unchecked checkbox whose label is its source-
/// and kind-qualified [PluginInventoryItem.qualifiedId] — inventory never
/// selects by default, and a false positive costs one skip. The returned
/// list is exactly the operator's checked selections.
final class PluginImportSelectionForm {
  const PluginImportSelectionForm({
    required this.sourceLabel,
    required this.items,
    this.truncated = false,
    this.note,
  });

  /// The container locator being inventoried.
  final String sourceLabel;

  /// Discovered candidates, in scan order.
  final List<PluginInventoryItem> items;

  /// Whether the scan hit a depth or entry budget.
  final bool truncated;

  /// Optional replacement explanatory note (e.g. collision repair).
  final String? note;

  Future<FormSessionResult<List<String>>> run(
    NoctuaFormSessionAdapter forms,
  ) {
    return forms.runPaginatedForm<List<String>>(
      buildForm: (onSuccess) => PaginatedForm(
        onSuccess: onSuccess,
        submitLabel: 'Continue',
        fieldSets: <FieldSet>[
          FieldSet(
            name: 'Import inventory: $sourceLabel',
            children: <Component>[
              FormNote(
                note ??
                    'Select the resources to import. Each entry is '
                        'source- and kind-qualified; everything is '
                        'deselected by default.'
                        '${truncated ? ' The scan hit its budget; not '
                            'everything may have been inventoried.' : ''}',
              ),
              for (final item in items)
                CheckboxField(label: item.qualifiedId),
            ],
          ),
        ],
      ),
      interpret: (submission) => <String>[
        for (final item in items)
          if (submission[item.qualifiedId] == true) item.qualifiedId,
      ],
    );
  }
}
