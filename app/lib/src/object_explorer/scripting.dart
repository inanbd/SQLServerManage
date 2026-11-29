import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import 'explorer_loader.dart';
import 'explorer_node.dart';

/// Generates the scripts behind Object Explorer context-menu commands.
class Scripter {
  const Scripter(this.session);

  final DatabaseSession session;

  String _threePartName(ExplorerNode node) =>
      '${quoteIdentifier(node.database!)}.${quoteIdentifier(node.schema!)}'
      '.${quoteIdentifier(node.name!)}';

  String _twoPartName(ExplorerNode node) =>
      '${quoteIdentifier(node.schema!)}.${quoteIdentifier(node.name!)}';

  /// SSMS's "Select Top 1000 Rows" script, listing every column.
  Future<String> selectTopRows(ExplorerNode node, {int top = 1000}) async {
    final db = quoteIdentifier(node.database!);
    final result = await session.query('''
SELECT c.name
FROM $db.sys.columns AS c
WHERE c.object_id = OBJECT_ID(${quoteString(_threePartName(node))})
ORDER BY c.column_id;''');
    final columns = [for (final r in result.first.rows) r[0] as String];
    final list = columns.isEmpty
        ? '*'
        : [
            quoteIdentifier(columns.first),
            for (final c in columns.skip(1)) '      ,${quoteIdentifier(c)}',
          ].join('\n');
    return '/****** Script for SelectTopNRows command from SQLServerManage ******/\n'
        'SELECT TOP ($top) $list\n'
        '  FROM ${_threePartName(node)}';
  }

  /// "Script as CREATE" for views, procedures and functions, using the
  /// stored module definition.
  Future<String> createModule(ExplorerNode node) async {
    final db = quoteIdentifier(node.database!);
    final result = await session.query('''
SELECT m.definition, m.uses_ansi_nulls, m.uses_quoted_identifier
FROM $db.sys.sql_modules AS m
WHERE m.object_id = OBJECT_ID(${quoteString(_threePartName(node))});''');
    if (result.first.rows.isEmpty || result.first.rows.first[0] == null) {
      return '-- The definition of ${_twoPartName(node)} is not available '
          '(it may be encrypted or you may lack VIEW DEFINITION permission).';
    }
    final row = result.first.rows.first;
    final ansiNulls = row[1] == true || row[1] == 1;
    final quotedId = row[2] == true || row[2] == 1;
    return 'USE $db\nGO\n\n'
        'SET ANSI_NULLS ${ansiNulls ? 'ON' : 'OFF'}\nGO\n\n'
        'SET QUOTED_IDENTIFIER ${quotedId ? 'ON' : 'OFF'}\nGO\n\n'
        '${(row[0] as String).trim()}\nGO\n';
  }

