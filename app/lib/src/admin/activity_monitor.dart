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

/// Refresh intervals offered by Activity Monitor.
const activityIntervals = [
  Duration(seconds: 1),
  Duration(seconds: 5),
  Duration(seconds: 10),
  Duration(seconds: 30),
];

/// Columns of the Processes grid (value getter per column).
final _processColumns = <(String, Object? Function(ProcessInfo))>[
  ('Session ID', (p) => p.sessionId),
  ('User Process', (p) => p.isUserProcess ? 1 : 0),
  ('Login', (p) => p.login),
  ('Database', (p) => p.database),
  ('Task State', (p) => p.status),
  ('Command', (p) => p.command),
  ('Application', (p) => p.program),
  ('Wait Time (ms)', (p) => p.waitTimeMs),
  ('Wait Type', (p) => p.waitType),
  ('Wait Resource', (p) => p.waitResource),
  ('Blocked By', (p) => p.blockedBy),
  ('Head Blocker', (p) => p.isHeadBlocker ? 1 : 0),
  ('Open Tran', (p) => p.openTransactions),
  ('CPU (ms)', (p) => p.cpuMs),
  ('Memory (KB)', (p) => p.memoryKb),
  ('Host Name', (p) => p.host),
];

String _cellText(Object? v, int column) {
  if (v == null) return '';
  if (column == 1 || column == 11) return v == 1 ? '1' : '';
  return '$v';
}

final _queryColumns = <(String, Object? Function(ExpensiveQuery))>[
  ('Query', (q) => q.text.replaceAll(RegExp(r'\s+'), ' ').trim()),
  ('Executions', (q) => q.executions),
  ('CPU (ms/sec)', (q) => q.avgCpuMs),
  ('Total CPU (ms)', (q) => q.totalCpuMs),
  ('Avg Duration (ms)', (q) => q.avgDurationMs),
  ('Logical Reads', (q) => q.totalLogicalReads),
  ('Logical Writes', (q) => q.totalLogicalWrites),
  ('Last Execution', (q) => q.lastExecution),
  ('Database', (q) => q.database),
];

ExpensiveQueryOrder? _orderFor(int column) => switch (column) {
  1 => ExpensiveQueryOrder.executions,
  2 || 3 => ExpensiveQueryOrder.cpu,
  4 => ExpensiveQueryOrder.duration,
  5 => ExpensiveQueryOrder.logicalReads,
  6 => ExpensiveQueryOrder.logicalWrites,
  _ => null,
};

/// The Activity Monitor tab: samples the server on a timer.
class ActivityMonitorDocument extends ChangeNotifier implements ToolDocument {
  ActivityMonitorDocument({
    required this.id,
    required this.server,
    required this.admin,
    required this.sessionFactory,
    this.onEditQuery,
    Duration interval = const Duration(seconds: 10),
  }) : _interval = interval; // ignore: prefer_initializing_formals

  @override
  final String id;
  @override
  final ConnectedServer server;
  final AdminService admin;
  final SessionFactory sessionFactory;

  /// "Edit Query Text": opens a query window with the text.
  final void Function(String text, String? database)? onEditQuery;

  @override
  String get toolKey => 'activity';
  @override
  IconData get icon => Icons.monitor_heart_outlined;
  @override
  String get database => 'master';
  @override
  String get displayTitle => 'Activity Monitor';
  @override
  String get tooltip => 'Activity Monitor - ${server.profile.server}';
  @override
  bool get isDirty => false;
  @override
  bool get isBusy => _refreshing;

  DatabaseSession? _session;
  ActivitySampler? _sampler;
  Timer? _timer;
  bool _disposed = false;
  bool _refreshing = false;

  Duration _interval;
  Duration get interval => _interval;
  bool paused = false;
  bool includeSystemProcesses = false;
  String? error;
  DateTime? lastRefresh;

  /// Overview history, oldest first.
  final List<double?> cpu = [];
  final List<double?> waitingTasks = [];
  final List<double?> databaseIo = [];
  final List<double?> batchRequests = [];
  static const historyLength = 60;

