import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../query/query_tab_controller.dart';
import '../workspace/workspace.dart';
import 'commands.dart';

/// One menu command with its shortcut(s).
class AppCommand {
  const AppCommand({
    required this.id,
    required this.label,
    required this.run,
    this.icon,
    this.shortcuts = const [],
    this.shortcutLabel,
    this.needsTab = true,
    this.checked,
    this.enabled,
  });

  final String id;
  final String label;
  final IconData? icon;

  /// Single-key shortcuts (chords like Ctrl+K, Ctrl+C are handled
  /// separately and only shown through [shortcutLabel]).
  final List<SingleActivator> shortcuts;
  final String? shortcutLabel;
  final bool needsTab;
  final void Function(BuildContext context, WidgetRef ref) run;

  /// Check mark / radio state for toggles.
  final bool Function(QueryTabController tab)? checked;

  /// Extra enablement rule (besides [needsTab]).
  final bool Function(QueryTabController tab)? enabled;

  String? get displayShortcut => shortcutLabel ?? _label(shortcuts.firstOrNull);

  static String? _label(SingleActivator? a) {
    if (a == null) return null;
    final parts = [
      if (a.control) 'Ctrl',
      if (a.meta) 'Cmd',
      if (a.alt) 'Alt',
      if (a.shift) 'Shift',
      switch (a.trigger) {
        LogicalKeyboardKey.space => 'Space',
        LogicalKeyboardKey.enter => 'Enter',
        LogicalKeyboardKey.pause => 'Break',
        final k => k.keyLabel.toUpperCase(),
      },
    ];
    return parts.join('+');
  }
}

SingleActivator _ctrl(LogicalKeyboardKey key, {bool shift = false}) =>
    SingleActivator(key, control: true, shift: shift);

/// Everything in the File, Edit and Query menus.
final appCommands = <String, List<AppCommand>>{
  'File': [
    AppCommand(
      id: 'newQuery',
      label: 'New Query',
      icon: Icons.note_add_outlined,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyN)],
      needsTab: false,
      run: (c, r) => newQueryCommand(c, r),
    ),
    AppCommand(
      id: 'open',
      label: 'Open File…',
      icon: Icons.folder_open_outlined,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyO)],
      needsTab: false,
      run: (c, r) => openFileCommand(c, r),
    ),
    AppCommand(
      id: 'save',
      label: 'Save',
      icon: Icons.save_outlined,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyS)],
      run: (c, r) => saveCommand(c, r),
    ),
    AppCommand(
      id: 'saveAs',
      label: 'Save As…',
      run: (c, r) => saveCommand(c, r, saveAs: true),
    ),
  ],
  'Edit': [
    AppCommand(
      id: 'find',
      label: 'Find…',
      icon: Icons.search,
      shortcutLabel: 'Ctrl+F',
      run: (c, r) => findCommand(r),
    ),
    AppCommand(
      id: 'replace',
      label: 'Replace…',
      icon: Icons.find_replace,
      shortcutLabel: 'Ctrl+H',
      run: (c, r) => findCommand(r, replace: true),
    ),
    AppCommand(
      id: 'goToLine',
      label: 'Go To Line…',
      shortcuts: [_ctrl(LogicalKeyboardKey.keyG)],
      run: (c, r) => goToLineCommand(c, r),
    ),
    AppCommand(
      id: 'comment',
      label: 'Comment Out Selected Lines',
      icon: Icons.format_quote_outlined,
      shortcutLabel: 'Ctrl+K, Ctrl+C',
      run: (c, r) => commentCommand(r, comment: true),
    ),
    AppCommand(
      id: 'uncomment',
      label: 'Uncomment Selected Lines',
      shortcutLabel: 'Ctrl+K, Ctrl+U',
      run: (c, r) => commentCommand(r, comment: false),
    ),
    AppCommand(
      id: 'toggleComment',
      label: 'Toggle Line Comment',
      shortcutLabel: 'Ctrl+/',
      run: (c, r) => commentCommand(r),
    ),
    AppCommand(
      id: 'format',
      label: 'Format Document / Selection',
      icon: Icons.format_align_left,
      shortcutLabel: 'Ctrl+K, Ctrl+D',
      run: (c, r) => formatCommand(r),
    ),
    AppCommand(
      id: 'upper',
      label: 'Make Uppercase',
      shortcuts: [_ctrl(LogicalKeyboardKey.keyU, shift: true)],
      run: (c, r) => changeCaseCommand(r, upper: true),
    ),
    AppCommand(
      id: 'lower',
      label: 'Make Lowercase',
      shortcuts: [_ctrl(LogicalKeyboardKey.keyL, shift: true)],
      run: (c, r) => changeCaseCommand(r, upper: false),
    ),
  ],
  'Query': [
    AppCommand(
      id: 'execute',
      label: 'Execute',
      icon: Icons.play_arrow,
      shortcuts: const [
        SingleActivator(LogicalKeyboardKey.f5),
        SingleActivator(LogicalKeyboardKey.enter, control: true),
        SingleActivator(LogicalKeyboardKey.enter, meta: true),
        SingleActivator(LogicalKeyboardKey.keyE, control: true),
      ],
      enabled: (t) => !t.isRunning,
      run: (c, r) => executeCommand(c, r),
    ),
    AppCommand(
      id: 'cancel',
      label: 'Cancel Executing Query',
      icon: Icons.stop,
      shortcuts: const [SingleActivator(LogicalKeyboardKey.pause, alt: true)],
      enabled: (t) => t.isRunning,
      run: (c, r) => cancelCommand(r),
    ),
    AppCommand(
      id: 'estimatedPlan',
      label: 'Display Estimated Execution Plan',
      icon: Icons.account_tree_outlined,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyL)],
      enabled: (t) => !t.isRunning,
      run: (c, r) => estimatedPlanCommand(r),
    ),
    AppCommand(
      id: 'actualPlan',
      label: 'Include Actual Execution Plan',
      icon: Icons.schema_outlined,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyM)],
      checked: (t) => t.includeActualPlan,
      run: (c, r) => toggleActualPlanCommand(r),
    ),
    AppCommand(
      id: 'clientStats',
      label: 'Include Client Statistics',
      icon: Icons.query_stats,
      shortcuts: const [
        SingleActivator(LogicalKeyboardKey.keyS, shift: true, alt: true),
      ],
      checked: (t) => t.includeClientStatistics,
      run: (c, r) => toggleClientStatisticsCommand(r),
    ),
    AppCommand(
      id: 'resultsGrid',
      label: 'Results to Grid',
      icon: Icons.grid_on,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyD)],
      checked: (t) => t.resultsMode == ResultsMode.grid,
      run: (c, r) => resultsModeCommand(r, ResultsMode.grid),
    ),
    AppCommand(
      id: 'resultsText',
      label: 'Results to Text',
      icon: Icons.notes,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyT)],
      checked: (t) => t.resultsMode == ResultsMode.text,
      run: (c, r) => resultsModeCommand(r, ResultsMode.text),
    ),
    AppCommand(
      id: 'resultsFile',
      label: 'Results to File',
      icon: Icons.save_alt,
      shortcuts: [_ctrl(LogicalKeyboardKey.keyF, shift: true)],
      checked: (t) => t.resultsMode == ResultsMode.file,
      run: (c, r) => resultsModeCommand(r, ResultsMode.file),
    ),
    AppCommand(
      id: 'sqlcmd',
      label: 'SQLCMD Mode',
      icon: Icons.terminal,
      checked: (t) => t.sqlcmdMode,
      run: (c, r) => toggleSqlcmdCommand(r),
    ),
    AppCommand(
      id: 'listMembers',
      label: 'IntelliSense: List Members',
      shortcuts: const [
        SingleActivator(LogicalKeyboardKey.space, control: true),
      ],
      run: (c, r) => completionCommand(r),
    ),
    AppCommand(
      id: 'refreshIntelliSense',
      label: 'Refresh IntelliSense Cache',
      shortcuts: [_ctrl(LogicalKeyboardKey.keyR, shift: true)],
      run: (c, r) => refreshIntelliSenseCommand(c, r),
    ),
    AppCommand(
      id: 'queryOptions',
      label: 'Query Options…',
      icon: Icons.tune,
      run: (c, r) => queryOptionsCommand(c, r),
    ),
  ],
};

