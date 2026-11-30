import 'package:sqlserver_tds/sqlserver_tds.dart'
    show quoteIdentifier, quoteString;
import 'package:tsql_language/tsql_language.dart';

import 'model.dart';
import 'schema_reader.dart';

/// What to script for an object (SSMS "Script X as").
enum ScriptAction {
  create('CREATE'),
  alter('ALTER'),
  drop('DROP'),
  dropAndCreate('DROP And CREATE'),
  select('SELECT'),
  insert('INSERT'),
  update('UPDATE'),
  delete('DELETE'),
  execute('EXECUTE');

  const ScriptAction(this.label);

  /// Menu label, e.g. `DROP And CREATE`.
  final String label;
}

class ScriptOptions {
  const ScriptOptions({
    this.ifNotExists = false,
    this.includeIndexes = true,
    this.includeForeignKeys = true,
    this.includeCheckConstraints = true,
    this.includeDefaults = true,
    this.includeTriggers = true,
    this.includeDescriptions = true,
    this.includeCollation = true,
    this.useDatabase,
    this.batchSeparator = true,
    this.header = true,
  });

  /// Guard CREATE statements with existence checks; DROP uses
  /// `DROP ... IF EXISTS`.
  final bool ifNotExists;
  final bool includeIndexes;
  final bool includeForeignKeys;
  final bool includeCheckConstraints;
  final bool includeDefaults;
  final bool includeTriggers;
  final bool includeDescriptions;

  /// Script explicit column collations.
  final bool includeCollation;

  /// Emit `USE [db]` first when set.
  final String? useDatabase;

  /// Separate batches with `GO` (needed for modules and multi-object
  /// scripts).
  final bool batchSeparator;

  /// A comment header like SSMS's `/****** Object: ... ******/`.
  final bool header;

  ScriptOptions copyWith({
    bool? ifNotExists,
    bool? includeIndexes,
    bool? includeForeignKeys,
    bool? includeCheckConstraints,
    bool? includeDefaults,
    bool? includeTriggers,
    bool? includeDescriptions,
    bool? includeCollation,
    String? useDatabase,
    bool clearUseDatabase = false,
    bool? batchSeparator,
    bool? header,
  }) =>
      ScriptOptions(
        ifNotExists: ifNotExists ?? this.ifNotExists,
        includeIndexes: includeIndexes ?? this.includeIndexes,
        includeForeignKeys: includeForeignKeys ?? this.includeForeignKeys,
        includeCheckConstraints:
            includeCheckConstraints ?? this.includeCheckConstraints,
        includeDefaults: includeDefaults ?? this.includeDefaults,
        includeTriggers: includeTriggers ?? this.includeTriggers,
        includeDescriptions: includeDescriptions ?? this.includeDescriptions,
        includeCollation: includeCollation ?? this.includeCollation,
        useDatabase:
            clearUseDatabase ? null : (useDatabase ?? this.useDatabase),
        batchSeparator: batchSeparator ?? this.batchSeparator,
        header: header ?? this.header,
      );
}

String _q(String name) => quoteIdentifier(name);

/// Produces T-SQL scripts from definitions (no server access).
class Scripter {
  const Scripter([this.options = const ScriptOptions()]);

  final ScriptOptions options;

  String get _go => options.batchSeparator ? '\nGO\n' : '\n';

  String _header(String kind, String name) =>
      options.header ? '/****** Object:  $kind $name ******/\n' : '';

  String _useDatabase() =>
      options.useDatabase == null ? '' : 'USE ${_q(options.useDatabase!)}$_go';

  // --------------------------------------------------------------- tables

