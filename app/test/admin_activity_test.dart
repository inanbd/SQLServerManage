import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/admin/activity_monitor.dart';
import 'package:sqlserver_manage/src/query/query_tab_controller.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_admin.dart';
import 'support/fake_session.dart';
import 'support/fixtures.dart';
import 'support/test_app.dart';

const _processes = [
  ProcessInfo(
    sessionId: 52,
    isUserProcess: true,
    login: 'sa',
    database: 'SalesDb',
    status: 'sleeping',
    command: 'AWAITING COMMAND',
    program: 'sqlcmd',
    isHeadBlocker: true,
    openTransactions: 1,
    sqlText: 'BEGIN TRAN; UPDATE dbo.Orders SET Total = 0;',
  ),
  ProcessInfo(
    sessionId: 53,
    isUserProcess: true,
    login: 'app_login',
    database: 'SalesDb',
    status: 'suspended',
    command: 'SELECT',
    program: 'SalesApp',
    waitType: 'LCK_M_S',
    waitTimeMs: 4200,
    blockedBy: 52,
    sqlText: 'SELECT * FROM dbo.Orders',
  ),
  ProcessInfo(
    sessionId: 60,
    isUserProcess: true,
    login: 'reporter',
    database: 'master',
    status: 'running',
    command: 'SELECT',
    program: 'Reports',
    cpuMs: 30,
  ),
];

