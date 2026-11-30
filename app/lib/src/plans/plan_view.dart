import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tsql_language/tsql_language.dart';

import '../theme/app_theme.dart';
import 'plan_document.dart';
import 'plan_layout.dart';

/// Graphical execution plan(s), SSMS-style: per statement a header with
/// its cost relative to the batch and any missing-index hint, then the
/// operator tree (root on the left). Zoom/pan, hover tooltips and a
/// properties panel for the selected operator.
class PlanView extends StatefulWidget {
  const PlanView({super.key, required this.documents, this.onSave});

  final List<PlanDocument> documents;

  /// "Save Execution Plan As…" for the document of the selected statement.
  final void Function(PlanDocument document)? onSave;

  @override
  State<PlanView> createState() => _PlanViewState();
}

class _Statement {
  _Statement(this.document, this.statement, this.number, this.costPercent);
  final PlanDocument document;
  final PlanStatement statement;
  final int number;
  final double costPercent;
}

class _PlanViewState extends State<PlanView> {
  final _transform = TransformationController();
  _Statement? _selectedStatement;
  PlanNode? _selectedNode;
  bool _showProperties = true;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  List<_Statement> _statements() {
    final all = <(PlanDocument, PlanStatement)>[
      for (final d in widget.documents)
        if (d.plan != null)
          for (final s in d.plan!.statements) (d, s),
    ];
    final total = all.fold<double>(0, (sum, e) => sum + e.$2.subtreeCost);
    return [
      for (var i = 0; i < all.length; i++)
        _Statement(
          all[i].$1,
          all[i].$2,
          i + 1,
          total <= 0 ? 0 : all[i].$2.subtreeCost / total * 100,
        ),
    ];
  }

