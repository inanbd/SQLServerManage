/// Execution plans from showplan XML (`SET SHOWPLAN_XML ON` for estimated
/// plans, `SET STATISTICS XML ON` for actual plans).
library;

import 'package:xml/xml.dart';

/// A whole showplan document: one entry per statement.
class ShowPlan {
  const ShowPlan({required this.statements, required this.isActual});

  final List<PlanStatement> statements;

  /// Whether runtime counters (actual rows, executions, time) are present.
  final bool isActual;

  /// Parses a `ShowPlanXML` document.
  ///
  /// Throws [FormatException] when [xml] is not a showplan.
  static ShowPlan parse(String xml) => _parseShowPlan(xml);

  /// Whether [value] looks like a showplan document (to detect plan
  /// result-set cells).
  static bool looksLikeShowPlan(Object? value) =>
      value is String &&
      value.contains('<ShowPlanXML') &&
      value.contains('schemas.microsoft.com/sqlserver/2004/07/showplan');
}

class PlanStatement {
  const PlanStatement({
    required this.text,
    required this.type,
    required this.subtreeCost,
    required this.estimatedRows,
    required this.root,
    required this.costPercentOfBatch,
    this.missingIndexes = const [],
    this.warnings = const [],
    this.properties = const {},
  });

  /// `StatementText`.
  final String text;

  /// `StatementType`, e.g. `SELECT`, `INSERT`, `COND`, `ASSIGN`.
  final String type;

  /// `StatementSubTreeCost` (0 when absent).
  final double subtreeCost;
  final double? estimatedRows;

  /// Root operator; `null` for statements without a query plan
  /// (e.g. `SET`, `DECLARE`).
  final PlanNode? root;

  /// This statement's share of the batch cost, 0-100 ("Query cost
  /// (relative to the batch)" in SSMS).
  final double costPercentOfBatch;

  final List<MissingIndex> missingIndexes;

  /// Plan-level warnings (implicit conversions, memory grants, ...).
  final List<String> warnings;

  /// Other interesting attributes (optimization level, DOP, compile time,
  /// cardinality estimation model, memory grant, ...), display-ready.
  final Map<String, String> properties;
}

class PlanNode {
  const PlanNode({
    required this.id,
    required this.physicalOp,
    required this.logicalOp,
    required this.estimatedRows,
    required this.estimatedIo,
    required this.estimatedCpu,
    required this.subtreeCost,
    required this.operatorCost,
    required this.costPercent,
    required this.children,
    this.estimatedExecutions,
    this.actualRows,
    this.actualExecutions,
    this.actualElapsedMs,
    this.objectName,
    this.indexName,
    this.outputColumns = const [],
    this.predicate,
    this.seekPredicate,
    this.parallel = false,
    this.executionMode,
    this.warnings = const [],
    this.properties = const {},
  });

  /// `NodeId`.
  final int id;
  final String physicalOp;
  final String logicalOp;

  /// Estimated rows per execution.
  final double estimatedRows;
  final double estimatedIo;
  final double estimatedCpu;
  final double? estimatedExecutions;

  /// `EstimatedTotalSubtreeCost`.
  final double subtreeCost;

  /// This operator's own cost (subtree cost minus the children's).
  final double operatorCost;

  /// Operator cost as a share of the statement, 0-100 ("Cost: 42%").
  final double costPercent;

  /// Runtime counters summed over threads (actual plans only).
  final int? actualRows;
  final int? actualExecutions;
  final int? actualElapsedMs;

  /// `[db].[schema].[table]` the operator reads or writes, if any.
  final String? objectName;
  final String? indexName;

  final List<String> outputColumns;
  final String? predicate;
  final String? seekPredicate;
  final bool parallel;

  /// `Row` or `Batch`.
  final String? executionMode;

  /// Operator warnings (no join predicate, spills, missing statistics...).
  final List<String> warnings;

  /// Remaining attributes for the properties grid, display-ready.
  final Map<String, String> properties;

  final List<PlanNode> children;

  /// Thickness hint for the arrow to the parent: actual rows when known,
  /// else estimated rows * estimated executions.
  double get flowRows =>
      (actualRows ?? (estimatedRows * (estimatedExecutions ?? 1))).toDouble();

  Iterable<PlanNode> get descendantsAndSelf sync* {
    yield this;
    for (final c in children) {
      yield* c.descendantsAndSelf;
    }
  }
}

