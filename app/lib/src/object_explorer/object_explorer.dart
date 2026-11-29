import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../connection/connect_dialog.dart';
import '../data/database_session.dart';
import '../registered_servers/registered_servers_panel.dart';
import '../workspace/connected_server.dart';
import '../workspace/workspace.dart';
import 'explorer_controller.dart';
import 'explorer_node.dart';
import 'scripting.dart';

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

class _NodeRow extends ConsumerWidget {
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

  ExplorerController get _controller => server.explorer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = identical(_controller.selected, node);
    final label = node.kind == ExplorerNodeKind.server
        ? server.explorerLabel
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

    return GestureDetector(
      onSecondaryTapDown: (d) {
        _controller.select(node);
        _showMenu(context, ref, d.globalPosition);
      },
      onLongPressStart: (d) {
        _controller.select(node);
        _showMenu(context, ref, d.globalPosition);
      },
      child: InkWell(
        onTap: () {
          _controller.select(node);
          _controller.toggle(node);
        },
        child: Container(
          color: selected ? scheme.secondaryContainer : null,
          padding: EdgeInsets.only(left: 6.0 + depth * 14, right: 6),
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
    );
  }

  Future<void> _showMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
  ) async {
    final commands = _commandsFor(node);
    if (commands.isEmpty) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<_Command>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final c in commands)
          if (c == _Command.divider)
            const PopupMenuDivider()
          else
            PopupMenuItem(
              value: c,
              enabled: c.enabled,
              height: 32,
              child: Text(c.label(node)),
            ),
      ],
    );
    if (selected == null || !context.mounted) return;
    await _run(context, ref, selected);
  }

  Future<void> _run(
    BuildContext context,
    WidgetRef ref,
    _Command command,
  ) async {
    final workspace = ref.read(workspaceProvider.notifier);
    final scripter = Scripter(server.explorerSession);
    try {
      switch (command) {
        case _Command.newQuery:
          workspace.newQuery(server, database: node.database);
          onCommandRun?.call();
        case _Command.selectTop:
          final script = await scripter.selectTopRows(node);
          workspace.newQuery(
            server,
            database: node.database,
            text: script,
            execute: true,
          );
          onCommandRun?.call();
        case _Command.scriptCreate:
          final script = node.kind == ExplorerNodeKind.table
              ? await scripter.createTable(node)
              : await scripter.createModule(node);
          workspace.newQuery(server, database: node.database, text: script);
          onCommandRun?.call();
        case _Command.refresh:
          await _controller.refresh(node);
          if (node.kind == ExplorerNodeKind.server ||
              node.kind == ExplorerNodeKind.databasesFolder) {
            ref.invalidate(databaseNamesProvider(server.id));
          }
        case _Command.disconnect:
          await workspace.disconnect(server.id);
        case _Command.register:
          await showRegisterServerDialog(context, ref, profile: server.profile);
        case _Command.editTop:
        case _Command.divider:
          break;
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  static List<_Command> _commandsFor(ExplorerNode node) {
    switch (node.kind) {
      case ExplorerNodeKind.server:
        return [
          _Command.newQuery,
          _Command.divider,
          _Command.refresh,
          _Command.register,
          _Command.disconnect,
        ];
      case ExplorerNodeKind.database:
        return [_Command.newQuery, _Command.divider, _Command.refresh];
      case ExplorerNodeKind.table:
        return [
          _Command.selectTop,
          _Command.editTop,
          _Command.divider,
          _Command.scriptCreate,
          _Command.divider,
          _Command.refresh,
        ];
      case ExplorerNodeKind.view:
        return [
          _Command.selectTop,
          _Command.divider,
          _Command.scriptCreate,
          _Command.divider,
          _Command.refresh,
        ];
      case ExplorerNodeKind.procedure:
      case ExplorerNodeKind.function:
        return [_Command.scriptCreate];
      case ExplorerNodeKind.column:
      case ExplorerNodeKind.login:
      case ExplorerNodeKind.message:
        return const [];
      default:
        return node.kind.isExpandable ? [_Command.refresh] : const [];
    }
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
      ExplorerNodeKind.column =>
        node.isPrimaryKey ? Icons.key : Icons.view_column_outlined,
      ExplorerNodeKind.login => Icons.person_outline,
      ExplorerNodeKind.securityFolder => Icons.shield_outlined,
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
      _ => scheme.onSurfaceVariant,
    };
  }
}

enum _Command {
  newQuery,
  selectTop,
  editTop,
  scriptCreate,
  refresh,
  register,
  disconnect,
  divider;

  bool get enabled => this != editTop;

  String label(ExplorerNode node) => switch (this) {
    newQuery => 'New Query',
    selectTop => 'Select Top 1000 Rows',
    editTop => 'Edit Top 200 Rows (coming soon)',
    scriptCreate => switch (node.kind) {
      ExplorerNodeKind.table => 'Script Table as CREATE',
      ExplorerNodeKind.view => 'Script View as CREATE',
      ExplorerNodeKind.procedure => 'Script Stored Procedure as CREATE',
      _ => 'Script Function as CREATE',
    },
    refresh => 'Refresh',
    register => 'Register…',
    disconnect => 'Disconnect',
    divider => '',
  };
}
