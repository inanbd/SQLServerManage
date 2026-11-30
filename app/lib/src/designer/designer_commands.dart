import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';

import '../data/database_session.dart';
import '../files/file_service.dart';
import '../object_explorer/explorer_node.dart';
import '../widgets/text_prompt_dialog.dart';
import 'table_designer_controller.dart';
import '../widgets/dialog_size.dart';

/// Saves a table design: asks for a name (new tables), shows validation
/// problems, asks to confirm data-loss warnings, runs the change, then
/// refreshes the Object Explorer. Returns whether the design was saved.
Future<bool> saveDesignerCommand(
  BuildContext context,
  WidgetRef ref,
  TableDesignerController d,
) async {
  if (d.isNew && RegExp(r'^Table_\d+$').hasMatch(d.table.name)) {
    final name = await showChooseNameDialog(context, d.table.name);
    if (name == null || !context.mounted) return false;
    d.setTableProperties(name: name);
  }
  final problems = d.validate();
  if (problems.isNotEmpty) {
    await _message(context, 'Cannot save the table', problems.join('\n'));
    return false;
  }
  final TableChangeScript change;
  try {
    change = d.changeScript();
  } catch (e) {
    if (context.mounted) {
      await _message(context, 'Cannot save the table', describeError(e));
    }
    return false;
  }
  if (change.warnings.isNotEmpty || change.requiresRebuild) {
    if (!context.mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('designer.warnings'),
        title: const Text('Save table changes'),
        content: SizedBox(
          width: dialogWidth(context, 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (change.requiresRebuild)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text(
                    'This change re-creates the table and copies its data. '
                    'It can take a long time on large tables.',
                  ),
                ),
              for (final w in change.warnings)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.warning_amber, size: 16),
                      const SizedBox(width: 6),
                      Expanded(child: Text(w)),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              const Text('Do you want to continue?'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('No'),
          ),
          FilledButton(
            key: const Key('designer.confirmSave'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Yes'),
          ),
        ],
      ),
    );
    if (ok != true) return false;
  }
  try {
    await d.save();
  } catch (e) {
    if (context.mounted) {
      await _message(context, 'The table could not be saved', describeError(e));
    }
    return false;
  }
  await d.server.explorer.refreshWhere(
    (n) =>
        n.kind == ExplorerNodeKind.tablesFolder &&
        n.database?.toLowerCase() == d.database.toLowerCase(),
  );
  return true;
}

/// "Choose Name" for a new table.
Future<String?> showChooseNameDialog(BuildContext context, String initial) =>
    showTextPrompt(
      context,
      title: 'Choose Name',
      label: 'Enter a name for the table',
      initial: initial,
      fieldKey: const Key('designer.chooseName'),
      okKey: const Key('designer.chooseNameOk'),
    );

/// "Generate Change Script": shows the script with Copy / Save.
Future<void> showChangeScriptDialog(
  BuildContext context,
  WidgetRef ref,
  TableDesignerController d,
) async {
  String script;
  List<String> warnings = const [];
  try {
    final change = d.changeScript();
    warnings = change.warnings;
    script = change.isEmpty
        ? '-- No changes.'
        : d.scripting.changeScriptText(change);
  } catch (e) {
    await _message(
      context,
      'Cannot generate the change script',
      describeError(e),
    );
    return;
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('designer.changeScript'),
      title: const Text('Save Change Script'),
      content: SizedBox(
        width: dialogWidth(context, 680),
        height: dialogHeight(context, 420),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '⚠ $w',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(8),
                  child: SelectableText(
                    script,
                    key: const Key('designer.changeScriptText'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          key: const Key('designer.copyScript'),
          onPressed: () => Clipboard.setData(ClipboardData(text: script)),
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('Copy'),
        ),
        TextButton.icon(
          key: const Key('designer.saveScript'),
          onPressed: () async {
            final files = ref.read(fileServiceProvider);
            final path = await files.pickSavePath('${d.table.name}.sql', [
              FileTypeFilter.sql,
            ]);
            if (path == null) return;
            await files.writeText(path, script);
            if (context.mounted) Navigator.pop(context);
          },
          icon: const Icon(Icons.save_outlined, size: 16),
          label: const Text('Save…'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

Future<void> _message(BuildContext context, String title, String text) =>
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(width: 460, child: SelectableText(text)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
