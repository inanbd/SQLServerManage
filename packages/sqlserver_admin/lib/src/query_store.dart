import 'package:sqlserver_tds/sqlserver_tds.dart';

class QueryStoreOptions {
  const QueryStoreOptions({
    required this.desiredState,
    required this.actualState,
    required this.currentStorageMb,
    required this.maxStorageMb,
    required this.captureMode,
    required this.staleQueryThresholdDays,
    required this.intervalLengthMinutes,
    this.readonlyReason,
  });

  /// `OFF`, `READ_ONLY`, `READ_WRITE`.
  final String desiredState;
  final String actualState;
  final int currentStorageMb;
  final int maxStorageMb;

  /// `ALL`, `AUTO`, `NONE`, `CUSTOM`.
  final String captureMode;
  final int staleQueryThresholdDays;
  final int intervalLengthMinutes;
  final int? readonlyReason;

  bool get isEnabled => actualState != 'OFF';
}

/// Query Store options of the current database.
Future<QueryStoreOptions> readQueryStoreOptions(SqlRunner run) async {
  final r = await run('''
SELECT desired_state_desc, actual_state_desc, current_storage_size_mb,
       max_storage_size_mb, query_capture_mode_desc,
       stale_query_threshold_days, interval_length_minutes, readonly_reason
FROM sys.database_query_store_options;''');
  final m = r.first.maps.first;
  return QueryStoreOptions(
    desiredState: m['desired_state_desc'] as String,
    actualState: m['actual_state_desc'] as String,
    currentStorageMb: m['current_storage_size_mb'] as int? ?? 0,
    maxStorageMb: m['max_storage_size_mb'] as int? ?? 0,
    captureMode: m['query_capture_mode_desc'] as String,
    staleQueryThresholdDays: m['stale_query_threshold_days'] as int? ?? 0,
    intervalLengthMinutes: m['interval_length_minutes'] as int? ?? 0,
    readonlyReason: m['readonly_reason'] as int?,
  );
}

/// `ALTER DATABASE CURRENT SET QUERY_STORE = ON (...)` / `OFF`.
String queryStoreSetupScript({
  required bool enabled,
  String operationMode = 'READ_WRITE',
  int? maxStorageMb,
  String? captureMode,
  int? staleQueryThresholdDays,
  int? intervalLengthMinutes,
}) {
  if (!enabled) return 'ALTER DATABASE CURRENT SET QUERY_STORE = OFF;';
  const modes = {'READ_WRITE', 'READ_ONLY'};
  const captures = {'ALL', 'AUTO', 'NONE', 'CUSTOM'};
  const intervals = {1, 5, 10, 15, 30, 60, 1440};
  if (!modes.contains(operationMode)) {
    throw ArgumentError.value(operationMode, 'operationMode');
  }
  if (captureMode != null && !captures.contains(captureMode)) {
    throw ArgumentError.value(captureMode, 'captureMode');
  }
  if (intervalLengthMinutes != null &&
      !intervals.contains(intervalLengthMinutes)) {
    throw ArgumentError.value(intervalLengthMinutes, 'intervalLengthMinutes',
        'Must be one of $intervals');
  }
  final o = <String>[
    'OPERATION_MODE = $operationMode',
    if (maxStorageMb != null) 'MAX_STORAGE_SIZE_MB = $maxStorageMb',
    if (captureMode != null) 'QUERY_CAPTURE_MODE = $captureMode',
    if (staleQueryThresholdDays != null)
      'CLEANUP_POLICY = (STALE_QUERY_THRESHOLD_DAYS = $staleQueryThresholdDays)',
    if (intervalLengthMinutes != null)
      'INTERVAL_LENGTH_MINUTES = $intervalLengthMinutes',
  ];
  return 'ALTER DATABASE CURRENT SET QUERY_STORE = ON;\n'
      'ALTER DATABASE CURRENT SET QUERY_STORE (${o.join(', ')});';
}

enum QueryStoreMetric {
  duration,
  cpu,
  logicalReads,
  logicalWrites,
  physicalReads,
  memory,
  executions
}