  List<ProcessInfo> processes = const [];
  List<WaitCategoryStat> waits = const [];
  List<FileIoStat> fileIo = const [];
  List<ExpensiveQuery> queries = const [];

  // Processes grid state.
  String processFilter = '';
  int processSort = 0;
  bool processAscending = true;
  int? selectedProcess;

  // Expensive queries state.
  int querySort = 2;
  bool queryAscending = false;
  int? selectedQuery;

  @override
  void start() => unawaited(refreshNow());

  Future<DatabaseSession> _open() async {
    final existing = _session;
    if (existing != null && existing.isOpen) return existing;
    final s = await sessionFactory.open(
      server.options.copyWith(database: 'master'),
    );
    _session = s;
    _sampler = admin.activitySampler(s);
    return s;
  }

  /// Samples now (and reschedules the timer).
  Future<void> refreshNow() async {
    if (_refreshing || _disposed) return;
    _timer?.cancel();
    _refreshing = true;
    _notify();
    try {
      await _open();
      final sampler = _sampler!;
      await sampler.refresh(includeSystemProcesses: includeSystemProcesses);
      final order = _orderFor(querySort) ?? ExpensiveQueryOrder.cpu;
      queries = await sampler.expensiveQueries(orderBy: order);
      final o = sampler.overview;
      _push(cpu, o?.cpuPercent);
      _push(waitingTasks, o?.waitingTasks.toDouble());
      _push(databaseIo, o?.databaseIoMbPerSecond);
      _push(batchRequests, o?.batchRequestsPerSecond);
      processes = sampler.processes;
      waits = sampler.waits;
      fileIo = sampler.fileIo;
      lastRefresh = DateTime.now();
      error = null;
    } catch (e) {
      error = describeError(e);
    } finally {
      _refreshing = false;
      _schedule();
      _notify();
    }
  }

  void _push(List<double?> list, double? v) {
    list.add(v);
    if (list.length > historyLength) list.removeAt(0);
  }

  void _schedule() {
    _timer?.cancel();
    if (paused || _disposed) return;
    _timer = Timer(_interval, refreshNow);
  }

  void setInterval(Duration d) {
    _interval = d;
    _schedule();
    _notify();
  }

  void togglePause() {
    paused = !paused;
    if (paused) {
      _timer?.cancel();
    } else {
      unawaited(refreshNow());
    }
    _notify();
  }

  void setIncludeSystem(bool v) {
    includeSystemProcesses = v;
    unawaited(refreshNow());
  }

  // ------------------------------------------------------------ processes

  /// Filtered and sorted processes.
  List<ProcessInfo> get visibleProcesses {
    final f = processFilter.trim().toLowerCase();
    final list = [
      for (final p in processes)
        if (f.isEmpty ||
            [
              p.sessionId,
              p.login,
              p.database,
              p.status,
              p.command,
              p.program,
              p.waitType,
              p.host,
            ].any((v) => v != null && '$v'.toLowerCase().contains(f)))
          p,
    ];
    final getter = _processColumns[processSort].$2;
    list.sort((a, b) {
      final c = compareCells(getter(a), getter(b));
      return processAscending ? c : -c;
    });
    return list;
  }

  void sortProcesses(int column) {
    if (processSort == column) {
      processAscending = !processAscending;
    } else {
      processSort = column;
      processAscending = true;
    }
    _notify();
  }

  void filterProcesses(String text) {
    processFilter = text;
    selectedProcess = null;
    _notify();
  }

  void selectProcess(int? sessionId) {
    selectedProcess = sessionId;
    _notify();
  }

  ProcessInfo? get selectedProcessInfo {
    for (final p in processes) {
      if (p.sessionId == selectedProcess) return p;
    }
    return null;
  }

  Future<void> kill(int sessionId) async {
    final s = await _open();
    await s.query(admin.killSessionScript(sessionId));
    selectedProcess = null;
    await refreshNow();
  }

  // ------------------------------------------------------ expensive queries

  List<ExpensiveQuery> get sortedQueries {
    final getter = _queryColumns[querySort].$2;
    final list = [...queries]
      ..sort((a, b) {
        final c = compareCells(getter(a), getter(b));
        return queryAscending ? c : -c;
      });
    return list;
  }

