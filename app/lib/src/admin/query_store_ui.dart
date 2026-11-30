import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';

import '../data/database_session.dart';
import '../data/providers.dart';
import '../plans/plan_document.dart';
import '../plans/plan_view.dart';
import '../workspace/connected_server.dart';
import '../workspace/document.dart';
import '../workspace/workspace.dart';
import 'admin_dialog.dart';
import 'admin_service.dart';
import 'charts.dart';

String queryStoreMetricLabel(QueryStoreMetric m) => switch (m) {
  QueryStoreMetric.duration => 'Duration (ms)',
  QueryStoreMetric.cpu => 'CPU Time (ms)',
  QueryStoreMetric.logicalReads => 'Logical Reads (8 KB pages)',
  QueryStoreMetric.logicalWrites => 'Logical Writes (8 KB pages)',
  QueryStoreMetric.physicalReads => 'Physical Reads (8 KB pages)',
  QueryStoreMetric.memory => 'Memory Consumption (KB)',
  QueryStoreMetric.executions => 'Execution Count',
};

String _aggregateLabel(QueryStoreAggregate a) => switch (a) {
  QueryStoreAggregate.total => 'Total',
  QueryStoreAggregate.average => 'Avg',
  QueryStoreAggregate.max => 'Max',
};

/// Time windows of the reports.
enum QueryStorePeriod {
  lastHour('Last hour', Duration(hours: 1)),
  last12Hours('Last 12 hours', Duration(hours: 12)),
  lastDay('Last day', Duration(days: 1)),
  lastWeek('Last week', Duration(days: 7)),
  lastMonth('Last month', Duration(days: 30));

  const QueryStorePeriod(this.label, this.duration);
  final String label;
  final Duration duration;
}

String _num(double v) => v >= 100 || v == v.roundToDouble()
    ? v.toStringAsFixed(0)
    : v.toStringAsFixed(2);

// ------------------------------------------------------------ properties

/// State of Database Properties → Query Store.
class QueryStoreOptionsController extends ChangeNotifier {
  QueryStoreOptionsController({required this.admin, required this.before}) {
    mode = before.desiredState;
    maxStorageMb = '${before.maxStorageMb}';
    captureMode = before.captureMode;
    staleDays = '${before.staleQueryThresholdDays}';
    interval = before.intervalLengthMinutes;
  }

  final AdminService admin;
  final QueryStoreOptions before;

  static const intervals = [1, 5, 10, 15, 30, 60, 1440];

  late String mode;
  late String maxStorageMb;
  late String captureMode;
  late String staleDays;
  late int interval;

  void update(void Function() change) {
    change();
    notifyListeners();
  }

  String? validate() {
    if (mode == 'OFF') return null;
    final max = int.tryParse(maxStorageMb.trim());
    if (max == null || max < 1) return 'Max size must be a positive number.';
    final stale = int.tryParse(staleDays.trim());
    if (stale == null || stale < 1) {
      return 'Stale query threshold must be a positive number of days.';
    }
    return null;
  }

  String script() {
    if (mode == 'OFF') return admin.queryStoreSetupScript(enabled: false);
    return admin.queryStoreSetupScript(
      enabled: true,
      operationMode: mode,
      maxStorageMb: int.parse(maxStorageMb.trim()),
      captureMode: captureMode,
      staleQueryThresholdDays: int.parse(staleDays.trim()),
      intervalLengthMinutes: intervals.contains(interval) ? interval : 60,
    );
  }
}

/// Query Store → Properties.
Future<void> showQueryStoreProperties(
  BuildContext context,
  WidgetRef ref,
  ConnectedServer server,
  String database,
) async {
  final admin = ref.read(adminServiceProvider);
  final session = await server.databaseSession(
    ref.read(sessionFactoryProvider),
    database,
  );
  final options = await admin.readQueryStoreOptions(session);
  final c = QueryStoreOptionsController(admin: admin, before: options);
  if (!context.mounted) return;
  await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AdminDialog(
      key: const Key('qs.properties'),
      title: 'Query Store - $database',
      listenable: c,
      validate: c.validate,
      width: 640,
      height: 480,
      buildScript: () async => c.script(),
      onScriptToQuery: (script) => ref
          .read(workspaceProvider.notifier)
          .newQuery(server, database: database, text: script),
      execute: (script, run) async {
        await runAdminScript(session, script);
        return null;
      },
      pages: [
        AdminPage(
          'General',
          (context) => _QueryStoreGeneral(c),
          icon: Icons.tune,
        ),
      ],
    ),
  );
  c.dispose();
}

