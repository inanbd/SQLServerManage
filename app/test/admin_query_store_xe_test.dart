import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/admin/query_store_ui.dart';
import 'package:sqlserver_manage/src/admin/xevents_ui.dart';
import 'package:sqlserver_manage/src/plans/plan_view.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_admin.dart';
import 'support/fake_session.dart';
import 'support/fixtures.dart';
import 'support/test_app.dart';

Future<void> _rightClick(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first, buttons: kSecondaryButton);
  await settle(tester, frames: 4);
}

Future<void> _menu(WidgetTester tester, List<String> path) async {
  for (final label in path) {
    await tester.tap(find.text(label).last);
    await settle(tester, frames: 4);
  }
}

Iterable<String> _executed(FakeSessionFactory f) =>
    f.sessions.expand((s) => s.executed);

XeEvent _event(int seq, String text, {String app = 'SalesApp'}) => XeEvent(
  name: 'sql_batch_completed',
  timestamp: DateTime.utc(2026, 11, 30, 10, 0, seq),
  fields: {
    'duration': '${seq * 1000}',
    'cpu_time': '10',
    'logical_reads': '4',
    'batch_text': text,
    'result': 'OK',
  },
  actions: {
    'client_app_name': app,
    'database_name': 'SalesDb',
    'username': 'sa',
    'session_id': '53',
    'event_sequence': '$seq',
  },
);

