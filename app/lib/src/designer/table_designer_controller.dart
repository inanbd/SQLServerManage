import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';

import '../data/database_session.dart';
import '../scripting/scripting_service.dart';
import '../workspace/connected_server.dart';
import '../workspace/document.dart';

/// State of one table designer tab: the table as read from the server
/// ([original], null for a new table) and as edited ([table]).
///
/// Saving runs `diffTables(original, table)` in one transaction on the
/// designer's own session, then re-reads the table.
class TableDesignerController extends ChangeNotifier
    implements WorkspaceDocument {
  TableDesignerController({
    required this.id,
    required this.server,
    required this.database,
    required this.sessionFactory,
    required this.scripting,
    String? schema,
    String? name,
    String newTableName = 'Table_1',
  }) : originalSchema = name == null ? null : schema,
       originalName = name,
       table = TableDefinition(
         schema: schema ?? 'dbo',
         name: name ?? newTableName,
         columns: const [],
       );

  @override
  final String id;
  @override
  final ConnectedServer server;
  @override
  final String database;
  final SessionFactory sessionFactory;
  final ScriptingService scripting;

  /// Name of the table on the server (null until a new table is saved).
  String? originalSchema;
  String? originalName;

  TableDefinition? original;
  TableDefinition table;

  /// Stable ids of [table]'s columns (for widget state across reorders).
  final List<int> columnIds = [];
  int _nextColumnId = 1;

  int? selectedColumn;

  bool loading = false;
  String? loadError;
  bool saving = false;
  bool _dirty = false;
  bool _disposed = false;
  DatabaseSession? _session;

  bool get isNew => originalName == null;

  @override
  bool get isDirty => _dirty;

  @override
  bool get isBusy => loading || saving;

  @override
  String get displayTitle =>
      '${table.schema}.${table.name}${_dirty ? '*' : ''}';

  @override
  String get tooltip =>
      'Design ${table.schema}.${table.name} - ${server.profile.server}.$database'
      ' (${server.loginName})';

  ColumnDefinition? get selected {
    final i = selectedColumn;
    return i == null || i >= table.columns.length ? null : table.columns[i];
  }

  // ------------------------------------------------------------- loading

  Future<DatabaseSession> _ensureSession() async {
    final s = _session;
    if (s != null && s.isOpen) return s;
    final opened = await sessionFactory.open(
      server.options.copyWith(database: database),
    );
    if (_disposed) {
      await opened.close();
      throw StateError('Closed');
    }
    return _session = opened;
  }

  Future<void> load() async {
    if (isNew) {
      _resetIds();
      if (table.columns.isEmpty) {
        // Start with one empty column row, as SSMS does.
        selectedColumn = null;
      }
      _notify();
      return;
    }
    loading = true;
    loadError = null;
    _notify();
    try {
      final session = await _ensureSession();
      final t = await scripting.readTable(
        session,
        originalSchema!,
        originalName!,
      );
      original = t;
      table = t;
      _resetIds();
      selectedColumn = t.columns.isEmpty ? null : 0;
      _dirty = false;
    } catch (e) {
      loadError = describeError(e);
    } finally {
      loading = false;
      _notify();
    }
  }

  void _resetIds() {
    columnIds
      ..clear()
      ..addAll([for (final _ in table.columns) _nextColumnId++]);
  }

  // ------------------------------------------------------------- editing

  void _change(TableDefinition updated) {
    table = updated;
    _dirty = true;
    _notify();
  }

  void selectColumn(int? index) {
    selectedColumn = index;
    _notify();
  }

  /// Table-level properties.
  void setTableProperties({String? schema, String? name, String? description}) {
    _change(
      table.copyWith(
        schema: schema,
        name: name,
        description: description,
        clearDescription: description != null && description.isEmpty,
      ),
    );
  }

  /// Adds a column (SSMS default type `nchar(10)`, nullable) at [index]
  /// (end when null). Returns its index.
  int addColumn({String name = '', int? index}) {
    final at = (index ?? table.columns.length).clamp(0, table.columns.length);
    final column = ColumnDefinition(
      name: name.isEmpty ? _uniqueName('Column') : name,
      dataType: 'nchar',
      maxLength: 10,
    );
    final columns = [...table.columns]..insert(at, column);
    columnIds.insert(at, _nextColumnId++);
    selectedColumn = at;
    _change(table.copyWith(columns: columns));
    return at;
  }

  String _uniqueName(String base) {
    final taken = {for (final c in table.columns) c.name.toLowerCase()};
    for (var i = 1; ; i++) {
      final candidate = '$base$i';
      if (!taken.contains(candidate.toLowerCase())) return candidate;
    }
  }

  /// Replaces column [index] (type, nullability, properties...).
  void updateColumn(int index, ColumnDefinition column) {
    final old = table.columns[index];
    if (old.name != column.name) {
      renameColumn(index, column.name, replacement: column);
      return;
    }
    final columns = [...table.columns]..[index] = column;
    _change(table.copyWith(columns: columns));
  }

  /// Renames column [index] and every key, index and foreign key that
  /// refers to it.
  void renameColumn(
    int index,
    String newName, {
    ColumnDefinition? replacement,
  }) {
    final old = table.columns[index];
    final oldName = old.name;
    final column = (replacement ?? old).copyWith(name: newName);
    final columns = [...table.columns]..[index] = column;
    String r(String n) =>
        n.toLowerCase() == oldName.toLowerCase() ? newName : n;
    IndexColumn ri(IndexColumn c) =>
        IndexColumn(r(c.name), descending: c.descending);
    KeyConstraint rk(KeyConstraint k) => KeyConstraint(
      name: k.name,
      isPrimaryKey: k.isPrimaryKey,
      isClustered: k.isClustered,
      columns: [for (final c in k.columns) ri(c)],
    );
    _change(
      table.copyWith(
        columns: columns,
        primaryKey: table.primaryKey == null ? null : rk(table.primaryKey!),
        uniqueConstraints: [for (final u in table.uniqueConstraints) rk(u)],
        indexes: [
          for (final i in table.indexes)
            IndexDefinition(
              name: i.name,
              keyColumns: [for (final c in i.keyColumns) ri(c)],
              includedColumns: [for (final c in i.includedColumns) r(c)],
              isUnique: i.isUnique,
              isClustered: i.isClustered,
              isColumnstore: i.isColumnstore,
              filter: i.filter,
            ),
        ],
        foreignKeys: [
          for (final f in table.foreignKeys)
            ForeignKeyDefinition(
              name: f.name,
              columns: [for (final c in f.columns) r(c)],
              referencedSchema: f.referencedSchema,
              referencedTable: f.referencedTable,
              referencedColumns: f.referencedColumns,
              onDelete: f.onDelete,
              onUpdate: f.onUpdate,
              isDisabled: f.isDisabled,
              isNotTrusted: f.isNotTrusted,
            ),
        ],
      ),
    );
  }

  /// Deletes column [index] and drops it from keys and indexes (keys and
  /// indexes left without columns are removed).
  void removeColumn(int index) {
    final name = table.columns[index].name.toLowerCase();
    bool keep(String n) => n.toLowerCase() != name;
    KeyConstraint? prune(KeyConstraint? k) {
      if (k == null) return null;
      final cols = [
        for (final c in k.columns)
          if (keep(c.name)) c,
      ];
      return cols.isEmpty
          ? null
          : KeyConstraint(
              name: k.name,
              isPrimaryKey: k.isPrimaryKey,
              isClustered: k.isClustered,
              columns: cols,
            );
    }

    final columns = [...table.columns]..removeAt(index);
    columnIds.removeAt(index);
    final pk = prune(table.primaryKey);
    selectedColumn = columns.isEmpty
        ? null
        : index.clamp(0, columns.length - 1);
    _change(
      table.copyWith(
        columns: columns,
        primaryKey: pk,
        clearPrimaryKey: pk == null,
        uniqueConstraints: [for (final u in table.uniqueConstraints) ?prune(u)],
        indexes: [
          for (final i in table.indexes)
            if (i.keyColumns.any((c) => keep(c.name)))
              IndexDefinition(
                name: i.name,
                keyColumns: [
                  for (final c in i.keyColumns)
                    if (keep(c.name)) c,
                ],
                includedColumns: [
                  for (final c in i.includedColumns)
                    if (keep(c)) c,
                ],
                isUnique: i.isUnique,
                isClustered: i.isClustered,
                isColumnstore: i.isColumnstore,
                filter: i.filter,
              ),
        ],
        foreignKeys: [
          for (final f in table.foreignKeys)
            if (f.columns.every(keep)) f,
        ],
      ),
    );
  }

  /// Moves column [from] to position [to] (column order changes may
  /// require re-creating the table).
  void moveColumn(int from, int to) {
    if (from == to || from < 0 || from >= table.columns.length) return;
    final target = to.clamp(0, table.columns.length - 1);
    final columns = [...table.columns];
    final column = columns.removeAt(from);
    columns.insert(target, column);
    final id = columnIds.removeAt(from);
    columnIds.insert(target, id);
    selectedColumn = target;
    _change(table.copyWith(columns: columns));
  }

  /// "Set Primary Key" on [columnNames] (empty removes the key). Key
  /// columns become NOT NULL, as in SSMS.
  void setPrimaryKey(List<String> columnNames) {
    if (columnNames.isEmpty) {
      _change(table.copyWith(clearPrimaryKey: true));
      return;
    }
    final lower = {for (final n in columnNames) n.toLowerCase()};
    final existing = table.primaryKey;
    final clusteredElsewhere =
        table.indexes.any((i) => i.isClustered) ||
        table.uniqueConstraints.any((u) => u.isClustered);
    final pk = KeyConstraint(
      name: existing?.name ?? 'PK_${table.name}',
      isPrimaryKey: true,
      isClustered: existing?.isClustered ?? !clusteredElsewhere,
      columns: [for (final n in columnNames) IndexColumn(n)],
    );
    _change(
      table.copyWith(
        primaryKey: pk,
        columns: [
          for (final c in table.columns)
            lower.contains(c.name.toLowerCase())
                ? c.copyWith(isNullable: false)
                : c,
        ],
      ),
    );
  }

  void setKeysAndIndexes({
    required KeyConstraint? primaryKey,
    required List<KeyConstraint> uniqueConstraints,
    required List<IndexDefinition> indexes,
  }) {
    _change(
      table.copyWith(
        primaryKey: primaryKey,
        clearPrimaryKey: primaryKey == null,
        uniqueConstraints: uniqueConstraints,
        indexes: indexes,
      ),
    );
  }

  void setForeignKeys(List<ForeignKeyDefinition> foreignKeys) =>
      _change(table.copyWith(foreignKeys: foreignKeys));

  void setCheckConstraints(List<CheckConstraintDefinition> checks) =>
      _change(table.copyWith(checkConstraints: checks));

  // -------------------------------------------------------------- saving

  /// Problems that prevent saving (empty names, duplicates, ...).
  List<String> validate() {
    final problems = <String>[];
    if (table.name.trim().isEmpty) problems.add('The table needs a name.');
    if (table.columns.isEmpty) {
      problems.add('The table needs at least one column.');
    }
    final seen = <String>{};
    for (final c in table.columns) {
      if (c.name.trim().isEmpty) {
        problems.add('Every column needs a name.');
      } else if (!seen.add(c.name.toLowerCase())) {
        problems.add('Column name "${c.name}" is used more than once.');
      }
      if (c.identity != null && c.isNullable) {
        problems.add('Identity column "${c.name}" cannot allow nulls.');
      }
    }
    final pk = table.primaryKey;
    if (pk != null) {
      for (final k in pk.columns) {
        final c = table.column(k.name);
        if (c == null) {
          problems.add('Primary key column "${k.name}" does not exist.');
        } else if (c.isNullable) {
          problems.add('Primary key column "${k.name}" cannot allow nulls.');
        }
      }
    }
    return problems;
  }

  /// The change as [TableChangeScript] (statements + warnings).
  TableChangeScript changeScript() => scripting.diffTables(original, table);

  /// The change as one runnable script, for "Generate Change Script".
  String changeScriptText() => scripting.changeScriptText(changeScript());

  /// Runs the change in one transaction, then re-reads the table.
  /// Throws (with the server's message) when the change fails; nothing is
  /// changed on the server in that case.
  Future<void> save() async {
    final problems = validate();
    if (problems.isNotEmpty) throw StateError(problems.join('\n'));
    final change = changeScript();
    saving = true;
    _notify();
    try {
      final session = await _ensureSession();
      if (!change.isEmpty) {
        await session.query('SET XACT_ABORT ON; BEGIN TRANSACTION;');
        try {
          // Each statement is a complete batch (some declare variables,
          // triggers must be alone in their batch): run them one by one.
          for (final statement in change.statements) {
            await session.query(statement);
          }
          await session.query('COMMIT TRANSACTION;');
        } catch (_) {
          try {
            await session.query(
              'IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;',
              throwOnError: false,
            );
          } catch (_) {}
          rethrow;
        }
      }
      final saved = await scripting.readTable(
        session,
        table.schema,
        table.name,
      );
      original = saved;
      table = saved;
      originalSchema = saved.schema;
      originalName = saved.name;
      _resetIds();
      if (selectedColumn != null && selectedColumn! >= saved.columns.length) {
        selectedColumn = saved.columns.isEmpty ? null : 0;
      }
      _dirty = false;
    } finally {
      saving = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final s = _session;
    _session = null;
    if (s != null) unawaited(s.close().catchError((_) {}));
    super.dispose();
  }
}