  /// "Script Table as CREATE": columns (types, nullability, identity,
  /// computed expressions, defaults) plus primary key and unique
  /// constraints.
  Future<String> createTable(ExplorerNode node) async {
    final db = quoteIdentifier(node.database!);
    final objectId = 'OBJECT_ID(${quoteString(_threePartName(node))})';
    final result = await session.query('''
SELECT c.name, ty.name AS type_name, c.max_length, c.precision, c.scale,
       c.is_nullable, c.is_identity,
       CAST(idc.seed_value AS bigint) AS seed,
       CAST(idc.increment_value AS bigint) AS increment,
       cc.definition AS computed_definition, cc.is_persisted,
       dc.name AS default_name, dc.definition AS default_definition,
       ty.is_user_defined, SCHEMA_NAME(ty.schema_id) AS type_schema
FROM $db.sys.columns AS c
JOIN $db.sys.types AS ty ON ty.user_type_id = c.user_type_id
LEFT JOIN $db.sys.identity_columns AS idc
  ON idc.object_id = c.object_id AND idc.column_id = c.column_id
LEFT JOIN $db.sys.computed_columns AS cc
  ON cc.object_id = c.object_id AND cc.column_id = c.column_id
LEFT JOIN $db.sys.default_constraints AS dc
  ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
WHERE c.object_id = $objectId
ORDER BY c.column_id;

SELECT i.name, i.type_desc, i.is_primary_key, col.name AS column_name,
       ic.is_descending_key
FROM $db.sys.indexes AS i
JOIN $db.sys.index_columns AS ic
  ON ic.object_id = i.object_id AND ic.index_id = i.index_id
JOIN $db.sys.columns AS col
  ON col.object_id = ic.object_id AND col.column_id = ic.column_id
WHERE i.object_id = $objectId
  AND (i.is_primary_key = 1 OR i.is_unique_constraint = 1)
  AND ic.is_included_column = 0
ORDER BY i.index_id, ic.key_ordinal;''');

    final columns = result.resultSets.isNotEmpty
        ? result.resultSets[0].maps.toList()
        : const <Map<String, Object?>>[];
    final keys = result.resultSets.length > 1
        ? result.resultSets[1].maps.toList()
        : const <Map<String, Object?>>[];
    if (columns.isEmpty) {
      return '-- Table ${_twoPartName(node)} was not found.';
    }

    bool isTrue(Object? v) => v == true || v == 1;
    int asInt(Object? v) => v is int ? v : int.tryParse('$v') ?? 0;

    final lines = <String>[];
    final defaults = <String>[];
    for (final c in columns) {
      final name = quoteIdentifier(c['name'] as String);
      final computed = c['computed_definition'] as String?;
      if (computed != null) {
        lines.add(
          '\t$name AS $computed${isTrue(c['is_persisted']) ? ' PERSISTED' : ''}',
        );
        continue;
      }
      final typeName = c['type_name'] as String;
      final type = isTrue(c['is_user_defined'])
          ? '${quoteIdentifier(c['type_schema'] as String)}.${quoteIdentifier(typeName)}'
          : _bracketType(
              formatColumnType(
                typeName,
                asInt(c['max_length']),
                asInt(c['precision']),
                asInt(c['scale']),
              ),
            );
      final identity = isTrue(c['is_identity'])
          ? ' IDENTITY(${c['seed'] ?? 1},${c['increment'] ?? 1})'
          : '';
      lines.add(
        '\t$name $type$identity ${isTrue(c['is_nullable']) ? 'NULL' : 'NOT NULL'}',
      );
      final def = c['default_definition'] as String?;
      if (def != null) {
        defaults.add(
          'ALTER TABLE ${_twoPartName(node)} ADD CONSTRAINT '
          '${quoteIdentifier(c['default_name'] as String)} DEFAULT $def FOR $name\nGO',
        );
      }
    }

    // Group key columns by constraint, preserving key order.
    final constraints = <String, List<Map<String, Object?>>>{};
    for (final k in keys) {
      constraints.putIfAbsent(k['name'] as String, () => []).add(k);
    }
    for (final entry in constraints.entries) {
      final first = entry.value.first;
      final kind = isTrue(first['is_primary_key']) ? 'PRIMARY KEY' : 'UNIQUE';
      final clustered = (first['type_desc'] as String?) == 'CLUSTERED'
          ? 'CLUSTERED'
          : 'NONCLUSTERED';
      final cols = [
        for (final k in entry.value)
          '\t${quoteIdentifier(k['column_name'] as String)} '
              '${isTrue(k['is_descending_key']) ? 'DESC' : 'ASC'}',
      ].join(',\n');
      lines.add(
        ' CONSTRAINT ${quoteIdentifier(entry.key)} $kind $clustered \n(\n$cols\n)',
      );
    }

    return [
      'USE $db\nGO\n',
      'SET ANSI_NULLS ON\nGO\n',
      'SET QUOTED_IDENTIFIER ON\nGO\n',
      'CREATE TABLE ${_twoPartName(node)}(\n${lines.join(',\n')}\n)\nGO\n',
      ...defaults.map((d) => '$d\n'),
    ].join('\n');
  }

  /// `nvarchar(50)` → `[nvarchar](50)`, as SSMS scripts types.
  static String _bracketType(String type) {
    final paren = type.indexOf('(');
    return paren < 0
        ? quoteIdentifier(type)
        : '${quoteIdentifier(type.substring(0, paren))}${type.substring(paren)}';
  }
}
