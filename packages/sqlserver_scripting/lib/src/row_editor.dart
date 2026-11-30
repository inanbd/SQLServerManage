import 'package:sqlserver_tds/sqlserver_tds.dart' show quoteIdentifier;

import 'model.dart';

/// One parameterized statement to run with `query(sql, parameters: ...)`.
class EditCommand {
  const EditCommand(this.sql, this.parameters);
  final String sql;
  final Map<String, Object?> parameters;

  @override
  String toString() => '$sql\n$parameters';
}

/// Generates the DML behind "Edit Top 200 Rows".
///
/// Rows are identified by the primary key (or the first unique key);
/// without one, by all comparable column values, and the statement fails
/// unless exactly one row matches (like SSMS). A `rowversion` column is
/// always added to the match for optimistic concurrency.
///
/// New values are passed as given (typically the text the user typed, or
/// `null` for NULL) and converted by the server with
/// `CAST(@p AS <column type>)`, exactly like typing into SSMS. Original
/// values are the values read from the server.
///
/// Every statement returns the affected row (all columns) as its last
/// result set so the grid can show server-generated values (identity,
/// defaults, computed columns, rowversion). It works on tables with
/// triggers (the row goes through `OUTPUT ... INTO` a table variable).
class RowEditor {
  RowEditor(this.table);

  final TableDefinition table;

  static const _uncomparable = {
    'text',
    'ntext',
    'image',
    'xml',
    'sql_variant',
    'geography',
    'geometry',
  };
  static const _noOutput = {'text', 'ntext', 'image'};

  KeyConstraint? get _key =>
      table.primaryKey ??
      (table.uniqueConstraints.isEmpty ? null : table.uniqueConstraints.first);

  /// `SELECT TOP (n)` over the table, columns in table order.
  String selectTop(int n) =>
      'SELECT TOP ($n) ${table.columns.map((c) => _q(c.name)).join(', ')}\n'
      'FROM ${table.quotedName};';

  /// Whether rows can be identified by a key (otherwise all values are
  /// compared, which fails for duplicate rows).
  bool get hasKey => _key != null;

  /// Columns that identify a row (key columns, or all comparable columns),
  /// plus the rowversion column if there is one.
  List<ColumnDefinition> get identifyingColumns {
    final key = _key;
    final rowVersion = table.columns.where((c) => c.isRowVersion);
    if (key != null) {
      return [
        for (final k in key.columns) table.column(k.name)!,
        ...rowVersion,
      ];
    }
    return [
      for (final c in table.columns)
        if (!c.isComputed &&
            !_uncomparable.contains(c.baseType ?? c.dataType) &&
            (c.typeSchema == null || c.baseType != null))
          c,
    ];
  }

  EditCommand update(
      Map<String, Object?> original, Map<String, Object?> changes) {
    final params = <String, Object?>{};
    final sets = <String>[];
    var i = 0;
    for (final entry in changes.entries) {
      final c = _column(entry.key);
      if (!c.isWritable) {
        throw ArgumentError.value(
            entry.key, 'changes', 'Column ${c.name} cannot be edited');
      }
      sets.add('${_q(c.name)} = ${_value(c, entry.value, 'v${i++}', params)}');
    }
    if (sets.isEmpty) {
      throw ArgumentError.value(changes, 'changes', 'Nothing to update');
    }
    final where = _where(original, params);
    return EditCommand(
      _checked(
        'UPDATE ${table.quotedName}\nSET ${sets.join(',\n    ')}\n'
        '${_output('INSERTED')}\nWHERE $where;',
        returnsRow: true,
      ),
      params,
    );
  }