  /// Column definition as used in CREATE TABLE / ALTER TABLE ADD.
  String columnDefinition(ColumnDefinition c, {bool includeDefault = true}) {
    final b = StringBuffer(_q(c.name));
    if (c.isComputed) {
      b.write(' AS ${c.computedExpression}');
      if (c.isPersisted) {
        b.write(' PERSISTED');
        if (!c.isNullable) b.write(' NOT NULL');
      }
      return b.toString();
    }
    b.write(' ${c.typeDeclaration}');
    if (c.collation != null && options.includeCollation) {
      b.write(' COLLATE ${c.collation}');
    }
    if (c.isSparse) b.write(' SPARSE');
    if (c.identity != null) {
      b.write(' IDENTITY(${c.identity!.seed},${c.identity!.increment})');
    }
    if (c.isRowGuidCol) b.write(' ROWGUIDCOL');
    b.write(c.isNullable ? ' NULL' : ' NOT NULL');
    final d = c.defaultConstraint;
    if (includeDefault && d != null && options.includeDefaults) {
      if (d.name != null) b.write(' CONSTRAINT ${_q(d.name!)}');
      b.write(' DEFAULT ${d.definition}');
    }
    return b.toString();
  }

  String keyConstraintDefinition(KeyConstraint k) {
    final kind = k.isPrimaryKey ? 'PRIMARY KEY' : 'UNIQUE';
    final clustering = k.isClustered ? 'CLUSTERED' : 'NONCLUSTERED';
    return 'CONSTRAINT ${_q(k.name)} $kind $clustering (${_indexColumns(k.columns)})';
  }

  String _indexColumns(List<IndexColumn> columns) => columns
      .map((c) => '${_q(c.name)} ${c.descending ? 'DESC' : 'ASC'}')
      .join(', ');

  String createTable(TableDefinition table) {
    final name = table.quotedName;
    final b = StringBuffer()
      ..write(_useDatabase())
      ..write(_header('Table', name))
      ..write('SET ANSI_NULLS ON$_go')
      ..write('SET QUOTED_IDENTIFIER ON$_go');

    final body = StringBuffer('CREATE TABLE $name (\n');
    final lines = [
      for (final c in table.columns) '    ${columnDefinition(c)}',
      if (table.primaryKey != null)
        '    ${keyConstraintDefinition(table.primaryKey!)}',
      for (final u in table.uniqueConstraints)
        '    ${keyConstraintDefinition(u)}',
    ];
    body
      ..write(lines.join(',\n'))
      ..write('\n);');
    b
      ..write(options.ifNotExists
          ? _guard("OBJECT_ID(N'${_esc(name)}', N'U') IS NULL", body.toString())
          : body.toString())
      ..write(_go);

    if (options.includeCheckConstraints) {
      for (final c in table.checkConstraints) {
        b.write(_checkConstraint(table, c));
      }
    }
    if (options.includeForeignKeys) {
      b.write(foreignKeys(table));
    }
    if (options.includeIndexes) {
      for (final i in table.indexes) {
        b
          ..write(createIndex(table, i))
          ..write(_go);
      }
    }
    if (options.includeTriggers) {
      for (final t in table.triggers) {
        b.write(createModule(t, standalone: false));
      }
    }
    if (options.includeDescriptions) {
      b.write(descriptions(table));
    }
    return b.toString();
  }

  String _checkConstraint(TableDefinition table, CheckConstraintDefinition c) {
    final name = table.quotedName;
    final add = 'ALTER TABLE $name WITH ${c.isDisabled ? 'NOCHECK' : 'CHECK'} '
        'ADD CONSTRAINT ${_q(c.name)} CHECK ${c.definition};';
    final b = StringBuffer(options.ifNotExists
        ? _guard(
            "OBJECT_ID(N'${_esc('${_q(table.schema)}.${_q(c.name)}')}', N'C') IS NULL",
            add)
        : add);
    b.write(_go);
    if (c.isDisabled) {
      b.write('ALTER TABLE $name NOCHECK CONSTRAINT ${_q(c.name)};$_go');
    }
    return b.toString();
  }