class MissingIndex {
  const MissingIndex({
    required this.impact,
    required this.database,
    required this.schema,
    required this.table,
    this.equalityColumns = const [],
    this.inequalityColumns = const [],
    this.includeColumns = const [],
  });

  /// Estimated improvement, 0-100.
  final double impact;
  final String database;
  final String schema;
  final String table;
  final List<String> equalityColumns;
  final List<String> inequalityColumns;
  final List<String> includeColumns;

  /// Suggested `CREATE NONCLUSTERED INDEX` statement (as SSMS shows it).
  String get createStatement {
    final keys = [...equalityColumns, ...inequalityColumns].join(', ');
    final include = includeColumns.isEmpty
        ? ''
        : '\nINCLUDE (${includeColumns.join(', ')})';
    return 'CREATE NONCLUSTERED INDEX [<Name of Missing Index, sysname,>]\n'
        'ON $database.$schema.$table ($keys)$include';
  }
}

// ------------------------------------------------------------------ parser

String _local(XmlElement e) => e.name.local;

Iterable<XmlElement> _children(XmlElement e, String name) =>
    e.childElements.where((c) => _local(c) == name);

XmlElement? _child(XmlElement e, String name) {
  for (final c in e.childElements) {
    if (_local(c) == name) return c;
  }
  return null;
}

double? _num(XmlElement e, String attr) {
  final v = e.getAttribute(attr);
  return v == null ? null : double.tryParse(v);
}

/// Descendant elements named [name], not looking inside nested RelOps.
Iterable<XmlElement> _ownDescendants(XmlElement e, String name) sync* {
  for (final c in e.childElements) {
    if (_local(c) == 'RelOp') continue;
    if (_local(c) == name) yield c;
    yield* _ownDescendants(c, name);
  }
}

/// RelOps directly below [e] (through operator elements, not through
/// other RelOps).
List<XmlElement> _childRelOps(XmlElement e) {
  final out = <XmlElement>[];
  void walk(XmlElement x) {
    for (final c in x.childElements) {
      if (_local(c) == 'RelOp') {
        out.add(c);
      } else {
        walk(c);
      }
    }
  }

  walk(e);
  return out;
}

ShowPlan _parseShowPlan(String xml) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(xml);
  } on XmlException catch (e) {
    throw FormatException('Not a valid showplan document: ${e.message}');
  }
  final root = doc.rootElement;
  if (_local(root) != 'ShowPlanXML') {
    throw const FormatException('Not a showplan document (no ShowPlanXML).');
  }

  final statementElements = root.descendantElements
      .where((e) =>
          _local(e).startsWith('Stmt') && e.getAttribute('StatementText') != null)
      .toList();
  final isActual = root.descendantElements
      .any((e) => _local(e) == 'RunTimeCountersPerThread');

  final costs = [
    for (final s in statementElements)
      _num(s, 'StatementSubTreeCost') ?? 0.0,
  ];
  final totalCost = costs.fold<double>(0, (a, b) => a + b);

  final statements = <PlanStatement>[];
  for (var i = 0; i < statementElements.length; i++) {
    final s = statementElements[i];
    final queryPlan = _child(s, 'QueryPlan') ??
        _child(_child(s, 'Condition') ?? s, 'QueryPlan');
    final relOp = queryPlan == null ? null : _child(queryPlan, 'RelOp');
    final cost = costs[i];
    final root = relOp == null
        ? null
        : _parseRelOp(relOp, cost > 0 ? cost : (_num(relOp, 'EstimatedTotalSubtreeCost') ?? 0));

    final props = <String, String>{};
    for (final a in const [
      'StatementOptmLevel',
      'StatementOptmEarlyAbortReason',
      'CardinalityEstimationModelVersion',
      'QueryHash',
      'QueryPlanHash',
      'RetrievedFromCache',
      'StatementEstRows',
      'StatementSubTreeCost',
    ]) {
      final v = s.getAttribute(a);
      if (v != null) props[_humanize(a)] = v;
    }
    if (queryPlan != null) {
      for (final a in queryPlan.attributes) {
        props[_humanize(a.name.local)] = a.value;
      }
      final timeStats = _child(queryPlan, 'QueryTimeStats');
      if (timeStats != null) {
        for (final a in timeStats.attributes) {
          props['Query ${_humanize(a.name.local)} (ms)'] = a.value;
        }
      }
      final grant = _child(queryPlan, 'MemoryGrantInfo');
      if (grant != null) {
        for (final a in grant.attributes) {
          props['Memory Grant: ${_humanize(a.name.local)}'] = a.value;
        }
      }
    }

    statements.add(PlanStatement(
      text: s.getAttribute('StatementText')!.trim(),
      type: s.getAttribute('StatementType') ?? _local(s),
      subtreeCost: cost,
      estimatedRows: _num(s, 'StatementEstRows'),
      root: root,
      costPercentOfBatch: totalCost > 0
          ? cost / totalCost * 100
          : (statementElements.length == 1 ? 100 : 0),
      missingIndexes:
          queryPlan == null ? const [] : _missingIndexes(queryPlan),
      warnings: queryPlan == null
          ? const []
          : [
              for (final w in _children(queryPlan, 'Warnings'))
                ..._describeWarnings(w),
            ],
      properties: props,
    ));
  }
  return ShowPlan(statements: statements, isActual: isActual);
}