enum QueryStoreAggregate { total, average, max }

class QueryStoreQuery {
  const QueryStoreQuery({
    required this.queryId,
    required this.text,
    required this.objectName,
    required this.executions,
    required this.value,
    required this.planCount,
    required this.lastExecution,
    this.forcedPlanId,
  });

  final int queryId;
  final String text;

  /// `[schema].[procedure]` when the query belongs to a module.
  final String? objectName;
  final int executions;

  /// The requested metric/aggregate (durations and CPU in ms, I/O in 8 KB
  /// pages, memory in KB).
  final double value;
  final int planCount;
  final DateTime lastExecution;
  final int? forcedPlanId;
}

/// Column of sys.query_store_runtime_stats and the factor converting it
/// to the documented unit.
(String avg, String max, double factor) _metric(QueryStoreMetric m) =>
    switch (m) {
      QueryStoreMetric.duration => ('avg_duration', 'max_duration', 0.001),
      QueryStoreMetric.cpu => ('avg_cpu_time', 'max_cpu_time', 0.001),
      QueryStoreMetric.logicalReads => (
          'avg_logical_io_reads',
          'max_logical_io_reads',
          1
        ),
      QueryStoreMetric.logicalWrites => (
          'avg_logical_io_writes',
          'max_logical_io_writes',
          1
        ),
      QueryStoreMetric.physicalReads => (
          'avg_physical_io_reads',
          'max_physical_io_reads',
          1
        ),
      QueryStoreMetric.memory => (
          'avg_query_max_used_memory',
          'max_query_max_used_memory',
          8
        ),
      QueryStoreMetric.executions => ('1', '1', 1),
    };

const _qsFrom = '''
FROM sys.query_store_runtime_stats rs
JOIN sys.query_store_runtime_stats_interval rsi
  ON rsi.runtime_stats_interval_id = rs.runtime_stats_interval_id
JOIN sys.query_store_plan p ON p.plan_id = rs.plan_id
JOIN sys.query_store_query q ON q.query_id = p.query_id''';

double _num(Object? v) => switch (v) {
      num() => v.toDouble(),
      SqlDecimal() => v.toDouble(),
      _ => 0,
    };

DateTime _utc(Object? v) => switch (v) {
      SqlDateTimeOffset() => v.toUtc(),
      SqlDateTime() => v.toDateTime(utc: true),
      _ => DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    };

/// Top resource-consuming queries between [from] and [to] (UTC).
Future<List<QueryStoreQuery>> topQueries(
  SqlRunner run, {
  QueryStoreMetric metric = QueryStoreMetric.duration,
  QueryStoreAggregate aggregate = QueryStoreAggregate.total,
  required DateTime from,
  required DateTime to,
  int top = 25,
}) async {
  final (avg, max, factor) = _metric(metric);
  final value = metric == QueryStoreMetric.executions
      ? 'SUM(rs.count_executions)'
      : switch (aggregate) {
          QueryStoreAggregate.total =>
            'SUM(rs.$avg * rs.count_executions) * $factor',
          QueryStoreAggregate.average =>
            'SUM(rs.$avg * rs.count_executions) / NULLIF(SUM(rs.count_executions), 0) * $factor',
          QueryStoreAggregate.max => 'MAX(rs.$max) * $factor',
        };
  final r = await run('''
SELECT TOP (@top) q.query_id, qt.query_sql_text,
       OBJECT_SCHEMA_NAME(q.object_id) AS object_schema,
       OBJECT_NAME(q.object_id) AS object_name,
       SUM(rs.count_executions) AS executions,
       CAST($value AS float) AS metric_value,
       COUNT(DISTINCT p.plan_id) AS plan_count,
       MAX(rs.last_execution_time) AS last_execution,
       (SELECT TOP (1) fp.plan_id FROM sys.query_store_plan fp
         WHERE fp.query_id = q.query_id AND fp.is_forced_plan = 1) AS forced_plan
$_qsFrom
JOIN sys.query_store_query_text qt ON qt.query_text_id = q.query_text_id
WHERE rsi.start_time < @to AND rsi.end_time > @from
GROUP BY q.query_id, qt.query_sql_text, q.object_id
ORDER BY metric_value DESC;''',
      parameters: {'top': top, 'from': from.toUtc(), 'to': to.toUtc()});
  return [
    for (final m in r.first.maps)
      QueryStoreQuery(
        queryId: m['query_id'] as int,
        text: (m['query_sql_text'] as String? ?? '').trim(),
        objectName: m['object_name'] == null
            ? null
            : '${quoteIdentifier(m['object_schema'] as String)}.'
                '${quoteIdentifier(m['object_name'] as String)}',
        executions: m['executions'] as int? ?? 0,
        value: _num(m['metric_value']),
        planCount: m['plan_count'] as int? ?? 0,
        lastExecution: _utc(m['last_execution']),
        forcedPlanId: m['forced_plan'] as int?,
      ),
  ];
}