  /// `ALTER TABLE ... ADD CONSTRAINT ... FOREIGN KEY` for every foreign key.
  String foreignKeys(TableDefinition table) {
    final b = StringBuffer();
    for (final fk in table.foreignKeys) {
      b.write(foreignKey(table, fk));
    }
    return b.toString();
  }

  String foreignKey(TableDefinition table, ForeignKeyDefinition fk) {
    final name = table.quotedName;
    final check = fk.isNotTrusted || fk.isDisabled ? 'NOCHECK' : 'CHECK';
    final add = StringBuffer(
        'ALTER TABLE $name WITH $check ADD CONSTRAINT ${_q(fk.name)} '
        'FOREIGN KEY (${fk.columns.map(_q).join(', ')}) '
        'REFERENCES ${_q(fk.referencedSchema)}.${_q(fk.referencedTable)} '
        '(${fk.referencedColumns.map(_q).join(', ')})');
    if (fk.onDelete != ReferentialAction.noAction) {
      add.write(' ON DELETE ${fk.onDelete.sql}');
    }
    if (fk.onUpdate != ReferentialAction.noAction) {
      add.write(' ON UPDATE ${fk.onUpdate.sql}');
    }
    add.write(';');
    final b = StringBuffer(options.ifNotExists
        ? _guard(
            "OBJECT_ID(N'${_esc('${_q(table.schema)}.${_q(fk.name)}')}', N'F') IS NULL",
            add.toString())
        : add.toString());
    b.write(_go);
    if (fk.isDisabled) {
      b.write('ALTER TABLE $name NOCHECK CONSTRAINT ${_q(fk.name)};$_go');
    }
    return b.toString();
  }

  String createIndex(TableDefinition table, IndexDefinition i) {
    final name = table.quotedName;
    String sql;
    if (i.isColumnstore) {
      sql = i.isClustered
          ? 'CREATE CLUSTERED COLUMNSTORE INDEX ${_q(i.name)} ON $name;'
          : 'CREATE NONCLUSTERED COLUMNSTORE INDEX ${_q(i.name)} ON $name '
              '(${i.keyColumns.map((c) => _q(c.name)).join(', ')});';
    } else {
      final b = StringBuffer('CREATE ');
      if (i.isUnique) b.write('UNIQUE ');
      b
        ..write(i.isClustered ? 'CLUSTERED' : 'NONCLUSTERED')
        ..write(
            ' INDEX ${_q(i.name)} ON $name (${_indexColumns(i.keyColumns)})');
      if (i.includedColumns.isNotEmpty) {
        b.write(' INCLUDE (${i.includedColumns.map(_q).join(', ')})');
      }
      if (i.filter != null) b.write(' WHERE ${i.filter}');
      b.write(';');
      sql = b.toString();
    }
    return options.ifNotExists
        ? _guard(
            "NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = "
            "OBJECT_ID(N'${_esc(name)}') AND name = ${quoteString(i.name)})",
            sql)
        : sql;
  }

  /// `sp_addextendedproperty` calls for table and column descriptions.
  String descriptions(TableDefinition table) {
    final b = StringBuffer();
    String guarded(String? column, String statement) {
      if (!options.ifNotExists) return statement;
      final id = "OBJECT_ID(N'${_esc(table.quotedName)}')";
      final minor = column == null
          ? '0'
          : "COLUMNPROPERTY($id, ${quoteString(column)}, 'ColumnId')";
      return _guard(
          'NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 '
          "AND major_id = $id AND minor_id = $minor AND name = N'MS_Description')",
          statement);
    }

    if (table.description != null) {
      b.write(guarded(
          null, _describe(table.schema, table.name, null, table.description!)));
      b.write(_go);
    }
    for (final c in table.columns) {
      if (c.description != null) {
        b.write(guarded(c.name,
            _describe(table.schema, table.name, c.name, c.description!)));
        b.write(_go);
      }
    }
    return b.toString();
  }

