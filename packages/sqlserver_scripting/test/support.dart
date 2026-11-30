// Shared helpers for the integration tests.
import 'dart:io';

import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

final env = Platform.environment;
final skipReason =
    (env['MSSQL_SERVER'] == null || env['MSSQL_PASSWORD'] == null)
        ? 'Set MSSQL_SERVER / MSSQL_USER / MSSQL_PASSWORD to run'
        : null;

Future<SqlConnection> connect([String? database]) => SqlConnection.connect(
      ConnectionOptions(
        server: env['MSSQL_SERVER']!,
        authentication: SqlPasswordAuthentication(
            env['MSSQL_USER'] ?? 'sa', env['MSSQL_PASSWORD']!),
        database: database,
        trustServerCertificate: true,
      ),
    );

SqlRunner runnerOf(SqlConnection c) =>
    (sql, {parameters}) => c.query(sql, parameters: parameters);

/// Runs a GO-separated script.
Future<void> runScript(SqlConnection c, String script) async {
  for (final batch in splitBatches(script)) {
    await c.query(batch.text);
  }
}

void expectSameTable(TableDefinition a, TableDefinition b) {
  expect(b.schema, a.schema);
  expect(b.name, a.name);
  expect(b.description, a.description);
  expect(b.columns.length, a.columns.length, reason: '${a.name} columns');
  for (var i = 0; i < a.columns.length; i++) {
    final x = a.columns[i], y = b.columns[i];
    final what = '${a.name}.${x.name}';
    expect(y.name, x.name, reason: what);
    expect(y.typeDeclaration, x.typeDeclaration, reason: what);
    expect(y.isNullable, x.isNullable, reason: what);
    expect(y.identity, x.identity, reason: what);
    expect(y.computedExpression, x.computedExpression, reason: what);
    expect(y.isPersisted, x.isPersisted, reason: what);
    expect(y.defaultConstraint?.definition, x.defaultConstraint?.definition,
        reason: what);
    expect(y.defaultConstraint?.name, x.defaultConstraint?.name, reason: what);
    expect(y.collation, x.collation, reason: what);
    expect(y.isRowGuidCol, x.isRowGuidCol, reason: what);
    expect(y.isSparse, x.isSparse, reason: what);
    expect(y.description, x.description, reason: what);
  }
  String key(KeyConstraint? k) => k == null
      ? '-'
      : '${k.name}|${k.isPrimaryKey}|${k.isClustered}|'
          '${k.columns.map((c) => '${c.name}${c.descending ? ' desc' : ''}')}';
  expect(key(b.primaryKey), key(a.primaryKey));
  expect(b.uniqueConstraints.map(key), a.uniqueConstraints.map(key));
  expect(
      b.foreignKeys.map((f) => '${f.name}|${f.columns}|${f.referencedSchema}.'
          '${f.referencedTable}|${f.referencedColumns}|${f.onDelete}|'
          '${f.onUpdate}|${f.isDisabled}'),
      a.foreignKeys.map((f) => '${f.name}|${f.columns}|${f.referencedSchema}.'
          '${f.referencedTable}|${f.referencedColumns}|${f.onDelete}|'
          '${f.onUpdate}|${f.isDisabled}'));
  expect(
      b.checkConstraints
          .map((c) => '${c.name}|${c.definition}|${c.isDisabled}'),
      a.checkConstraints
          .map((c) => '${c.name}|${c.definition}|${c.isDisabled}'));
  expect(
      b.indexes.map((i) => '${i.name}|${i.isUnique}|${i.isClustered}|'
          '${i.keyColumns.map((c) => '${c.name}${c.descending}')}|'
          '${i.includedColumns}|${i.filter}'),
      a.indexes.map((i) => '${i.name}|${i.isUnique}|${i.isClustered}|'
          '${i.keyColumns.map((c) => '${c.name}${c.descending}')}|'
          '${i.includedColumns}|${i.filter}'));
  expect(
      b.triggers
          .map((t) => '${t.name}|${t.isDisabled}|${t.definition?.trim()}'),
      a.triggers
          .map((t) => '${t.name}|${t.isDisabled}|${t.definition?.trim()}'));
}