PlanNode _parseRelOp(XmlElement e, double statementCost) {
  final children = [
    for (final c in _childRelOps(e)) _parseRelOp(c, statementCost),
  ];
  final subtree = _num(e, 'EstimatedTotalSubtreeCost') ?? 0;
  final childCost =
      children.fold<double>(0, (sum, c) => sum + c.subtreeCost);
  var own = subtree - childCost;
  if (own < 0) own = 0;

  // Runtime counters, summed over threads.
  int? actualRows, actualExecutions, elapsed;
  final runtime = _child(e, 'RunTimeInformation');
  if (runtime != null) {
    var rows = 0, execs = 0, maxElapsed = 0;
    for (final t in _children(runtime, 'RunTimeCountersPerThread')) {
      rows += int.tryParse(t.getAttribute('ActualRows') ?? '') ?? 0;
      execs += int.tryParse(t.getAttribute('ActualExecutions') ?? '') ?? 0;
      final ms = int.tryParse(t.getAttribute('ActualElapsedms') ?? '') ?? 0;
      if (ms > maxElapsed) maxElapsed = ms;
    }
    actualRows = rows;
    actualExecutions = execs;
    elapsed = maxElapsed;
  }

  // The operator element (IndexScan, Hash, NestedLoops, ...).
  XmlElement? op;
  for (final c in e.childElements) {
    if (!const {
      'OutputList',
      'RunTimeInformation',
      'RunTimePartitionSummary',
      'MemoryFractions',
      'Warnings',
      'InternalInfo',
    }.contains(_local(c))) {
      op = c;
      break;
    }
  }

  String? objectName, indexName;
  String? predicate, seekPredicate;
  final props = <String, String>{};
  for (final a in e.attributes) {
    props[_humanize(a.name.local)] = a.value;
  }
  if (op != null) {
    for (final a in op.attributes) {
      props[_humanize(a.name.local)] = a.value;
    }
    final obj = _ownDescendants(op, 'Object').firstOrNull;
    if (obj != null) {
      final parts = [
        obj.getAttribute('Database'),
        obj.getAttribute('Schema'),
        obj.getAttribute('Table'),
      ].whereType<String>().toList();
      objectName = parts.isEmpty ? null : parts.join('.');
      indexName = obj.getAttribute('Index');
      final alias = obj.getAttribute('Alias');
      if (alias != null) props['Alias'] = alias;
      if (indexName != null) props['Index'] = indexName;
      if (objectName != null) props['Object'] = objectName;
    }
    final pred = _ownDescendants(op, 'Predicate').firstOrNull;
    if (pred != null) predicate = _scalarString(pred);
    final seek = _ownDescendants(op, 'SeekPredicates').firstOrNull;
    if (seek != null) {
      final parts = [
        for (final s in seek.descendantElements)
          if (_local(s) == 'ScalarOperator' &&
              s.getAttribute('ScalarString') != null)
            s.getAttribute('ScalarString')!,
      ];
      final keys = [
        for (final c in seek.descendantElements)
          if (_local(c) == 'RangeColumns')
            for (final r in _children(c, 'ColumnReference')) _columnName(r),
      ];
      seekPredicate = keys.isEmpty
          ? parts.join(', ')
          : [
              for (var i = 0; i < keys.length && i < parts.length; i++)
                '${keys[i]} = ${parts[i]}',
            ].join(' AND ');
    }
  }

  final outputColumns = [
    for (final c in _children(_child(e, 'OutputList') ?? e, 'ColumnReference'))
      _columnName(c),
  ];

  final warnings = [
    for (final w in _children(e, 'Warnings')) ..._describeWarnings(w),
  ];

  final rebinds = _num(e, 'EstimateRebinds') ?? 0;
  final rewinds = _num(e, 'EstimateRewinds') ?? 0;

  return PlanNode(
    id: int.tryParse(e.getAttribute('NodeId') ?? '') ?? 0,
    physicalOp: e.getAttribute('PhysicalOp') ?? '?',
    logicalOp: e.getAttribute('LogicalOp') ?? '?',
    estimatedRows: _num(e, 'EstimateRows') ?? 0,
    estimatedIo: _num(e, 'EstimateIO') ?? 0,
    estimatedCpu: _num(e, 'EstimateCPU') ?? 0,
    estimatedExecutions: rebinds + rewinds + 1,
    subtreeCost: subtree,
    operatorCost: own,
    costPercent: statementCost > 0 ? own / statementCost * 100 : 0,
    actualRows: actualRows,
    actualExecutions: actualExecutions,
    actualElapsedMs: elapsed,
    objectName: objectName,
    indexName: indexName,
    outputColumns: outputColumns,
    predicate: predicate,
    seekPredicate: seekPredicate,
    parallel: e.getAttribute('Parallel') == '1' ||
        e.getAttribute('Parallel') == 'true',
    executionMode: e.getAttribute('ActualExecutionMode') ??
        e.getAttribute('EstimatedExecutionMode'),
    warnings: warnings,
    properties: props,
    children: children,
  );
}