  String _describe(String schema, String table, String? column, String value,
      {String procedure = 'sp_addextendedproperty'}) {
    final b = StringBuffer("EXEC sys.$procedure @name = N'MS_Description', "
        '${procedure == 'sp_dropextendedproperty' ? '' : '@value = ${quoteString(value)}, '}'
        "@level0type = N'SCHEMA', @level0name = ${quoteString(schema)}, "
        "@level1type = N'TABLE', @level1name = ${quoteString(table)}");
    if (column != null) {
      b.write(
          ", @level2type = N'COLUMN', @level2name = ${quoteString(column)}");
    }
    b.write(';');
    return b.toString();
  }

  /// Statement setting (adding, updating or dropping) a description.
  String setDescription(String schema, String table, String? column,
      {String? oldValue, String? newValue}) {
    if (newValue == null) {
      return _describe(schema, table, column, '',
          procedure: 'sp_dropextendedproperty');
    }
    return _describe(schema, table, column, newValue,
        procedure: oldValue == null
            ? 'sp_addextendedproperty'
            : 'sp_updateextendedproperty');
  }

  String dropTable(TableDefinition table) => dropObject(
      ObjectRef(table.schema, table.name, ScriptableObjectType.table));

  // --------------------------------------------------------------- modules

  /// `CREATE` (or `ALTER` with [alter]) for a module; the stored text is
  /// used as-is apart from the leading keyword.
  String createModule(ModuleDefinition module,
      {bool alter = false, bool standalone = true}) {
    final ref = module.ref;
    final b = StringBuffer();
    if (standalone) b.write(_useDatabase());
    b.write(_header(_kindName(module.type), ref.quotedName));
    final definition = module.definition;
    if (definition == null) {
      return '$b-- ${ref.quotedName} is encrypted; its definition cannot be '
          'scripted.\n';
    }
    b
      ..write('SET ANSI_NULLS ${module.usesAnsiNulls ? 'ON' : 'OFF'}$_go')
      ..write('SET QUOTED_IDENTIFIER '
          '${module.usesQuotedIdentifier ? 'ON' : 'OFF'}$_go');
    var text = definition.trim();
    if (alter) text = replaceCreateKeyword(text, 'ALTER');
    if (options.ifNotExists && !alter) {
      final code = switch (module.type) {
        ScriptableObjectType.view => 'V',
        ScriptableObjectType.procedure => 'P',
        ScriptableObjectType.trigger => 'TR',
        _ => null,
      };
      final test = code == null
          ? "OBJECT_ID(N'${_esc(ref.quotedName)}') IS NULL"
          : "OBJECT_ID(N'${_esc(ref.quotedName)}', N'$code') IS NULL";
      b.write('IF $test\nEXEC sys.sp_executesql ${quoteString(text)};');
    } else {
      b.write(text);
    }
    b.write(_go);
    if (module.type == ScriptableObjectType.trigger && module.isDisabled) {
      b.write(
          'DISABLE TRIGGER ${ref.quotedName} ON ${module.parentTable};$_go');
    }
    return b.toString();
  }

  String dropObject(ObjectRef object) {
    final kind = switch (object.type) {
      ScriptableObjectType.table => 'TABLE',
      ScriptableObjectType.view => 'VIEW',
      ScriptableObjectType.procedure => 'PROCEDURE',
      ScriptableObjectType.scalarFunction ||
      ScriptableObjectType.tableFunction =>
        'FUNCTION',
      ScriptableObjectType.trigger => 'TRIGGER',
      ScriptableObjectType.schema => 'SCHEMA',
      ScriptableObjectType.sequence => 'SEQUENCE',
      ScriptableObjectType.synonym => 'SYNONYM',
      ScriptableObjectType.userDefinedType => 'TYPE',
    };
    final ifExists = options.ifNotExists ? 'IF EXISTS ' : '';
    return '${_useDatabase()}${_header(_kindName(object.type), object.quotedName)}'
        'DROP $kind $ifExists${object.quotedName};$_go';
  }

