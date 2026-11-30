// Query Store against a real SQL Server.
@Tags(['integration'])
library;

import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('options, top queries, plans, force/unforce, regressed', () async {
    final admin = await connect();
    addTearDown(admin.close);
    await recreateDatabase(admin, 'QsTest');
    addTearDown(() => dropDatabase(admin, 'QsTest'));
    final db = await connect('QsTest');
    addTearDown(db.close);
    final run = runnerOf(db);

    await db.query(queryStoreSetupScript(
        enabled: true,
        captureMode: 'ALL',
        intervalLengthMinutes: 1,
        maxStorageMb: 100));
    final options = await readQueryStoreOptions(run);
    expect(options.isEnabled, isTrue);
    expect(options.actualState, 'READ_WRITE');
    expect(options.captureMode, 'ALL');
    expect(options.intervalLengthMinutes, 1);
    expect(options.maxStorageMb, 100);

    await db.query('CREATE TABLE dbo.T (id int PRIMARY KEY, v int);'
        'INSERT dbo.T SELECT TOP (5000) ROW_NUMBER() OVER (ORDER BY (SELECT 1)), 1 '
        'FROM sys.all_objects a CROSS JOIN sys.all_objects b;');
    for (var i = 0; i < 20; i++) {
      await db.query('SELECT COUNT(*) FROM dbo.T WHERE v = @v AND id > @i',
          parameters: {'v': 1, 'i': i});
    }
    await db.query(flushQueryStoreScript);

    final now = DateTime.now().toUtc();
    final from = now.subtract(const Duration(hours: 1));
    final to = now.add(const Duration(hours: 1));
    final top = await topQueries(run,
        metric: QueryStoreMetric.executions, from: from, to: to);
    final mine =
        top.firstWhere((q) => q.text.contains('FROM dbo.T WHERE v = @v'));
    expect(mine.executions, 20);
    expect(mine.value, 20);
    expect(mine.planCount, 1);
    expect(mine.forcedPlanId, isNull);
    expect(mine.lastExecution.isAfter(from), isTrue);

    for (final metric in QueryStoreMetric.values) {
      for (final agg in QueryStoreAggregate.values) {
        final rows = await topQueries(run,
            metric: metric, aggregate: agg, from: from, to: to, top: 5);
        expect(rows, isNotEmpty, reason: '$metric $agg');
        expect(rows.first.value, greaterThanOrEqualTo(0));
      }
    }
    final byAvgDuration = await topQueries(run,
        aggregate: QueryStoreAggregate.average, from: from, to: to);
    expect(byAvgDuration.first.value,
        greaterThanOrEqualTo(byAvgDuration.last.value));

    final plans = await queryPlans(run, mine.queryId, from: from);
    final plan = plans.single;
    expect(plan.executions, 20);
    expect(plan.planXml, contains('<ShowPlanXML'));
    expect(plan.points, isNotEmpty);
    expect(plan.avgLogicalReads, greaterThan(0));

    await db.query(forcePlanScript(mine.queryId, plan.planId));
    expect((await queryPlans(run, mine.queryId, from: from)).single.isForced,
        isTrue);
    final forced = (await topQueries(run,
            metric: QueryStoreMetric.executions, from: from, to: to))
        .firstWhere((q) => q.queryId == mine.queryId);
    expect(forced.forcedPlanId, plan.planId);
    await db.query(unforcePlanScript(mine.queryId, plan.planId));
    expect((await queryPlans(run, mine.queryId, from: from)).single.isForced,
        isFalse);

    // Everything ran in the recent window, so nothing has regressed.
    final regressed = await regressedQueries(run,
        recentFrom: now.subtract(const Duration(minutes: 30)),
        historyFrom: from,
        to: to);
    expect(regressed, isEmpty);

    await db.query(queryStoreSetupScript(enabled: false));
    expect((await readQueryStoreOptions(run)).isEnabled, isFalse);
  }, skip: skipReason, timeout: const Timeout(Duration(minutes: 2)));

  test('setup script validation', () {
    expect(() => queryStoreSetupScript(enabled: true, intervalLengthMinutes: 7),
        throwsArgumentError);
    expect(queryStoreSetupScript(enabled: false),
        'ALTER DATABASE CURRENT SET QUERY_STORE = OFF;');
  });
}
