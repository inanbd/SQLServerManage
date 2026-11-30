import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'model.dart';

/// Runs one (optionally parameterized) batch and returns its results.
/// Adapt a [SqlConnection] with `(sql, {parameters}) =>
/// conn.query(sql, parameters: parameters)`.
typedef SqlRunner = Future<BatchResult> Function(String sql,
    {Map<String, Object?>? parameters});

/// Reads object definitions from the catalog views of the current
/// database. Works on SQL Server 2016+ and Azure SQL Database.
class SchemaReader {
  SchemaReader(this.run);

  final SqlRunner run;

  /// Full definition of a user table, including constraints, indexes,
  /// triggers and descriptions. Throws [StateError] if it doesn't exist.
  Future<TableDefinition> readTable(String schema, String name) async {
    final r =
        await run(_tableSql, parameters: {'schema': schema, 'name': name});
    final sets = r.resultSets;
    if (sets.isEmpty || sets[0].rows.isEmpty || sets[0].rows.first[0] == null) {
      throw StateError('Table $schema.$name does not exist.');
    }
    final header = sets[0].maps.first;
    final dbCollation = header['db_collation'] as String?;

    final columns = <ColumnDefinition>[];
    for (final c in sets[1].maps) {
      final userDefined = c['is_user_defined'] == true;
      final typeName = c['type_name'] as String;
      final dataType = typeName.toLowerCase();
      final maxBytes = c['max_length'] as int;
      int? maxLength;
      int? precision;
      int? scale;
      final baseType = (c['base_type'] as String?)?.toLowerCase();
      // Sizes come from the column itself, so they apply to alias types too.
      {
        switch (userDefined ? (baseType ?? dataType) : dataType) {
          case 'char' || 'varchar' || 'binary' || 'varbinary':
            maxLength = maxBytes;
          case 'nchar' || 'nvarchar':
            maxLength = maxBytes < 0 ? -1 : maxBytes ~/ 2;
          case 'decimal' || 'numeric':
            precision = c['precision'] as int;
            scale = c['scale'] as int;
          case 'datetime2' || 'time' || 'datetimeoffset':
            scale = c['scale'] as int;
          case 'float':
            precision = c['precision'] as int;
        }
      }
      final collation = c['collation_name'] as String?;
      columns.add(ColumnDefinition(
        name: c['name'] as String,
        originalName: c['name'] as String,
        dataType: userDefined ? typeName : dataType,
        typeSchema: userDefined ? c['type_schema'] as String : null,
        baseType: userDefined ? baseType : null,
        maxLength: maxLength,
        precision: precision,
        scale: scale,
        isNullable: c['is_nullable'] == true,
        identity: c['is_identity'] == true
            ? IdentitySpec(
                seed: _int(c['seed_value']) ?? 1,
                increment: _int(c['increment_value']) ?? 1)
            : null,
        computedExpression: c['computed'] as String?,
        isPersisted: c['is_persisted'] == true,
        defaultConstraint: c['default_def'] == null
            ? null
            : DefaultConstraint(
                name: c['default_is_system_named'] == true
                    ? null
                    : c['default_name'] as String?,
                definition: c['default_def'] as String),
        collation:
            collation != null && collation != dbCollation ? collation : null,
        isRowGuidCol: c['is_rowguidcol'] == true,
        isSparse: c['is_sparse'] == true,
        description: c['description'] as String?,
      ));
    }

    // Keys: PK and UNIQUE constraints.
    KeyConstraint? primaryKey;
    final uniques = <KeyConstraint>[];
    for (final group in _groupBy(sets[2].maps, 'name')) {
      final first = group.first;
      final key = KeyConstraint(
        name: first['name'] as String,
        isPrimaryKey: first['type'] == 'PK',
        isClustered: first['type_desc'] == 'CLUSTERED',
        columns: [
          for (final row in group)
            IndexColumn(row['column_name'] as String,
                descending: row['is_descending_key'] == true),
        ],
      );
      if (key.isPrimaryKey) {
        primaryKey = key;
      } else {
        uniques.add(key);
      }
    }

    final indexes = <IndexDefinition>[
      for (final group in _groupBy(sets[3].maps, 'name'))
        IndexDefinition(
          name: group.first['name'] as String,
          isUnique: group.first['is_unique'] == true,
          isClustered: group.first['type'] == 1 || group.first['type'] == 5,
          isColumnstore: group.first['type'] == 5 || group.first['type'] == 6,
          filter: group.first['filter_definition'] as String?,
          keyColumns: [
            for (final row in group)
              if (row['is_included_column'] != true)
                IndexColumn(row['column_name'] as String,
                    descending: row['is_descending_key'] == true),
          ],
          includedColumns: [
            for (final row in group)
              if (row['is_included_column'] == true)
                row['column_name'] as String,
          ],
        ),
    ];

    final foreignKeys = <ForeignKeyDefinition>[
      for (final group in _groupBy(sets[4].maps, 'name'))
        ForeignKeyDefinition(
          name: group.first['name'] as String,
          columns: [for (final r in group) r['column_name'] as String],
          referencedSchema: group.first['ref_schema'] as String,
          referencedTable: group.first['ref_table'] as String,
          referencedColumns: [for (final r in group) r['ref_column'] as String],
          onDelete: _action(group.first['delete_referential_action'] as int),
          onUpdate: _action(group.first['update_referential_action'] as int),
          isDisabled: group.first['is_disabled'] == true,
          isNotTrusted: group.first['is_not_trusted'] == true,
        ),
    ];

    final checks = <CheckConstraintDefinition>[
      for (final c in sets[5].maps)
        CheckConstraintDefinition(
          name: c['name'] as String,
          definition: c['definition'] as String,
          isDisabled: c['is_disabled'] == true,
        ),
    ];

    final triggers = <ModuleDefinition>[
      for (final t in sets[6].maps)
        ModuleDefinition(
          schema: schema,
          name: t['name'] as String,
          type: ScriptableObjectType.trigger,
          definition: t['definition'] as String?,
          usesAnsiNulls: t['uses_ansi_nulls'] != false,
          usesQuotedIdentifier: t['uses_quoted_identifier'] != false,
          parentTable: '${quoteIdentifier(schema)}.${quoteIdentifier(name)}',
          isDisabled: t['is_disabled'] == true,
        ),
    ];

    return TableDefinition(
      schema: header['schema_name'] as String,
      name: header['table_name'] as String,
      originalSchema: header['schema_name'] as String,
      originalName: header['table_name'] as String,
      columns: columns,
      primaryKey: primaryKey,
      uniqueConstraints: uniques,
      foreignKeys: foreignKeys,
      checkConstraints: checks,
      indexes: indexes,
      triggers: triggers,
      description: header['description'] as String?,
    );
  }