  // ------------------------------------------------------------- templates

  /// `SELECT [col], ... FROM [schema].[table]` (tables and views).
  String selectStatement(TableDefinition table, {int? top}) {
    final cols = table.columns.map((c) => _q(c.name)).toList();
    final b = StringBuffer(_useDatabase())
      ..write('SELECT ${top == null ? '' : 'TOP ($top) '}')
      ..write(cols.join(',\n       '))
      ..write('\nFROM ${table.quotedName};')
      ..write(_go);
    return b.toString();
  }

  String _placeholder(ColumnDefinition c) =>
      '<${c.name}, ${c.typeDeclaration},>';

  /// SSMS-style templates with `<column, type,>` placeholders.
  String insertTemplate(TableDefinition table) {
    final cols = table.columns.where((c) => c.isWritable).toList();
    return '${_useDatabase()}INSERT INTO ${table.quotedName}\n'
        '           (${cols.map((c) => _q(c.name)).join('\n           ,')})\n'
        '     VALUES\n'
        '           (${cols.map(_placeholder).join('\n           ,')});$_go';
  }

  String updateTemplate(TableDefinition table) {
    final cols = table.columns.where((c) => c.isWritable).toList();
    return '${_useDatabase()}UPDATE ${table.quotedName}\n'
        '   SET ${cols.map((c) => '${_q(c.name)} = ${_placeholder(c)}').join('\n      ,')}\n'
        ' WHERE <Search Conditions,,>;$_go';
  }

  String deleteTemplate(TableDefinition table) =>
      '${_useDatabase()}DELETE FROM ${table.quotedName}\n'
      '      WHERE <Search Conditions,,>;$_go';

  /// `EXECUTE [schema].[proc] @p = <@p, type,>, ...`.
  String executeTemplate(
      ModuleDefinition procedure, List<ColumnDefinition> parameters) {
    final b = StringBuffer(_useDatabase())
      ..write('DECLARE @RC int;\n')
      ..write('EXECUTE @RC = ${procedure.ref.quotedName}');
    if (parameters.isNotEmpty) {
      b.write('\n   ');
      b.write(parameters
          .map((p) => '${p.name} = <${p.name}, ${p.typeDeclaration},>')
          .join('\n  ,'));
    }
    b.write(';$_go');
    return b.toString();
  }

  /// `SELECT * FROM [schema].[tvf](<@p, type,>, ...)`.
  String selectFromFunction(
      ModuleDefinition function, List<ColumnDefinition> parameters) {
    final args =
        parameters.map((p) => '<${p.name}, ${p.typeDeclaration},>').join(', ');
    return '${_useDatabase()}SELECT * FROM ${function.ref.quotedName}($args);$_go';
  }

  // ------------------------------------------------------- other objects

  String createSchema(String name, String owner) =>
      '${_useDatabase()}${_header('Schema', _q(name))}'
      '${options.ifNotExists ? "IF SCHEMA_ID(${quoteString(name)}) IS NULL\n"
          "EXEC sys.sp_executesql N'CREATE SCHEMA ${_esc(_q(name))} AUTHORIZATION ${_esc(_q(owner))}';" : 'CREATE SCHEMA ${_q(name)} AUTHORIZATION ${_q(owner)};'}$_go';

  String _guard(String condition, String statement) =>
      'IF $condition\nBEGIN\n${statement.split('\n').map((l) => '    $l').join('\n')}\nEND;';

  static String _esc(String s) => s.replaceAll("'", "''");

  static String _kindName(ScriptableObjectType t) => switch (t) {
        ScriptableObjectType.table => 'Table',
        ScriptableObjectType.view => 'View',
        ScriptableObjectType.procedure => 'StoredProcedure',
        ScriptableObjectType.scalarFunction ||
        ScriptableObjectType.tableFunction =>
          'UserDefinedFunction',
        ScriptableObjectType.trigger => 'Trigger',
        ScriptableObjectType.schema => 'Schema',
        ScriptableObjectType.sequence => 'Sequence',
        ScriptableObjectType.synonym => 'Synonym',
        ScriptableObjectType.userDefinedType => 'UserDefinedDataType',
      };
}