class RegressedQuery {
  const RegressedQuery({
    required this.queryId,
    required this.text,
    required this.recentAverage,
    required this.historyAverage,
    required this.recentExecutions,
    required this.historyExecutions,
  });

  final int queryId;
  final String text;
  final double recentAverage;
  final double historyAverage;
  final int recentExecutions;
  final int historyExecutions;

  double get regressionRatio =>
      historyAverage == 0 ? double.infinity : recentAverage / historyAverage;
}

/// Queries whose average [metric] in the recent window is worse than in
/// the history window (most regressed first).
Future<List<RegressedQuery>> regressedQueries(
  SqlRunner run, {
  QueryStoreMetric metric = QueryStoreMetric.duration,
  required DateTime recentFrom,
  required DateTime historyFrom,
  required DateTime to,
  int minExecutions = 1,
  int top = 25,
}) async {
  final (avg, _, factor) = _metric(metric);
  final x = metric == QueryStoreMetric.executions ? '1' : 'rs.$avg';
  final r = await run('''
WITH s AS (
  SELECT p.query_id,
    SUM(CASE WHEN rsi.start_time >= @recent THEN $x * rs.count_executions END) AS recent_total,
    SUM(CASE WHEN rsi.start_time >= @recent THEN rs.count_executions END) AS recent_exec,
    SUM(CASE WHEN rsi.start_time < @recent THEN $x * rs.count_executions END) AS hist_total,
    SUM(CASE WHEN rsi.start_time < @recent THEN rs.count_executions END) AS hist_exec
  $_qsFrom
  WHERE rsi.end_time > @history AND rsi.start_time < @to
  GROUP BY p.query_id
)
SELECT TOP (@top) s.query_id, qt.query_sql_text,
       CAST(s.recent_total / s.recent_exec * $factor AS float) AS recent_avg,
       CAST(s.hist_total / s.hist_exec * $factor AS float) AS hist_avg,
       s.recent_exec, s.hist_exec
FROM s
JOIN sys.query_store_query q ON q.query_id = s.query_id
JOIN sys.query_store_query_text qt ON qt.query_text_id = q.query_text_id
WHERE s.recent_exec >= @min AND s.hist_exec >= @min
  AND s.recent_total / s.recent_exec > s.hist_total / s.hist_exec
ORDER BY s.recent_total / s.recent_exec - s.hist_total / s.hist_exec DESC;''',
      parameters: {
        'top': top,
        'min': minExecutions,
        'recent': recentFrom.toUtc(),
        'history': historyFrom.toUtc(),
        'to': to.toUtc(),
      });
  return [
    for (final m in r.first.maps)
      RegressedQuery(
        queryId: m['query_id'] as int,
        text: (m['query_sql_text'] as String? ?? '').trim(),
        recentAverage: _num(m['recent_avg']),
        historyAverage: _num(m['hist_avg']),
        recentExecutions: m['recent_exec'] as int? ?? 0,
        historyExecutions: m['hist_exec'] as int? ?? 0,
      ),
  ];
}

class QueryStorePlan {
  const QueryStorePlan({
    required this.planId,
    required this.isForced,
    required this.executions,
    required this.avgDurationMs,
    required this.avgCpuMs,
    required this.avgLogicalReads,
    required this.lastExecution,
    required this.planXml,
    this.points = const [],
  });

