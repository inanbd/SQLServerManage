import 'dart:typed_data';

/// Formats driver values the way SSMS's results grid shows them.
///
/// The driver's value classes (`SqlDecimal`, `SqlDate`, `SqlDateTime`, ...)
/// already render SSMS-style from `toString()`, so only the Dart built-ins
/// need special handling here.
abstract final class ValueFormat {
  /// Longest binary value rendered in full before truncation (in bytes).
  static const int maxBinaryBytes = 1024;

  /// Longest text rendered in a grid cell (SSMS caps non-XML at 65535).
  static const int maxCellChars = 65535;

  /// Text shown in a grid cell. `null` becomes `NULL`.
  static String cell(Object? value) {
    final text = raw(value, maxBinaryBytes: maxBinaryBytes);
    final clipped = text.length > maxCellChars
        ? text.substring(0, maxCellChars)
        : text;
    // The grid is single-line: show control whitespace as spaces.
    return clipped.replaceAll(_lineBreaks, ' ');
  }

  /// Text used when copying a value to the clipboard (no truncation of
  /// strings, line breaks preserved).
  static String copy(Object? value) => raw(value);

  static String raw(Object? value, {int? maxBinaryBytes}) {
    return switch (value) {
      null => 'NULL',
      String s => s,
      bool b => b ? '1' : '0',
      int i => i.toString(),
      double d => formatDouble(d),
      Uint8List bytes => hex(bytes, maxBytes: maxBinaryBytes),
      List<int> bytes => hex(
        Uint8List.fromList(bytes),
        maxBytes: maxBinaryBytes,
      ),
      DateTime dt => dt.toIso8601String().replaceFirst('T', ' '),
      _ => value.toString(),
    };
  }

  static String formatDouble(double d) {
    if (d.isNaN) return 'NaN';
    if (d.isInfinite) return d.isNegative ? '-Infinity' : 'Infinity';
    if (d == d.truncateToDouble() && d.abs() < 1e15) {
      return d.toInt().toString();
    }
    return d.toString().replaceFirst('e', 'E');
  }

  static String hex(Uint8List bytes, {int? maxBytes}) {
    final take = maxBytes == null || bytes.length <= maxBytes
        ? bytes.length
        : maxBytes;
    final b = StringBuffer('0x');
    for (var i = 0; i < take; i++) {
      b.write(_hexDigits[bytes[i] >> 4]);
      b.write(_hexDigits[bytes[i] & 0x0F]);
    }
    if (take < bytes.length) b.write('…');
    return b.toString();
  }

  static const _hexDigits = '0123456789ABCDEF';
  static final _lineBreaks = RegExp(r'[\r\n\t]');
}
