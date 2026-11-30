import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../query/query_tab_controller.dart';
import '../theme/app_theme.dart';
import '../workspace/workspace.dart';
import 'app_commands.dart';
import 'commands.dart';

/// SSMS-style toolbar: Connect, New Query, database picker, Execute, Cancel.
class MainToolbar extends ConsumerWidget {
  const MainToolbar({super.key, this.onOpenExplorer});

  /// Shown on narrow layouts where the Object Explorer lives in a drawer.
  final VoidCallback? onOpenExplorer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(workspaceProvider.select((s) => s.activeTab));
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: scheme.surfaceContainer,
      child: SizedBox(
        height: 42,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            children: [
              const AppMenus(),
              const _ToolbarDivider(),
              if (onOpenExplorer != null)
                IconButton(
                  tooltip: 'Object Explorer',
                  icon: const Icon(Icons.account_tree_outlined),
                  onPressed: onOpenExplorer,
                ),
              _ToolButton(
                key: const Key('toolbar.connect'),
                icon: Icons.power,
                label: 'Connect',
                onPressed: () => connectCommand(context, ref),
              ),
              _ToolButton(
                key: const Key('toolbar.newQuery'),
                icon: Icons.note_add_outlined,
                label: 'New Query',
                onPressed: () => newQueryCommand(context, ref),
              ),
              _ToolButton(
                key: const Key('toolbar.activityMonitor'),
                icon: Icons.monitor_heart_outlined,
                label: 'Activity Monitor',
                onPressed: () => activityMonitorCommand(context, ref),
              ),
              const _ToolbarDivider(),
              if (active != null)
                ListenableBuilder(
                  listenable: active,
                  builder: (context, _) => Row(
                    children: [
                      _DatabasePicker(tab: active),
                      const _ToolbarDivider(),
                      _ToolButton(
                        key: const Key('toolbar.execute'),
                        icon: Icons.play_arrow,
                        iconColor: scheme.success,
                        label: 'Execute',
                        tooltip: 'Execute (F5 / Ctrl+Enter)',
                        onPressed: active.isRunning
                            ? null
                            : () => executeCommand(context, ref),
                      ),
                      _ToolButton(
                        key: const Key('toolbar.cancel'),
                        icon: Icons.stop,
                        iconColor: scheme.error,
                        label: 'Cancel',
                        tooltip: 'Cancel executing query (Alt+Break)',
                        onPressed: active.isRunning ? active.cancel : null,
                      ),
                      const _ToolbarDivider(),
                      _ToggleIcon(
                        key: const Key('toolbar.estimatedPlan'),
                        command: appCommand('estimatedPlan'),
                        tab: active,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.actualPlan'),
                        command: appCommand('actualPlan'),
                        tab: active,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.clientStats'),
                        command: appCommand('clientStats'),
                        tab: active,
                      ),
                      const _ToolbarDivider(),
                      _ToggleIcon(
                        key: const Key('toolbar.results.grid'),
                        command: appCommand('resultsGrid'),
                        tab: active,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.results.text'),
                        command: appCommand('resultsText'),
                        tab: active,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.results.file'),
                        command: appCommand('resultsFile'),
                        tab: active,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.sqlcmd'),
                        command: appCommand('sqlcmd'),
                        tab: active,
                      ),
                      const _ToolbarDivider(),
                      _ToggleIcon(
                        key: const Key('toolbar.comment'),
                        command: appCommand('comment'),
                        tab: active,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.uncomment'),
                        command: appCommand('uncomment'),
                        tab: active,
                        icon: Icons.format_clear,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.format'),
                        command: appCommand('format'),
                        tab: active,
                      ),
                      _ToggleIcon(
                        key: const Key('toolbar.options'),
                        command: appCommand('queryOptions'),
                        tab: active,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.iconColor,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Color? iconColor;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18, color: onPressed == null ? null : iconColor),
      label: Text(label),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }
}

/// Icon button for an [AppCommand]; shown selected when the command's
/// toggle is on.
class _ToggleIcon extends ConsumerWidget {
  const _ToggleIcon({
    super.key,
    required this.command,
    required this.tab,
    this.icon,
  });

  final AppCommand command;
  final QueryTabController tab;
  final IconData? icon;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final checked = command.checked?.call(tab) ?? false;
    final shortcut = command.displayShortcut;
    return IconButton(
      tooltip: shortcut == null
          ? command.label
          : '${command.label} ($shortcut)',
      iconSize: 18,
      isSelected: checked,
      style: checked
          ? IconButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.primary
                  .withValues(alpha: 0.15),
            )
          : null,
      icon: Icon(icon ?? command.icon ?? Icons.circle),
      onPressed: commandEnabled(command, tab)
          ? () => command.run(context, ref)
          : null,
    );
  }
}

class _ToolbarDivider extends StatelessWidget {
  const _ToolbarDivider();

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: 22,
    margin: const EdgeInsets.symmetric(horizontal: 6),
    color: Theme.of(context).colorScheme.outlineVariant,
  );
}

/// The "Available Databases" dropdown for the active query tab.
class _DatabasePicker extends ConsumerWidget {
  const _DatabasePicker({required this.tab});

  final QueryTabController tab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final names = ref.watch(databaseNamesProvider(tab.server.id));
    final list = <String>{
      ...names.value ?? const <String>[],
      tab.database,
    }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return Tooltip(
      message: 'Available Databases',
      child: SizedBox(
        width: 200,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const Key('toolbar.database'),
            isExpanded: true,
            isDense: true,
            value: tab.database,
            icon: names.isLoading
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  )
                : const Icon(Icons.arrow_drop_down),
            items: [
              for (final name in list)
                DropdownMenuItem(
                  value: name,
                  child: Row(
                    children: [
                      Icon(
                        Icons.storage,
                        size: 15,
                        color: Theme.of(context).colorScheme.tertiary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          name,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.mono(context, size: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            onChanged: tab.isRunning
                ? null
                : (value) {
                    if (value != null) tab.changeDatabase(value);
                  },
          ),
        ),
      ),
    );
  }
}