String? _scalarString(XmlElement e) {
  for (final d in e.descendantElements) {
    if (_local(d) == 'ScalarOperator') return d.getAttribute('ScalarString');
  }
  return null;
}

String _columnName(XmlElement c) {
  final column = c.getAttribute('Column') ?? '?';
  final owner = c.getAttribute('Alias') ?? c.getAttribute('Table');
  return owner == null ? column : '$owner.$column';
}

List<MissingIndex> _missingIndexes(XmlElement queryPlan) {
  final out = <MissingIndex>[];
  final container = _child(queryPlan, 'MissingIndexes');
  if (container == null) return out;
  for (final group in _children(container, 'MissingIndexGroup')) {
    final impact = _num(group, 'Impact') ?? 0;
    for (final mi in _children(group, 'MissingIndex')) {
      List<String> columns(String usage) => [
            for (final g in _children(mi, 'ColumnGroup'))
              if (g.getAttribute('Usage') == usage)
                for (final c in _children(g, 'Column'))
                  c.getAttribute('Name') ?? '?',
          ];
      out.add(MissingIndex(
        impact: impact,
        database: mi.getAttribute('Database') ?? '',
        schema: mi.getAttribute('Schema') ?? '',
        table: mi.getAttribute('Table') ?? '',
        equalityColumns: columns('EQUALITY'),
        inequalityColumns: columns('INEQUALITY'),
        includeColumns: columns('INCLUDE'),
      ));
    }
  }
  out.sort((a, b) => b.impact.compareTo(a.impact));
  return out;
}

List<String> _describeWarnings(XmlElement w) {
  final out = <String>[];
  for (final a in w.attributes) {
    if (a.value == 'true' || a.value == '1') out.add(_humanize(a.name.local));
  }
  for (final c in w.childElements) {
    final name = _humanize(_local(c));
    final details = [
      for (final a in c.attributes) '${_humanize(a.name.local)}: ${a.value}',
    ];
    if (_local(c) == 'ColumnsWithNoStatistics') {
      final cols = [
        for (final r in c.descendantElements)
          if (_local(r) == 'ColumnReference') _columnName(r),
      ];
      out.add('$name: ${cols.join(', ')}');
    } else {
      out.add(details.isEmpty ? name : '$name (${details.join(', ')})');
    }
  }
  return out;
}

/// `EstimatedTotalSubtreeCost` -> `Estimated Total Subtree Cost`.
String _humanize(String name) {
  final b = StringBuffer();
  for (var i = 0; i < name.length; i++) {
    final c = name[i];
    final isUpper = c.toUpperCase() == c && c.toLowerCase() != c;
    if (i > 0 && isUpper) {
      final prev = name[i - 1];
      final prevLower = prev.toLowerCase() == prev && prev.toUpperCase() != prev;
      final nextLower = i + 1 < name.length &&
          name[i + 1].toLowerCase() == name[i + 1] &&
          name[i + 1].toUpperCase() != name[i + 1];
      final prevUpper = prev.toUpperCase() == prev && prev.toLowerCase() != prev;
      if (prevLower || (prevUpper && nextLower)) b.write(' ');
    }
    b.write(c);
  }
  return b.toString();
}
