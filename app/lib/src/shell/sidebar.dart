import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../object_explorer/object_explorer.dart';
import '../registered_servers/registered_servers_panel.dart';

enum SidebarTab {
  objectExplorer('Object Explorer'),
  registeredServers('Registered Servers');

  const SidebarTab(this.label);
  final String label;
}

class SidebarTabNotifier extends Notifier<SidebarTab> {
  @override
  SidebarTab build() => SidebarTab.objectExplorer;

  void show(SidebarTab tab) => state = tab;
}

final sidebarTabProvider = NotifierProvider<SidebarTabNotifier, SidebarTab>(
  SidebarTabNotifier.new,
);

/// Left panel: Object Explorer and Registered Servers, switched by tabs.
class Sidebar extends ConsumerWidget {
  const Sidebar({super.key, this.onCommandRun});

  final VoidCallback? onCommandRun;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(sidebarTabProvider);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
            child: Row(
              children: [
                for (final t in SidebarTab.values)
                  Expanded(
                    child: _TabButton(
                      key: Key('sidebar.${t.name}'),
                      label: t.label,
                      selected: t == tab,
                      onTap: () =>
                          ref.read(sidebarTabProvider.notifier).show(t),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: tab.index,
              children: [
                ObjectExplorer(onCommandRun: onCommandRun, showTitle: false),
                RegisteredServersPanel(onCommandRun: onCommandRun),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              width: 2,
              color: selected ? scheme.primary : Colors.transparent,
            ),
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
