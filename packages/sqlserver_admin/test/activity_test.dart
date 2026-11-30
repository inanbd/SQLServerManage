// Activity Monitor against a real SQL Server, with a real blocking chain.
@Tags(['integration'])
library;

import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test(
      'processes, blocking, kill, rates, waits, file I/O and expensive '
      'queries', () async {
    final admin = await connect();
    addTearDown(admin.close);
    await recreateDatabase(admin, 'ActTest');
    addTearDown(() => dropDatabase(admin, 'ActTest'));
    final blocker = await connect('ActTest');
    final waiter = await connect('ActTest');
    addTearDown(() => waiter.close());
    await blocker.query('CREATE TABLE dbo.T (v int); INSERT dbo.T VALUES (1);');

    // The blocker holds an exclusive lock; the waiter's SELECT blocks.
    await blocker.query('BEGIN TRAN; UPDATE dbo.T SET v = 2;');
    final blockedQuery = waiter.query('SELECT v FROM dbo.T;');
    await Future<void>.delayed(const Duration(milliseconds: 500));

    final monitor = ActivityMonitor(runnerOf(admin));
    await monitor.refresh();
    ProcessInfo session(int id) =>
        monitor.processes.firstWhere((p) => p.sessionId == id);
    final head = session(blocker.serverInfo.spid);
    final blocked = session(waiter.serverInfo.spid);
    expect(blocked.blockedBy, blocker.serverInfo.spid);
    expect(blocked.waitType, startsWith('LCK_M_S'));
    expect(blocked.sqlText, contains('SELECT v FROM dbo.T'));
    expect(blocked.database, 'ActTest');
    expect(head.isHeadBlocker, isTrue);
    expect(head.openTransactions, 1);
    expect(head.sqlText, contains('UPDATE dbo.T'));
    expect(session(admin.serverInfo.spid).status, 'running');
    expect(monitor.waits.map((w) => w.category), contains('Lock'));
    expect(monitor.overview!.waitingTasks, greaterThanOrEqualTo(1));

    // Killing the head blocker releases the waiter (rollback: v = 1).
    await admin.query(killSessionScript(blocker.serverInfo.spid));
    expect((await blockedQuery).scalar, 1);
    await blocker.done.timeout(const Duration(seconds: 5));

    // Second sample: rates.
    for (var i = 0; i < 50; i++) {
      await waiter.query('SELECT COUNT(*) FROM sys.objects;');
    }
    await waiter
        .query('INSERT dbo.T SELECT TOP (2000) 1 FROM sys.all_objects a '
            'CROSS JOIN sys.all_objects b; CHECKPOINT;');
    await monitor.refresh();
    final o = monitor.overview!;
    expect(o.batchRequestsPerSecond, greaterThan(0));
    expect(o.cpuPercent, isNotNull);
    expect(monitor.fileIo.any((f) => f.database == 'ActTest'), isTrue);
    expect(monitor.fileIo.every((f) => f.readMbPerSecond >= 0), isTrue);

    final expensive =
        await monitor.expensiveQueries(orderBy: ExpensiveQueryOrder.executions);
    expect(expensive, isNotEmpty);
    final mine = expensive
        .firstWhere((q) => q.text.contains('SELECT COUNT(*) FROM sys.objects'));
    expect(mine.executions, greaterThanOrEqualTo(50));
    final plan = await queryPlanXml(runnerOf(admin), mine.planHandle);
    expect(plan, contains('<ShowPlanXML'));
  }, skip: skipReason, timeout: const Timeout(Duration(minutes: 2)));

  test('wait categories and kill script', () {
    expect(waitCategory('LCK_M_X'), 'Lock');
    expect(waitCategory('PAGEIOLATCH_SH'), 'Buffer I/O');
    expect(waitCategory('WRITELOG'), 'Logging');
    expect(waitCategory('SOS_SCHEDULER_YIELD'), 'CPU');
    expect(killSessionScript(57), 'KILL 57;');
    expect(() => killSessionScript(0), throwsArgumentError);
  });
}
