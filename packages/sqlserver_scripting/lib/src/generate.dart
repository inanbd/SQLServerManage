import 'package:sqlserver_tds/sqlserver_tds.dart' show SqlRunner, quoteIdentifier;

import 'literals.dart';
import 'model.dart';
import 'schema_reader.dart';
import 'scripter.dart';

enum ScriptContent { schemaOnly, dataOnly, schemaAndData }

class GenerateScriptsOptions {
  const GenerateScriptsOptions({
    this.content = ScriptContent.schemaOnly,
    this.scriptOptions = const ScriptOptions(),
    this.includeDrops = false,
    this.dataBatchSize = 100,
  });

  final ScriptContent content;
  final ScriptOptions scriptOptions;

  /// Emit DROP statements (reverse dependency order) before the CREATEs.
  final bool includeDrops;

  /// Rows per INSERT ... VALUES statement when scripting data (max 1000).
  final int dataBatchSize;
}

/// Progress callback: (objects done, objects total, current object).
typedef ScriptProgress = void Function(int done, int total, ObjectRef current);

/// Thrown from [generateScripts] when [GenerateScriptsCancel.cancel] was
/// called.
class ScriptingCancelled implements Exception {
  const ScriptingCancelled();
  @override
  String toString() => 'Scripting was cancelled.';
}

/// Lets a caller stop [generateScripts] between objects.
class GenerateScriptsCancel {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// The Generate Scripts wizard: scripts [objects] in dependency order and
/// optionally their data, as one script with GO separators.
///
/// Order: schemas, user-defined types, sequences, tables (without foreign
/// keys), table data, foreign keys, synonyms, then views, functions and
/// procedures in dependency order, then triggers. Foreign keys come after
/// all tables and data so that cycles and load order don't matter.
Future<String> generateScripts(
  SchemaReader reader,
  List<ObjectRef> objects, {
  GenerateScriptsOptions options = const GenerateScriptsOptions(),
  ScriptProgress? onProgress,
  GenerateScriptsCancel? cancel,
}) async {
  final ordered = await reader.dependencyOrder(objects);
  final opts = options.scriptOptions;
  final base = opts.copyWith(clearUseDatabase: true, batchSeparator: true);
  final s = Scripter(base);
  final schemaPart = options.content != ScriptContent.dataOnly;
  final dataPart = options.content != ScriptContent.schemaOnly;
  final out = StringBuffer();
  if (opts.useDatabase != null) {
    out.write('USE ${quoteIdentifier(opts.useDatabase!)}\nGO\n\n');
  }

  void checkCancel() {
    if (cancel?.isCancelled ?? false) throw const ScriptingCancelled();
  }

  // Read tables once (needed for schema, data and foreign keys).
  final tables = <ObjectRef, TableDefinition>{};
  var done = 0;
  final total = ordered.length;
  void progress(ObjectRef o) => onProgress?.call(done, total, o);

  List<ObjectRef> ofType(Set<ScriptableObjectType> types) => [
        for (final o in ordered)
          if (types.contains(o.type)) o
      ];

  final selectedTables = ofType({ScriptableObjectType.table});
  for (final o in selectedTables) {
    checkCancel();
    tables[o] = await reader.readTable(o.schema, o.name);
  }

  if (schemaPart && options.includeDrops) {
    // Foreign keys first, so tables that reference each other can go.
    for (final o in selectedTables) {
      final t = tables[o]!;
      for (final fk in t.foreignKeys) {
        final fkName =
            '${quoteIdentifier(t.schema)}.${quoteIdentifier(fk.name)}';
        out.write(
            "IF OBJECT_ID(N'${fkName.replaceAll("'", "''")}', N'F') IS NOT NULL\n"
            '    ALTER TABLE ${t.quotedName} DROP CONSTRAINT ${quoteIdentifier(fk.name)};\nGO\n');
      }
    }
    final dropper = Scripter(base.copyWith(ifNotExists: true, header: false));
    for (final o in ordered.reversed) {
      out.write(dropper.dropObject(o));
    }
    out.writeln();
  }