/// Replaces the first `CREATE` keyword (outside comments and strings) of a
/// module definition, e.g. with `ALTER` or `CREATE OR ALTER`. Handles
/// definitions already written as `CREATE OR ALTER`.
String replaceCreateKeyword(String definition, String replacement) {
  final tokens = tokenizeTsql(definition);
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    if (t.kind.isTrivia) continue;
    if (t.upper != 'CREATE') return definition;
    var end = t.end;
    // Skip an existing "OR ALTER".
    final rest =
        tokens.skip(i + 1).where((x) => !x.kind.isTrivia).take(2).toList();
    if (rest.length == 2 && rest[0].upper == 'OR' && rest[1].upper == 'ALTER') {
      end = rest[1].end;
    }
    return definition.substring(0, t.start) +
        replacement +
        definition.substring(end);
  }
  return definition;
}

/// Actions available for [type], in menu order.
List<ScriptAction> scriptActionsFor(ScriptableObjectType type) =>
    switch (type) {
      ScriptableObjectType.table => const [
          ScriptAction.create,
          ScriptAction.drop,
          ScriptAction.dropAndCreate,
          ScriptAction.select,
          ScriptAction.insert,
          ScriptAction.update,
          ScriptAction.delete,
        ],
      ScriptableObjectType.view => const [
          ScriptAction.create,
          ScriptAction.alter,
          ScriptAction.drop,
          ScriptAction.dropAndCreate,
          ScriptAction.select,
          ScriptAction.insert,
          ScriptAction.update,
          ScriptAction.delete,
        ],
      ScriptableObjectType.procedure => const [
          ScriptAction.create,
          ScriptAction.alter,
          ScriptAction.drop,
          ScriptAction.dropAndCreate,
          ScriptAction.execute,
        ],
      ScriptableObjectType.tableFunction => const [
          ScriptAction.create,
          ScriptAction.alter,
          ScriptAction.drop,
          ScriptAction.dropAndCreate,
          ScriptAction.select,
        ],
      ScriptableObjectType.scalarFunction ||
      ScriptableObjectType.trigger =>
        const [
          ScriptAction.create,
          ScriptAction.alter,
          ScriptAction.drop,
          ScriptAction.dropAndCreate,
        ],
      ScriptableObjectType.schema ||
      ScriptableObjectType.sequence ||
      ScriptableObjectType.synonym ||
      ScriptableObjectType.userDefinedType =>
        const [
          ScriptAction.create,
          ScriptAction.drop,
          ScriptAction.dropAndCreate,
        ],
    };