  void sortQueries(int column) {
    if (querySort == column) {
      queryAscending = !queryAscending;
    } else {
      querySort = column;
      queryAscending = column == 0 || column == 8;
      // Fetch the top queries by the new measure.
      if (_orderFor(column) != null) unawaited(refreshNow());
    }
    selectedQuery = null;
    _notify();
  }

  void selectQuery(int? index) {
    selectedQuery = index;
    _notify();
  }

  Future<String?> planXml(ExpensiveQuery q) async {
    final s = await _open();
    return admin.queryPlanXml(s, q.planHandle);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Widget buildView(BuildContext context) => ActivityMonitorView(doc: this);

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    final s = _session;
    if (s != null) unawaited(s.close());
    super.dispose();
  }
}

/// Opens (or activates) Activity Monitor for [server].
ActivityMonitorDocument openActivityMonitor(
  WidgetRef ref,
  ConnectedServer server,
) {
  final notifier = ref.read(workspaceProvider.notifier);
  return notifier.openTool(
    server,
    'activity',
    (id) => ActivityMonitorDocument(
      id: id,
      server: server,
      admin: ref.read(adminServiceProvider),
      sessionFactory: ref.read(sessionFactoryProvider),
      onEditQuery: (text, db) =>
          notifier.newQuery(server, database: db, text: text),
    ),
  );
}

class ActivityMonitorView extends StatelessWidget {
  const ActivityMonitorView({super.key, required this.doc});
  final ActivityMonitorDocument doc;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: doc,
      builder: (context, _) {
        final theme = Theme.of(context);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Header(doc: doc),
            if (doc.error != null)
              Container(
                key: const Key('am.error'),
                color: theme.colorScheme.errorContainer,
                padding: const EdgeInsets.all(8),
                child: Text(doc.error!),
              ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Section(
                      id: 'overview',
                      title: 'Overview',
                      initiallyExpanded: true,
                      child: _Overview(doc: doc),
                    ),
                    _Section(
                      id: 'processes',
                      title: 'Processes',
                      initiallyExpanded: true,
                      child: _Processes(doc: doc),
                    ),
                    _Section(
                      id: 'waits',
                      title: 'Resource Waits',
                      child: SizedBox(
                        height: 240,
                        child: SimpleGrid(
                          key: const Key('am.waits'),
                          columns: const [
                            'Wait Category',
                            'Wait Time (ms/sec)',
                            'Waiting Tasks',
                            'Cumulative Wait Time (ms)',
                          ],
                          flex: const [3, 2, 2, 2],
                          emptyText: 'No waits in the last interval.',
                          rows: [
                            for (final w in doc.waits)
                              [
                                w.category,
                                w.waitMsPerSecond.toStringAsFixed(1),
                                '${w.waitingTasks}',
                                '${w.cumulativeWaitMs}',
                              ],
                          ],
                        ),
                      ),
                    ),
                    _Section(
                      id: 'fileio',
                      title: 'Data File I/O',
                      child: SizedBox(
                        height: 260,
                        child: SimpleGrid(
                          key: const Key('am.fileio'),
                          columns: const [
                            'Database',
                            'File Name',
                            'MB/sec Read',
                            'MB/sec Written',
                            'Read Latency (ms)',
                            'Write Latency (ms)',
                          ],
                          flex: const [2, 4, 1, 1, 1, 1],
                          minWidth: 760,
                          rows: [
                            for (final f in doc.fileIo)
                              [
                                f.database,
                                f.physicalName,
                                f.readMbPerSecond.toStringAsFixed(2),
                                f.writeMbPerSecond.toStringAsFixed(2),
                                f.readLatencyMs.toStringAsFixed(1),
                                f.writeLatencyMs.toStringAsFixed(1),
                              ],
                          ],
                        ),
                      ),
                    ),
                    _Section(
                      id: 'queries',
                      title: 'Recent Expensive Queries',
                      child: _ExpensiveQueries(doc: doc),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.doc});
  final ActivityMonitorDocument doc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    String label(Duration d) => '${d.inSeconds} s';
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            Text(doc.server.profile.server, style: theme.textTheme.titleSmall),
            const Text('Refresh every'),
            DropdownButton<Duration>(
              key: const Key('am.interval'),
              value: doc.interval,
              items: [
                for (final d in activityIntervals)
                  DropdownMenuItem(value: d, child: Text(label(d))),
              ],
              onChanged: (d) => doc.setInterval(d!),
            ),
            IconButton(
              key: const Key('am.pause'),
              tooltip: doc.paused ? 'Resume' : 'Pause',
              icon: Icon(doc.paused ? Icons.play_arrow : Icons.pause),
              onPressed: doc.togglePause,
            ),
            IconButton(
              key: const Key('am.refresh'),
              tooltip: 'Refresh now',
              icon: const Icon(Icons.refresh),
              onPressed: doc.refreshNow,
            ),
            Text(
              doc.paused
                  ? 'Paused'
                  : doc.lastRefresh == null
                  ? 'Loading…'
                  : 'Updated ${formatDateTime(doc.lastRefresh)}',
              key: const Key('am.status'),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.id,
    required this.title,
    required this.child,
    this.initiallyExpanded = false,
  });

