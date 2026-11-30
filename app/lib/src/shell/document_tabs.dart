import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../designer/table_designer_controller.dart';
import '../designer/table_designer_view.dart';
import '../edit_data/edit_data_controller.dart';
import '../edit_data/edit_data_view.dart';
import '../query/query_tab_controller.dart';
import '../query/query_tab_view.dart';
import '../workspace/document.dart';
import '../workspace/workspace.dart';
import 'commands.dart';

/// Tab strip plus the open query windows. Inactive windows stay alive in an
/// [IndexedStack] so editor state and results survive tab switches.
class DocumentArea extends ConsumerWidget {
  const DocumentArea({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final workspace = ref.watch(workspaceProvider);
    final tabs = workspace.tabs;
    if (tabs.isEmpty) return const _Welcome();
    final activeIndex = tabs
        .indexWhere((t) => t.id == workspace.activeTabId)
        .clamp(0, tabs.length - 1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _TabStrip(tabs: tabs, activeIndex: activeIndex),
        const Divider(),
        Expanded(
          child: IndexedStack(
            index: activeIndex,
            sizing: StackFit.expand,
            children: [
              for (final t in tabs)
                switch (t) {
                  final QueryTabController q => QueryTabView(
                    key: ValueKey(q.id),
                    controller: q,
                  ),
                  final EditDataController e => EditDataView(
                    key: ValueKey(e.id),
                    controller: e,
                    onClose: () => closeTabCommand(context, ref, e),
                  ),
                  final TableDesignerController d => TableDesignerView(
                    key: ValueKey(d.id),
                    controller: d,
                  ),
                  final ToolDocument t => KeyedSubtree(
                    key: ValueKey(t.id),
                    child: Builder(builder: t.buildView),
                  ),
                  _ => const SizedBox.shrink(),
                },
            ],
          ),
        ),
      ],
    );
  }
}

class _TabStrip extends ConsumerWidget {
  const _TabStrip({required this.tabs, required this.activeIndex});

  final List<WorkspaceDocument> tabs;
  final int activeIndex;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 32,
      color: scheme.surfaceContainerLow,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: tabs.length,
        itemBuilder: (context, i) =>
            _DocumentTab(tab: tabs[i], active: i == activeIndex),
      ),
    );
  }
}

class _DocumentTab extends ConsumerWidget {
  const _DocumentTab({required this.tab, required this.active});

  final WorkspaceDocument tab;
  final bool active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(workspaceProvider.notifier);
    return ListenableBuilder(
      listenable: tab,
      builder: (context, _) {
        return Tooltip(
          message: tab.tooltip,
          waitDuration: const Duration(milliseconds: 700),
          child: InkWell(
            onTap: () => notifier.activate(tab.id),
            onTertiaryTapUp: (_) => closeTabCommand(context, ref, tab),
            child: Container(
              padding: const EdgeInsets.only(left: 10, right: 2),
              decoration: BoxDecoration(
                color: active ? scheme.surface : null,
                border: Border(
                  top: BorderSide(
                    color: active ? scheme.primary : Colors.transparent,
                    width: 2,
                  ),
                  right: BorderSide(color: scheme.outlineVariant),
                ),
              ),
              child: Row(
                children: [
                  if (tab is! QueryTabController)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(switch (tab) {
                        final ToolDocument t => t.icon,
                        EditDataController() => Icons.edit_note,
                        _ => Icons.table_chart_outlined,
                      }, size: 14),
                    ),
                  if (tab.isBusy)
                    const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(strokeWidth: 1.5),
                      ),
                    ),
                  Text(
                    tab.displayTitle,
                    key: Key('tab.title.${tab.id}'),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: active ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    iconSize: 14,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close),
                    onPressed: () => closeTabCommand(context, ref, tab),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Welcome extends ConsumerWidget {
  const _Welcome();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.storage, size: 56, color: theme.colorScheme.primary),
            const SizedBox(height: 12),
            Text('SQLServerManage', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 4),
            Text(
              'Connect to a SQL Server and open a query window to get started.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: () => connectCommand(context, ref),
                  icon: const Icon(Icons.power),
                  label: const Text('Connect…'),
                ),
                OutlinedButton.icon(
                  onPressed: () => newQueryCommand(context, ref),
                  icon: const Icon(Icons.note_add_outlined),
                  label: const Text('New Query'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