  final int planId;
  final bool isForced;
  final int executions;
  final double avgDurationMs;
  final double avgCpuMs;
  final double avgLogicalReads;
  final DateTime lastExecution;
  final String? planXml;

  /// Per-interval averages for charts.
  final List<QueryStorePoint> points;
}

class QueryStorePoint {
  const QueryStorePoint(
      this.intervalStart, this.executions, this.avgDurationMs, this.avgCpuMs);
  final DateTime intervalStart;
  final int executions;
  final double avgDurationMs;
  final double avgCpuMs;
}

/// Plans of [queryId] with per-interval statistics since [from].
Future<List<QueryStorePlan>> queryPlans(SqlRunner run, int queryId,
    {required DateTime from}) async {
  final r = await run('''
SELECT p.plan_id, p.is_forced_plan, p.query_plan, p.last_execution_time
FROM sys.query_store_plan p
WHERE p.query_id = @q
ORDER BY p.plan_id;
SELECT rs.plan_id, rsi.start_time,
       SUM(rs.count_executions) AS executions,
       CAST(SUM(rs.avg_duration * rs.count_executions) AS float) AS total_duration,
       CAST(SUM(rs.avg_cpu_time * rs.count_executions) AS float) AS total_cpu,
       CAST(SUM(rs.avg_logical_io_reads * rs.count_executions) AS float) AS total_reads
FROM sys.query_store_runtime_stats rs
JOIN sys.query_store_runtime_stats_interval rsi
  ON rsi.runtime_stats_interval_id = rs.runtime_stats_interval_id
JOIN sys.query_store_plan p ON p.plan_id = rs.plan_id
WHERE p.query_id = @q AND rsi.end_time > @from
GROUP BY rs.plan_id, rsi.start_time
ORDER BY rsi.start_time;''', parameters: {'q': queryId, 'from': from.toUtc()});
  final points = <int, List<QueryStorePoint>>{};
  final totals = <int, (int, double, double, double)>{};
  for (final m in r.resultSets[1].maps) {
    final plan = m['plan_id'] as int;
    final execs = m['executions'] as int? ?? 0;
    final duration = _num(m['total_duration']);
    final cpu = _num(m['total_cpu']);
    final reads = _num(m['total_reads']);
    (points[plan] ??= []).add(QueryStorePoint(
      _utc(m['start_time']),
      execs,
      execs == 0 ? 0 : duration / execs / 1000,
      execs == 0 ? 0 : cpu / execs / 1000,
    ));
    final t = totals[plan] ?? (0, 0.0, 0.0, 0.0);
    totals[plan] = (t.$1 + execs, t.$2 + duration, t.$3 + cpu, t.$4 + reads);
  }
  return [
    for (final m in r.first.maps)
      () {
        final id = m['plan_id'] as int;
        final t = totals[id] ?? (0, 0.0, 0.0, 0.0);
        return QueryStorePlan(
          planId: id,
          isForced: m['is_forced_plan'] == true,
          executions: t.$1,
          avgDurationMs: t.$1 == 0 ? 0 : t.$2 / t.$1 / 1000,
          avgCpuMs: t.$1 == 0 ? 0 : t.$3 / t.$1 / 1000,
          avgLogicalReads: t.$1 == 0 ? 0 : t.$4 / t.$1,
          lastExecution: _utc(m['last_execution_time']),
          planXml: m['query_plan'] as String?,
          points: points[id] ?? const [],
        );
      }(),
  ];
}

String forcePlanScript(int queryId, int planId) =>
    'EXEC sys.sp_query_store_force_plan @query_id = $queryId, @plan_id = $planId;';
String unforcePlanScript(int queryId, int planId) =>
    'EXEC sys.sp_query_store_unforce_plan @query_id = $queryId, @plan_id = $planId;';

/// `EXEC sys.sp_query_store_flush_db` (writes in-memory data to disk).
const String flushQueryStoreScript = 'EXEC sys.sp_query_store_flush_db;';
