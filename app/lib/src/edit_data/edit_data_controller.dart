import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import '../results/value_format.dart';
import '../scripting/scripting_service.dart';
import '../workspace/connected_server.dart';
import '../workspace/document.dart';

/// One grid column of an edit session.
class EditColumn {
  const EditColumn(this.name, this.typeName, this.definition);

  final String name;

  /// Type shown in the header tooltip (`nvarchar(50)`).
  final String typeName;

  /// The table column, or null for expressions from a custom SELECT.
  final ColumnDefinition? definition;

  bool get isReadOnly => definition == null || !definition!.isWritable;

  /// Why the column can't be edited, for tooltips.
  String? get readOnlyReason {
    final d = definition;
    if (d == null) return 'Not a column of the table';
    if (d.identity != null) return 'Identity column';
    if (d.isComputed) return 'Computed column';
    if (d.isRowVersion) return 'Row version column';
    return null;
  }
}

/// One grid row: the values last read from the server plus pending edits.
class EditRow {
  EditRow(this.values, {this.isNew = false});

  /// Server values, in grid column order (all null for the new-row line).
  List<Object?> values;

  /// Edits not yet committed: column index → typed text, or null for NULL.
  final Map<int, Object?> pending = {};

  /// The "new row" line at the end of the grid (insert on commit).
  bool isNew;

  /// Server error of the last commit attempt.
  String? error;
  bool committing = false;

  bool get isModified => pending.isNotEmpty;

  /// Value to show: the pending edit if any, else the server value.
  Object? valueAt(int column) =>
      pending.containsKey(column) ? pending[column] : values[column];
}

/// "Edit Top 200 Rows": an editable grid over one table, on its own
/// session. Edits commit row by row (when the user leaves the row), as in
/// SSMS, with parameterized DML from [RowEditing].
class EditDataController extends ChangeNotifier implements WorkspaceDocument {
  EditDataController({
    required this.id,
    required this.server,
    required this.database,
    required this.schema,
    required this.name,
    required this.sessionFactory,
    required this.scripting,
    this.topRows = 200,
  });

  @override
  final String id;
  @override
  final ConnectedServer server;
  @override
  final String database;
  final String schema;
  final String name;
  final SessionFactory sessionFactory;
  final ScriptingService scripting;
  final int topRows;

  DatabaseSession? _session;
  TableDefinition? table;
  RowEditing? editor;

  final List<EditColumn> columns = [];

  /// Data rows followed by the new-row line.
  final List<EditRow> rows = [];

  bool loading = false;
  String? loadError;

  /// Error of the last failed commit/delete, shown in a banner.
  String? lastError;

  /// The SELECT behind the grid (editable in the SQL pane).
  String sql = '';
  bool showSqlPane = false;

  /// Current cell (selection).
  int? currentRow;
  int? currentColumn;

  bool _disposed = false;

  String get qualifiedName => '$schema.$name';

  /// Whether rows are identified by a key (false shows a warning banner).
  bool get hasKey => editor?.hasKey ?? true;

  int get dataRowCount => rows.where((r) => !r.isNew).length;

  bool get hasPendingEdits => rows.any((r) => r.isModified);

  @override
  bool get isDirty => hasPendingEdits;

  @override
  bool get isBusy => loading || rows.any((r) => r.committing);

  @override
  String get displayTitle => '$qualifiedName${isDirty ? '*' : ''}';