/// Reads [object] through [reader] and scripts [action] for it.
/// Throws [UnsupportedError] for combinations SSMS doesn't offer either
/// (e.g. ALTER for a table, INSERT for a procedure).
Future<String> scriptObject(
    SchemaReader reader, ObjectRef object, ScriptAction action,
    {ScriptOptions options = const ScriptOptions()}) async {
  if (!scriptActionsFor(object.type).contains(action)) {
    throw UnsupportedError(
        'Script ${action.label} is not available for ${object.type.name}.');
  }
  final s = Scripter(options);
  // Later statements of a combined script must not repeat USE.
  final rest = Scripter(options.copyWith(clearUseDatabase: true));

  Future<String> create(Scripter sc, {bool alter = false}) async {
    switch (object.type) {
      case ScriptableObjectType.table:
        return sc
            .createTable(await reader.readTable(object.schema, object.name));
      case ScriptableObjectType.schema:
        return sc.createSchema(
            object.name, await _schemaOwner(reader, object.name));
      case ScriptableObjectType.sequence:
        return sc._useDatabase() + await _createSequence(reader, object, sc);
      case ScriptableObjectType.synonym:
        return sc._useDatabase() + await _createSynonym(reader, object, sc);
      case ScriptableObjectType.userDefinedType:
        return sc._useDatabase() + await _createType(reader, object, sc);
      default:
        return sc.createModule(
            await reader.readModule(object.schema, object.name),
            alter: alter);
    }
  }

  switch (action) {
    case ScriptAction.create:
      return create(s);
    case ScriptAction.alter:
      return create(s, alter: true);
    case ScriptAction.drop:
      return s.dropObject(object);
    case ScriptAction.dropAndCreate:
      // DROP ... IF EXISTS (with USE), then CREATE without repeating USE.
      final drop =
          Scripter(options.copyWith(ifNotExists: true)).dropObject(object);
      return drop + await create(rest);
    case ScriptAction.select:
      if (object.type == ScriptableObjectType.tableFunction) {
        final m = await reader.readModule(object.schema, object.name);
        return s.selectFromFunction(
            m, await reader.readParameters(object.schema, object.name));
      }
      return s.selectStatement(await _columnsOf(reader, object));
    case ScriptAction.insert:
      return s.insertTemplate(await _columnsOf(reader, object));
    case ScriptAction.update:
      return s.updateTemplate(await _columnsOf(reader, object));
    case ScriptAction.delete:
      return s.deleteTemplate(await _columnsOf(reader, object));
    case ScriptAction.execute:
      final m = await reader.readModule(object.schema, object.name);
      return s.executeTemplate(
          m, await reader.readParameters(object.schema, object.name));
  }
}

/// Columns of a table or view (views have no constraints).
Future<TableDefinition> _columnsOf(SchemaReader reader, ObjectRef o) async {
  if (o.type == ScriptableObjectType.table) {
    return reader.readTable(o.schema, o.name);
  }
  final r = await reader.run('''
SELECT c.name, t.name AS type_name, c.max_length, c.precision, c.scale,
       c.is_nullable, c.is_identity, c.is_computed
FROM sys.columns c JOIN sys.types t ON t.user_type_id = c.user_type_id
WHERE c.object_id = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@name))
ORDER BY c.column_id;''', parameters: {'schema': o.schema, 'name': o.name});
  return TableDefinition(schema: o.schema, name: o.name, columns: [
    for (final c in r.first.maps)
      ColumnDefinition(
        name: c['name'] as String,
        dataType: (c['type_name'] as String).toLowerCase(),
        maxLength: switch ((c['type_name'] as String).toLowerCase()) {
          'char' ||
          'varchar' ||
          'binary' ||
          'varbinary' =>
            c['max_length'] as int,
          'nchar' ||
          'nvarchar' =>
            (c['max_length'] as int) < 0 ? -1 : (c['max_length'] as int) ~/ 2,
          _ => null,
        },
        precision: c['precision'] as int,
        scale: c['scale'] as int,
        isNullable: c['is_nullable'] == true,
        identity: c['is_identity'] == true ? const IdentitySpec() : null,
        computedExpression: c['is_computed'] == true ? '(computed)' : null,
      ),
  ]);
}

Future<String> _schemaOwner(SchemaReader reader, String schema) async {
  final r = await reader.run(
      'SELECT USER_NAME(principal_id) FROM sys.schemas WHERE name = @name',
      parameters: {'name': schema});
  return (r.scalar as String?) ?? 'dbo';
}

