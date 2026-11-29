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
    final columns = await children(
      (await children(find(tables, 'dbo.Customers'))).single,
    );
    expect(columns.map((n) => n.label), [
      'Id (PK, int, not null)',
      'Name (nvarchar(100), null)',
      'Email (varchar(max), not null)',
      'Balance (decimal(18,2), null)',
      'Upper (Computed, nvarchar(100), null)',
    ]);
    final orderColumns = await children(
      (await children(find(tables, 'dbo.Orders'))).single,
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
    final logins = await children(security.single);
    expect(logins.map((n) => n.name), contains('sa'));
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
    final scripter = Scripter(session);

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

    final table = await scripter.createTable(
      node(ExplorerNodeKind.table, 'Customers'),
    );
    expect(table, contains('[Id] [int] IDENTITY(1,1) NOT NULL'));
    expect(table, contains('[Name] [nvarchar](100) NULL'));
    expect(table, contains('[Upper] AS (upper([Name]))'));
    expect(table, contains('CONSTRAINT [PK_Customers] PRIMARY KEY CLUSTERED'));
    expect(
      table,
      contains('CONSTRAINT [UQ_Customers_Email] UNIQUE NONCLUSTERED'),
    );
    expect(table, contains('ADD CONSTRAINT [DF_Customers_Email] DEFAULT'));

    final proc = await scripter.createModule(
      node(ExplorerNodeKind.procedure, 'GetCustomer'),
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
}