Iterable<AppCommand> get allAppCommands => appCommands.values.expand((l) => l);

AppCommand appCommand(String id) =>
    allAppCommands.firstWhere((c) => c.id == id);

/// Whether [command] can run with [tab] active.
bool commandEnabled(AppCommand command, QueryTabController? tab) {
  if (!command.needsTab) return true;
  if (tab == null) return false;
  return command.enabled?.call(tab) ?? true;
}

/// File / Edit / Query menus for the toolbar.
class AppMenus extends ConsumerWidget {
  const AppMenus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(workspaceProvider.select((s) => s.activeTab));
    Widget menu(String title, List<AppCommand> commands) => MenuAnchor(
      builder: (context, controller, _) => TextButton(
        key: Key('menu.$title'),
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        child: Text(title),
      ),
      menuChildren: [
        for (final c in commands) _CommandItem(command: c, tab: tab),
      ],
    );
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final entry in appCommands.entries) menu(entry.key, entry.value),
      ],
    );
    return tab == null
        ? row
        : ListenableBuilder(listenable: tab, builder: (_, _) => row);
  }
}

class _CommandItem extends ConsumerWidget {
  const _CommandItem({required this.command, required this.tab});

  final AppCommand command;
  final QueryTabController? tab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = tab;
    final enabled = commandEnabled(command, t);
    final checked = t == null ? null : command.checked?.call(t);
    final shortcut = command.displayShortcut;
    return MenuItemButton(
      key: Key('command.${command.id}'),
      onPressed: enabled ? () => command.run(context, ref) : null,
      leadingIcon: checked == null
          ? Icon(
              command.icon ?? Icons.circle,
              size: 16,
              color: command.icon == null ? Colors.transparent : null,
            )
          : Icon(
              checked ? Icons.check_box : Icons.check_box_outline_blank,
              size: 16,
            ),
      trailingIcon: shortcut == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(left: 24),
              child: Text(
                shortcut,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
      child: Text(command.label),
    );
  }
}