void main() {
  testWidgets('Activity Monitor: charts, processes, kill, queries, plan', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final admin = FakeAdminService()
      ..planXml = planFixture('estimated_join.sqlplan');
    admin.sampler
      ..processes = _processes
      ..waits = const [WaitCategoryStat('Lock', 850.5, 1, 12000)]
      ..fileIo = const [
        FileIoStat(
          database: 'SalesDb',
          fileName: 'SalesDb',
          physicalName: '/var/opt/mssql/data/SalesDb.mdf',
          readMbPerSecond: 1.25,
          writeMbPerSecond: 0.5,
          readLatencyMs: 2,
          writeLatencyMs: 3,
        ),
      ]
      ..queries = [
        ExpensiveQuery(
          queryHash: '0xAB12',
          text: 'SELECT * FROM dbo.Orders WHERE Total > 0',
          database: 'SalesDb',
          executions: 10,
          totalCpuMs: 200,
          totalDurationMs: 500,
          totalLogicalReads: 4000,
          totalLogicalWrites: 0,
          lastExecution: DateTime(2026, 11, 30, 10),
          planHandle: '0x0600',
        ),
        ExpensiveQuery(
          queryHash: '0xCD34',
          text: 'EXEC dbo.Purge',
          database: 'SalesDb',
          executions: 1,
          totalCpuMs: 900,
          totalDurationMs: 1500,
          totalLogicalReads: 100,
          totalLogicalWrites: 50,
          lastExecution: DateTime(2026, 11, 30, 9),
          planHandle: '0x0700',
        ),
      ];
    final container = await pumpApp(tester, factory: factory, admin: admin);
    await connectDirectly(container, factory);
    await settle(tester);

    await tester.tap(find.byKey(const Key('toolbar.activityMonitor')));
    await settle(tester);
    final doc = container
        .read(workspaceProvider)
        .tabs
        .whereType<ActivityMonitorDocument>()
        .single;
    expect(find.text('Activity Monitor'), findsWidgets);
    expect(admin.sampler.refreshes, 1);
    for (final k in ['cpu', 'waiting', 'io', 'batch']) {
      expect(find.byKey(Key('am.chart.$k')), findsOneWidget);
    }
    expect(find.text('11%'), findsOneWidget, reason: 'latest CPU sample');

    // Processes: blocking summary, highlighted rows, sorting, filtering.
    expect(
      find.text('3 sessions · 1 blocked · 1 head blocker'),
      findsOneWidget,
    );
    expect(find.text('LCK_M_S'), findsOneWidget);
    // Sort by login descending.
    await tester.tap(find.byKey(const Key('grid.header.2')).first);
    await settle(tester, frames: 4);
    expect(doc.visibleProcesses.map((p) => p.login), [
      'app_login',
      'reporter',
      'sa',
    ]);
    await tester.tap(find.byKey(const Key('grid.header.2')).first);
    await settle(tester, frames: 4);
    expect(doc.visibleProcesses.first.login, 'sa');
    await tester.enterText(find.byKey(const Key('am.processFilter')), 'sales');
    await settle(tester, frames: 4);
    expect(doc.visibleProcesses.map((p) => p.sessionId), [52, 53]);
    await tester.enterText(find.byKey(const Key('am.processFilter')), '');
    await settle(tester, frames: 4);

    // Kill the head blocker after confirming.
    doc.selectProcess(52);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('am.kill')));
    await settle(tester, frames: 4);
    expect(find.text('KILL 52;'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm.ok')));
    await settle(tester);
    expect(factory.sessions.expand((s) => s.executed), contains('KILL 52;'));
    expect(admin.sampler.refreshes, greaterThanOrEqualTo(2));

    // Pause stops the timer; the interval can change.
    await tester.tap(find.byKey(const Key('am.pause')));
    await settle(tester, frames: 4);
    expect(doc.paused, isTrue);
    expect(find.text('Paused'), findsOneWidget);
    await tester.tap(find.byKey(const Key('am.interval')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('1 s').last);
    await settle(tester, frames: 4);
    expect(doc.interval, const Duration(seconds: 1));
    final before = admin.sampler.refreshes;
    await tester.pump(const Duration(seconds: 3));
    expect(admin.sampler.refreshes, before, reason: 'paused');

    // Resource waits and data file I/O.
    Future<void> reveal(String text) async {
      await tester.ensureVisible(find.text(text));
      await settle(tester, frames: 2);
    }

    await reveal('Resource Waits');
    await tester.tap(find.text('Resource Waits'));
    await settle(tester, frames: 6);
    expect(find.text('Lock'), findsOneWidget);
    await reveal('Data File I/O');
    await tester.tap(find.text('Data File I/O'));
    await settle(tester, frames: 6);
    expect(find.text('/var/opt/mssql/data/SalesDb.mdf'), findsOneWidget);

    // Expensive queries: sorted by CPU (desc) by default; plan + edit text.
    await reveal('Recent Expensive Queries');
    await tester.tap(find.text('Recent Expensive Queries'));
    await settle(tester, frames: 6);
    expect(doc.sortedQueries.first.queryHash, '0xCD34');
    doc.selectQuery(1);
    await settle(tester, frames: 4);
    await tester.ensureVisible(find.byKey(const Key('am.showPlan')));
    await tester.tap(find.byKey(const Key('am.showPlan')));
    await settle(tester);
    expect(admin.calls, contains('queryPlanXml:0x0600'));
    expect(find.text('Execution Plan - 0xAB12'), findsOneWidget);
    await tester.tap(find.byTooltip('Close').last);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('am.editQuery')));
    await settle(tester);
    final tab = container.read(workspaceProvider).activeTab!;
    expect(tab, isA<QueryTabController>());
    expect(tab.editor.text, 'SELECT * FROM dbo.Orders WHERE Total > 0');

    // Close Activity Monitor (stops its timer).
    container.read(workspaceProvider.notifier).closeTab(doc.id);
    await settle(tester, frames: 4);
  });

  testWidgets('Activity Monitor refreshes on its timer and reuses the tab', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final admin = FakeAdminService();
    final container = await pumpApp(tester, factory: factory, admin: admin);
    final server = await connectDirectly(container, factory);
    await settle(tester);
    await tester.tap(find.byKey(const Key('toolbar.activityMonitor')));
    await settle(tester);
    final doc = container
        .read(workspaceProvider)
        .tabs
        .whereType<ActivityMonitorDocument>()
        .single;
    doc.setInterval(const Duration(seconds: 1));
    final n = admin.sampler.refreshes;
    await tester.pump(const Duration(milliseconds: 1100));
    await settle(tester, frames: 2);
    expect(admin.sampler.refreshes, greaterThan(n));

    // Server context menu → Activity Monitor activates the same tab.
    container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('toolbar.activityMonitor')));
    await settle(tester, frames: 4);
    expect(
      container
          .read(workspaceProvider)
          .tabs
          .whereType<ActivityMonitorDocument>(),
      hasLength(1),
    );
    expect(container.read(workspaceProvider).activeTabId, doc.id);
    container.read(workspaceProvider.notifier).closeTab(doc.id);
    await settle(tester, frames: 4);
  });

  testWidgets('disconnecting closes the server\'s tool documents', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    await settle(tester);
    await tester.tap(find.byKey(const Key('toolbar.activityMonitor')));
    await settle(tester);
    container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester, frames: 4);
    await container.read(workspaceProvider.notifier).disconnect(server.id);
    await settle(tester, frames: 4);
    final tabs = container.read(workspaceProvider).tabs;
    expect(tabs.whereType<ActivityMonitorDocument>(), isEmpty);
    expect(tabs.whereType<QueryTabController>(), hasLength(1));
  });
}