  void _zoom(double factor) {
    final m = _transform.value.clone()..scaleByDouble(factor, factor, 1, 1);
    _transform.value = m;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final errors = [
      for (final d in widget.documents)
        if (d.error != null) d.error.toString(),
    ];
    final statements = _statements();
    if (statements.isEmpty) {
      return Center(
        child: Text(
          errors.isEmpty
              ? 'No execution plan.'
              : 'Could not read the execution plan: ${errors.first}',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }

    final content = Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final s in statements) ...[
            _StatementHeader(
              item: s,
              selected: identical(_selectedStatement, s),
              onTap: () => setState(() {
                _selectedStatement = s;
                _selectedNode = null;
              }),
            ),
            const SizedBox(height: 8),
            if (s.statement.root != null)
              _PlanDiagram(
                statement: s.statement,
                selected: _selectedNode,
                onSelect: (node) => setState(() {
                  _selectedStatement = s;
                  _selectedNode = node;
                }),
              ),
            const SizedBox(height: 28),
          ],
        ],
      ),
    );

    final selected = _selectedStatement ?? statements.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 32,
          color: scheme.surfaceContainerLow,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              IconButton(
                key: const Key('plan.zoomIn'),
                tooltip: 'Zoom in',
                iconSize: 16,
                icon: const Icon(Icons.zoom_in),
                onPressed: () => _zoom(1.2),
              ),
              IconButton(
                tooltip: 'Zoom out',
                iconSize: 16,
                icon: const Icon(Icons.zoom_out),
                onPressed: () => _zoom(1 / 1.2),
              ),
              IconButton(
                tooltip: 'Reset zoom',
                iconSize: 16,
                icon: const Icon(Icons.fit_screen),
                onPressed: () => _transform.value = Matrix4.identity(),
              ),
              if (widget.onSave != null)
                IconButton(
                  key: const Key('plan.save'),
                  tooltip: 'Save Execution Plan As…',
                  iconSize: 16,
                  icon: const Icon(Icons.save_outlined),
                  onPressed: () => widget.onSave!(selected.document),
                ),
              const Spacer(),
              if (statements.first.document.plan?.isActual ?? false)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    'Actual execution plan',
                    style: TextStyle(fontSize: 12, color: scheme.primary),
                  ),
                )
              else
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(
                    'Estimated execution plan',
                    style: TextStyle(fontSize: 12, color: scheme.tertiary),
                  ),
                ),
              IconButton(
                tooltip: _showProperties ? 'Hide properties' : 'Properties',
                iconSize: 16,
                icon: const Icon(Icons.view_list),
                onPressed: () =>
                    setState(() => _showProperties = !_showProperties),
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRect(
                  child: InteractiveViewer(
                    transformationController: _transform,
                    constrained: false,
                    minScale: 0.15,
                    maxScale: 3,
                    boundaryMargin: const EdgeInsets.all(400),
                    child: content,
                  ),
                ),
              ),
              if (_showProperties) ...[
                const VerticalDivider(width: 1),
                SizedBox(
                  width: 300,
                  child: _PropertiesPanel(
                    statement: selected.statement,
                    node: _selectedNode,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _StatementHeader extends StatelessWidget {
  const _StatementHeader({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _Statement item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = AppTheme.mono(context, size: 12);
    final text = item.statement.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    return GestureDetector(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 1100),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          border: Border.all(
            color: selected ? scheme.primary : Colors.transparent,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Query ${item.number}: Query cost (relative to the batch): '
              '${item.costPercent.round()}%',
              key: Key('plan.header.${item.number}'),
              style: mono.copyWith(fontWeight: FontWeight.w600),
            ),
            Text(
              text.length > 400 ? '${text.substring(0, 400)}…' : text,
              style: mono,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            for (final mi in item.statement.missingIndexes)
              _MissingIndexHint(index: mi),
          ],
        ),
      ),
    );
  }
}

class _MissingIndexHint extends StatelessWidget {
  const _MissingIndexHint({required this.index});

  final MissingIndex index;

  @override
  Widget build(BuildContext context) {
    final green = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF6CCB5F)
        : const Color(0xFF107C10);
    final mono = AppTheme.mono(context, size: 12).copyWith(color: green);
    final keys = [...index.equalityColumns, ...index.inequalityColumns];
    final include = index.includeColumns.isEmpty
        ? ''
        : ' INCLUDE (${index.includeColumns.join(', ')})';
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              'Missing Index (Impact ${index.impact.toStringAsFixed(2)}): '
              'CREATE NONCLUSTERED INDEX [<Name of Missing Index, sysname,>] '
              'ON ${index.database}.${index.schema}.${index.table} '
              '(${keys.join(', ')})$include',
              key: const Key('plan.missingIndex'),
              style: mono,
            ),
          ),
          IconButton(
            key: const Key('plan.copyIndex'),
            tooltip: 'Copy CREATE INDEX statement',
            iconSize: 14,
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.copy, color: green),
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: index.createStatement),
              );
              if (!context.mounted) return;
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                const SnackBar(content: Text('CREATE INDEX statement copied.')),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _PlanDiagram extends StatelessWidget {
  const _PlanDiagram({
    required this.statement,
    required this.selected,
    required this.onSelect,
  });

  final PlanStatement statement;
  final PlanNode? selected;
  final void Function(PlanNode? node) onSelect;

  @override
  Widget build(BuildContext context) {
    final root = statement.root!;
    final layout = PlanLayout.of(root);
    final nodes = {for (final n in root.descendantsAndSelf) n.id: n};
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: layout.size.width,
      height: layout.size.height,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _EdgePainter(layout, scheme.onSurfaceVariant),
            ),
          ),
          Positioned.fromRect(
            rect: layout.boxes[-1]!,
            child: _StatementNode(
              type: statement.type,
              onTap: () => onSelect(null),
            ),
          ),
          for (final entry in nodes.entries)
            Positioned.fromRect(
              rect: layout.boxes[entry.key]!,
              child: _OperatorNode(
                node: entry.value,
                selected: identical(selected, entry.value),
                onTap: () => onSelect(entry.value),
              ),
            ),
        ],
      ),
    );
  }
}

class _EdgePainter extends CustomPainter {
  _EdgePainter(this.layout, this.color);

  final PlanLayout layout;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: 0.7)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.butt;
    for (final e in layout.edges) {
      final p = layout.boxes[e.parent];
      final c = layout.boxes[e.child];
      if (p == null || c == null) continue;
      final start = Offset(c.left, c.top + 30); // child, at its icon
      final end = Offset(p.right, p.top + 30); // parent
      final midX = (start.dx + end.dx) / 2;
      paint.strokeWidth = e.thickness;
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..lineTo(midX, start.dy)
        ..lineTo(midX, end.dy)
        ..lineTo(end.dx + 7, end.dy);
      canvas.drawPath(path, paint);
      // Arrow head pointing at the parent (data flows right to left).
      final head = Path()
        ..moveTo(end.dx, end.dy)
        ..lineTo(end.dx + 8, end.dy - 5 - e.thickness / 2)
        ..lineTo(end.dx + 8, end.dy + 5 + e.thickness / 2)
        ..close();
      canvas.drawPath(
        head,
        Paint()
          ..color = paint.color
          ..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.layout != layout || old.color != color;
}

class _StatementNode extends StatelessWidget {
  const _StatementNode({required this.type, required this.onTap});

  final String type;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Icon(Icons.play_arrow, size: 36, color: scheme.primary),
          Text(type, style: const TextStyle(fontWeight: FontWeight.w600)),
          const Text('Cost: 0 %', style: TextStyle(fontSize: 11.5)),
        ],
      ),
    );
  }
}

