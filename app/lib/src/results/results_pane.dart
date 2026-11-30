import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/database_session.dart';
import '../files/file_service.dart';
import '../plans/plan_document.dart';
import '../plans/plan_view.dart';
import '../query/query_tab_controller.dart';
import '../stats/client_statistics.dart';
import '../theme/app_theme.dart';
import 'export.dart';
import 'result_models.dart';
import 'results_grid.dart';

/// The lower half of a query window: Results (grid or text), Messages,
/// Execution plan and Client Statistics tabs.
class ResultsPane extends ConsumerWidget {
  const ResultsPane({super.key, required this.controller});

  final QueryTabController controller;

  Future<void> _export(
    BuildContext context,
    WidgetRef ref,
    ResultSetBuffer data,
    String format,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      if (format == 'insert') {
        await Clipboard.setData(
          ClipboardData(text: ResultExport.inserts(data.columns, data.rows)),
        );
        messenger?.showSnackBar(
          SnackBar(
            content: Text('${data.rows.length} INSERT statements copied.'),
          ),
        );
        return;
      }
      final files = ref.read(fileServiceProvider);
      final (filter, content) = switch (format) {
        'tsv' => (
          FileTypeFilter.tsv,
          ResultExport.tsv(data.columns, data.rows),
        ),
        'json' => (
          FileTypeFilter.json,
          ResultExport.json(data.columns, data.rows),
        ),
        _ => (FileTypeFilter.csv, ResultExport.csv(data.columns, data.rows)),
      };
      final path = await files.pickSavePath(
        'Results.${filter.extensions.first}',
        [filter],
      );
      if (path == null) return;
      await files.writeText(path, content);
      messenger?.showSnackBar(
        SnackBar(content: Text('Saved ${data.rows.length} rows to $path.')),
      );
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  Future<void> _savePlan(
    BuildContext context,
    WidgetRef ref,
    PlanDocument document,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final files = ref.read(fileServiceProvider);
      final path = await files.pickSavePath('ExecutionPlan.sqlplan', [
        FileTypeFilter.plan,
      ]);
      if (path == null) return;
      await files.writeText(path, document.xml);
      messenger?.showSnackBar(SnackBar(content: Text('Plan saved to $path.')));
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final view = controller.view;
        final hasErrors = controller.messages.any((m) => m.isError);
        final showPlan = controller.plans.isNotEmpty;
        final showStats =
            controller.includeClientStatistics && controller.trials.isNotEmpty;
        final textMode = controller.resultsMode == ResultsMode.text;
        final effective = switch (view) {
          ResultsView.plan when !showPlan => ResultsView.results,
          ResultsView.statistics when !showStats => ResultsView.results,
          _ => view,
        };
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
                    icon: textMode ? Icons.notes : Icons.grid_on,
                    label: 'Results',
                    selected: effective == ResultsView.results,
                    onTap: () => controller.setView(ResultsView.results),
                  ),
                  _PaneTab(
                    key: const Key('results.tab.messages'),
                    icon: hasErrors
                        ? Icons.error_outline
                        : Icons.message_outlined,
                    iconColor: hasErrors ? scheme.error : null,
                    label: 'Messages',
                    selected: effective == ResultsView.messages,
                    onTap: () => controller.setView(ResultsView.messages),
                  ),
                  if (showPlan)
                    _PaneTab(
                      key: const Key('results.tab.plan'),
                      icon: Icons.account_tree_outlined,
                      label: 'Execution plan',
                      selected: effective == ResultsView.plan,
                      onTap: () => controller.setView(ResultsView.plan),
                    ),
                  if (showStats)
                    _PaneTab(
                      key: const Key('results.tab.statistics'),
                      icon: Icons.query_stats,
                      label: 'Client Statistics',
                      selected: effective == ResultsView.statistics,
                      onTap: () => controller.setView(ResultsView.statistics),
                    ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: switch (effective) {
                ResultsView.results when textMode => TextResultsView(
                  lines: controller.textLines,
                  running: controller.isRunning,
                ),
                ResultsView.results => _ResultSets(
                  controller: controller,
                  onExport: (data, format) =>
                      _export(context, ref, data, format),
                ),
                ResultsView.messages => MessagesView(
                  messages: controller.messages,
                  onLineTap: (line) => controller.revealLine?.call(line),
                ),
                ResultsView.plan => PlanView(
                  key: ObjectKey(controller.plans.first),
                  documents: List.of(controller.plans),
                  onSave: (doc) => _savePlan(context, ref, doc),
                ),
                ResultsView.statistics => ClientStatisticsView(
                  trials: controller.trials,
                ),
              },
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
  const _ResultSets({required this.controller, required this.onExport});

  final QueryTabController controller;
  final void Function(ResultSetBuffer data, String format) onExport;

  @override
  Widget build(BuildContext context) {
    final sets = controller.resultSets;
    final maxChars = controller.options.maxCharsGrid;
    if (sets.isEmpty) {
      return Center(
        child: Text(
          controller.isRunning
              ? 'Executing…'
              : (controller.resultsMode == ResultsMode.file
                    ? 'Results were written to a file. See Messages.'
                    : 'No results.'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (sets.length == 1) {
      return ResultsGrid(
        key: ObjectKey(sets.first),
        data: sets.first,
        onExport: onExport,
        maxCellChars: maxChars,
      );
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
            child: ResultsGrid(
              key: ObjectKey(sets[i]),
              data: sets[i],
              onExport: onExport,
              maxCellChars: maxChars,
            ),
          ),
        );
      },
    );
  }
}

/// SSMS "Results to Text": fixed-width text, virtualized by line.
class TextResultsView extends StatelessWidget {
  const TextResultsView({super.key, required this.lines, this.running = false});

  final List<String> lines;
  final bool running;

  @override
  Widget build(BuildContext context) {
    final mono = AppTheme.mono(context, size: 12.5);
    if (lines.isEmpty) {
      return Center(child: Text(running ? 'Executing…' : 'No results.'));
    }
    return Stack(
      children: [
        SelectionArea(
          child: ListView.builder(
            key: const Key('results.text'),
            padding: const EdgeInsets.all(8),
            itemCount: lines.length,
            itemExtent: 18,
            itemBuilder: (context, i) => Text(
              lines[i],
              style: mono,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.clip,
            ),
          ),
        ),
        Positioned(
          right: 8,
          top: 4,
          child: IconButton(
            tooltip: 'Copy all',
            iconSize: 16,
            icon: const Icon(Icons.copy_all),
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: lines.join('\n'))),
          ),
        ),
      ],
    );
  }
}

/// The Client Statistics tab: one column per trial (newest first) plus
/// the average, as in SSMS.
class ClientStatisticsView extends StatelessWidget {
  const ClientStatisticsView({super.key, required this.trials});