void main() {
  testWidgets('Query Store: properties, top queries, plans, force plan', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final xml = planFixture('estimated_join.sqlplan');
    final admin = FakeAdminService()
      ..top = [
        QueryStoreQuery(
          queryId: 7,
          text: 'SELECT * FROM dbo.Orders WHERE CustomerId = @p',
          objectName: null,
          executions: 120,
          value: 950.5,
          planCount: 2,
          lastExecution: DateTime.utc(2026, 11, 30, 9),
        ),
        QueryStoreQuery(
          queryId: 9,
          text: 'EXEC dbo.Report',
          objectName: '[dbo].[Report]',
          executions: 3,
          value: 120,
          planCount: 1,
          lastExecution: DateTime.utc(2026, 11, 30, 8),
        ),
      ]
      ..plans = [
        QueryStorePlan(
          planId: 11,
          isForced: false,
          executions: 100,
          avgDurationMs: 5,
          avgCpuMs: 4,
          avgLogicalReads: 20,
          lastExecution: DateTime.utc(2026, 11, 30, 9),
          planXml: xml,
        ),
        QueryStorePlan(
          planId: 12,
          isForced: false,
          executions: 20,
          avgDurationMs: 40,
          avgCpuMs: 30,
          avgLogicalReads: 900,
          lastExecution: DateTime.utc(2026, 11, 30, 8),
          planXml: xml,
        ),
      ];
    final container = await pumpApp(tester, factory: factory, admin: admin);
    await connectDirectly(container, factory);
    await settle(tester);
    await tester.tap(find.text('Databases'));
    await settle(tester);
    await tester.tap(find.text('SalesDb'));
    await settle(tester);
    expect(find.text('Query Store'), findsOneWidget);

    // Properties: turning it off scripts QUERY_STORE = OFF.
    await _rightClick(tester, 'Query Store');
    await _menu(tester, ['Properties']);
    await settle(tester);
    expect(find.byKey(const Key('qs.properties')), findsOneWidget);
    expect(admin.calls, contains('readQueryStoreOptions:SalesDb'));
    await tester.tap(find.byKey(const Key('qs.capture')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('All').last);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    expect(_executed(factory).join('\n'), contains('QUERY_CAPTURE_MODE = ALL'));

    // Top Resource Consuming Queries.
    await tester.tap(find.text('Query Store'));
    await settle(tester);
    await tester.tap(find.text('Top Resource Consuming Queries'));
    await settle(tester);
    final doc = container
        .read(workspaceProvider)
        .tabs
        .whereType<QueryStoreReportDocument>()
        .single;
    expect(admin.calls, contains('topQueries:duration:total'));
    expect(find.byKey(const Key('bar.0')), findsOneWidget);
    expect(find.byKey(const Key('bar.1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('qs.metric')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('CPU Time (ms)').last);
    await settle(tester);
    expect(admin.calls, contains('topQueries:cpu:total'));
    await tester.tap(find.byKey(const Key('qs.aggregate')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('Avg').last);
    await settle(tester);
    expect(admin.calls, contains('topQueries:cpu:average'));

    // Drill down: plans for the query, plan view, force plan 12.
    await tester.tap(find.byKey(const Key('bar.0')));
    await settle(tester);
    expect(admin.calls, contains('queryPlans:7'));
    expect(doc.selectedPlan, 11);
    await tester.ensureVisible(find.byKey(const Key('qs.planView')));
    expect(find.byType(PlanView), findsOneWidget);
    doc.selectPlan(12);
    await settle(tester, frames: 4);
    await tester.ensureVisible(find.byKey(const Key('qs.force')));
    await tester.tap(find.byKey(const Key('qs.force')));
    await settle(tester, frames: 4);
    expect(
      find.text(
        'EXEC sys.sp_query_store_force_plan @query_id = 7, @plan_id = 12;',
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('confirm.ok')));
    await settle(tester);
    expect(
      _executed(factory),
      contains(
        'EXEC sys.sp_query_store_force_plan @query_id = 7, @plan_id = 12;',
      ),
    );

    // Regressed Queries opens its own tab.
    await tester.tap(find.text('Regressed Queries'));
    await settle(tester);
    expect(
      container
          .read(workspaceProvider)
          .tabs
          .whereType<QueryStoreReportDocument>(),
      hasLength(2),
    );
    expect(admin.calls, contains('regressedQueries:duration'));
    expect(find.text('No queries in this period.'), findsOneWidget);
  });

  testWidgets('Extended Events: sessions, new session, live data', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final admin = FakeAdminService();
    final container = await pumpApp(tester, factory: factory, admin: admin);
    await connectDirectly(container, factory);
    await settle(tester);
    await tester.tap(find.text('Management'));
    await settle(tester);
    await tester.tap(find.text('Extended Events'));
    await settle(tester);
    await tester.tap(find.text('Sessions'));
    await settle(tester);
    expect(find.text('system_health'), findsOneWidget);
    expect(find.text('trace_app (stopped)'), findsOneWidget);

    // Start a stopped session.
    await _rightClick(tester, 'trace_app (stopped)');
    expect(
      tester
          .widget<MenuItemButton>(
            find.byKey(const Key('oe.menu.watchLiveData')),
          )
          .onPressed,
      isNull,
    );
    await _menu(tester, ['Start Session']);
    await settle(tester);
    expect(
      _executed(factory),
      contains('ALTER EVENT SESSION [trace_app] ON SERVER STATE = START;'),
    );

    // New Session with filters; started and watched.
    await _rightClick(tester, 'Sessions');
    await _menu(tester, ['New Session…']);
    await settle(tester);
    await tester.enterText(find.byKey(const Key('xe.name')), 'slow_batches');
    await tester.tap(find.byKey(const Key('admin.page.Filters')));
    await settle(tester, frames: 4);
    await tester.enterText(
      find.byKey(const Key('xe.filter.database')),
      'SalesDb',
    );
    await tester.enterText(find.byKey(const Key('xe.filter.duration')), '500');
    admin.xeSource.batches.addAll([
      [_event(1, 'SELECT 1'), _event(2, 'UPDATE dbo.Orders SET X = 1')],
      [_event(3, 'SELECT 3', app: 'Reports')],
    ]);
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    final script = _executed(factory).join('\n');
    expect(script, contains('CREATE EVENT SESSION [slow_batches] ON SERVER'));
    expect(script, contains("sqlserver.database_name = N'SalesDb'"));
    expect(script, contains('duration >= 500000'));
    expect(
      script,
      contains('ALTER EVENT SESSION [slow_batches] ON SERVER STATE = START;'),
    );

    final live = container
        .read(workspaceProvider)
        .tabs
        .whereType<XeLiveDocument>()
        .single;
    expect(find.text('slow_batches: Live Data'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1100));
    await settle(tester, frames: 4);
    expect(live.events, hasLength(3));
    expect(find.text('3 of 3 events'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('xe.live.filter')), 'reports');
    await settle(tester, frames: 4);
    expect(find.text('1 of 3 events'), findsOneWidget);
    await tester.tap(find.byKey(const Key('grid.row.0')));
    await settle(tester, frames: 4);
    expect(
      find.descendant(
        of: find.byKey(const Key('xe.live.details')),
        matching: find.text('Reports'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('xe.live.pause')));
    await settle(tester, frames: 4);
    expect(live.paused, isTrue);
    final polls = admin.xeSource.polls;
    await tester.pump(const Duration(seconds: 3));
    expect(admin.xeSource.polls, polls);
    await tester.tap(find.byKey(const Key('xe.live.clear')));
    await settle(tester, frames: 4);
    expect(live.events, isEmpty);

    container.read(workspaceProvider.notifier).closeTab(live.id);
    await settle(tester, frames: 4);

    // Delete a session.
    await _rightClick(tester, 'system_health');
    await _menu(tester, ['Delete']);
    expect(
      find.text('DROP EVENT SESSION [system_health] ON SERVER;'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('confirm.ok')));
    await settle(tester);
    expect(
      _executed(factory),
      contains('DROP EVENT SESSION [system_health] ON SERVER;'),
    );
  });
}
