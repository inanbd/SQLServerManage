// Extended Events against a real SQL Server.
@Tags(['integration'])
library;

import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:test/test.dart';

import 'support.dart';

const _session = 'ssm_test_session';

void main() {
  test('create, start, watch live data, stop and drop a session', () async {
    final admin = await connect();
    addTearDown(admin.close);
    await recreateDatabase(admin, 'XeTest');
    addTearDown(() => dropDatabase(admin, 'XeTest'));
    await admin.query("IF EXISTS (SELECT 1 FROM sys.server_event_sessions "
        "WHERE name = N'$_session') DROP EVENT SESSION [$_session] ON SERVER;");
    addTearDown(() => admin.query(
        "IF EXISTS (SELECT 1 FROM sys.server_event_sessions "
        "WHERE name = N'$_session') DROP EVENT SESSION [$_session] ON SERVER;"));
    final run = runnerOf(admin);

    await admin.query(createXeSessionScript(const XeSessionTemplate(
      name: _session,
      databaseName: 'XeTest',
      textLike: '%xe_marker%',
      minDurationMicroseconds: 0,
    )));
    var sessions = await listXeSessions(run);
    var mine = sessions.firstWhere((s) => s.name == _session);
    expect(mine.isRunning, isFalse);
    expect(mine.events,
        ['sqlserver.rpc_completed', 'sqlserver.sql_batch_completed']);
    expect(mine.targets, ['package0.ring_buffer']);

    await admin.query(startXeSessionScript(_session));
    mine = (await listXeSessions(run)).firstWhere((s) => s.name == _session);
    expect(mine.isRunning, isTrue);

    final db = await connect('XeTest');
    addTearDown(db.close);
    final reader = XeLiveReader(run, _session);
    await db.query("SELECT 'xe_marker one' AS m;");
    await db.query('SELECT @p AS m /* xe_marker rpc */', parameters: {'p': 1});
    await admin
        .query('SELECT 1 AS other_db_xe_marker'); // other database: filtered
    await Future<void>.delayed(const Duration(seconds: 3));

    var events = await reader.poll();
    final names = events.map((e) => e.name).toList();
    expect(names, containsAll(['sql_batch_completed', 'rpc_completed']));
    final batch = events.firstWhere((e) => e.name == 'sql_batch_completed');
    expect(batch.fields['batch_text'], contains('xe_marker one'));
    expect(batch.fields, contains('duration'));
    expect(batch.fields['result'], 'OK');
    expect(batch.actions['database_name'], 'XeTest');
    expect(batch.actions['sql_text'], contains('xe_marker'));
    expect(batch.sequence, isNotNull);
    expect(batch.timestamp.isUtc, isTrue);
    expect(
        events.any((e) => (e.actions['sql_text'] ?? '').contains('other_db')),
        isFalse);

    // A second poll returns only new events.
    expect(await reader.poll(), isEmpty);
    await db.query("SELECT 'xe_marker two' AS m;");
    await Future<void>.delayed(const Duration(seconds: 3));
    events = await reader.poll();
    expect(events.length, 1);
    expect(events.single.fields['batch_text'], contains('xe_marker two'));

    await admin.query(stopXeSessionScript(_session));
    sessions = await listXeSessions(run);
    expect(sessions.firstWhere((s) => s.name == _session).isRunning, isFalse);
    await admin.query(dropXeSessionScript(_session));
    expect((await listXeSessions(run)).map((s) => s.name),
        isNot(contains(_session)));
  }, skip: skipReason, timeout: const Timeout(Duration(minutes: 2)));

  test('session script', () {
    final s = createXeSessionScript(const XeSessionTemplate(
        name: 'x',
        events: ['sqlserver.error_reported', 'sqlserver.rpc_completed'],
        actions: [],
        minDurationMicroseconds: 1000));
    // The duration filter only applies to events that have the field.
    expect(s, contains('ADD EVENT sqlserver.error_reported (\n)'));
    expect(s, contains('WHERE (duration >= 1000)'));
    expect(
        () => createXeSessionScript(
            const XeSessionTemplate(name: 'x', events: ['bad name; DROP'])),
        throwsArgumentError);
    expect(dropXeSessionScript('x', databaseScoped: true),
        'DROP EVENT SESSION [x] ON DATABASE;');
  });
}