  final List<ClientStatisticsTrial> trials;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = AppTheme.mono(context, size: 12);
    final ordered = trials.reversed.toList();
    String two(int v) => v.toString().padLeft(2, '0');
    String time(DateTime t) =>
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';

    TableRow row(
      List<String> cells, {
      bool header = false,
      bool section = false,
    }) {
      return TableRow(
        decoration: BoxDecoration(
          color: section ? scheme.surfaceContainerHigh : null,
        ),
        children: [
          for (var i = 0; i < cells.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Text(
                cells[i],
                textAlign: i == 0 ? TextAlign.left : TextAlign.right,
                style: (header || section)
                    ? mono.copyWith(fontWeight: FontWeight.w600)
                    : mono,
              ),
            ),
        ],
      );
    }

    final columnCount = ordered.length + 2;
    final rows = <TableRow>[
      row([
        '',
        for (var i = 0; i < ordered.length; i++) 'Trial ${trials.length - i}',
        'Average',
      ], header: true),
      row(['Client Execution Time', for (final t in ordered) time(t.time), '']),
    ];
    for (final (title, items) in clientStatisticsSections) {
      rows.add(
        row([title, for (var i = 1; i < columnCount; i++) ''], section: true),
      );
      for (final r in items) {
        rows.add(
          row([
            r.label,
            for (final t in ordered) '${r.value(t)}',
            averageText(r, trials),
          ]),
        );
      }
    }
    return SingleChildScrollView(
      key: const Key('results.statistics'),
      padding: const EdgeInsets.all(8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: scheme.outlineVariant, width: 0.5),
          children: rows,
        ),
      ),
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
