import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../workspace/workspace.dart';

import '../connection/connect_dialog.dart';
import '../workspace/connected_server.dart';
import 'explorer_controller.dart';
import 'explorer_menu.dart';
import 'explorer_node.dart';

/// The Object Explorer panel: one lazily-loaded tree per connected server.
class ObjectExplorer extends ConsumerWidget {
  const ObjectExplorer({super.key, this.onCommandRun, this.showTitle = true});

  /// Called after a command opened a document (used to close the drawer
  /// on narrow layouts).
  final VoidCallback? onCommandRun;

  /// Shows the "Object Explorer" title (off when a tab already names it).
  final bool showTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final servers = ref.watch(workspaceProvider.select((s) => s.servers));
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
            child: Row(
              children: [
                Expanded(
                  child: showTitle
                      ? Text(
                          'Object Explorer',
                          style: Theme.of(context).textTheme.titleSmall,
                        )
                      : const SizedBox.shrink(),
                ),
                IconButton(
                  tooltip: 'Connect',
                  icon: const Icon(Icons.power, size: 18),
                  onPressed: () => showConnectDialog(context, ref),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(
            child: servers.isEmpty
                ? _EmptyExplorer(
                    onConnect: () => showConnectDialog(context, ref),
                  )
                : ListenableBuilder(
                    listenable: Listenable.merge([
                      for (final s in servers) s.explorer,
                    ]),
                    builder: (context, _) {
                      // Flatten every server's visible nodes into one
                      // virtualized list.
                      final rows = [
                        for (final s in servers)
                          for (final (node, depth) in s.explorer.visibleNodes)
                            (s, node, depth),
                      ];
                      return ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        itemExtent: 24,
                        itemCount: rows.length,
                        itemBuilder: (context, i) {
                          final (server, node, depth) = rows[i];
                          return _NodeRow(
                            key: ValueKey('${server.id}|${node.id}'),
                            server: server,
                            node: node,
                            depth: depth,
                            onCommandRun: onCommandRun,
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _EmptyExplorer extends StatelessWidget {
  const _EmptyExplorer({required this.onConnect});

  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'No servers connected.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: onConnect,
              icon: const Icon(Icons.power),
              label: const Text('Connect…'),
            ),
          ],
        ),
      ),
    );
  }
}

class _NodeRow extends ConsumerStatefulWidget {
  const _NodeRow({
    super.key,
    required this.server,
    required this.node,
    required this.depth,
    this.onCommandRun,
  });

  final ConnectedServer server;
  final ExplorerNode node;
  final int depth;
  final VoidCallback? onCommandRun;

  @override
  ConsumerState<_NodeRow> createState() => _NodeRowState();
}

class _NodeRowState extends ConsumerState<_NodeRow> {
  final _menu = MenuController();

  ExplorerNode get node => widget.node;
  ExplorerController get _controller => widget.server.explorer;

  void _openMenu(Offset localPosition) {
    _controller.select(node);
    if (explorerMenuItems(context, ref, widget.server, node).isEmpty) return;
    _menu.open(position: localPosition);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = identical(_controller.selected, node);
    final label = node.kind == ExplorerNodeKind.server
        ? widget.server.explorerLabel
        : node.label;

    final chevron = node.kind.isExpandable
        ? (node.loading
              ? const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                )
              : Icon(
                  node.expanded ? Icons.expand_more : Icons.chevron_right,
                  size: 16,
                ))
        : const SizedBox(width: 16);

    return MenuAnchor(
      controller: _menu,
      consumeOutsideTap: true,
      menuChildren: explorerMenuItems(
        context,
        ref,
        widget.server,
        node,
        onCommandRun: widget.onCommandRun,
      ),
      child: GestureDetector(
        onSecondaryTapDown: (d) => _openMenu(d.localPosition),
        onLongPressStart: (d) => _openMenu(d.localPosition),
        child: InkWell(
          onTap: () {
            if (_menu.isOpen) _menu.close();
            _controller.select(node);
            if (node.kind.isExpandable) {
              _controller.toggle(node);
            } else {
              explorerDefaultAction(
                context,
                ref,
                widget.server,
                node,
                onCommandRun: widget.onCommandRun,
              )?.call();
            }
          },
          child: Container(
            color: selected ? scheme.secondaryContainer : null,
            padding: EdgeInsets.only(left: 6.0 + widget.depth * 14, right: 6),
            height: 24,
            child: Row(
              children: [
                SizedBox(width: 16, child: Center(child: chevron)),
                const SizedBox(width: 4),
                Icon(_iconFor(node), size: 16, color: _iconColor(node, scheme)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 12.5,
                      color: node.isError ? scheme.error : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static IconData _iconFor(ExplorerNode node) {
    if (node.isError) return Icons.error_outline;
    return switch (node.kind) {
      ExplorerNodeKind.server => Icons.dns,
      ExplorerNodeKind.database => Icons.storage,
      ExplorerNodeKind.table => Icons.table_chart_outlined,
      ExplorerNodeKind.view => Icons.preview_outlined,
      ExplorerNodeKind.procedure => Icons.code,
      ExplorerNodeKind.function => Icons.functions,
      ExplorerNodeKind.trigger => Icons.bolt_outlined,
      ExplorerNodeKind.sequence => Icons.format_list_numbered,
      ExplorerNodeKind.synonym => Icons.shortcut,
      ExplorerNodeKind.userDefinedType => Icons.category_outlined,
      ExplorerNodeKind.schema => Icons.folder_special_outlined,
      ExplorerNodeKind.column =>
        node.isPrimaryKey ? Icons.key : Icons.view_column_outlined,
      ExplorerNodeKind.login => Icons.person_outline,
      ExplorerNodeKind.user => Icons.person,
      ExplorerNodeKind.serverRole ||
      ExplorerNodeKind.databaseRole => Icons.groups_outlined,
      ExplorerNodeKind.agent =>
        node.detail == 'stopped' ? Icons.smart_toy_outlined : Icons.smart_toy,
      ExplorerNodeKind.job => switch (node.detail) {
        'running' => Icons.play_circle,
        'failed' => Icons.error,
        'disabled' => Icons.pause_circle_outline,
        _ => Icons.work_outline,
      },
      ExplorerNodeKind.jobActivityMonitor => Icons.work_history_outlined,
      ExplorerNodeKind.xeSession =>
        node.detail == 'running'
            ? Icons.play_circle_outline
            : Icons.stop_circle_outlined,
      ExplorerNodeKind.queryStoreReport =>
        node.detail == 'regressed'
            ? Icons.trending_down
            : Icons.leaderboard_outlined,
      ExplorerNodeKind.managementFolder => Icons.build_outlined,
      ExplorerNodeKind.securityFolder ||
      ExplorerNodeKind.databaseSecurityFolder => Icons.shield_outlined,
      ExplorerNodeKind.message => Icons.info_outline,
      _ => node.expanded ? Icons.folder_open : Icons.folder,
    };
  }

  static Color? _iconColor(ExplorerNode node, ColorScheme scheme) {
    if (node.isError) return scheme.error;
    if (node.kind.isFolder) return const Color(0xFFDCA94A);
    return switch (node.kind) {
      ExplorerNodeKind.server => scheme.primary,
      ExplorerNodeKind.database => scheme.tertiary,
      ExplorerNodeKind.column when node.isPrimaryKey => const Color(0xFFC9A227),
      ExplorerNodeKind.job when node.detail == 'failed' => scheme.error,
      ExplorerNodeKind.job ||
      ExplorerNodeKind.xeSession when node.detail == 'running' => Colors.green,
      ExplorerNodeKind.agent when node.detail == 'stopped' => scheme.error,
      _ => scheme.onSurfaceVariant,
    };
  }
}
