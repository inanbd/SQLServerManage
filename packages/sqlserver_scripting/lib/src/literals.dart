import 'dart:typed_data';

import 'package:sqlserver_tds/sqlserver_tds.dart';

/// T-SQL literal for [value] as returned by `sqlserver_tds`, suitable for
/// an INSERT into a column of type [typeDeclaration] (e.g. `datetime2(3)`):
/// `NULL`, numbers, `N'...'`, `0x...`, `CAST(N'...' AS datetime2(3))`, ...
///
/// Date/time values use ISO 8601 (`yyyy-mm-ddThh:mm:ss`), which SQL Server
/// interprets the same way under every language and DATEFORMAT setting.
String sqlLiteral(Object? value, {String? typeDeclaration}) {
  final type = typeDeclaration?.toLowerCase().trim();
  switch (value) {
    case null:
      return 'NULL';
    case bool():
      return value ? '1' : '0';
    case int():
      return value.toString();
    case double():
      if (value.isNaN || value.isInfinite) {
        throw ArgumentError.value(value, 'value', 'not representable in SQL');
      }
      final text = value.toString();
      // 1e+21 is a valid float literal; plain integers get no decimal point.
      return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
    case SqlDecimal():
      return value.toString();
    case Uint8List():
      final b = StringBuffer('0x');
      for (final x in value) {
        b.write(x.toRadixString(16).padLeft(2, '0').toUpperCase());
      }
      return b.toString();
    case String():
      final escaped = value.replaceAll("'", "''");
      final nonUnicode = type != null &&
          (type.startsWith('varchar') ||
              type.startsWith('char') ||
              type == 'text');
      return nonUnicode ? "'$escaped'" : "N'$escaped'";
    case SqlDate():
      return "CAST(N'$value' AS date)";
    case SqlTime():
      final scale = _scaleOf(type, 'time') ?? value.scale;
      return "CAST(N'${_time(value, scale)}' AS time($scale))";
    case SqlDateTime():
      return _dateTime(value, type);
    case DateTime():
      return _dateTime(SqlDateTime.fromDateTime(value), type);
    case SqlDateTimeOffset():
      final scale = _scaleOf(type, 'datetimeoffset') ?? value.local.time.scale;
      final o = value.offsetMinutes;
      final sign = o < 0 ? '-' : '+';
      final hh = (o.abs() ~/ 60).toString().padLeft(2, '0');
      final mm = (o.abs() % 60).toString().padLeft(2, '0');
      return "CAST(N'${value.local.date}T${_time(value.local.time, scale)}"
          "$sign$hh:$mm' AS datetimeoffset($scale))";
    default:
      throw ArgumentError.value(
          value, 'value', 'No SQL literal for ${value.runtimeType}');
  }
}

String _dateTime(SqlDateTime v, String? type) {
  if (type == 'datetime') {
    return "CAST(N'${v.date}T${_time(v.time, 3)}' AS datetime)";
  }
  if (type == 'smalldatetime') {
    return "CAST(N'${v.date}T${_time(v.time, 0)}' AS smalldatetime)";
  }
  if (type == 'date') return "CAST(N'${v.date}' AS date)";
  final scale = _scaleOf(type, 'datetime2') ?? 7;
  return "CAST(N'${v.date}T${_time(v.time, scale)}' AS datetime2($scale))";
}

/// `hh:mm:ss[.fffffff]` with exactly [scale] fractional digits.
String _time(SqlTime t, int scale) {
  String two(int v) => v.toString().padLeft(2, '0');
  final base = '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  if (scale <= 0) return base;
  final fraction = t.nanosecond.toString().padLeft(9, '0').substring(0, scale);
  return '$base.$fraction';
}

/// Scale from `datetime2(3)` style declarations of [base].
int? _scaleOf(String? type, String base) {
  if (type == null || !type.startsWith(base)) return null;
  final m = RegExp(r'\((\d)\)').firstMatch(type);
  if (m != null) return int.parse(m[1]!);
  return type == base ? 7 : null;
}
