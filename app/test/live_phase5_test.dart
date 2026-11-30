// Phase 5 against a real server: backup/restore, logins and users,
// Activity Monitor, Agent jobs, Query Store reports and Extended Events,
// through the app's controllers/documents and the real sqlserver_admin
// package.
//
// Skipped unless MSSQL_TEST_SERVER is set (see live_server_test.dart).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/admin/activity_monitor.dart';
import 'package:sqlserver_manage/src/admin/admin_dialog.dart';
import 'package:sqlserver_manage/src/admin/admin_service.dart';
import 'package:sqlserver_manage/src/admin/agent_ui.dart';
import 'package:sqlserver_manage/src/admin/backup_dialog.dart';
import 'package:sqlserver_manage/src/admin/query_store_ui.dart';
import 'package:sqlserver_manage/src/admin/restore_dialog.dart';
import 'package:sqlserver_manage/src/admin/security_dialogs.dart';
import 'package:sqlserver_manage/src/admin/xevents_ui.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/data/database_session.dart';
import 'package:sqlserver_manage/src/object_explorer/explorer_loader.dart';
import 'package:sqlserver_manage/src/object_explorer/explorer_node.dart';
import 'package:sqlserver_manage/src/workspace/connected_server.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

void main() {
  final env = Platform.environment;
  final serverName = env['MSSQL_TEST_SERVER'];
  final skip = serverName == null ? 'Set MSSQL_TEST_SERVER to run' : null;
  const db = 'SqlServerManagePhase5Test';
  const copy = 'SqlServerManagePhase5Copy';
  const login = 'ssm_phase5_login';
  const job = 'SSM Phase 5 job';
  const xe = 'ssm_phase5_xe';
  const admin = PackageAdminService();
  const factory = TdsSessionFactory();

  late ConnectionOptions options;
  late DatabaseSession master;
  late DatabaseSession inDb;
  late ConnectedServer server;
  late ServerCapabilities caps;

  Future<void> cleanup() async {
    await master.query('''
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'$job')
  EXEC msdb.dbo.sp_delete_job @job_name = N'$job';
IF EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = N'$xe')
  DROP EVENT SESSION [$xe] ON SERVER;
IF DB_ID('$copy') IS NOT NULL BEGIN
  ALTER DATABASE [$copy] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
  DROP DATABASE [$copy];
END
IF DB_ID('$db') IS NOT NULL BEGIN
  ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
  DROP DATABASE [$db];
END
IF SUSER_ID(N'$login') IS NOT NULL DROP LOGIN [$login];''');
  }

  setUpAll(() async {
    if (serverName == null) return;
    final profile = ConnectionProfile(
      server: serverName,
      userName: env['MSSQL_TEST_USER'] ?? 'sa',
      encrypt: EncryptMode.values.firstWhere(
        (m) => m.name == env['MSSQL_TEST_ENCRYPT'],
        orElse: () => EncryptMode.mandatory,
      ),
      trustServerCertificate: true,
    );
    options = profile.toOptions(password: env['MSSQL_TEST_PASSWORD'] ?? '');
    master = await factory.open(options);
    await cleanup();
    await master.query('CREATE DATABASE [$db];');
    await master.query('ALTER DATABASE [$db] SET RECOVERY FULL;');
    inDb = await factory.open(options.copyWith(database: db));
    await inDb.query('''
CREATE TABLE dbo.Orders (Id int IDENTITY PRIMARY KEY, Total money NOT NULL);
INSERT dbo.Orders (Total) VALUES (10), (20), (30);''');
    server = ConnectedServer(
      id: 's1',
      profile: profile,
      options: options,
      explorerSession: master,
    );
    caps = await admin.capabilities(master);
  });

  tearDownAll(() async {
    if (serverName == null) return;
    await inDb.close();
    await server.dispose();
    master = await factory.open(options);
    await cleanup();
    await master.close();
  });

  test('Object Explorer shows the Phase 5 nodes', () async {
    final loader = ExplorerLoader(master);
    final root = ExplorerNode(
      id: 'server',
      kind: ExplorerNodeKind.server,
      label: '',
    );
    final children = await loader.loadChildren(root);
    final kinds = children.map((c) => c.kind).toList();
    expect(kinds, contains(ExplorerNodeKind.managementFolder));
    expect(kinds, contains(ExplorerNodeKind.agent));
    final agent = children.firstWhere((c) => c.kind == ExplorerNodeKind.agent);
    expect(agent.detail, caps.isAgentRunning ? 'running' : 'stopped');
    final jobs = await loader.loadChildren(
      (await loader.loadChildren(agent)).first,
    );
    expect(jobs, isA<List<ExplorerNode>>());
    final dbNode = ExplorerNode(
      id: 'db',
      kind: ExplorerNodeKind.database,
      label: db,
      database: db,
    );
    final dbChildren = await loader.loadChildren(dbNode);
    expect(
      dbChildren.map((c) => c.kind),
      contains(ExplorerNodeKind.queryStoreFolder),
    );
    final security = dbChildren.firstWhere(
      (c) => c.kind == ExplorerNodeKind.databaseSecurityFolder,
    );
    final folders = await loader.loadChildren(security);
    final users = await loader.loadChildren(
      folders.firstWhere((f) => f.kind == ExplorerNodeKind.usersFolder),
    );
    expect(users.map((u) => u.name), contains('dbo'));
    final roles = await loader.loadChildren(
      folders.firstWhere((f) => f.kind == ExplorerNodeKind.databaseRolesFolder),
    );
    expect(roles.firstWhere((r) => r.name == 'db_owner').detail, 'fixed');
    final xeFolder = ExplorerNode(
      id: 'xe',
      kind: ExplorerNodeKind.xeSessionsFolder,
      label: 'Sessions',
    );
    final sessions = await loader.loadChildren(xeFolder);
    expect(sessions.map((s) => s.name), contains('system_health'));
  }, skip: skip);

  test('backup with progress, then restore as a copy', () async {
    final backup = BackupController(
      admin: admin,
      database: db,
      capabilities: caps,
      databases: [db],
    );
    final path = backup.destinations.single;
    expect(path, endsWith('$db.bak'));
    backup.update(() => backup.overwrite = true);
    final run = AdminRunContext();
    final progress = <double?>[];
    run.progress.addListener(() => progress.add(run.progress.value));
    final session = await factory.open(options);
    final done = await backup.run(session, backup.script(), run);
    await session.close();
    expect(done, contains('completed successfully'));
    expect(progress, isNotEmpty);
    await backup.loadHistory(master);
    expect(backup.history.first.paths, contains(path));

    // Log backup to a second file.
    backup.setType(BackupType.log);
    expect(backup.destinations.single, endsWith('.trn'));
    final s2 = await factory.open(options);
    await backup.run(s2, backup.script(), AdminRunContext());
    await s2.close();

    final restore = RestoreController(
      admin: admin,
      capabilities: caps,
      databases: [db],
      sourceDatabase: db,
    );
    await restore.loadPlan(master);
    expect(restore.error, isNull);
    expect(restore.plan!.steps.first.type, BackupType.full);
    expect(restore.plan!.steps.last.type, BackupType.log);
    restore.setTarget(copy);
    expect(restore.relocate.values.every((p) => p.contains(copy)), isTrue);
    expect(restore.validate(), isNull);
    final s3 = await factory.open(options);
    final restored = await restore.run(s3, restore.script(), AdminRunContext());
    await s3.close();
    expect(restored, contains('restored successfully'));
    final state = await master.query(
      "SELECT state_desc FROM sys.databases WHERE name = N'$copy';",
    );
    expect(state.scalar, 'ONLINE');
    final rows = await master.query('SELECT COUNT(*) FROM [$copy].dbo.Orders;');
    expect(rows.scalar, 3);
  }, skip: skip);

  test('login and user dialogs: create, alter, permissions, drop', () async {
    final c = LoginController(admin: admin)
      ..name = login
      ..password = 'Ph@se5-pass!'
      ..confirm = 'Ph@se5-pass!'
      ..defaultDatabase = db;
    c.serverRoles.add('dbcreator');
    expect(c.validate(), isNull);
    expect(admin.maskSecrets(c.script()), isNot(contains('Ph@se5-pass!')));
    await runAdminScript(master, c.script());

    final before = (await admin.listLogins(master))
        .firstWhere((l) => l.name == login);
    expect(before.serverRoles, contains('dbcreator'));
    final edit = LoginController(admin: admin, before: before)..disabled = true;
    edit.serverRoles.remove('dbcreator');
    await runAdminScript(master, edit.script());
    final after = (await admin.listLogins(master))
        .firstWhere((l) => l.name == login);
    expect(after.isDisabled, isTrue);
    expect(after.serverRoles, isNot(contains('dbcreator')));

    // Server permission through the Securables model.
    final serverPerms = PermissionsModel(
      admin: admin,
      grantee: login,
      serverLevel: true,
    );
    await serverPerms.load(master);
    serverPerms.set(
      const Securable.server(),
      'VIEW SERVER STATE',
      PermissionState.grant,
    );
    await runAdminScript(master, serverPerms.script());
    final granted = await admin.listPermissions(
      master,
      login,
      serverLevel: true,
    );
    expect(granted.map((p) => p.permission), contains('VIEW SERVER STATE'));

    // User for the login, in a role, with a schema permission.
    final u =
        UserController(
            admin: admin,
            logins: [login],
            roleNames: ['db_datareader'],
          )
          ..name = 'phase5_user'
          ..login = login;
    u.roles.add('db_datareader');
    expect(u.validate(), isNull);
    await runAdminScript(inDb, u.script());
    final perms = PermissionsModel(admin: admin, grantee: 'phase5_user');
    await perms.load(inDb);
    perms.addSecurable(const Securable.object('dbo', 'Orders'));
    perms.set(
      const Securable.object('dbo', 'Orders'),
      'UPDATE',
      PermissionState.grantWithGrantOption,
    );
    await runAdminScript(inDb, perms.script());
    final user = (await admin.listUsers(inDb))
        .firstWhere((x) => x.name == 'phase5_user');
    expect(user.login, login);
    expect(user.roles, contains('db_datareader'));
    final userPerms = await admin.listPermissions(inDb, 'phase5_user');
    expect(
      userPerms.any(
        (p) =>
            p.permission == 'UPDATE' &&
            p.state == PermissionState.grantWithGrantOption,
      ),
      isTrue,
    );

    // Role with a member.
    final role = RoleController(admin: admin, server: false)
      ..name = 'phase5_role';
    role.members.add('phase5_user');
    await runAdminScript(inDb, role.script());
    final roles = await admin.listDatabaseRoles(inDb);
    expect(
      roles.firstWhere((r) => r.name == 'phase5_role').members,
      contains('phase5_user'),
    );

    // Dropping the user removes its role memberships.
    await runAdminScript(inDb, admin.dropUserScript('phase5_user'));
    await runAdminScript(inDb, admin.dropRoleScript('phase5_role'));
    await runAdminScript(master, admin.dropLoginScript(login));
    expect(
      (await admin.listLogins(master)).map((l) => l.name),
      isNot(contains(login)),
    );
  }, skip: skip);

  test('Activity Monitor document samples processes and queries', () async {
    final doc = ActivityMonitorDocument(
      id: 'am',
      server: server,
      admin: admin,
      sessionFactory: factory,
    );
    doc.paused = true; // no timer: refresh by hand
    await doc.refreshNow();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await doc.refreshNow();
    expect(doc.error, isNull);
    expect(doc.processes, isNotEmpty);
    expect(doc.cpu, hasLength(2));
    expect(doc.batchRequests.last, isNotNull);
    expect(doc.fileIo.map((f) => f.database), contains(db));
    expect(doc.queries, isNotEmpty);
    final plan = await doc.planXml(doc.queries.first);
    expect(plan == null || plan.contains('ShowPlanXML'), isTrue);
    doc.sortProcesses(2);
    expect(doc.visibleProcesses, isNotEmpty);
    doc.dispose();
  }, skip: skip);

  test('Agent: create a job, run it, read history, delete it', () async {
    final msdb = await server.databaseSession(factory, 'msdb');
    if (!await admin.isAgentRunning(msdb)) {
      markTestSkipped('SQL Server Agent is not running');
      return;
    }
    final c = JobController()
      ..name = job
      ..description = 'Phase 5 live test';
    c.putStep(
      JobStep(
        name: 'Count',
        command: 'SELECT COUNT(*) FROM dbo.Orders;',
        database: db,
      ),
    );
    c.putStep(
      const JobStep(name: 'Wait', command: "WAITFOR DELAY '00:00:01';"),
    );
    c.putSchedule(
      const JobSchedule(
        name: 'Weekly',
        frequency: ScheduleFrequency.weekly,
        weekDays: {1, 3},
        startTime: Duration(hours: 4),
      ),
    );
    expect(c.validate(), isNull);
    await runAdminScript(msdb, admin.createJobScript(c.job));
    final read = await admin.readJob(msdb, job);
    expect(read.steps.map((s) => s.name), ['Count', 'Wait']);
    expect(scheduleText(read.schedules.single), contains('week'));

    // Edit (replace): reorder steps.
    final edit = JobController(before: read);
    edit.moveStep(1, -1);
    // Moving keeps the start step on "Count"; start at the new first step.
    expect(edit.startStepId, 2);
    edit.startStepId = 1;
    await runAdminScript(msdb, admin.createJobScript(edit.job, replace: true));
    expect((await admin.readJob(msdb, job)).steps.first.name, 'Wait');

    final jam = JobActivityMonitorDocument(
      id: 'jam',
      server: server,
      admin: admin,
      session: () async => msdb,
    );
    await runAdminScript(msdb, admin.startJobScript(job));
    List<JobHistoryEntry> history = const [];
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      history = await admin.jobHistory(msdb, job);
      if (history.any((h) => h.stepId == 0)) break;
    }
    final runs = groupJobHistory(history);
    expect(runs, isNotEmpty);
    expect(runs.first.outcome.outcome, JobOutcome.succeeded);
    expect(runs.first.steps.map((s) => s.stepName), ['Wait', 'Count']);
    await jam.refresh();
    final listed = jam.jobs.firstWhere((j) => j.name == job);
    expect(listed.lastOutcome, JobOutcome.succeeded);
    jam.dispose();

    await runAdminScript(msdb, admin.enableJobScript(job, false));
    expect((await admin.readJob(msdb, job)).enabled, isFalse);
    await runAdminScript(msdb, admin.deleteJobScript(job));
    expect(
      (await admin.listJobs(msdb)).map((j) => j.name),
      isNot(contains(job)),
    );
  }, skip: skip);

  test('Query Store: properties, top queries, plans, force/unforce', () async {
    final qsOptions = QueryStoreOptionsController(
      admin: admin,
      before: await admin.readQueryStoreOptions(inDb),
    )..mode = 'READ_WRITE';
    qsOptions.captureMode = 'ALL';
    qsOptions.interval = 1;
    expect(qsOptions.validate(), isNull);
    await runAdminScript(inDb, qsOptions.script());
    expect((await admin.readQueryStoreOptions(inDb)).isEnabled, isTrue);

    for (var i = 0; i < 5; i++) {
      await inDb.query('SELECT SUM(Total) FROM dbo.Orders WHERE Id > $i;');
    }
    await inDb.query(admin.flushQueryStoreScript);

    final report = QueryStoreReportDocument(
      id: 'qs',
      server: server,
      database: db,
      kind: QueryStoreReportKind.top,
      admin: admin,
      session: () async => inDb,
    );
    report.period = QueryStorePeriod.lastHour;
    await report.load();
    expect(report.error, isNull);
    expect(report.top, isNotEmpty);
    final q = report.top.firstWhere(
      (x) => RegExp(r'SUM\(\[?Total').hasMatch(x.text),
    );
    await report.selectQuery(q.queryId);
    expect(report.plans, isNotEmpty);
    expect(report.selectedPlanInfo!.planXml, contains('ShowPlanXML'));
    await report.setForced(true);
    expect(
      report.plans.firstWhere((p) => p.planId == report.selectedPlan).isForced,
      isTrue,
    );
    await report.setForced(false);
    expect(report.plans.any((p) => p.isForced), isFalse);
    report.metric = QueryStoreMetric.cpu;
    report.aggregate = QueryStoreAggregate.max;
    await report.load();
    expect(report.top, isNotEmpty);
    expect(report.error, isNull);
    report.dispose();

    final regressed = QueryStoreReportDocument(
      id: 'qs2',
      server: server,
      database: db,
      kind: QueryStoreReportKind.regressed,
      admin: admin,
      session: () async => inDb,
    );
    await regressed.load();
    expect(regressed.error, isNull);
    regressed.dispose();
  }, skip: skip);

  test('Extended Events: new session, live data, stop, delete', () async {
    final c = XeSessionController(admin: admin)
      ..name = xe
      ..database = db
      ..textLike = '%phase5_marker%';
    expect(c.validate(), isNull);
    await runAdminScript(master, c.script());
    var sessions = await admin.listXeSessions(master);
    expect(sessions.firstWhere((s) => s.name == xe).isRunning, isTrue);

    final live = XeLiveDocument(
      id: 'xe',
      server: server,
      sessionName: xe,
      open: () async => admin.liveReader(master, xe),
      // Poll by hand: the timer never fires during the test.
      interval: const Duration(hours: 1),
    );
    await live.poll();
    await inDb.query('SELECT 1 AS phase5_marker;');
    await inDb.query('SELECT 2 AS phase5_marker;');
    for (var i = 0; i < 20 && live.events.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await live.poll();
    }
    expect(live.events.length, greaterThanOrEqualTo(2));
    expect(xeEventText(live.events.first), contains('phase5_marker'));
    live.setFilter('SELECT 2');
    expect(live.visible, hasLength(1));
    live.dispose();

    await runAdminScript(master, admin.stopXeSessionScript(xe));
    sessions = await admin.listXeSessions(master);
    expect(sessions.firstWhere((s) => s.name == xe).isRunning, isFalse);
    await runAdminScript(master, admin.dropXeSessionScript(xe));
    sessions = await admin.listXeSessions(master);
    expect(sessions.map((s) => s.name), isNot(contains(xe)));
  }, skip: skip);
}
