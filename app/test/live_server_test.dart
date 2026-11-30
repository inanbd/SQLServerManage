// Runs the Object Explorer and scripting SQL against a real server.
//
// Skipped unless MSSQL_TEST_SERVER is set, e.g.
//   MSSQL_TEST_SERVER=localhost,1433 MSSQL_TEST_USER=sa \
//   MSSQL_TEST_PASSWORD='...' flutter test test/live_server_test.dart
// MSSQL_TEST_ENCRYPT may be optional, mandatory (default) or strict.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/data/database_session.dart';
import 'package:sqlserver_manage/src/query/query_tab_controller.dart';
import 'package:sqlserver_manage/src/results/result_models.dart';
import 'package:sqlserver_manage/src/workspace/connected_server.dart';
import 'package:sqlserver_manage/src/object_explorer/explorer_loader.dart';
import 'package:sqlserver_manage/src/object_explorer/explorer_node.dart';
import 'package:sqlserver_manage/src/object_explorer/scripting.dart';
import 'package:sqlserver_manage/src/scripting/scripting_service.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

void main() {
  final env = Platform.environment;
  final server = env['MSSQL_TEST_SERVER'];
  final skip = server == null ? 'Set MSSQL_TEST_SERVER to run' : null;

  late DatabaseSession session;
  late ConnectionProfile profile;
  late ConnectionOptions options;
  const db = 'SqlServerManageAppTest';

  setUpAll(() async {
    if (server == null) return;
    profile = ConnectionProfile(
      server: server,
      userName: env['MSSQL_TEST_USER'] ?? 'sa',
      encrypt: EncryptMode.values.firstWhere(
        (m) => m.name == env['MSSQL_TEST_ENCRYPT'],
        orElse: () => EncryptMode.mandatory,
      ),
      trustServerCertificate: true,
    );
    options = profile.toOptions(password: env['MSSQL_TEST_PASSWORD'] ?? '');
    session = await const TdsSessionFactory().open(options);
    await session.query('''
IF DB_ID('$db') IS NOT NULL BEGIN
  ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
  DROP DATABASE [$db];
END
CREATE DATABASE [$db];''');
    for (final sql in [
      '''CREATE TABLE [$db].dbo.Customers(
  Id int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Customers PRIMARY KEY,
  Name nvarchar(100) NULL,
  Email varchar(max) NOT NULL CONSTRAINT DF_Customers_Email DEFAULT (''),
  Balance decimal(18,2) NULL,
  Upper AS (UPPER(Name)),
  CONSTRAINT UQ_Customers_Email UNIQUE (Balance))''',
      'CREATE TABLE [$db].dbo.Orders(Id int NOT NULL PRIMARY KEY, '
          'CustomerId int NOT NULL REFERENCES dbo.Customers(Id))',
    ]) {
      await session.query(
        'USE [$db]; EXEC(N\'${sql.replaceAll("'", "''")}\');',
      );
    }
    await session.query('''
USE [$db];
EXEC(N'CREATE VIEW dbo.ActiveCustomers AS SELECT Id, Name FROM dbo.Customers');
EXEC(N'CREATE PROCEDURE dbo.GetCustomer @Id int AS SELECT * FROM dbo.Customers WHERE Id = @Id');
EXEC(N'CREATE FUNCTION dbo.Twice(@x int) RETURNS int AS BEGIN RETURN @x * 2 END');
USE master;''');
  });

  tearDownAll(() async {
    if (server == null) return;
    await session.query(
      'ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; '
      'DROP DATABASE [$db];',
    );
    await session.close();
  });

  Future<List<ExplorerNode>> children(ExplorerNode node) =>
      ExplorerLoader(session).loadChildren(node);

  ExplorerNode find(List<ExplorerNode> nodes, String label) => nodes.firstWhere(
    (n) => n.label == label,
    orElse: () =>
        throw StateError('$label not in ${nodes.map((n) => n.label).toList()}'),
  );

  test('walks the tree', () async {
    final root = ExplorerNode(
      id: 's',
      kind: ExplorerNodeKind.server,
      label: '',
    );
    final top = await children(root);
    final dbs = await children(find(top, 'Databases'));
    expect(dbs.first.label, 'System Databases');
    expect((await children(dbs.first)).map((n) => n.label), contains('master'));
    final database = find(dbs, db);
    final folders = await children(database);
    final tables = await children(find(folders, 'Tables'));
    expect(tables.map((n) => n.label), ['dbo.Customers', 'dbo.Orders']);
    final customerFolders = await children(find(tables, 'dbo.Customers'));
    expect(customerFolders.map((n) => n.label), ['Columns', 'Triggers']);
    final columns = await children(customerFolders.first);
    expect(columns.map((n) => n.label), [
      'Id (PK, int, not null)',
      'Name (nvarchar(100), null)',
      'Email (varchar(max), not null)',
      'Balance (decimal(18,2), null)',
      'Upper (Computed, nvarchar(100), null)',
    ]);
    final orderColumns = await children(
      (await children(find(tables, 'dbo.Orders'))).first,
    );
    expect(orderColumns.last.label, 'CustomerId (FK, int, not null)');

    expect(
      (await children(find(folders, 'Views'))).single.label,
      'dbo.ActiveCustomers',
    );
    final prog = await children(find(folders, 'Programmability'));
    expect(
      (await children(find(prog, 'Stored Procedures'))).single.label,
      'dbo.GetCustomer',
    );
    final functions = await children(find(prog, 'Functions'));
    expect(
      (await children(find(functions, 'Scalar-valued Functions'))).single.label,
      'dbo.Twice',
    );

    final security = await children(find(top, 'Security'));
    expect(security.map((n) => n.label), ['Logins', 'Server Roles']);
    final logins = await children(find(security, 'Logins'));
    expect(logins.map((n) => n.name), contains('sa'));
    final roles = await children(find(security, 'Server Roles'));
    expect(roles.map((n) => n.name), contains('sysadmin'));
  }, skip: skip);

  test('scripts objects', () async {
    ExplorerNode node(ExplorerNodeKind kind, String name) => ExplorerNode(
      id: name,
      kind: kind,
      label: name,
      database: db,
      schema: 'dbo',
      name: name,
    );
    final scripter = ExplorerScripts(session);

    final select = await scripter.selectTopRows(
      node(ExplorerNodeKind.table, 'Customers'),
    );
    expect(select, contains('SELECT TOP (1000) [Id]'));
    final run = await session.query(select);
    expect(run.first.columns.map((c) => c.name), [
      'Id',
      'Name',
      'Email',
      'Balance',
      'Upper',
    ]);

    // Script As goes through sqlserver_scripting on a session in the DB.
    final dbSession = await const TdsSessionFactory().open(
      options.copyWith(database: db),
    );
    addTearDown(dbSession.close);
    const scripting = PackageScriptingService();
    final table = await scripting.scriptObject(
      dbSession,
      const ObjectRef('dbo', 'Customers', ScriptableObjectType.table),
      ScriptAction.create,
      options: const ScriptOptions(useDatabase: db),
    );
    expect(table, contains('USE [$db]'));
    expect(table, contains('[Id] int IDENTITY(1,1) NOT NULL'));
    expect(table, contains('[Name] nvarchar(100) NULL'));
    expect(table, contains('[Upper] AS (upper([Name]))'));
    expect(table, contains('CONSTRAINT [PK_Customers] PRIMARY KEY CLUSTERED'));
    expect(
      table,
      contains('CONSTRAINT [UQ_Customers_Email] UNIQUE NONCLUSTERED'),
    );
    expect(table, contains('CONSTRAINT [DF_Customers_Email] DEFAULT'));

    final proc = await scripting.scriptObject(
      dbSession,
      const ObjectRef('dbo', 'GetCustomer', ScriptableObjectType.procedure),
      ScriptAction.create,
    );
    expect(proc, contains('CREATE PROCEDURE dbo.GetCustomer'));
  }, skip: skip);

  test('query tab runs a multi-batch script end to end', () async {
    final tab = QueryTabController(
      id: 'q1',
      title: 'SQLQuery1.sql',
      server: ConnectedServer(
        id: 's1',
        profile: profile,
        options: options,
        explorerSession: session,
      ),
      sessionFactory: const TdsSessionFactory(),
      database: db,
    );
    addTearDown(tab.dispose);
    await tab.run('''
PRINT 'hello';
SELECT Id, Name FROM dbo.Customers;
GO
USE master;
GO

SELECT 1 AS a;
SELECT * FROM dbo.DoesNotExist;''');
    expect(tab.status, ExecutionStatus.completedWithErrors);
    expect(tab.resultSets, hasLength(2));
    expect(tab.resultSets.first.columns.map((c) => c.name), ['Id', 'Name']);
    expect(tab.database, 'master');
    final texts = tab.messages.map((m) => m.text).toList();
    expect(texts, contains('hello'));
    expect(texts, contains('(0 rows affected)'));
    expect(texts, contains('(1 row affected)'));
    final error = tab.messages.firstWhere((m) => m.isError);
    expect(error.text, startsWith('Msg 208, Level 16, State 1, Line 8'));
    expect(error.line, 8);
  }, skip: skip);

  QueryTabController liveTab() {
    final tab = QueryTabController(
      id: 'q2',
      title: 'SQLQuery2.sql',
      server: ConnectedServer(
        id: 's1',
        profile: profile,
        options: options,
        explorerSession: session,
      ),
      sessionFactory: const TdsSessionFactory(),
      database: db,
    );
    addTearDown(tab.dispose);
    return tab;
  }

  test('estimated and actual plans from the real server', () async {
    final tab = liveTab();
    const sql =
        'SELECT c.Name, COUNT(*) FROM dbo.Customers AS c '
        'JOIN dbo.Orders AS o ON o.CustomerId = c.Id GROUP BY c.Name;';
    await tab.run(sql, estimatedPlan: true);
    expect(tab.status, ExecutionStatus.succeeded);
    expect(tab.resultSets, isEmpty);
    expect(tab.plans, hasLength(1));
    final estimated = tab.plans.single.plan!;
    expect(estimated.isActual, isFalse);
    expect(estimated.statements.single.root, isNotNull);
    expect(tab.view, ResultsView.plan);

    tab.toggleActualPlan();
    await tab.run(sql);
    expect(tab.resultSets, hasLength(1));
    expect(tab.plans, hasLength(1));
    expect(tab.plans.single.plan!.isActual, isTrue);
    // Compute Scalar roots carry no runtime counters; scans/joins do.
    expect(
      tab.plans.single.plan!.statements.single.root!.descendantsAndSelf.any(
        (n) => n.actualRows != null,
      ),
      isTrue,
    );
    // The session is back to normal execution afterwards.
    tab.toggleActualPlan();
    await tab.run('SELECT 1 AS x;');
    expect(tab.plans, isEmpty);
    expect(tab.resultSets.single.rows.single, [1]);
  }, skip: skip);

  test('IntelliSense metadata, options and client statistics', () async {
    final tab = liveTab();
    await tab.loadIntelliSense();
    final snapshot = tab.schemaSnapshot;
    expect(snapshot.databases, contains(db));
    final customers = snapshot
        .objectsIn(db)
        .firstWhere((o) => o.name == 'Customers');
    expect(customers.columns.map((c) => c.name), contains('Email'));
    expect(
      customers.columns.firstWhere((c) => c.name == 'Name').type,
      'nvarchar(100)',
    );
    expect(snapshot.objectsIn(db).any((o) => o.schema == 'sys'), isTrue);

    tab.setOptions(tab.options.copyWith(nocount: true));
    tab.toggleClientStatistics();
    await tab.run('SELECT @@OPTIONS & 512 AS nocount;\nGO\nSELECT 2;');
    expect(tab.resultSets.first.rows.single.single, 512);
    expect(tab.messages.where((m) => m.text.contains('affected')), isEmpty);
    final trial = tab.trials.single;
    expect(trial.selectStatements, greaterThanOrEqualTo(0));
    expect(trial.bytesReceived, greaterThan(0));
    expect(trial.packetsSent, greaterThanOrEqualTo(2));
    expect(trial.totalExecutionTime, greaterThan(Duration.zero));
  }, skip: skip);

  test('SQLCMD mode against the real server', () async {
    final tab = liveTab();
    tab.toggleSqlcmdMode();
    await tab.run(":setvar Who world\nSELECT N'hello \$(Who)' AS greeting;");
    expect(tab.resultSets.single.rows.single.single, 'hello world');
  }, skip: skip);
}