  final String id;
  final String title;
  final Widget child;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      key: Key('am.section.$id'),
      title: Text(title),
      initiallyExpanded: initiallyExpanded,
      maintainState: true,
      tilePadding: const EdgeInsets.symmetric(horizontal: 8),
      childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
      children: [child],
    );
  }
}

class _Overview extends StatelessWidget {
  const _Overview({required this.doc});
  final ActivityMonitorDocument doc;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        LineChart(
          key: const Key('am.chart.cpu'),
          title: '% Processor Time',
          values: [...doc.cpu],
          maxValue: 100,
          unit: '%',
          color: scheme.primary,
          capacity: ActivityMonitorDocument.historyLength,
        ),
        LineChart(
          key: const Key('am.chart.waiting'),
          title: 'Waiting Tasks',
          values: [...doc.waitingTasks],
          color: scheme.tertiary,
          capacity: ActivityMonitorDocument.historyLength,
        ),
        LineChart(
          key: const Key('am.chart.io'),
          title: 'Database I/O',
          values: [...doc.databaseIo],
          unit: ' MB/s',
          color: Colors.teal,
          capacity: ActivityMonitorDocument.historyLength,
        ),
        LineChart(
          key: const Key('am.chart.batch'),
          title: 'Batch Requests/sec',
          values: [...doc.batchRequests],
          color: Colors.deepOrange,
          capacity: ActivityMonitorDocument.historyLength,
        ),
      ],
    );
  }
}

class _Processes extends StatelessWidget {
  const _Processes({required this.doc});
  final ActivityMonitorDocument doc;

  Future<void> _kill(BuildContext context, ProcessInfo p) async {
    final ok = await confirmScript(
      context,
      title: 'Kill Process',
      message:
          'Kill session ${p.sessionId}'
          '${p.login == null ? '' : ' (${p.login})'}? Its open transaction '
          'will be rolled back.',
      script: doc.admin.killSessionScript(p.sessionId),
      okLabel: 'Kill',
      destructive: true,
    );
    if (!ok) return;
    try {
      await doc.kill(p.sessionId);
      if (context.mounted) {
        showAdminSnack(context, 'Session ${p.sessionId} was killed.');
      }
    } catch (e) {
      if (context.mounted) showAdminSnack(context, describeError(e));
    }
  }

