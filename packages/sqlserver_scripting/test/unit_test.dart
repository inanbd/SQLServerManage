import 'dart:typed_data';

import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

void main() {
  test('sqlLiteral', () {
    expect(sqlLiteral(null), 'NULL');
    expect(sqlLiteral(true), '1');
    expect(sqlLiteral(-42), '-42');
    expect(sqlLiteral(1.5), '1.5');
    expect(sqlLiteral(3.0), '3');
    expect(sqlLiteral(SqlDecimal.parse('-0.50')), '-0.50');
    expect(sqlLiteral("O'Brien"), "N'O''Brien'");
    expect(sqlLiteral('x', typeDeclaration: 'varchar(10)'), "'x'");
    expect(sqlLiteral(Uint8List.fromList([0, 255])), '0x00FF');
    expect(
        sqlLiteral(const SqlDate(2024, 2, 29)), "CAST(N'2024-02-29' AS date)");
    final dt = SqlDateTime(const SqlDate(2024, 1, 2),
        const SqlTime(3, 4, 5, nanosecond: 997000000, scale: 3));
    expect(sqlLiteral(dt, typeDeclaration: 'datetime'),
        "CAST(N'2024-01-02T03:04:05.997' AS datetime)");
    expect(sqlLiteral(dt, typeDeclaration: 'datetime2(2)'),
        "CAST(N'2024-01-02T03:04:05.99' AS datetime2(2))");
    expect(sqlLiteral(dt, typeDeclaration: 'smalldatetime'),
        "CAST(N'2024-01-02T03:04:05' AS smalldatetime)");
    expect(
        sqlLiteral(SqlDateTimeOffset(dt, -330),
            typeDeclaration: 'datetimeoffset(3)'),
        "CAST(N'2024-01-02T03:04:05.997-05:30' AS datetimeoffset(3))");
    expect(() => sqlLiteral(double.nan), throwsArgumentError);
  });

  test('column type declarations', () {
    expect(
        const ColumnDefinition(name: 'a', dataType: 'nvarchar', maxLength: -1)
            .typeDeclaration,
        'nvarchar(max)');
    expect(
        const ColumnDefinition(
                name: 'a', dataType: 'decimal', precision: 9, scale: 3)
            .typeDeclaration,
        'decimal(9,3)');
    const alias = ColumnDefinition(
        name: 'a',
        dataType: 'Phone',
        typeSchema: 'dbo',
        baseType: 'nvarchar',
        maxLength: 20);
    expect(alias.typeDeclaration, '[dbo].[Phone]');
    expect(alias.systemTypeDeclaration, 'nvarchar(20)');
  });

  test('replaceCreateKeyword skips comments and handles CREATE OR ALTER', () {
    expect(
        replaceCreateKeyword(
            '/* CREATE */ -- x\nCREATE VIEW v AS SELECT 1', 'ALTER'),
        '/* CREATE */ -- x\nALTER VIEW v AS SELECT 1');
    expect(replaceCreateKeyword('create or alter proc p as select 1', 'ALTER'),
        'ALTER proc p as select 1');
  });

  test('change script wraps statements in a guarded transaction', () {
    const t = TableDefinition(schema: 'dbo', name: 'T', columns: [
      ColumnDefinition(name: 'a', dataType: 'int'),
    ]);
    final change = diffTables(null, t);
    expect(change.statements.single, startsWith('CREATE TABLE [dbo].[T]'));
    expect(change.script, contains('BEGIN TRANSACTION;'));
    expect(change.script, contains('IF @@TRANCOUNT = 0 SET NOEXEC ON;'));
    expect(change.script.trim(), endsWith('SET NOEXEC OFF;\nGO'));
  });

  test('script actions per type', () {
    expect(scriptActionsFor(ScriptableObjectType.table),
        isNot(contains(ScriptAction.alter)));
    expect(scriptActionsFor(ScriptableObjectType.procedure),
        contains(ScriptAction.execute));
    expect(ScriptAction.dropAndCreate.label, 'DROP And CREATE');
  });
}
