import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../query/query_tab_controller.dart';
import '../theme/app_theme.dart';
import '../workspace/workspace.dart';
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
                        onPressed: active.isRunning ? null : active.execute,
                      ),
                      _ToolButton(
                        key: const Key('toolbar.cancel'),
                        icon: Icons.stop,
                        iconColor: scheme.error,
                        label: 'Cancel',
                        tooltip: 'Cancel executing query (Alt+Break)',
                        onPressed: active.isRunning ? active.cancel : null,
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