  @override
  String get tooltip =>
      'Edit $qualifiedName - ${server.profile.server}.$database'
      ' (${server.loginName})';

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
    _session = opened;
    return opened;
  }

  /// Reads the table definition and its first [topRows] rows, or runs
  /// [customSql] (from the SQL pane) instead of the default SELECT.
  Future<void> load({String? customSql}) async {
    loading = true;
    loadError = null;
    lastError = null;
    _notify();
    try {
      final session = await _ensureSession();
      if (table == null) {
        table = await scripting.readTable(session, schema, name);
        editor = scripting.rowEditor(table!);
      }
      final query =
          customSql ?? (sql.isEmpty ? editor!.selectTop(topRows) : sql);
      final result = await session.query(query);
      sql = query;
      final set = result.resultSets.isEmpty ? null : result.resultSets.first;
      columns
        ..clear()
        ..addAll([
          for (final c in set?.columns ?? const <SqlColumn>[])
            EditColumn(c.name, c.typeName, table!.column(c.name)),
        ]);
      rows
        ..clear()
        ..addAll([for (final r in set?.rows ?? const []) EditRow(List.of(r))])
        ..add(_newRowLine());
      currentRow = null;
      currentColumn = null;
    } catch (e) {
      loadError = describeError(e);
    } finally {
      loading = false;
      _notify();
    }
  }

  EditRow _newRowLine() =>
      EditRow(List<Object?>.filled(columns.length, null), isNew: true);

  /// Reloads with the current SELECT, discarding pending edits.
  Future<void> refresh() => load(customSql: sql.isEmpty ? null : sql);

  /// Runs [text] from the SQL pane.
  Future<void> runSql(String text) => load(customSql: text);

  void toggleSqlPane() {
    showSqlPane = !showSqlPane;
    _notify();
  }

  // ------------------------------------------------------------- editing

  /// Whether [column] of [row] accepts edits.
  bool canEdit(int row, int column) =>
      editor != null &&
      row >= 0 &&
      row < rows.length &&
      column >= 0 &&
      column < columns.length &&
      !columns[column].isReadOnly &&
      !rows[row].committing;

  /// Moves the current cell. Leaving a modified row commits it.
  Future<void> select(int row, int column) async {
    final previous = currentRow;
    currentRow = row;
    currentColumn = column;
    _notify();
    if (previous != null && previous != row && previous < rows.length) {
      final r = rows[previous];
      if (r.isModified && r.error == null) await commitRow(previous);
    }
  }

  /// Records an edit: [value] is the typed text, or null for NULL.
  void setCell(int row, int column, Object? value) {
    if (!canEdit(row, column)) return;
    final r = rows[row];
    final original = r.values[column];
    if (!r.isNew && _sameAsOriginal(original, value)) {
      r.pending.remove(column);
    } else {
      r.pending[column] = value;
    }
    r.error = null;
    _notify();
  }

  static bool _sameAsOriginal(Object? original, Object? value) {
    if (original == null || value == null) return original == value;
    return value is String && value == editText(original);
  }

  /// Text put in a cell editor for [value] (empty for NULL).
  static String editText(Object? value) =>
      value == null ? '' : ValueFormat.raw(value);

  Map<String, Object?> _originalOf(EditRow r) => {
    for (var i = 0; i < columns.length; i++)
      if (columns[i].definition != null) columns[i].name: r.values[i],
  };

  Map<String, Object?> _changesOf(EditRow r) => {
    for (final e in r.pending.entries) columns[e.key].name: e.value,
  };

  /// Commits pending edits of [row] (UPDATE, or INSERT for the new-row
  /// line). Returns whether the row is clean afterwards.
  Future<bool> commitRow(int row) async {
    if (row < 0 || row >= rows.length) return true;
    final r = rows[row];
    if (!r.isModified) return true;
    final e = editor;
    if (e == null) return false;
    r.committing = true;
    _notify();
    try {
      final command = r.isNew
          ? e.insert(_changesOf(r))
          : e.update(_originalOf(r), _changesOf(r));
      final session = await _ensureSession();
      final result = await session.query(
        command.sql,
        parameters: command.parameters,
      );
      _applyReturnedRow(r, result);
      r.pending.clear();
      r.error = null;
      lastError = null;
      if (r.isNew) {
        r.isNew = false;
        rows.add(_newRowLine());
      }
      return true;
    } catch (err) {
      r.error = describeError(err);
      lastError = r.isNew
          ? 'No row was inserted. ${r.error}'
          : 'No row was updated. ${r.error}';
      return false;
    } finally {
      r.committing = false;
      _notify();
    }
  }

  /// Replaces [r]'s values with the row the statement returned (server
  /// generated values), or with the pending values when none came back.
  void _applyReturnedRow(EditRow r, BatchResult result) {
    ResultSet? set;
    for (final s in result.resultSets) {
      if (s.rows.isNotEmpty) set = s;
    }
    if (set == null) {
      for (final e in r.pending.entries) {
        r.values[e.key] = e.value;
      }
      return;
    }
    final returned = set.rows.first;
    for (var i = 0; i < columns.length; i++) {
      final index = set.columnIndex(columns[i].name);
      if (index >= 0) {
        r.values[i] = returned[index];
      } else if (r.pending.containsKey(i)) {
        r.values[i] = r.pending[i];
      }
    }
  }

  /// Discards pending edits of [row] (Esc).
  void revertRow(int row) {
    if (row < 0 || row >= rows.length) return;
    final r = rows[row];
    r.pending.clear();
    r.error = null;
    if (lastError != null && !rows.any((x) => x.error != null)) {
      lastError = null;
    }
    _notify();
  }

  /// Deletes [row] on the server. The new-row line is just cleared.
  Future<bool> deleteRow(int row) async {
    if (row < 0 || row >= rows.length) return false;
    final r = rows[row];
    if (r.isNew) {
      revertRow(row);
      return true;
    }
    final e = editor;
    if (e == null) return false;
    r.committing = true;
    _notify();
    try {
      final command = e.delete(_originalOf(r));
      final session = await _ensureSession();
      await session.query(command.sql, parameters: command.parameters);
      rows.removeAt(row);
      lastError = null;
      if (currentRow != null && currentRow! >= rows.length) {
        currentRow = rows.length - 1;
      }
      return true;
    } catch (err) {
      r.error = describeError(err);
      lastError = 'The row was not deleted. ${r.error}';
      return false;
    } finally {
      r.committing = false;
      _notify();
    }
  }

  void dismissError() {
    lastError = null;
    _notify();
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