/// Icon for an operator family (Material icons; not SSMS artwork).
IconData operatorIcon(String physicalOp, String logicalOp) {
  final p = physicalOp.toLowerCase();
  final l = logicalOp.toLowerCase();
  if (p.contains('seek')) return Icons.search;
  if (p.contains('lookup')) return Icons.key;
  if (p.contains('scan') && p.contains('constant')) return Icons.data_object;
  if (p.contains('scan')) return Icons.table_rows;
  if (p.contains('nested loops') ||
      p.contains('merge join') ||
      p.contains('adaptive join') ||
      (p.contains('hash match') && l.contains('join'))) {
    if (l.contains('left') || l.contains('right')) return Icons.join_left;
    if (l.contains('full')) return Icons.join_full;
    return Icons.join_inner;
  }
  if (l.contains('aggregate') || p.contains('aggregate')) {
    return Icons.functions;
  }
  if (p.contains('sort')) return Icons.sort;
  if (p.contains('compute scalar')) return Icons.calculate;
  if (p.contains('filter')) return Icons.filter_alt;
  if (p.contains('top')) return Icons.vertical_align_top;
  if (p.contains('parallelism')) return Icons.call_split;
  if (p.contains('spool')) return Icons.inventory_2;
  if (p.contains('insert') ||
      p.contains('update') ||
      p.contains('delete') ||
      p.contains('merge')) {
    return Icons.edit_note;
  }
  if (p.contains('concatenation')) return Icons.merge;
  return Icons.account_tree;
}

class _OperatorNode extends StatelessWidget {
  const _OperatorNode({
    required this.node,
    required this.selected,
    required this.onTap,
  });

  final PlanNode node;
  final bool selected;
  final VoidCallback onTap;

  /// Actual vs estimated rows, SSMS-style "123 of 456 (27%)".
  static String? rowsText(PlanNode n) {
    final actual = n.actualRows;
    if (actual == null) return null;
    final estimated = n.estimatedRows * (n.estimatedExecutions ?? 1);
    final pct = estimated <= 0 ? 0 : (actual / estimated * 100).round();
    return '$actual of\n${_fmt(estimated)} ($pct%)';
  }

  /// Estimates off by more than 10x either way.
  static bool estimateIsOff(PlanNode n) {
    final actual = n.actualRows;
    if (actual == null) return false;
    final estimated = n.estimatedRows * (n.estimatedExecutions ?? 1);
    if (estimated <= 0) return actual > 10;
    final ratio = actual / estimated;
    return ratio > 10 || (actual > 0 && ratio < 0.1);
  }

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = rowsText(node);
    final off = estimateIsOff(node);
    final label = node.logicalOp != node.physicalOp && node.logicalOp.isNotEmpty
        ? '${node.physicalOp}\n(${node.logicalOp})'
        : node.physicalOp;
    final object = [
      if (node.objectName != null) node.objectName!,
      if (node.indexName != null) node.indexName!,
    ].join('.');
    final tooltip = StringBuffer()
      ..writeln(node.physicalOp)
      ..writeln('Logical Operation: ${node.logicalOp}')
      ..writeln(
        'Estimated Operator Cost: '
        '${node.operatorCost.toStringAsFixed(6)} '
        '(${node.costPercent.round()}%)',
      )
      ..writeln(
        'Estimated Subtree Cost: ${node.subtreeCost.toStringAsFixed(6)}',
      )
      ..writeln('Estimated Number of Rows: ${_fmt(node.estimatedRows)}');
    if (node.actualRows != null) {
      tooltip.writeln('Actual Number of Rows: ${node.actualRows}');
    }
    if (object.isNotEmpty) tooltip.writeln('Object: $object');
    if (node.predicate != null) tooltip.writeln('Predicate: ${node.predicate}');
    if (node.seekPredicate != null) {
      tooltip.writeln('Seek Predicates: ${node.seekPredicate}');
    }
    for (final w in node.warnings) {
      tooltip.writeln('Warning: $w');
    }

