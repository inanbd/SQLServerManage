// Round-trip tests against a real SQL Server: build objects in a source
// database, script them, run the scripts in an empty database, read back
// and compare. Skipped unless MSSQL_SERVER and MSSQL_PASSWORD are set.
@Tags(['integration'])
library;

import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

import 'support.dart';

const sourceSetup = r'''
CREATE SCHEMA [sales] AUTHORIZATION [dbo];
GO
CREATE TYPE dbo.Phone FROM nvarchar(20) NULL;
GO
CREATE SEQUENCE sales.InvoiceNumbers AS int START WITH 1000 INCREMENT BY 5
  MINVALUE 1 MAXVALUE 100000 NO CYCLE CACHE 10;
GO
CREATE TABLE sales.Customers (
  CustomerId int IDENTITY(10, 2) NOT NULL,
  Code char(6) NOT NULL,
  Name nvarchar(100) COLLATE Latin1_General_CS_AS NOT NULL,
  Phone dbo.Phone,
  Rating decimal(4, 1) NULL CONSTRAINT DF_Customers_Rating DEFAULT ((2.5)),
  CreatedAt datetime2(3) NOT NULL DEFAULT (sysdatetime()),
  RowId uniqueidentifier ROWGUIDCOL NOT NULL CONSTRAINT DF_Customers_RowId DEFAULT (newid()),
  Notes nvarchar(max) SPARSE NULL,
  Upper AS (upper([Code])) PERSISTED,
  CONSTRAINT PK_Customers PRIMARY KEY CLUSTERED (CustomerId),
  CONSTRAINT UQ_Customers_Code UNIQUE NONCLUSTERED (Code DESC)
);
GO
ALTER TABLE sales.Customers ADD CONSTRAINT CK_Customers_Rating
  CHECK (Rating BETWEEN 0 AND 5);
GO
EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = N'Customers of the shop',
  @level0type = N'SCHEMA', @level0name = N'sales', @level1type = N'TABLE', @level1name = N'Customers';
EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = N'Short code, upper case',
  @level0type = N'SCHEMA', @level0name = N'sales', @level1type = N'TABLE', @level1name = N'Customers',
  @level2type = N'COLUMN', @level2name = N'Code';
GO
CREATE TABLE sales.Orders (
  OrderId bigint NOT NULL,
  CustomerId int NOT NULL,
  OrderedAt datetime NOT NULL,
  Total money NOT NULL,
  Status tinyint NOT NULL CONSTRAINT DF_Orders_Status DEFAULT ((0)),
  Deleted bit NOT NULL CONSTRAINT DF_Orders_Deleted DEFAULT ((0)),
  Version rowversion,
  CONSTRAINT PK_Orders PRIMARY KEY NONCLUSTERED (OrderId),
  CONSTRAINT FK_Orders_Customers FOREIGN KEY (CustomerId)
    REFERENCES sales.Customers (CustomerId) ON DELETE CASCADE
);
GO
CREATE CLUSTERED INDEX CIX_Orders_OrderedAt ON sales.Orders (OrderedAt DESC, OrderId);
CREATE NONCLUSTERED INDEX IX_Orders_Live ON sales.Orders (CustomerId, Status)
  INCLUDE (Total) WHERE ([Deleted] = (0));
GO
ALTER TABLE sales.Orders WITH NOCHECK ADD CONSTRAINT CK_Orders_Total CHECK (Total >= 0);
ALTER TABLE sales.Orders NOCHECK CONSTRAINT CK_Orders_Total;
GO
CREATE TRIGGER sales.trg_Orders_Audit ON sales.Orders AFTER UPDATE AS
BEGIN
  SET NOCOUNT ON;
  -- keep a 'quoted' comment
  UPDATE o SET Status = o.Status FROM sales.Orders o JOIN inserted i ON i.OrderId = o.OrderId WHERE 1 = 0;
END;
GO
DISABLE TRIGGER sales.trg_Orders_Audit ON sales.Orders;
GO
CREATE VIEW sales.CustomerTotals AS
SELECT c.CustomerId, c.Name, SUM(o.Total) AS Total
FROM sales.Customers c JOIN sales.Orders o ON o.CustomerId = c.CustomerId
GROUP BY c.CustomerId, c.Name;
GO
CREATE VIEW sales.TopCustomer AS SELECT TOP (1) * FROM sales.CustomerTotals ORDER BY Total DESC;
GO
CREATE PROCEDURE sales.GetOrders @CustomerId int, @Since datetime2(0) = NULL
AS SELECT * FROM sales.Orders WHERE CustomerId = @CustomerId AND (@Since IS NULL OR OrderedAt >= @Since);
GO
CREATE FUNCTION sales.OrderCount (@CustomerId int) RETURNS int AS
BEGIN RETURN (SELECT COUNT(*) FROM sales.Orders WHERE CustomerId = @CustomerId); END;
GO
CREATE FUNCTION sales.OrdersSince (@Since datetime) RETURNS TABLE AS
RETURN SELECT OrderId, Total FROM sales.Orders WHERE OrderedAt >= @Since;
GO
CREATE SYNONYM sales.Clients FOR sales.Customers;
GO
SET IDENTITY_INSERT sales.Customers ON;
INSERT sales.Customers (CustomerId, Code, Name, Phone, Rating, Notes)
VALUES (10, 'ABC123', N'Ünïcode ✓ Ltd', N'+1 555', 4.5, NULL),
       (12, 'XYZ999', N'O''Brien', NULL, NULL, N'line1
line2');
SET IDENTITY_INSERT sales.Customers OFF;
INSERT sales.Orders (OrderId, CustomerId, OrderedAt, Total)
VALUES (1, 10, '2024-02-29T13:14:15.997', 12.3456),
       (2, 12, '2023-01-01T00:00:00', 0);
''';