Future<String> _createSequence(
    SchemaReader reader, ObjectRef o, Scripter s) async {
  final r = await reader.run('''
SELECT TYPE_NAME(s.user_type_id) AS type_name, s.precision, s.scale,
       CAST(s.start_value AS nvarchar(100)) AS start_value,
       CAST(s.increment AS nvarchar(100)) AS increment,
       CAST(s.minimum_value AS nvarchar(100)) AS minimum_value,
       CAST(s.maximum_value AS nvarchar(100)) AS maximum_value,
       s.is_cycling, s.is_cached, s.cache_size
FROM sys.sequences s
WHERE s.object_id = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@name));''',
      parameters: {'schema': o.schema, 'name': o.name});
  final m = r.first.maps.single;
  final type = m['type_name'] as String;
  final typeDecl = type == 'decimal' || type == 'numeric'
      ? '$type(${m['precision']},${m['scale']})'
      : type;
  final cache = m['is_cached'] == true
      ? (m['cache_size'] == null ? ' CACHE' : ' CACHE ${m['cache_size']}')
      : ' NO CACHE';
  final sql = 'CREATE SEQUENCE ${o.quotedName} AS $typeDecl\n'
      ' START WITH ${m['start_value']}\n'
      ' INCREMENT BY ${m['increment']}\n'
      ' MINVALUE ${m['minimum_value']}\n'
      ' MAXVALUE ${m['maximum_value']}\n'
      ' ${m['is_cycling'] == true ? 'CYCLE' : 'NO CYCLE'}\n'
      '$cache;';
  return '${s._header('Sequence', o.quotedName)}'
      '${s.options.ifNotExists ? s._guard("OBJECT_ID(N'${Scripter._esc(o.quotedName)}', N'SO') IS NULL", sql) : sql}'
      '${s._go}';
}

Future<String> _createSynonym(
    SchemaReader reader, ObjectRef o, Scripter s) async {
  final r = await reader.run(
      'SELECT base_object_name FROM sys.synonyms '
      "WHERE object_id = OBJECT_ID(QUOTENAME(@schema) + N'.' + QUOTENAME(@name))",
      parameters: {'schema': o.schema, 'name': o.name});
  final sql = 'CREATE SYNONYM ${o.quotedName} FOR ${r.scalar};';
  return '${s._header('Synonym', o.quotedName)}'
      '${s.options.ifNotExists ? s._guard("OBJECT_ID(N'${Scripter._esc(o.quotedName)}', N'SN') IS NULL", sql) : sql}'
      '${s._go}';
}

Future<String> _createType(SchemaReader reader, ObjectRef o, Scripter s) async {
  final r = await reader.run('''
SELECT bt.name AS base_type, t.max_length, t.precision, t.scale, t.is_nullable
FROM sys.types t
JOIN sys.types bt ON bt.user_type_id = t.system_type_id
WHERE t.name = @name AND SCHEMA_NAME(t.schema_id) = @schema
  AND t.is_user_defined = 1;''',
      parameters: {'schema': o.schema, 'name': o.name});
  final m = r.first.maps.single;
  final base = (m['base_type'] as String).toLowerCase();
  final maxBytes = m['max_length'] as int;
  final column = ColumnDefinition(
    name: o.name,
    dataType: base,
    maxLength: switch (base) {
      'char' || 'varchar' || 'binary' || 'varbinary' => maxBytes,
      'nchar' || 'nvarchar' => maxBytes < 0 ? -1 : maxBytes ~/ 2,
      _ => null,
    },
    precision: m['precision'] as int,
    scale: {'decimal', 'numeric', 'datetime2', 'time', 'datetimeoffset'}
            .contains(base)
        ? m['scale'] as int
        : null,
  );
  final sql = 'CREATE TYPE ${o.quotedName} FROM ${column.typeDeclaration} '
      '${m['is_nullable'] == true ? 'NULL' : 'NOT NULL'};';
  return '${s._header('UserDefinedDataType', o.quotedName)}'
      '${s.options.ifNotExists ? s._guard("TYPE_ID(N'${Scripter._esc(o.quotedName)}') IS NULL", sql) : sql}'
      '${s._go}';
}