    return Tooltip(
      message: tooltip.toString().trimRight(),
      waitDuration: const Duration(milliseconds: 400),
      child: GestureDetector(
        key: Key('plan.node.${node.id}'),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            color: selected ? scheme.primary.withValues(alpha: 0.12) : null,
            border: Border.all(
              color: selected ? scheme.primary : Colors.transparent,
            ),
            borderRadius: BorderRadius.circular(4),
          ),
          padding: const EdgeInsets.all(2),
          // Clip rather than overflow with large fonts.
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            child: Column(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      operatorIcon(node.physicalOp, node.logicalOp),
                      size: 34,
                      color: scheme.primary,
                    ),
                    if (node.warnings.isNotEmpty)
                      const Positioned(
                        right: -10,
                        bottom: -4,
                        child: Icon(
                          Icons.warning_amber,
                          size: 16,
                          color: Color(0xFFE6A100),
                        ),
                      ),
                    if (node.parallel)
                      Positioned(
                        left: -12,
                        bottom: -4,
                        child: Icon(
                          Icons.call_split,
                          size: 14,
                          color: scheme.tertiary,
                        ),
                      ),
                  ],
                ),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, height: 1.15),
                ),
                if (object.isNotEmpty)
                  Text(
                    object,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                Text(
                  'Cost: ${node.costPercent.round()} %',
                  style: const TextStyle(fontSize: 11),
                ),
                if (rows != null)
                  Text(
                    rows.replaceAll('\n', ' '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: off ? const Color(0xFFD13438) : null,
                      fontWeight: off ? FontWeight.w600 : null,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PropertiesPanel extends StatelessWidget {
  const _PropertiesPanel({required this.statement, required this.node});

  final PlanStatement statement;
  final PlanNode? node;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final entries = <(String, String)>[];
    final n = node;
    if (n == null) {
      entries
        ..add(('Statement', statement.type))
        ..add(('Estimated Subtree Cost', statement.subtreeCost.toString()));
      if (statement.estimatedRows != null) {
        entries.add(('Estimated Number of Rows', '${statement.estimatedRows}'));
      }
      entries.addAll(statement.properties.entries.map((e) => (e.key, e.value)));
      for (final w in statement.warnings) {
        entries.add(('Warning', w));
      }
    } else {
      entries
        ..add(('Physical Operation', n.physicalOp))
        ..add(('Logical Operation', n.logicalOp))
        ..add(('Node ID', '${n.id}'));
      if (n.actualRows != null) {
        entries.add(('Actual Number of Rows', '${n.actualRows}'));
      }
      if (n.actualExecutions != null) {
        entries.add(('Actual Executions', '${n.actualExecutions}'));
      }
      if (n.actualElapsedMs != null) {
        entries.add(('Actual Elapsed Time (ms)', '${n.actualElapsedMs}'));
      }
      entries
        ..add(('Estimated Number of Rows', '${n.estimatedRows}'))
        ..add(('Estimated I/O Cost', '${n.estimatedIo}'))
        ..add(('Estimated CPU Cost', '${n.estimatedCpu}'))
        ..add((
          'Estimated Operator Cost',
          '${n.operatorCost.toStringAsFixed(6)} (${n.costPercent.round()}%)',
        ))
        ..add(('Estimated Subtree Cost', '${n.subtreeCost}'));
      if (n.estimatedExecutions != null) {
        entries.add((
          'Estimated Number of Executions',
          '${n.estimatedExecutions}',
        ));
      }
      if (n.objectName != null) entries.add(('Object', n.objectName!));
      if (n.indexName != null) entries.add(('Index', n.indexName!));
      if (n.seekPredicate != null) {
        entries.add(('Seek Predicates', n.seekPredicate!));
      }
      if (n.predicate != null) entries.add(('Predicate', n.predicate!));
      if (n.executionMode != null) {
        entries.add(('Execution Mode', n.executionMode!));
      }
      entries.add(('Parallel', n.parallel ? 'True' : 'False'));
      if (n.outputColumns.isNotEmpty) {
        entries.add(('Output List', n.outputColumns.join(', ')));
      }
      for (final w in n.warnings) {
        entries.add(('Warning', w));
      }
      entries.addAll(n.properties.entries.map((e) => (e.key, e.value)));
    }
    return Container(
      color: scheme.surfaceContainerLowest,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              n == null
                  ? 'Statement properties'
                  : 'Properties: ${n.physicalOp}',
              key: const Key('plan.properties.title'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const Divider(),
          Expanded(
            child: SelectionArea(
              child: ListView.builder(
                itemCount: entries.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 120,
                        child: Text(
                          entries[i].$1,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          entries[i].$2,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows a `.sqlplan` file in a full-size dialog.
Future<void> showPlanViewerDialog(
  BuildContext context,
  String title,
  PlanDocument document,
) {
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(child: PlanView(documents: [document])),
        ],
      ),
    ),
  );
}