void main() {
  late SqlConnection admin;
  late SqlConnection src;
  late SqlConnection dst;

  setUpAll(() async {
    if (skipReason != null) return;
    admin = await connect();
    for (final db in ['ScriptSrc', 'ScriptDst']) {
      await admin.query("IF DB_ID('$db') IS NOT NULL BEGIN "
          'ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; '
          'DROP DATABASE [$db]; END; CREATE DATABASE [$db];');
    }
    src = await connect('ScriptSrc');
    await runScript(src, sourceSetup);
  });

  tearDownAll(() async {
    if (skipReason != null) return;
    await src.close();
    await admin.close();
  });

  setUp(() async {
    if (skipReason != null) return;
    await admin.query(
        "ALTER DATABASE [ScriptDst] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; "
        'DROP DATABASE [ScriptDst]; CREATE DATABASE [ScriptDst];');
    dst = await connect('ScriptDst');
  });

  tearDown(() async {
    if (skipReason != null) return;
    await dst.close();
  });

  test('reads a table with every feature', () async {
    final t = await SchemaReader(runnerOf(src)).readTable('sales', 'Customers');
    expect(t.description, 'Customers of the shop');
    final byName = {for (final c in t.columns) c.name: c};
    expect(byName['CustomerId']!.identity,
        const IdentitySpec(seed: 10, increment: 2));
    expect(byName['Code']!.typeDeclaration, 'char(6)');
    expect(byName['Code']!.description, 'Short code, upper case');
    expect(byName['Name']!.collation, 'Latin1_General_CS_AS');
    expect(byName['Phone']!.typeDeclaration, '[dbo].[Phone]');
    expect(byName['Rating']!.defaultConstraint!.name, 'DF_Customers_Rating');
    expect(
        byName['CreatedAt']!.defaultConstraint!.name, isNull); // system-named
    expect(byName['RowId']!.isRowGuidCol, isTrue);
    expect(byName['Notes']!.isSparse, isTrue);
    expect(byName['Notes']!.typeDeclaration, 'nvarchar(max)');
    expect(byName['Upper']!.computedExpression, '(upper([Code]))');
    expect(byName['Upper']!.isPersisted, isTrue);
    expect(t.primaryKey!.name, 'PK_Customers');
    expect(t.uniqueConstraints.single.columns.single.descending, isTrue);
    expect(t.checkConstraints.single.name, 'CK_Customers_Rating');

    final o = await SchemaReader(runnerOf(src)).readTable('sales', 'Orders');
    expect(o.foreignKeys.single.onDelete, ReferentialAction.cascade);
    expect(o.indexes.map((i) => i.name),
        ['CIX_Orders_OrderedAt', 'IX_Orders_Live']);
    final live = o.indexes.last;
    expect(live.includedColumns, ['Total']);
    expect(live.filter, '([Deleted]=(0))');
    expect(o.triggers.single.isDisabled, isTrue);
    expect(o.checkConstraints.single.isDisabled, isTrue);
    expect(o.column('Version')!.isRowVersion, isTrue);
  }, skip: skipReason);

  test('every object scripts, re-creates and reads back identically', () async {
    final reader = SchemaReader(runnerOf(src));
    final objects = await reader.listObjects();
    expect(
        objects.map((o) => '${o.type.name}:${o.schema}.${o.name}'),
        containsAll([
          'table:sales.Customers',
          'table:sales.Orders',
          'view:sales.CustomerTotals',
          'procedure:sales.GetOrders',
          'scalarFunction:sales.OrderCount',
          'tableFunction:sales.OrdersSince',
          'trigger:sales.trg_Orders_Audit',
          'schema:sales.sales',
          'sequence:sales.InvoiceNumbers',
          'synonym:sales.Clients',
          'userDefinedType:dbo.Phone',
        ]));

    final ordered = await reader.dependencyOrder(objects);
    int pos(String name) => ordered.indexWhere((o) => o.name == name);
    expect(pos('sales'), lessThan(pos('Customers')));
    expect(pos('Phone'), lessThan(pos('Customers')));
    expect(pos('Customers'), lessThan(pos('Orders')));
    expect(pos('Orders'), lessThan(pos('CustomerTotals')));
    expect(pos('CustomerTotals'), lessThan(pos('TopCustomer')));

    for (final o in ordered) {
      // Triggers are scripted with their table.
      if (o.type == ScriptableObjectType.trigger) continue;
      final script = await scriptObject(reader, o, ScriptAction.create);
      await runScript(dst, script);
    }

    final copy = SchemaReader(runnerOf(dst));
    for (final name in ['Customers', 'Orders']) {
      expectSameTable(await reader.readTable('sales', name),
          await copy.readTable('sales', name));
    }
    for (final m in [
      'CustomerTotals',
      'TopCustomer',
      'GetOrders',
      'OrderCount',
      'OrdersSince'
    ]) {
      expect((await copy.readModule('sales', m)).definition,
          (await reader.readModule('sales', m)).definition);
    }
    // Sequence and synonym exist with the same settings.
    final seq = await dst.query(
        "SELECT CAST(start_value AS int), CAST(increment AS int), cache_size "
        "FROM sys.sequences WHERE name = 'InvoiceNumbers'");
    expect(seq.first.rows.single, [1000, 5, 10]);
    expect(
        (await dst.query("SELECT base_object_name FROM sys.synonyms")).scalar,
        '[sales].[Customers]');
  }, skip: skipReason);

  test('ALTER, DROP and DROP And CREATE scripts run', () async {
    final reader = SchemaReader(runnerOf(src));
    final view =
        const ObjectRef('sales', 'CustomerTotals', ScriptableObjectType.view);
    final alter = await scriptObject(reader, view, ScriptAction.alter);
    expect(alter, contains('ALTER VIEW sales.CustomerTotals'));
    await runScript(src, alter);
    final dropCreate = await scriptObject(
        reader,
        const ObjectRef('sales', 'GetOrders', ScriptableObjectType.procedure),
        ScriptAction.dropAndCreate,
        options: const ScriptOptions(useDatabase: 'ScriptSrc'));
    expect('USE'.allMatches(dropCreate).length, 1);
    expect(
        dropCreate, contains('DROP PROCEDURE IF EXISTS [sales].[GetOrders]'));
    await runScript(src, dropCreate);
    expect((await src.query("SELECT OBJECT_ID('sales.GetOrders')")).scalar,
        isNotNull);
  }, skip: skipReason);

  test('IF NOT EXISTS scripts can run twice', () async {
    final reader = SchemaReader(runnerOf(src));
    const options = ScriptOptions(ifNotExists: true);
    for (final o in [
      const ObjectRef('sales', 'sales', ScriptableObjectType.schema),
      const ObjectRef('dbo', 'Phone', ScriptableObjectType.userDefinedType),
      const ObjectRef('sales', 'Customers', ScriptableObjectType.table),
      const ObjectRef('sales', 'Orders', ScriptableObjectType.table),
      const ObjectRef('sales', 'CustomerTotals', ScriptableObjectType.view),
      const ObjectRef('sales', 'InvoiceNumbers', ScriptableObjectType.sequence),
      const ObjectRef('sales', 'Clients', ScriptableObjectType.synonym),
    ]) {
      final script =
          await scriptObject(reader, o, ScriptAction.create, options: options);
      await runScript(dst, script);
      await runScript(dst, script);
    }
  }, skip: skipReason);

  test('templates for SELECT, INSERT, UPDATE, DELETE and EXECUTE', () async {
    final reader = SchemaReader(runnerOf(src));
    const t = ObjectRef('sales', 'Customers', ScriptableObjectType.table);
    final select = await scriptObject(reader, t, ScriptAction.select);
    expect(select, contains('[CustomerId],'));
    await runScript(src, select);
    final insert = await scriptObject(reader, t, ScriptAction.insert);
    expect(insert, contains('<Code, char(6),>'));
    expect(insert, isNot(contains('[CustomerId]'))); // identity
    expect(insert, isNot(contains('[Upper]'))); // computed
    final exec = await scriptObject(
        reader,
        const ObjectRef('sales', 'GetOrders', ScriptableObjectType.procedure),
        ScriptAction.execute);
    expect(exec, contains('@CustomerId = <@CustomerId, int,>'));
    expect(exec, contains('@Since = <@Since, datetime2(0),>'));
    expect(() => scriptObject(reader, t, ScriptAction.alter),
        throwsUnsupportedError);
  }, skip: skipReason);

  test('Generate Scripts: whole database, schema and data, with drops',
      () async {
    final reader = SchemaReader(runnerOf(src));
    // Tables that reference each other (cycle) must still load.
    await runScript(src, '''
IF OBJECT_ID('dbo.A') IS NULL BEGIN
  CREATE TABLE dbo.A (Id int PRIMARY KEY, BId int NULL);
  CREATE TABLE dbo.B (Id int PRIMARY KEY, AId int NULL REFERENCES dbo.A (Id));
  ALTER TABLE dbo.A ADD CONSTRAINT FK_A_B FOREIGN KEY (BId) REFERENCES dbo.B (Id);
  INSERT dbo.A VALUES (1, NULL); INSERT dbo.B VALUES (1, 1); UPDATE dbo.A SET BId = 1;
END''');
    final objects = await reader.listObjects();
    final progress = <int>[];
    final script = await generateScripts(reader, objects,
        options: const GenerateScriptsOptions(
            content: ScriptContent.schemaAndData,
            includeDrops: true,
            dataBatchSize: 1,
            scriptOptions: ScriptOptions(useDatabase: 'ScriptDst')),
        onProgress: (done, total, _) => progress.add(done));
    expect(progress, isNotEmpty);
    expect(script, startsWith('USE [ScriptDst]'));
    expect(script, contains('SET IDENTITY_INSERT [sales].[Customers] ON;'));

    // Run twice: the DROP section makes the script re-runnable.
    await runScript(dst, script);
    await runScript(dst, script);

    final copy = SchemaReader(runnerOf(dst));
    for (final t in ['Customers', 'Orders']) {
      expectSameTable(
          await reader.readTable('sales', t), await copy.readTable('sales', t));
    }
    Future<List<String>> data(SqlConnection c) async {
      final r = await c.query('''
SELECT CustomerId, Code, Name, Phone, Rating, Notes, Upper FROM sales.Customers ORDER BY CustomerId;
SELECT OrderId, CustomerId, CONVERT(varchar(30), OrderedAt, 126), Total, Status, Deleted FROM sales.Orders ORDER BY OrderId;
SELECT Id, BId FROM dbo.A; SELECT Id, AId FROM dbo.B;''');
      return [
        for (final set in r.resultSets)
          for (final row in set.rows) row.join('|')
      ];
    }

    expect(await data(dst), await data(src));
    expect((await data(dst)).first, contains('Ünïcode ✓ Ltd'));
  }, skip: skipReason);

  test('Generate Scripts can be cancelled', () async {
    final reader = SchemaReader(runnerOf(src));
    final cancel = GenerateScriptsCancel()..cancel();
    await expectLater(
        generateScripts(reader, await reader.listObjects(), cancel: cancel),
        throwsA(isA<ScriptingCancelled>()));
  }, skip: skipReason);
}