class _QueryStoreGeneral extends StatelessWidget {
  const _QueryStoreGeneral(this.c);
  final QueryStoreOptionsController c;

  @override
  Widget build(BuildContext context) {
    final on = c.mode != 'OFF';
    final b = c.before;
    return ListView(
      children: [
        FormRow(
          label: 'Operation Mode (Requested)',
          child: DropdownButton<String>(
            key: const Key('qs.mode'),
            isExpanded: true,
            value: c.mode,
            items: const [
              DropdownMenuItem(value: 'OFF', child: Text('Off')),
              DropdownMenuItem(value: 'READ_ONLY', child: Text('Read only')),
              DropdownMenuItem(value: 'READ_WRITE', child: Text('Read write')),
            ],
            onChanged: (v) => c.update(() => c.mode = v!),
          ),
        ),
        FormRow(
          label: 'Operation Mode (Actual)',
          child: Text(b.actualState, key: const Key('qs.actual')),
        ),
        if (b.readonlyReason != null && b.readonlyReason != 0)
          FormRow(
            label: 'Read-only reason',
            child: Text('${b.readonlyReason}'),
          ),
        FormRow(
          label: 'Current Disk Usage',
          child: Text('${b.currentStorageMb} MB of ${b.maxStorageMb} MB'),
        ),
        if (on) ...[
          FormRow(
            label: 'Data Flush/Statistics Interval',
            child: DropdownButton<int>(
              key: const Key('qs.interval'),
              isExpanded: true,
              value: QueryStoreOptionsController.intervals.contains(c.interval)
                  ? c.interval
                  : null,
              items: [
                for (final i in QueryStoreOptionsController.intervals)
                  DropdownMenuItem(
                    value: i,
                    child: Text(i == 1440 ? '1 day' : '$i minutes'),
                  ),
              ],
              onChanged: (v) => c.update(() => c.interval = v!),
            ),
          ),
          FormRow(
            label: 'Max Size (MB)',
            child: AdminTextField(
              key: const Key('qs.maxSize'),
              value: c.maxStorageMb,
              onChanged: (v) => c.maxStorageMb = v,
            ),
          ),
          FormRow(
            label: 'Query Store Capture Mode',
            child: DropdownButton<String>(
              key: const Key('qs.capture'),
              isExpanded: true,
              value: c.captureMode,
              items: const [
                DropdownMenuItem(value: 'ALL', child: Text('All')),
                DropdownMenuItem(value: 'AUTO', child: Text('Auto')),
                DropdownMenuItem(value: 'NONE', child: Text('None')),
                DropdownMenuItem(value: 'CUSTOM', child: Text('Custom')),
              ],
              onChanged: (v) => c.update(() => c.captureMode = v!),
            ),
          ),
          FormRow(
            label: 'Stale Query Threshold (Days)',
            child: AdminTextField(
              key: const Key('qs.staleDays'),
              value: c.staleDays,
              onChanged: (v) => c.staleDays = v,
            ),
          ),
        ],
      ],
    );
  }
}

// --------------------------------------------------------------- reports

enum QueryStoreReportKind { top, regressed }

/// A row of either report, normalized for the chart and grid.
class QueryStoreReportRow {
  QueryStoreReportRow(this.queryId, this.text, this.value, this.cells);
  final int queryId;
  final String text;
  final double value;
  final List<String> cells;
}

