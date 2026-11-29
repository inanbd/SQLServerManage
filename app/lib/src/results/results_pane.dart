import 'package:material_ui/material_ui.dart';

import '../query/query_tab_controller.dart';
import '../theme/app_theme.dart';
import 'result_models.dart';
import 'results_grid.dart';

/// The lower half of a query window: "Results" and "Messages" tabs.
class ResultsPane extends StatelessWidget {
  const ResultsPane({super.key, required this.controller});

  final QueryTabController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final tab = controller.resultsTabIndex;
        final hasErrors = controller.messages.any((m) => m.isError);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              color: scheme.surfaceContainer,
              height: 30,
              child: Row(
                children: [
                  _PaneTab(
                    key: const Key('results.tab.results'),
                    icon: Icons.grid_on,
                    label: 'Results',
                    selected: tab == 0,
                    onTap: () => controller.setResultsTab(0),
                  ),
                  _PaneTab(
                    key: const Key('results.tab.messages'),
                    icon: hasErrors
                        ? Icons.error_outline
                        : Icons.message_outlined,
                    iconColor: hasErrors ? scheme.error : null,
                    label: 'Messages',
                    selected: tab == 1,
                    onTap: () => controller.setResultsTab(1),
                  ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: IndexedStack(
                index: tab,
                sizing: StackFit.expand,
                children: [
                  _ResultSets(controller: controller),
                  MessagesView(
                    messages: controller.messages,
                    onLineTap: (line) => controller.revealLine?.call(line),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PaneTab extends StatelessWidget {
  const _PaneTab({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.iconColor,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected ? scheme.surface : null,
          border: Border(
            bottom: BorderSide(
              color: selected ? scheme.primary : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 15, color: iconColor),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 12.5)),
          ],
        ),
      ),
    );
  }
}

/// Every result set of the last execution, stacked vertically like SSMS.
class _ResultSets extends StatelessWidget {
  const _ResultSets({required this.controller});

  final QueryTabController controller;

  @override
  Widget build(BuildContext context) {
    final sets = controller.resultSets;
    if (sets.isEmpty) {
      return Center(
        child: Text(
          controller.isRunning ? 'Executing…' : 'No results.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (sets.length == 1) {
      return ResultsGrid(key: ObjectKey(sets.first), data: sets.first);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // Each grid gets an equal share, but never less than 160 px; beyond
        // that the stack scrolls.
        final share = (constraints.maxHeight / sets.length).clamp(
          160.0,
          double.infinity,
        );
        return ListView.separated(
          itemCount: sets.length,
          separatorBuilder: (_, _) => Divider(
            height: 6,
            thickness: 6,
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
          itemBuilder: (context, i) => SizedBox(
            height: share - (i < sets.length - 1 ? 6 : 0),
            child: ResultsGrid(key: ObjectKey(sets[i]), data: sets[i]),
          ),
        );
      },
    );
  }
}

/// The Messages tab: row counts, PRINT output and errors.
class MessagesView extends StatelessWidget {
  const MessagesView({super.key, required this.messages, this.onLineTap});

  final List<QueryMessage> messages;

  /// Jumps the editor to a 1-based line (for errors).
  final void Function(int line)? onLineTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = AppTheme.mono(context, size: 12.5);
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: messages.length,
        itemBuilder: (context, i) {
          final m = messages[i];
          final text = Text(
            m.text,
            style: m.isError ? mono.copyWith(color: scheme.error) : mono,
          );
          if (m.line == null || onLineTap == null) return text;
          return MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onDoubleTap: () => onLineTap!(m.line!),
              child: Tooltip(
                message: 'Double-click to go to line ${m.line}',
                child: text,
              ),
            ),
          );
        },
      ),
    );
  }
}
