import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../query/query_tab_controller.dart';
import '../results/result_models.dart';
import '../workspace/workspace.dart';

/// Bottom status bar for the active query tab: state, server, login,
/// database, elapsed time and row count.
class StatusBar extends ConsumerWidget {
  const StatusBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(workspaceProvider.select((s) => s.activeTab));
    if (active == null) {
      return const _Bar(
        children: [_Item(icon: Icons.check_circle_outline, text: 'Ready')],
      );
    }
    return ListenableBuilder(
      listenable: active,
      builder: (context, _) => _TabStatus(tab: active),
    );
  }
}

class _TabStatus extends StatelessWidget {
  const _TabStatus({required this.tab});

  final QueryTabController tab;

  @override
  Widget build(BuildContext context) {
    final server = tab.server;
    final (icon, text) = switch (tab.status) {
      ExecutionStatus.idle when !tab.isConnected => (
        Icons.link_off,
        tab.connectionError == null ? 'Disconnected.' : 'Not connected.',
      ),
      ExecutionStatus.idle => (Icons.check_circle_outline, 'Connected.'),
      ExecutionStatus.failed when tab.connectionError != null => (
        Icons.error_outline,
        'Connection failed.',
      ),
      final s => (
        switch (s) {
          ExecutionStatus.connecting ||
          ExecutionStatus.executing => Icons.hourglass_top,
          ExecutionStatus.succeeded => Icons.check_circle_outline,
          ExecutionStatus.cancelled => Icons.cancel_outlined,
          _ => Icons.error_outline,
        },
        s.label,
      ),
    };
    return _Bar(
      children: [
        _Item(key: const Key('status.state'), icon: icon, text: text, flex: 3),
        _Item(
          icon: Icons.dns,
          text: tab.isConnected
              ? '${server.profile.server} (${server.info.version})'
              : server.profile.server,
          flex: 3,
        ),
        _Item(icon: Icons.person_outline, text: server.loginName, flex: 2),
        _Item(
          key: const Key('status.database'),
          icon: Icons.storage,
          text: tab.database,
          flex: 2,
        ),
        _Item(icon: Icons.timer_outlined, text: formatElapsed(tab.elapsed)),
        _Item(
          key: const Key('status.rows'),
          icon: Icons.table_rows_outlined,
          text: '${tab.totalRows} rows',
        ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primaryContainer,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: scheme.onPrimaryContainer, fontSize: 12),
        child: IconTheme.merge(
          data: IconThemeData(color: scheme.onPrimaryContainer, size: 14),
          child: SizedBox(
            height: 24,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(children: children),
            ),
          ),
        ),
      ),
    );
  }
}

class _Item extends StatelessWidget {
  const _Item({
    super.key,
    required this.icon,
    required this.text,
    this.flex = 1,
  });

  final IconData icon;
  final String text;
  final int flex;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
      child: Row(
        children: [
          Icon(icon),
          const SizedBox(width: 4),
          Expanded(child: Text(text, overflow: TextOverflow.ellipsis)),
        ],
      ),
    );
  }
}