  /// Definition of a view, procedure, function or trigger.
  Future<ModuleDefinition> readModule(String schema, String name) async {
    final r =
        await run(_moduleSql, parameters: {'schema': schema, 'name': name});
    if (r.first.rows.isEmpty) {
      throw StateError('Module $schema.$name does not exist.');
    }
    final m = r.first.maps.first;
    final type = _typeFromCode((m['type'] as String).trim());
    if (type == null || !type.isModule) {
      throw StateError('$schema.$name is not a view, procedure, function or '
          'trigger.');
    }
    final parentSchema = m['parent_schema'] as String?;
    final parentName = m['parent_name'] as String?;
    return ModuleDefinition(
      schema: m['schema_name'] as String,
      name: m['name'] as String,
      type: type,
      definition: m['definition'] as String?,
      usesAnsiNulls: m['uses_ansi_nulls'] != false,
      usesQuotedIdentifier: m['uses_quoted_identifier'] != false,
      parentTable: parentName == null
          ? null
          : '${quoteIdentifier(parentSchema!)}.${quoteIdentifier(parentName)}',
      isDisabled: m['is_disabled'] == true,
    );
  }

  /// Parameters of a procedure or function, as columns named `@...`
  /// (the return value of scalar functions is not included).
  Future<List<ColumnDefinition>> readParameters(
      String schema, String name) async {
    final r = await run('''
SELECT p.name, t.name AS type_name, t.is_user_defined,
       SCHEMA_NAME(t.schema_id) AS type_schema, p.max_length, p.precision,
       p.scale, p.is_output, p.has_default_value
FROM sys.parameters p
JOIN sys.types t ON t.user_type_id = p.user_type_id
WHERE p.object_id = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@name))
  AND p.parameter_id > 0
ORDER BY p.parameter_id;''', parameters: {'schema': schema, 'name': name});
    return [
      for (final p in r.first.maps) _parameterColumn(p),
    ];
  }

