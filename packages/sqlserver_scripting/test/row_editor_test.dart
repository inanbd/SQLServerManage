// "Edit Top 200 Rows" DML against a real SQL Server.
// Skipped unless MSSQL_SERVER and MSSQL_PASSWORD are set.
@Tags(['integration'])
library;

import 'dart:io';

import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

final _env = Platform.environment;
final _skip = (_env['MSSQL_SERVER'] == null || _env['MSSQL_PASSWORD'] == null)
    ? 'Set MSSQL_SERVER / MSSQL_USER / MSSQL_PASSWORD to run'
    : null;

const _setup = r'''
IF DB_ID('RowEditTest') IS NOT NULL
BEGIN
  ALTER DATABASE RowEditTest SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
  DROP DATABASE RowEditTest;
END;
CREATE DATABASE RowEditTest;''';

const _tables = r'''
CREATE TYPE dbo.Code FROM varchar(10) NOT NULL;
GO
CREATE TABLE dbo.Parent (Id int PRIMARY KEY);
INSERT dbo.Parent VALUES (1), (2);
GO
CREATE TABLE dbo.Items (
  Id int IDENTITY(1,1) PRIMARY KEY,
  ParentId int NOT NULL REFERENCES dbo.Parent (Id),
  Code dbo.Code,
  Name nvarchar(50) NULL,
  Tag nvarchar(20) COLLATE Latin1_General_CS_AS NULL,
  Price money NOT NULL DEFAULT (9.99),
  Seen datetime NULL,
  Uid uniqueidentifier NOT NULL DEFAULT (newid()),
  Label AS (CONCAT(Code, N'-', Name)),
  Version rowversion
);
GO
CREATE TABLE dbo.Audit (ItemId int, At datetime2 DEFAULT sysdatetime());
GO
CREATE TRIGGER dbo.trg_Items ON dbo.Items AFTER INSERT, UPDATE AS
  INSERT dbo.Audit (ItemId) SELECT Id FROM inserted;
GO
CREATE TABLE dbo.Heap (A int NULL, B datetime NULL, C float NULL, D varchar(20) NULL);
INSERT dbo.Heap VALUES (1, '2024-01-01T10:00:00.997', 0.1, 'x'),
                       (2, NULL, NULL, NULL),
                       (3, '2024-01-01', 1.5, 'dup'), (3, '2024-01-01', 1.5, 'dup');
''';

void main() {
  late SqlConnection conn;
  late SqlRunner run;

  setUpAll(() async {
    if (_skip != null) return;
    final opts = ConnectionOptions(
      server: _env['MSSQL_SERVER']!,
      authentication: SqlPasswordAuthentication(
          _env['MSSQL_USER'] ?? 'sa', _env['MSSQL_PASSWORD']!),
      trustServerCertificate: true,
    );
    final admin = await SqlConnection.connect(opts);
    await admin.query(_setup);
    await admin.close();
    conn = await SqlConnection.connect(opts.copyWith(database: 'RowEditTest'));
    for (final b in splitBatches(_tables)) {
      await conn.query(b.text);
    }
    run = (sql, {parameters}) => conn.query(sql, parameters: parameters);
  });

  tearDownAll(() async {
    if (_skip != null) return;
    await conn.close();
  });

  Future<Map<String, Object?>> exec(EditCommand cmd) async {
    final r = await conn.query(cmd.sql, parameters: cmd.parameters);
    return r.resultSets.isEmpty || r.resultSets.last.rows.isEmpty
        ? const {}
        : r.resultSets.last.maps.first;
  }

  test(
      'insert with defaults, update by key, delete — on a table with a '
      'trigger, computed column, rowversion and alias type', () async {
    final table = await SchemaReader(run).readTable('dbo', 'Items');
    final editor = RowEditor(table);
    expect(editor.hasKey, isTrue);
    expect(editor.identifyingColumns.map((c) => c.name), ['Id', 'Version']);

    // Insert: user typed text; defaults fill the rest.
    final inserted = await exec(editor.insert({
      'ParentId': '1',
      'Code': 'AB',
      'Name': 'Widget',
      'Tag': 'CaseSensitive',
      'Seen': '2024-02-29 13:14:15.997',
    }));
    expect(inserted['Id'], isA<int>());
    expect(inserted['Price'].toString(), '9.9900');
    expect(inserted['Label'], 'AB-Widget');
    expect(inserted['Tag'], 'CaseSensitive');
    expect(inserted['Uid'], isA<String>());
    expect(inserted['Seen'].toString(), '2024-02-29 13:14:15.997');

    // Update by key with the row as read from the server.
    final updated = await exec(
        editor.update(inserted, {'Name': 'Gadget', 'Price': '12.5'}));
    expect(updated['Name'], 'Gadget');
    expect(updated['Label'], 'AB-Gadget');
    expect(updated['Price'].toString(), '12.5000');
    expect(updated['Version'], isNot(inserted['Version']));

    // A stale rowversion means someone else changed the row: no update.
    await expectLater(
        exec(editor.update(inserted, {'Name': 'Stale'})),
        throwsA(isA<SqlServerException>()
            .having((e) => e.message, 'message', contains('(0 rows)'))));

    // Constraint errors surface as-is and roll back.
    await expectLater(exec(editor.update(updated, {'ParentId': '99'})),
        throwsA(isA<SqlServerException>().having((e) => e.number, 'n', 547)));
    expect((await conn.query('SELECT @@TRANCOUNT')).scalar, 0);

    // NULL entry and delete.
    final cleared = await exec(editor.update(updated, {'Name': null}));
    expect(cleared['Name'], isNull);
    await exec(editor.delete(cleared));
    expect(
        (await conn.query('SELECT COUNT(*) FROM dbo.Items WHERE Id = @id',
                parameters: {'id': inserted['Id']}))
            .scalar,
        0);
    expect(() => editor.update(cleared, {'Label': 'x'}), throwsArgumentError);
  }, skip: _skip);

  test('tables without a key match on every value', () async {
    final table = await SchemaReader(run).readTable('dbo', 'Heap');
    final editor = RowEditor(table);
    expect(editor.hasKey, isFalse);
    final rows = (await conn.query(editor.selectTop(200))).first.maps.toList();

    // datetime .997 and float values must match exactly.
    final updated = await exec(editor.update(rows[0], {'D': 'changed'}));
    expect(updated['D'], 'changed');
    expect(updated['B'].toString(), '2024-01-01 10:00:00.997');

    // NULL originals match with IS NULL.
    final nulls = await exec(editor.update(rows[1], {'D': 'was null'}));
    expect(nulls['A'], 2);

    // Duplicate rows cannot be told apart: refused, nothing changes.
    await expectLater(
        exec(editor.update(rows[2], {'D': 'one'})),
        throwsA(isA<SqlServerException>()
            .having((e) => e.message, 'message', contains('(2 rows)'))));
    expect(
        (await conn.query("SELECT COUNT(*) FROM dbo.Heap WHERE D = 'dup'"))
            .scalar,
        2);
  }, skip: _skip);
}