  Future<void> _details(BuildContext context, ProcessInfo p) =>
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          key: const Key('am.details'),
          title: Text('Session ${p.sessionId}'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: SelectableText(
                p.sqlText ?? '(no statement)',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
          actions: [
            if (p.sqlText != null && doc.onEditQuery != null)
              TextButton(
                onPressed: () {
                  Navigator.pop(context);
                  doc.onEditQuery!(p.sqlText!, p.database);
                },
                child: const Text('Edit Query Text'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = doc.visibleProcesses;
    final selectedIndex = rows.indexWhere(
      (p) => p.sessionId == doc.selectedProcess,
    );
    final selected = selectedIndex < 0 ? null : rows[selectedIndex];
    final blocked = rows.where((p) => p.blockedBy != null).length;
    final heads = rows.where((p) => p.isHeadBlocker).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 220,
              child: TextField(
                key: const Key('am.processFilter'),
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.filter_list, size: 18),
                  hintText: 'Filter',
                ),
                onChanged: doc.filterProcesses,
              ),
            ),
            FilterChip(
              key: const Key('am.systemProcesses'),
              label: const Text('System processes'),
              selected: doc.includeSystemProcesses,
              onSelected: doc.setIncludeSystem,
            ),
            Text(
              '${rows.length} sessions · $blocked blocked · $heads head '
              'blocker${heads == 1 ? '' : 's'}',
              key: const Key('am.processSummary'),
            ),
            OutlinedButton(
              key: const Key('am.details'),
              onPressed: selected == null
                  ? null
                  : () => _details(context, selected),
              child: const Text('Details'),
            ),
            OutlinedButton(
              key: const Key('am.kill'),
              onPressed: selected == null
                  ? null
                  : () => _kill(context, selected),
              child: const Text('Kill Process'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 300,
          child: SimpleGrid(
            key: const Key('am.processes'),
            columns: [for (final c in _processColumns) c.$1],
            flex: const [1, 1, 2, 2, 2, 2, 3, 1, 2, 2, 1, 1, 1, 1, 1, 2],
            minWidth: 1500,
            sortColumn: doc.processSort,
            sortAscending: doc.processAscending,
            onSort: doc.sortProcesses,
            selected: selectedIndex < 0 ? null : selectedIndex,
            onSelect: (i) => doc.selectProcess(rows[i].sessionId),
            rowColor: (i) {
              final p = rows[i];
              if (p.isHeadBlocker) return scheme.errorContainer;
              if (p.blockedBy != null) {
                return scheme.errorContainer.withValues(alpha: 0.45);
              }
              return null;
            },
            rows: [
              for (final p in rows)
                [
                  for (var c = 0; c < _processColumns.length; c++)
                    _cellText(_processColumns[c].$2(p), c),
                ],
            ],
          ),
        ),
      ],
    );
  }
}

class _ExpensiveQueries extends StatelessWidget {
  const _ExpensiveQueries({required this.doc});
  final ActivityMonitorDocument doc;

  Future<void> _showPlan(BuildContext context, ExpensiveQuery q) async {
    try {
      final xml = await doc.planXml(q);
      if (!context.mounted) return;
      if (xml == null) {
        showAdminSnack(context, 'The plan is no longer in the plan cache.');
        return;
      }
      await showPlanViewerDialog(
        context,
        'Execution Plan - ${q.queryHash}',
        PlanDocument(xml),
      );
    } catch (e) {
      if (context.mounted) showAdminSnack(context, describeError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = doc.sortedQueries;
    final selected =
        doc.selectedQuery == null || doc.selectedQuery! >= rows.length
        ? null
        : rows[doc.selectedQuery!];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              key: const Key('am.showPlan'),
              onPressed: selected == null
                  ? null
                  : () => _showPlan(context, selected),
              child: const Text('Show Execution Plan'),
            ),
            OutlinedButton(
              key: const Key('am.editQuery'),
              onPressed: selected == null || doc.onEditQuery == null
                  ? null
                  : () => doc.onEditQuery!(selected.text, selected.database),
              child: const Text('Edit Query Text'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 300,
          child: SimpleGrid(
            key: const Key('am.queries'),
            columns: [for (final c in _queryColumns) c.$1],
            flex: const [6, 1, 1, 1, 1, 1, 1, 2, 2],
            minWidth: 1200,
            sortColumn: doc.querySort,
            sortAscending: doc.queryAscending,
            onSort: doc.sortQueries,
            selected: doc.selectedQuery,
            onSelect: doc.selectQuery,
            emptyText: 'No cached query statistics.',
            rows: [
              for (final q in rows)
                [
                  for (final c in _queryColumns)
                    switch (c.$2(q)) {
                      final double d => d.toStringAsFixed(1),
                      final DateTime t => formatDateTime(t),
                      final v => v?.toString() ?? '',
                    },
                ],
            ],
          ),
        ),
      ],
    );
  }
}
