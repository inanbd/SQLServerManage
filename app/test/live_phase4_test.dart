// Phase 4 against a real server: Edit Top 200 Rows, the table designer and
// Generate Scripts, through the app's controllers and the real
// sqlserver_scripting package.
//
// Skipped unless MSSQL_TEST_SERVER is set (see live_server_test.dart).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/data/database_session.dart';
import 'package:sqlserver_manage/src/designer/table_designer_controller.dart';
import 'package:sqlserver_manage/src/designer/type_text.dart';
import 'package:sqlserver_manage/src/edit_data/edit_data_controller.dart';
import 'package:sqlserver_manage/src/scripting/scripting_service.dart';
import 'package:sqlserver_manage/src/workspace/connected_server.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

void main() {
  final env = Platform.environment;
  final serverName = env['MSSQL_TEST_SERVER'];
  final skip = serverName == null ? 'Set MSSQL_TEST_SERVER to run' : null;
  const db = 'SqlServerManagePhase4Test';
  const scripting = PackageScriptingService();
  const factory = TdsSessionFactory();

  late DatabaseSession master;
  late DatabaseSession inDb;
  late ConnectedServer server;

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
    final options = profile.toOptions(
      password: env['MSSQL_TEST_PASSWORD'] ?? '',
    );
    master = await factory.open(options);
    await master.query('''
IF DB_ID('$db') IS NOT NULL BEGIN
  ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
  DROP DATABASE [$db];
END
CREATE DATABASE [$db];''');
    inDb = await factory.open(options.copyWith(database: db));
    await inDb.query(
      '''
CREATE TABLE dbo.People (
  Id int IDENTITY(1,1) NOT NULL CONSTRAINT PK_People PRIMARY KEY,
  Name nvarchar(50) NULL,
  Age int NULL,
  Created datetime2(3) NOT NULL CONSTRAINT DF_People_Created DEFAULT SYSDATETIME(),
  Tag AS (UPPER(Name))
);
INSERT dbo.People (Name, Age) VALUES (N'Ann', 30), (N'Ben', 40);
CREATE TABLE dbo.Notes (At datetime NULL, Body nvarchar(100) NULL);
INSERT dbo.Notes VALUES ('2024-01-02T03:04:05.997', N'first'), (NULL, N'second');''',
    );
    server = ConnectedServer(
      id: 's1',
      profile: profile,
      options: options,
      explorerSession: master,
    );
  });

  tearDownAll(() async {
    if (serverName == null) return;
    await inDb.close();
    await master.query(
      'ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; '
      'DROP DATABASE [$db];',
    );
    await master.close();
  });

  EditDataController grid(String table) => EditDataController(
    id: 'e',
    server: server,
    database: db,
    schema: 'dbo',
    name: table,
    sessionFactory: factory,
    scripting: scripting,
  );

  test('Edit Top 200 Rows: update, insert, NULL, error, delete', () async {
    final g = grid('People');
    addTearDown(g.dispose);
    await g.load();
    expect(g.loadError, isNull);
    expect(g.hasKey, isTrue);
    expect(g.dataRowCount, 2);
    final name = g.columns.indexWhere((c) => c.name == 'Name');
    final age = g.columns.indexWhere((c) => c.name == 'Age');
    final tag = g.columns.indexWhere((c) => c.name == 'Tag');
    expect(g.columns[tag].isReadOnly, isTrue);

    // Update: the computed column comes back from the server.
    g.setCell(0, name, 'Zed');
    expect(await g.commitRow(0), isTrue);
    expect(g.rows[0].values[tag], 'ZED');
    expect(
      (await inDb.query("SELECT Age FROM dbo.People WHERE Name = N'Zed'"))
          .scalar,
      30,
    );

    // Insert through the new-row line: identity and default come back.
    final newRow = g.rows.length - 1;
    g.setCell(newRow, name, 'Cy');
    g.setCell(newRow, age, '41');
    expect(await g.commitRow(newRow), isTrue);
    expect(g.rows[newRow].values[0], 3);
    expect(g.rows[newRow].values[age], 41);
    expect(
      g.rows[newRow].values[g.columns.indexWhere((c) => c.name == 'Created')],
      isNotNull,
    );
    expect(g.rows.last.isNew, isTrue);

    // NULL entry.
    g.setCell(0, age, null);
    expect(await g.commitRow(0), isTrue);
    expect(
      (await inDb.query("SELECT Age FROM dbo.People WHERE Name = N'Zed'"))
          .scalar,
      isNull,
    );

    // A conversion error keeps the edit.
    g.setCell(1, age, 'not a number');
    expect(await g.commitRow(1), isFalse);
    expect(g.rows[1].error, contains('Conversion failed'));
    expect(g.rows[1].isModified, isTrue);
    g.revertRow(1);
    expect(g.rows[1].isModified, isFalse);

    // Delete.
    expect(await g.deleteRow(newRow), isTrue);
    expect((await inDb.query('SELECT COUNT(*) FROM dbo.People')).scalar, 2);
  }, skip: skip);

  test('Edit rows of a table without a key (datetime .997)', () async {
    final g = grid('Notes');
    addTearDown(g.dispose);
    await g.load();
    expect(g.hasKey, isFalse);
    final body = g.columns.indexWhere((c) => c.name == 'Body');
    final row = g.rows.indexWhere((r) => r.values[body] == 'first');
    g.setCell(row, body, 'first (edited)');
    expect(await g.commitRow(row), isTrue, reason: g.rows[row].error);
    expect(
      (await inDb.query(
        "SELECT COUNT(*) FROM dbo.Notes WHERE Body = N'first (edited)'",
      )).scalar,
      1,
    );
  }, skip: skip);

  test('Table designer: add, retype, rename, index, then save', () async {
    final d = TableDesignerController(
      id: 'd',
      server: server,
      database: db,
      schema: 'dbo',
      name: 'People',
      sessionFactory: factory,
      scripting: scripting,
    );
    addTearDown(d.dispose);
    await d.load();
    expect(d.loadError, isNull);
    final i = d.addColumn(name: 'Email');
    d.updateColumn(i, applyTypeText(d.table.columns[i], 'nvarchar(200)'));
    d.renameColumn(2, 'Years');
    d.setKeysAndIndexes(
      primaryKey: d.table.primaryKey,
      uniqueConstraints: const [],
      indexes: const [
        IndexDefinition(
          name: 'IX_People_Name',
          keyColumns: [IndexColumn('Name')],
          includedColumns: ['Years'],
        ),
      ],
    );
    expect(d.validate(), isEmpty);
    await d.save();
    expect(d.isDirty, isFalse);

    final t = await scripting.readTable(inDb, 'dbo', 'People');
    expect(t.columns.map((c) => c.name), containsAll(['Years', 'Email']));
    expect(t.column('Email')!.maxLength, 200);
    expect(t.indexes.single.name, 'IX_People_Name');
    expect(t.indexes.single.includedColumns, ['Years']);
    // Data survived the rename.
    expect(
      (await inDb.query('SELECT COUNT(*) FROM dbo.People WHERE Years = 40'))
          .scalar,
      1,
    );
  }, skip: skip);

  test('Table designer: a failing change is rolled back', () async {
    final d = TableDesignerController(
      id: 'd3',
      server: server,
      database: db,
      schema: 'dbo',
      name: 'People',
      sessionFactory: factory,
      scripting: scripting,
    );
    addTearDown(d.dispose);
    await d.load();
    // Shrinking Name below its data fails; the added column must not stay.
    d.addColumn(name: 'Extra');
    final nameIndex = d.table.columns.indexWhere((c) => c.name == 'Name');
    d.updateColumn(
      nameIndex,
      d.table.columns[nameIndex].copyWith(maxLength: 2),
    );
    await expectLater(d.save(), throwsA(isA<SqlServerException>()));
    expect(d.isDirty, isTrue);
    final t = await scripting.readTable(inDb, 'dbo', 'People');
    expect(t.column('Extra'), isNull);
    expect(t.column('Name')!.maxLength, 50);
  }, skip: skip);

  test('Table designer: renaming a column used by a computed column', () async {
    final d = TableDesignerController(
      id: 'd4',
      server: server,
      database: db,
      schema: 'dbo',
      name: 'People',
      sessionFactory: factory,
      scripting: scripting,
    );
    addTearDown(d.dispose);
    await d.load();
    d.renameColumn(
      d.table.columns.indexWhere((c) => c.name == 'Name'),
      'FullName',
    );
    await d.save();
    final t = await scripting.readTable(inDb, 'dbo', 'People');
    expect(t.column('FullName'), isNotNull);
    expect(t.column('Tag')!.computedExpression, contains('[FullName]'));
    // The computed column follows the renamed column for every row.
    final check = await inDb.query(
      'SELECT COUNT(*), SUM(CASE WHEN Tag = UPPER(FullName) THEN 1 ELSE 0 END) '
      'FROM dbo.People WHERE FullName IS NOT NULL',
    );
    final row = check.first.rows.single;
    expect(row[0], greaterThan(0));
    expect(row[1], row[0]);
  }, skip: skip);

  test('Table designer: create a new table', () async {
    final d = TableDesignerController(
      id: 'd2',
      server: server,
      database: db,
      sessionFactory: factory,
      scripting: scripting,
      newTableName: 'Table_9',
    );
    addTearDown(d.dispose);
    await d.load();
    final code = d.addColumn(name: 'Code');
    d.updateColumn(code, applyTypeText(d.table.columns[code], 'int'));
    d.setPrimaryKey(['Code']);
    final label = d.addColumn(name: 'Label');
    d.updateColumn(label, applyTypeText(d.table.columns[label], 'varchar(20)'));
    d.setTableProperties(name: 'Widgets');
    await d.save();
    expect(d.isNew, isFalse);
    final t = await scripting.readTable(inDb, 'dbo', 'Widgets');
    expect(t.primaryKey!.columns.single.name, 'Code');
    expect(t.column('Label')!.typeDeclaration, 'varchar(20)');
  }, skip: skip);

  test('Generate Scripts for the whole database', () async {
    final objects = await scripting.listObjects(inDb);
    final script = await scripting.generateScripts(
      inDb,
      objects,
      options: const GenerateScriptsOptions(
        content: ScriptContent.schemaAndData,
        scriptOptions: ScriptOptions(useDatabase: db),
      ),
    );
    expect(script, contains('USE [$db]'));
    expect(script, contains('CREATE TABLE [dbo].[People]'));
    expect(script, contains('INSERT INTO [dbo].[Notes]'));
  }, skip: skip);
}