/// "Top Resource Consuming Queries" / "Regressed Queries".
class QueryStoreReportDocument extends ChangeNotifier implements ToolDocument {
  QueryStoreReportDocument({
    required this.id,
    required this.server,
    required this.database,
    required this.kind,
    required this.admin,
    required this.session,
    this.onEditQuery,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  @override
  final String id;
  @override
  final ConnectedServer server;
  @override
  final String database;
  final QueryStoreReportKind kind;
  final AdminService admin;
  final Future<DatabaseSession> Function() session;
  final void Function(String text)? onEditQuery;
  final DateTime Function() _clock;

  @override
  String get toolKey => 'qs:${kind.name}:$database';
  @override
  IconData get icon => kind == QueryStoreReportKind.top
      ? Icons.leaderboard_outlined
      : Icons.trending_down;
  @override
  String get displayTitle => kind == QueryStoreReportKind.top
      ? 'Top Resource Consuming Queries [$database]'
      : 'Regressed Queries [$database]';
  @override
  String get tooltip => '$displayTitle - ${server.profile.server}';
  @override
  bool get isDirty => false;
  @override
  bool get isBusy => loading;

  QueryStoreMetric metric = QueryStoreMetric.duration;
  QueryStoreAggregate aggregate = QueryStoreAggregate.total;

  /// Top: the report window. Regressed: the recent window.
  QueryStorePeriod period = QueryStorePeriod.lastHour;

  /// Regressed: the history window.
  QueryStorePeriod history = QueryStorePeriod.lastWeek;

  bool loading = false;
  String? error;
  List<QueryStoreQuery> top = const [];
  List<RegressedQuery> regressed = const [];

  int? selectedQuery;
  List<QueryStorePlan> plans = const [];
  int? selectedPlan;
  bool plansLoading = false;
  bool _disposed = false;

  @override
  void start() => unawaited(load());

  List<QueryStoreReportRow> get rows => kind == QueryStoreReportKind.top
      ? [
          for (final q in top)
            QueryStoreReportRow(q.queryId, q.text, q.value, [
              '${q.queryId}',
              q.objectName ?? '',
              q.text.replaceAll(RegExp(r'\s+'), ' '),
              '${q.executions}',
              _num(q.value),
              '${q.planCount}',
              q.forcedPlanId == null ? '' : '${q.forcedPlanId}',
              formatDateTime(q.lastExecution),
            ]),
        ]
      : [
          for (final q in regressed)
            QueryStoreReportRow(q.queryId, q.text, q.recentAverage, [
              '${q.queryId}',
              q.text.replaceAll(RegExp(r'\s+'), ' '),
              _num(q.recentAverage),
              _num(q.historyAverage),
              q.regressionRatio.isInfinite
                  ? '∞'
                  : '${q.regressionRatio.toStringAsFixed(2)}x',
              '${q.recentExecutions}',
              '${q.historyExecutions}',
            ]),
        ];

  List<String> get columns => kind == QueryStoreReportKind.top
      ? const [
          'Query Id',
          'Object',
          'Query Text',
          'Executions',
          'Value',
          'Plans',
          'Forced Plan',
          'Last Execution',
        ]
      : const [
          'Query Id',
          'Query Text',
          'Recent Avg',
          'History Avg',
          'Regression',
          'Recent Execs',
          'History Execs',
        ];

  Future<void> load() async {
    if (_disposed) return;
    loading = true;
    error = null;
    _notify();
    try {
      final s = await session();
      final now = _clock();
      if (kind == QueryStoreReportKind.top) {
        top = await admin.topQueries(
          s,
          metric: metric,
          aggregate: aggregate,
          from: now.subtract(period.duration),
          to: now,
        );
      } else {
        regressed = await admin.regressedQueries(
          s,
          metric: metric,
          recentFrom: now.subtract(period.duration),
          historyFrom: now.subtract(history.duration),
          to: now,
        );
      }
      final ids = rows.map((r) => r.queryId).toList();
      if (selectedQuery != null && !ids.contains(selectedQuery)) {
        selectedQuery = null;
        plans = const [];
        selectedPlan = null;
      }
    } catch (e) {
      error = describeError(e);
    } finally {
      loading = false;
      _notify();
    }
    if (selectedQuery != null) await loadPlans();
  }

  void setMetric(QueryStoreMetric m) {
    metric = m;
    unawaited(load());
  }

  void setAggregate(QueryStoreAggregate a) {
    aggregate = a;
    unawaited(load());
  }

  void setPeriod(QueryStorePeriod p) {
    period = p;
    if (history.duration <= p.duration) {
      history = QueryStorePeriod.values.firstWhere(
        (h) => h.duration > p.duration,
        orElse: () => QueryStorePeriod.lastMonth,
      );
    }
    unawaited(load());
  }

  void setHistory(QueryStorePeriod p) {
    history = p;
    unawaited(load());
  }

  Future<void> selectQuery(int queryId) async {
    selectedQuery = queryId;
    selectedPlan = null;
    plans = const [];
    _notify();
    await loadPlans();
  }

  DateTime get _plansFrom => _clock().subtract(
    kind == QueryStoreReportKind.top ? period.duration : history.duration,
  );

  Future<void> loadPlans() async {
    final q = selectedQuery;
    if (q == null || _disposed) return;
    plansLoading = true;
    _notify();
    try {
      plans = await admin.queryPlans(await session(), q, from: _plansFrom);
      if (selectedPlan == null || !plans.any((p) => p.planId == selectedPlan)) {
        selectedPlan = plans.isEmpty ? null : plans.first.planId;
      }
    } catch (e) {
      error = describeError(e);
    } finally {
      plansLoading = false;
      _notify();
    }
  }

  void selectPlan(int planId) {
    selectedPlan = planId;
    _notify();
  }

  QueryStorePlan? get selectedPlanInfo {
    for (final p in plans) {
      if (p.planId == selectedPlan) return p;
    }
    return null;
  }

  String? get selectedQueryText {
    for (final r in rows) {
      if (r.queryId == selectedQuery) return r.text;
    }
    return null;
  }

  String forceScript(bool force) {
    final q = selectedQuery!;
    final p = selectedPlan!;
    return force ? admin.forcePlanScript(q, p) : admin.unforcePlanScript(q, p);
  }

  /// Forces or unforces the selected plan, then reloads.
  Future<void> setForced(bool force) async {
    await runAdminScript(await session(), forceScript(force));
    await load();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Widget buildView(BuildContext context) => _QueryStoreReportView(doc: this);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Opens (or activates) a Query Store report.
QueryStoreReportDocument openQueryStoreReport(
  WidgetRef ref,
  ConnectedServer server,
  String database,
  QueryStoreReportKind kind,
) {
  final notifier = ref.read(workspaceProvider.notifier);
  return notifier.openTool(
    server,
    'qs:${kind.name}:$database',
    (id) => QueryStoreReportDocument(
      id: id,
      server: server,
      database: database,
      kind: kind,
      admin: ref.read(adminServiceProvider),
      session: () =>
          server.databaseSession(ref.read(sessionFactoryProvider), database),
      onEditQuery: (text) =>
          notifier.newQuery(server, database: database, text: text),
    ),
  );
}

class _QueryStoreReportView extends StatelessWidget {
  const _QueryStoreReportView({required this.doc});
  final QueryStoreReportDocument doc;

  Future<void> _force(BuildContext context, bool force) async {
    final ok = await confirmScript(
      context,
      title: force ? 'Force Plan' : 'Unforce Plan',
      message: force
          ? 'Force plan ${doc.selectedPlan} for query ${doc.selectedQuery}?'
          : 'Unforce plan ${doc.selectedPlan} for query ${doc.selectedQuery}?',
      script: doc.forceScript(force),
      okLabel: force ? 'Force Plan' : 'Unforce Plan',
    );
    if (!ok) return;
    try {
      await doc.setForced(force);
      if (context.mounted) {
        showAdminSnack(
          context,
          force
              ? 'Plan ${doc.selectedPlan} is forced.'
              : 'Plan ${doc.selectedPlan} is no longer forced.',
        );
      }
    } catch (e) {
      if (context.mounted) showAdminSnack(context, describeError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: doc,
      builder: (context, _) {
        final theme = Theme.of(context);
        final rows = doc.rows;
        final selIndex = rows.indexWhere((r) => r.queryId == doc.selectedQuery);
        final plan = doc.selectedPlanInfo;
        final isTop = doc.kind == QueryStoreReportKind.top;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Metric'),
                  SizedBox(
                    width: 230,
                    child: DropdownButton<QueryStoreMetric>(
                      key: const Key('qs.metric'),
                      isExpanded: true,
                      value: doc.metric,
                      items: [
                        for (final m in QueryStoreMetric.values)
                          DropdownMenuItem(
                            value: m,
                            child: Text(queryStoreMetricLabel(m)),
                          ),
                      ],
                      onChanged: (m) => doc.setMetric(m!),
                    ),
                  ),
                  if (isTop && doc.metric != QueryStoreMetric.executions) ...[
                    const Text('Statistic'),
                    SizedBox(
                      width: 110,
                      child: DropdownButton<QueryStoreAggregate>(
                        key: const Key('qs.aggregate'),
                        isExpanded: true,
                        value: doc.aggregate,
                        items: [
                          for (final a in QueryStoreAggregate.values)
                            DropdownMenuItem(
                              value: a,
                              child: Text(_aggregateLabel(a)),
                            ),
                        ],
                        onChanged: (a) => doc.setAggregate(a!),
                      ),
                    ),
                  ],
                  Text(isTop ? 'Period' : 'Recent'),
                  SizedBox(
                    width: 150,
                    child: DropdownButton<QueryStorePeriod>(
                      key: const Key('qs.period'),
                      isExpanded: true,
                      value: doc.period,
                      items: [
                        for (final p in QueryStorePeriod.values)
                          if (isTop || p.duration <= const Duration(days: 7))
                            DropdownMenuItem(value: p, child: Text(p.label)),
                      ],
                      onChanged: (p) => doc.setPeriod(p!),
                    ),
                  ),
                  if (!isTop) ...[
                    const Text('History'),
                    SizedBox(
                      width: 150,
                      child: DropdownButton<QueryStorePeriod>(
                        key: const Key('qs.history'),
                        isExpanded: true,
                        value: doc.history,
                        items: [
                          for (final p in QueryStorePeriod.values)
                            if (p.duration > doc.period.duration)
                              DropdownMenuItem(value: p, child: Text(p.label)),
                        ],
                        onChanged: (p) => doc.setHistory(p!),
                      ),
                    ),
                  ],
                  IconButton(
                    key: const Key('qs.refresh'),
                    tooltip: 'Refresh',
                    icon: const Icon(Icons.refresh),
                    onPressed: doc.load,
                  ),
                  if (doc.loading)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              if (doc.error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    doc.error!,
                    key: const Key('qs.error'),
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: 8),
              BarChart(
                key: const Key('qs.chart'),
                values: [for (final r in rows) r.value],
                labels: [for (final r in rows) '${r.queryId}'],
                selected: selIndex < 0 ? null : selIndex,
                onSelect: (i) => doc.selectQuery(rows[i].queryId),
                valueLabel: isTop
                    ? '${doc.metric == QueryStoreMetric.executions ? '' : '${_aggregateLabel(doc.aggregate)} '}'
                          '${queryStoreMetricLabel(doc.metric)}'
                    : 'Recent avg ${queryStoreMetricLabel(doc.metric)}',
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 240,
                child: SimpleGrid(
                  key: const Key('qs.grid'),
                  columns: doc.columns,
                  flex: isTop
                      ? const [1, 2, 6, 1, 1, 1, 1, 2]
                      : const [1, 6, 1, 1, 1, 1, 1],
                  minWidth: 1000,
                  selected: selIndex < 0 ? null : selIndex,
                  onSelect: (i) => doc.selectQuery(rows[i].queryId),
                  emptyText: doc.loading
                      ? 'Loading…'
                      : 'No queries in this period.',
                  rows: [for (final r in rows) r.cells],
                ),
              ),
              if (doc.selectedQuery != null) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Plan summary for query ${doc.selectedQuery}',
                      style: theme.textTheme.titleSmall,
                    ),
                    if (doc.plansLoading)
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    OutlinedButton(
                      key: const Key('qs.force'),
                      onPressed: plan == null || plan.isForced
                          ? null
                          : () => _force(context, true),
                      child: const Text('Force Plan'),
                    ),
                    OutlinedButton(
                      key: const Key('qs.unforce'),
                      onPressed: plan == null || !plan.isForced
                          ? null
                          : () => _force(context, false),
                      child: const Text('Unforce Plan'),
                    ),
                    OutlinedButton(
                      key: const Key('qs.editQuery'),
                      onPressed:
                          doc.onEditQuery == null ||
                              doc.selectedQueryText == null
                          ? null
                          : () => doc.onEditQuery!(doc.selectedQueryText!),
                      child: const Text('Edit Query Text'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                BarChart(
                  key: const Key('qs.planChart'),
                  height: 140,
                  values: [for (final p in doc.plans) p.avgDurationMs],
                  labels: [
                    for (final p in doc.plans)
                      '${p.planId}${p.isForced ? ' ✓' : ''}',
                  ],
                  selected: plan == null ? null : doc.plans.indexOf(plan),
                  onSelect: (i) => doc.selectPlan(doc.plans[i].planId),
                  valueLabel: 'Avg duration (ms) per plan',
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 150,
                  child: SimpleGrid(
                    key: const Key('qs.plans'),
                    columns: const [
                      'Plan Id',
                      'Forced',
                      'Executions',
                      'Avg Duration (ms)',
                      'Avg CPU (ms)',
                      'Avg Logical Reads',
                      'Last Execution',
                    ],
                    minWidth: 800,
                    selected: plan == null ? null : doc.plans.indexOf(plan),
                    onSelect: (i) => doc.selectPlan(doc.plans[i].planId),
                    emptyText: doc.plansLoading ? 'Loading…' : 'No plans.',
                    rows: [
                      for (final p in doc.plans)
                        [
                          '${p.planId}',
                          p.isForced ? 'Yes' : '',
                          '${p.executions}',
                          _num(p.avgDurationMs),
                          _num(p.avgCpuMs),
                          _num(p.avgLogicalReads),
                          formatDateTime(p.lastExecution),
                        ],
                    ],
                  ),
                ),
                if (plan?.planXml != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Plan ${plan!.planId}',
                    style: theme.textTheme.titleSmall,
                  ),
                  SizedBox(
                    key: const Key('qs.planView'),
                    height: 420,
                    child: PlanView(
                      key: ValueKey('plan.${plan.planId}'),
                      documents: [PlanDocument(plan.planXml!)],
                    ),
                  ),
                ],
              ],
            ],
          ),
        );
      },
    );
  }
}
