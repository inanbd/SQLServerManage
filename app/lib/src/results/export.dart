import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'value_format.dart';

/// Exports a result set as CSV, TSV, JSON or INSERT statements.
abstract final class ResultExport {
  /// RFC 4180 CSV with a header row; NULL becomes an empty field.
  static String csv(List<SqlColumn> columns, List<List<Object?>> rows) =>
      _delimited(columns, rows, ',', _csvField);

  /// Tab-separated values with a header row; NULL becomes `NULL`.
  static String tsv(List<SqlColumn> columns, List<List<Object?>> rows) =>
      _delimited(
        columns,
        rows,
        '\t',
        (v) => v == null ? 'NULL' : _tsvField(ValueFormat.copy(v)),
      );

  /// A JSON array of objects keyed by column name. Numbers and booleans
  /// stay JSON numbers/booleans; decimals keep their exact text.
  static String json(List<SqlColumn> columns, List<List<Object?>> rows) {
    final names = _uniqueNames(columns);
    final list = [
      for (final row in rows)
        {for (var i = 0; i < names.length; i++) names[i]: _jsonValue(row[i])},
    ];
    return const JsonEncoder.withIndent('  ').convert(list);
  }

  /// `INSERT INTO table (...) VALUES (...);` per row.
  static String inserts(
    List<SqlColumn> columns,
    List<List<Object?>> rows, {
    String table = '[dbo].[TableName]',
  }) {
    final names = [
      for (final c in columns)
        quoteIdentifier(c.name.isEmpty ? 'Column' : c.name),
    ].join(', ');
    final b = StringBuffer();
    for (final row in rows) {
      b.writeln(
        'INSERT INTO $table ($names) VALUES '
        '(${[for (final v in row) sqlLiteral(v)].join(', ')});',
      );
    }
    return b.toString();
  }

  /// T-SQL literal for a value from the driver.
  static String sqlLiteral(Object? v) => switch (v) {
    null => 'NULL',
    bool b => b ? '1' : '0',
    int i => '$i',
    double d => ValueFormat.formatDouble(d),
    SqlDecimal d => '$d',
    Uint8List bytes => ValueFormat.hex(bytes),
    String s => quoteString(s),
    _ => "'${v.toString().replaceAll("'", "''")}'",
  };

  static String _delimited(
    List<SqlColumn> columns,
    List<List<Object?>> rows,
    String sep,
    String Function(Object?) field,
  ) {
    final b = StringBuffer()
      ..write([for (final c in columns) field(c.name)].join(sep))
      ..write('\r\n');
    for (final row in rows) {
      b
        ..write([for (final v in row) field(v)].join(sep))
        ..write('\r\n');
    }
    return b.toString();
  }

  static String _csvField(Object? v) {
    if (v == null) return '';
    final s = v is String ? v : ValueFormat.copy(v);
    if (s.contains(RegExp(r'[",\r\n]')) || s != s.trim()) {
      return '"${s.replaceAll('"', '""')}"';
    }
    return s;
  }

  static String _tsvField(String s) =>
      s.replaceAll('\t', ' ').replaceAll('\r', ' ').replaceAll('\n', ' ');

  static Object? _jsonValue(Object? v) => switch (v) {
    null || bool() || int() || String() => v,
    double d => d.isFinite ? d : d.toString(),
    _ => ValueFormat.copy(v),
  };

  static List<String> _uniqueNames(List<SqlColumn> columns) {
    final seen = <String, int>{};
    return [
      for (var i = 0; i < columns.length; i++)
        () {
          final base = columns[i].name.isEmpty
              ? 'Column${i + 1}'
              : columns[i].name;
          final n = seen.update(base, (c) => c + 1, ifAbsent: () => 0);
          return n == 0 ? base : '${base}_$n';
        }(),
    ];
  }
}

/// SSMS "Results to Text": fixed-width columns sized from the column
/// metadata (so rows can be written as they stream in), capped at
/// [maxChars] characters per column.
class TextResultFormatter {
  TextResultFormatter(this.columns, {this.maxChars = 256})
    : widths = [for (final c in columns) _width(c, maxChars)];

  final List<SqlColumn> columns;
  final int maxChars;
  final List<int> widths;

  /// Column names and the dashed separator line.
  String header() {
    final names = [
      for (var i = 0; i < columns.length; i++)
        _pad(columns[i].name, widths[i], _rightAligned(columns[i])),
    ].join(' ');
    final dashes = [for (final w in widths) '-' * w].join(' ');
    return '${names.trimRight()}\n$dashes\n';
  }

  /// One formatted row (with a trailing newline).
  String row(List<Object?> values) {
    final cells = [
      for (var i = 0; i < columns.length; i++)
        _pad(_cell(values[i]), widths[i], _rightAligned(columns[i])),
    ].join(' ');
    return '${cells.trimRight()}\n';
  }

  String _cell(Object? v) {
    final s = ValueFormat.raw(v).replaceAll(RegExp(r'[\r\n\t]'), ' ');
    return s.length > maxChars ? s.substring(0, maxChars) : s;
  }

  static String _pad(String s, int width, bool right) {
    if (s.length >= width) return s.substring(0, width);
    return right ? s.padLeft(width) : s.padRight(width);
  }

  static bool _rightAligned(SqlColumn c) {
    final t = c.typeName.toLowerCase();
    return t.startsWith('int') ||
        t.startsWith('bigint') ||
        t.startsWith('smallint') ||
        t.startsWith('tinyint') ||
        t.startsWith('decimal') ||
        t.startsWith('numeric') ||
        t.startsWith('money') ||
        t.startsWith('smallmoney') ||
        t.startsWith('float') ||
        t.startsWith('real');
  }

  /// Display width of a column type (SSMS uses the same display sizes).
  static int displaySize(SqlColumn c, int maxChars) {
    final t = c.typeName.toLowerCase();
    final paren = RegExp(r'\((\w+)(?:,\s*(\d+))?\)').firstMatch(t);
    final arg = paren?.group(1);
    final n = arg == null || arg == 'max' ? null : int.tryParse(arg);
    final base = t.split('(').first;
    return switch (base) {
      'bit' => 1,
      'tinyint' => 3,
      'smallint' => 6,
      'int' => 11,
      'bigint' => 20,
      'real' => 14,
      'float' => 24,
      'smallmoney' => 12,
      'money' => 21,
      'decimal' || 'numeric' => (n ?? 18) + 2,
      'date' => 10,
      'smalldatetime' => 19,
      'datetime' => 23,
      'datetime2' => 20 + (n ?? 7),
      'time' => 9 + (n ?? 7),
      'datetimeoffset' => 27 + (n ?? 7),
      'uniqueidentifier' => 36,
      'timestamp' => 18,
      'char' || 'varchar' || 'nchar' || 'nvarchar' => n ?? maxChars,
      'binary' || 'varbinary' => n == null ? maxChars : 2 + 2 * n,
      _ => maxChars,
    };
  }

  static int _width(SqlColumn c, int maxChars) {
    final size = displaySize(c, maxChars).clamp(1, maxChars);
    final name = c.name.length;
    return name > size ? name : size;
  }
}