  EditCommand insert(Map<String, Object?> values) {
    final params = <String, Object?>{};
    final columns = <String>[];
    final exprs = <String>[];
    var i = 0;
    for (final entry in values.entries) {
      final c = _column(entry.key);
      if (!c.isWritable) {
        throw ArgumentError.value(
            entry.key, 'values', 'Column ${c.name} cannot be edited');
      }
      columns.add(_q(c.name));
      exprs.add(_value(c, entry.value, 'v${i++}', params));
    }
    final body = columns.isEmpty
        ? '${_output('INSERTED')}\nDEFAULT VALUES;'
        : '(${columns.join(', ')})\n${_output('INSERTED')}\n'
            'VALUES (${exprs.join(', ')});';
    return EditCommand(
      '${_declareOut()}\nINSERT INTO ${table.quotedName} $body\n'
      'SELECT * FROM @out;',
      params,
    );
  }

  EditCommand delete(Map<String, Object?> original) {
    final params = <String, Object?>{};
    final where = _where(original, params);
    return EditCommand(
      _checked('DELETE FROM ${table.quotedName}\nWHERE $where;',
          returnsRow: false),
      params,
    );
  }

  // ---------------------------------------------------------------------

  ColumnDefinition _column(String name) {
    final c = table.column(name);
    if (c == null) {
      throw ArgumentError.value(name, 'column', 'No such column');
    }
    return c;
  }

  /// `CAST(@p AS type)` (or NULL) for a new value.
  String _value(ColumnDefinition c, Object? value, String param,
      Map<String, Object?> params) {
    if (value == null) return 'NULL';
    params[param] = value;
    // CAST accepts only system types.
    return 'CAST(@$param AS ${c.systemTypeDeclaration})';
  }

  String _where(Map<String, Object?> original, Map<String, Object?> params) {
    final parts = <String>[];
    var i = 0;
    for (final c in identifyingColumns) {
      final key = original.keys.firstWhere(
          (k) => k.toLowerCase() == c.name.toLowerCase(),
          orElse: () => throw ArgumentError.value(
              original, 'original', 'Missing value for ${c.name}'));
      final v = original[key];
      if (v == null) {
        parts.add('${_q(c.name)} IS NULL');
        continue;
      }
      final p = 'o${i++}';
      params[p] = v;
      final type = c.isRowVersion ? 'binary(8)' : c.systemTypeDeclaration;
      parts.add('${_q(c.name)} = CAST(@$p AS $type)');
    }
    return parts.join('\n  AND ');
  }

  /// Table variable that receives the affected row.
  String _declareOut() {
    final cols = [
      for (final c in table.columns) '${_q(c.name)} ${_outType(c)} NULL',
    ];
    return 'DECLARE @out TABLE (${cols.join(', ')});';
  }

  String _outType(ColumnDefinition c) {
    if (c.isRowVersion) return 'binary(8)';
    if (_noOutput.contains(c.baseType ?? c.dataType)) return 'bit';
    // Table variables only accept system types.
    final t = c.systemTypeDeclaration;
    const textTypes = {'char', 'varchar', 'nchar', 'nvarchar'};
    if (textTypes.contains(c.baseType ?? c.dataType)) {
      return '$t COLLATE ${c.collation ?? 'DATABASE_DEFAULT'}';
    }
    return t;
  }

  String _output(String source) {
    final cols = [
      for (final c in table.columns)
        _noOutput.contains(c.dataType) ? 'NULL' : '$source.${_q(c.name)}',
    ];
    return 'OUTPUT ${cols.join(', ')} INTO @out';
  }

  /// Wraps a statement in a transaction that rolls back unless exactly one
  /// row was affected.
  String _checked(String statement, {required bool returnsRow}) {
    final indented = statement.split('\n').map((l) => '    $l').join('\n');
    return '''
${returnsRow ? _declareOut() : ''}
DECLARE @rows int;
BEGIN TRY
    BEGIN TRANSACTION;
$indented
    SET @rows = @@ROWCOUNT;
    IF @rows <> 1
    BEGIN
        DECLARE @msg nvarchar(400) = CONCAT(N'The row value(s) updated or deleted either do not make the row unique or they alter multiple rows (', @rows, N' rows).');
        THROW 50000, @msg, 1;
    END;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
${returnsRow ? 'SELECT * FROM @out;' : ''}'''
        .trim();
  }

  static String _q(String name) => quoteIdentifier(name);
}