  ColumnDefinition _parameterColumn(Map<String, Object?> p) {
    final userDefined = p['is_user_defined'] == true;
    final dataType = (p['type_name'] as String).toLowerCase();
    final maxBytes = p['max_length'] as int;
    return ColumnDefinition(
      name: p['name'] as String,
      dataType: userDefined ? p['type_name'] as String : dataType,
      typeSchema: userDefined ? p['type_schema'] as String : null,
      maxLength: switch (dataType) {
        'char' || 'varchar' || 'binary' || 'varbinary' => maxBytes,
        'nchar' || 'nvarchar' => maxBytes < 0 ? -1 : maxBytes ~/ 2,
        _ => null,
      },
      precision: dataType == 'decimal' || dataType == 'numeric'
          ? p['precision'] as int
          : null,
      scale: {'decimal', 'numeric', 'datetime2', 'time', 'datetimeoffset'}
              .contains(dataType)
          ? p['scale'] as int
          : null,
    );
  }

  /// User objects in the current database (no system objects), sorted by
  /// type, schema and name. [types] restricts the kinds returned.
  Future<List<ObjectRef>> listObjects(
      {Set<ScriptableObjectType>? types}) async {
    final r = await run(_listSql);
    final out = <ObjectRef>[];
    for (final m in r.first.maps) {
      final type = _typeFromCode((m['type'] as String).trim());
      if (type == null) continue;
      if (types != null && !types.contains(type)) continue;
      out.add(ObjectRef(m['schema_name'] as String, m['name'] as String, type));
    }
    out.sort((a, b) {
      final t = a.type.index.compareTo(b.type.index);
      if (t != 0) return t;
      final s = a.schema.toLowerCase().compareTo(b.schema.toLowerCase());
      if (s != 0) return s;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return out;
  }

  /// [objects] sorted so that every object comes after the objects it
  /// depends on (foreign keys, view/procedure/function references,
  /// schemas, alias types, trigger tables). Cycles keep their original
  /// relative order.
  Future<List<ObjectRef>> dependencyOrder(List<ObjectRef> objects) async {
    if (objects.length < 2) return List.of(objects);
    final r = await run(_dependencySql);
    // object/type id -> ref
    final byId = <String, ObjectRef>{};
    for (final m in r.resultSets[0].maps) {
      final type = _typeFromCode((m['type'] as String).trim());
      if (type == null) continue;
      byId['${m['kind']}:${m['id']}'] =
          ObjectRef(m['schema_name'] as String, m['name'] as String, type);
    }
    final index = <ObjectRef, int>{
      for (var i = 0; i < objects.length; i++) objects[i]: i,
    };
    // deps[i] = indices that i depends on
    final deps = List.generate(objects.length, (_) => <int>{});
    for (final m in r.resultSets[1].maps) {
      final from = byId['${m['from_kind']}:${m['from_id']}'];
      final to = byId['${m['to_kind']}:${m['to_id']}'];
      if (from == null || to == null) continue;
      final i = index[from], j = index[to];
      if (i != null && j != null && i != j) deps[i].add(j);
    }
    // Objects depend on their schema when the schema is scripted too.
    for (var i = 0; i < objects.length; i++) {
      final o = objects[i];
      if (o.type == ScriptableObjectType.schema) continue;
      final s =
          index[ObjectRef(o.schema, o.schema, ScriptableObjectType.schema)];
      if (s != null) deps[i].add(s);
    }

    // Stable topological sort (Kahn, always taking the lowest index).
    final remaining = List.generate(objects.length, (i) => deps[i].length);
    final dependents = List.generate(objects.length, (_) => <int>[]);
    for (var i = 0; i < objects.length; i++) {
      for (final j in deps[i]) {
        dependents[j].add(i);
      }
    }
    final done = List.filled(objects.length, false);
    final out = <ObjectRef>[];
    while (out.length < objects.length) {
      var next = -1;
      for (var i = 0; i < objects.length; i++) {
        if (!done[i] && remaining[i] == 0) {
          next = i;
          break;
        }
      }
      if (next < 0) {
        // Cycle: take the first unfinished object.
        next = done.indexOf(false);
      }
      done[next] = true;
      out.add(objects[next]);
      for (final d in dependents[next]) {
        remaining[d]--;
      }
    }
    return out;
  }
}

int? _int(Object? v) => switch (v) {
      int() => v,
      SqlDecimal() => (v.unscaled ~/ BigInt.from(10).pow(v.scale)).toInt(),
      String() => int.tryParse(v),
      _ => null,
    };

ReferentialAction _action(int code) => switch (code) {
      1 => ReferentialAction.cascade,
      2 => ReferentialAction.setNull,
      3 => ReferentialAction.setDefault,
      _ => ReferentialAction.noAction,
    };

ScriptableObjectType? _typeFromCode(String code) => switch (code) {
      'U' => ScriptableObjectType.table,
      'V' => ScriptableObjectType.view,
      'P' => ScriptableObjectType.procedure,
      'FN' => ScriptableObjectType.scalarFunction,
      'IF' || 'TF' => ScriptableObjectType.tableFunction,
      'TR' => ScriptableObjectType.trigger,
      'SO' => ScriptableObjectType.sequence,
      'SN' => ScriptableObjectType.synonym,
      'SCHEMA' => ScriptableObjectType.schema,
      'TYPE' => ScriptableObjectType.userDefinedType,
      _ => null,
    };

Iterable<List<Map<String, Object?>>> _groupBy(
    Iterable<Map<String, Object?>> rows, String key) sync* {
  List<Map<String, Object?>>? group;
  Object? current;
  for (final row in rows) {
    if (group == null || row[key] != current) {
      if (group != null) yield group;
      group = [];
      current = row[key];
    }
    group.add(row);
  }
  if (group != null) yield group;
}

const _tableSql = '''
DECLARE @id int = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@name), N'U');
SELECT @id AS id, OBJECT_SCHEMA_NAME(@id) AS schema_name,
       OBJECT_NAME(@id) AS table_name,
       CAST(DATABASEPROPERTYEX(DB_NAME(), 'Collation') AS nvarchar(128)) AS db_collation,
       (SELECT CAST(ep.value AS nvarchar(max)) FROM sys.extended_properties ep
         WHERE ep.class = 1 AND ep.major_id = @id AND ep.minor_id = 0
           AND ep.name = N'MS_Description') AS description;

SELECT c.column_id, c.name, t.name AS type_name, t.is_user_defined,
       (SELECT bt.name FROM sys.types bt
         WHERE bt.user_type_id = t.system_type_id) AS base_type,
       SCHEMA_NAME(t.schema_id) AS type_schema, c.max_length, c.precision,
       c.scale, c.is_nullable, c.is_identity,
       CAST(ic.seed_value AS bigint) AS seed_value,
       CAST(ic.increment_value AS bigint) AS increment_value,
       cc.definition AS computed, cc.is_persisted,
       dc.name AS default_name, dc.definition AS default_def,
       dc.is_system_named AS default_is_system_named,
       c.collation_name, c.is_rowguidcol, c.is_sparse,
       CAST(ep.value AS nvarchar(max)) AS description
FROM sys.columns c
JOIN sys.types t ON t.user_type_id = c.user_type_id
LEFT JOIN sys.identity_columns ic
  ON ic.object_id = c.object_id AND ic.column_id = c.column_id
LEFT JOIN sys.computed_columns cc
  ON cc.object_id = c.object_id AND cc.column_id = c.column_id
LEFT JOIN sys.default_constraints dc
  ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
LEFT JOIN sys.extended_properties ep
  ON ep.class = 1 AND ep.major_id = c.object_id AND ep.minor_id = c.column_id
 AND ep.name = N'MS_Description'
WHERE c.object_id = @id
ORDER BY c.column_id;

SELECT kc.name, kc.type, i.type_desc, col.name AS column_name,
       ic.is_descending_key
FROM sys.key_constraints kc
JOIN sys.indexes i
  ON i.object_id = kc.parent_object_id AND i.index_id = kc.unique_index_id
JOIN sys.index_columns ic
  ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal > 0
JOIN sys.columns col
  ON col.object_id = ic.object_id AND col.column_id = ic.column_id
WHERE kc.parent_object_id = @id
ORDER BY kc.type, kc.name, ic.key_ordinal;

SELECT i.name, i.is_unique, i.type, i.filter_definition,
       col.name AS column_name, ic.is_descending_key, ic.is_included_column
FROM sys.indexes i
JOIN sys.index_columns ic
  ON ic.object_id = i.object_id AND ic.index_id = i.index_id
JOIN sys.columns col
  ON col.object_id = ic.object_id AND col.column_id = ic.column_id
WHERE i.object_id = @id AND i.is_primary_key = 0
  AND i.is_unique_constraint = 0 AND i.type > 0 AND i.is_hypothetical = 0
ORDER BY i.name, ic.is_included_column, ic.key_ordinal, ic.index_column_id;

SELECT fk.name, fk.delete_referential_action, fk.update_referential_action,
       fk.is_disabled, fk.is_not_trusted,
       SCHEMA_NAME(rt.schema_id) AS ref_schema, rt.name AS ref_table,
       pc.name AS column_name, rc.name AS ref_column
FROM sys.foreign_keys fk
JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id = fk.object_id
JOIN sys.tables rt ON rt.object_id = fk.referenced_object_id
JOIN sys.columns pc
  ON pc.object_id = fkc.parent_object_id AND pc.column_id = fkc.parent_column_id
JOIN sys.columns rc
  ON rc.object_id = fkc.referenced_object_id
 AND rc.column_id = fkc.referenced_column_id
WHERE fk.parent_object_id = @id
ORDER BY fk.name, fkc.constraint_column_id;

SELECT name, definition, is_disabled
FROM sys.check_constraints
WHERE parent_object_id = @id
ORDER BY name;

SELECT t.name, m.definition, t.is_disabled, m.uses_ansi_nulls,
       m.uses_quoted_identifier
FROM sys.triggers t
JOIN sys.sql_modules m ON m.object_id = t.object_id
WHERE t.parent_id = @id
ORDER BY t.name;''';

const _moduleSql = '''
SELECT SCHEMA_NAME(o.schema_id) AS schema_name, o.name, o.type,
       m.definition, m.uses_ansi_nulls, m.uses_quoted_identifier,
       OBJECT_SCHEMA_NAME(o.parent_object_id) AS parent_schema,
       OBJECT_NAME(o.parent_object_id) AS parent_name, tr.is_disabled
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id = o.object_id
LEFT JOIN sys.triggers tr ON tr.object_id = o.object_id
WHERE o.object_id = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@name));''';

const _listSql = '''
SELECT SCHEMA_NAME(o.schema_id) AS schema_name, o.name, o.type
FROM sys.objects o
WHERE o.is_ms_shipped = 0
  AND o.type IN ('U', 'V', 'P', 'FN', 'IF', 'TF', 'TR', 'SO', 'SN')
  AND NOT (o.type = 'U' AND o.name = 'sysdiagrams')
UNION ALL
SELECT s.name, s.name, 'SCHEMA'
FROM sys.schemas s
WHERE s.schema_id BETWEEN 5 AND 16383
UNION ALL
SELECT SCHEMA_NAME(t.schema_id), t.name, 'TYPE'
FROM sys.types t
WHERE t.is_user_defined = 1 AND t.is_table_type = 0 AND t.is_assembly_type = 0;''';

const _dependencySql = '''
SELECT 'O' AS kind, o.object_id AS id, SCHEMA_NAME(o.schema_id) AS schema_name,
       o.name, o.type
FROM sys.objects o WHERE o.is_ms_shipped = 0
UNION ALL
SELECT 'S', s.schema_id, s.name, s.name, 'SCHEMA' FROM sys.schemas s
UNION ALL
SELECT 'T', t.user_type_id, SCHEMA_NAME(t.schema_id), t.name, 'TYPE'
FROM sys.types t WHERE t.is_user_defined = 1;

SELECT 'O' AS from_kind, d.referencing_id AS from_id,
       'O' AS to_kind, d.referenced_id AS to_id
FROM sys.sql_expression_dependencies d
WHERE d.referenced_id IS NOT NULL
UNION ALL
SELECT 'O', fk.parent_object_id, 'O', fk.referenced_object_id
FROM sys.foreign_keys fk
WHERE fk.parent_object_id <> fk.referenced_object_id
UNION ALL
SELECT 'O', tr.object_id, 'O', tr.parent_id
FROM sys.triggers tr WHERE tr.parent_class = 1
UNION ALL
SELECT DISTINCT 'O', c.object_id, 'T', c.user_type_id
FROM sys.columns c
JOIN sys.types t ON t.user_type_id = c.user_type_id
WHERE t.is_user_defined = 1;''';