  if (schemaPart) {
    for (final o in ofType({
      ScriptableObjectType.schema,
      ScriptableObjectType.userDefinedType,
      ScriptableObjectType.sequence,
    })) {
      checkCancel();
      progress(o);
      out
        ..write(
            await scriptObject(reader, o, ScriptAction.create, options: base))
        ..writeln();
      done++;
    }
    final tableScripter = Scripter(
        base.copyWith(includeForeignKeys: false, includeTriggers: false));
    for (final o in selectedTables) {
      checkCancel();
      progress(o);
      out
        ..write(tableScripter.createTable(tables[o]!))
        ..writeln();
      done++;
    }
  }

  if (dataPart) {
    for (final o in selectedTables) {
      checkCancel();
      if (!schemaPart) progress(o);
      final t = tables[o] ??= await reader.readTable(o.schema, o.name);
      var any = false;
      await for (final chunk
          in scriptTableData(reader.run, t, batchSize: options.dataBatchSize)) {
        out.write(chunk);
        any = true;
      }
      if (any) out.write('GO\n\n');
      if (!schemaPart) done++;
    }
  }

  if (schemaPart) {
    if (opts.includeForeignKeys) {
      for (final o in selectedTables) {
        final fks = s.foreignKeys(tables[o]!);
        if (fks.isNotEmpty) out.writeln(fks);
      }
    }
    for (final o in ofType({ScriptableObjectType.synonym})) {
      checkCancel();
      progress(o);
      out
        ..write(
            await scriptObject(reader, o, ScriptAction.create, options: base))
        ..writeln();
      done++;
    }
    for (final o in ofType({
      ScriptableObjectType.view,
      ScriptableObjectType.scalarFunction,
      ScriptableObjectType.tableFunction,
      ScriptableObjectType.procedure,
    })) {
      checkCancel();
      progress(o);
      out
        ..write(s.createModule(await reader.readModule(o.schema, o.name),
            standalone: false))
        ..writeln();
      done++;
    }
    // Triggers: those of scripted tables, plus selected standalone ones.
    final scriptedTriggers = <ObjectRef>{};
    if (opts.includeTriggers) {
      for (final o in selectedTables) {
        for (final trigger in tables[o]!.triggers) {
          out
            ..write(s.createModule(trigger, standalone: false))
            ..writeln();
          scriptedTriggers.add(trigger.ref);
        }
      }
    }
    for (final o in ofType({ScriptableObjectType.trigger})) {
      checkCancel();
      progress(o);
      if (!scriptedTriggers.contains(o)) {
        out
          ..write(s.createModule(await reader.readModule(o.schema, o.name),
              standalone: false))
          ..writeln();
      }
      done++;
    }
  }
  return out.toString();
}

/// INSERT statements for all rows of [table], [batchSize] rows per
/// statement (max 1000), with `SET IDENTITY_INSERT` around tables with
/// identity columns. Computed and rowversion columns are skipped.
Stream<String> scriptTableData(SqlRunner run, TableDefinition table,
    {int batchSize = 100}) async* {
  final cols = [
    for (final c in table.columns)
      if (!c.isComputed && !c.isRowVersion) c,
  ];
  if (cols.isEmpty) return;
  final names = cols.map((c) => quoteIdentifier(c.name)).join(', ');
  final key = table.primaryKey ??
      (table.uniqueConstraints.isEmpty ? null : table.uniqueConstraints.first);
  final orderBy = key == null
      ? ''
      : ' ORDER BY ${key.columns.map((c) => quoteIdentifier(c.name)).join(', ')}';
  final r = await run('SELECT $names FROM ${table.quotedName}$orderBy;');
  final rows = r.resultSets.isEmpty ? const <List<Object?>>[] : r.first.rows;
  if (rows.isEmpty) return;

  final identity = cols.any((c) => c.identity != null);
  if (identity) yield 'SET IDENTITY_INSERT ${table.quotedName} ON;\n';
  final size = batchSize.clamp(1, 1000);
  for (var start = 0; start < rows.length; start += size) {
    final chunk = rows.skip(start).take(size);
    final values = chunk.map((row) {
      final literals = [
        for (var i = 0; i < cols.length; i++)
          sqlLiteral(row[i], typeDeclaration: cols[i].systemTypeDeclaration),
      ];
      return '(${literals.join(', ')})';
    }).join(',\n');
    yield 'INSERT INTO ${table.quotedName} ($names) VALUES\n$values;\n';
  }
  if (identity) yield 'SET IDENTITY_INSERT ${table.quotedName} OFF;\n';
}
