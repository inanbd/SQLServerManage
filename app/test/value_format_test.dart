import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlserver_manage/src/results/result_models.dart';
import 'package:sqlserver_manage/src/results/value_format.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

void main() {
  group('ValueFormat', () {
    test('formats values like the SSMS grid', () {
      expect(ValueFormat.cell(null), 'NULL');
      expect(ValueFormat.cell(true), '1');
      expect(ValueFormat.cell(false), '0');
      expect(ValueFormat.cell(42), '42');
      expect(ValueFormat.cell(1.0), '1');
      expect(ValueFormat.cell(0.1), '0.1');
      expect(ValueFormat.cell(1e21), '1E+21');
      expect(ValueFormat.cell(Uint8List.fromList([0, 0xAB, 0x10])), '0x00AB10');
      expect(ValueFormat.cell(SqlDecimal.parse('-12.50')), '-12.50');
      expect(ValueFormat.cell('a\r\nb\tc'), 'a  b c');
    });

    test('copy keeps line breaks and full binary', () {
      expect(ValueFormat.copy('a\nb'), 'a\nb');
      final big = Uint8List(2000);
      expect(ValueFormat.copy(big).length, 2 + 4000);
      expect(ValueFormat.cell(big), endsWith('…'));
    });
  });

  group('ResultSetBuffer', () {
    test('caps stored rows but counts all of them', () {
      final buffer = ResultSetBuffer(const [], rowLimit: 3);
      buffer.addRows([
        [1],
        [2],
      ]);
      buffer.addRows([
        [3],
        [4],
        [5],
      ]);
      expect(buffer.rows, hasLength(3));
      expect(buffer.totalRows, 5);
      expect(buffer.truncated, isTrue);
    });
  });

  test('SSMS message helpers', () {
    expect(rowsAffectedText(1), '(1 row affected)');
    expect(rowsAffectedText(0), '(0 rows affected)');
    expect(
      formatElapsed(const Duration(hours: 1, minutes: 2, seconds: 3)),
      '01:02:03',
    );
    expect(
      completionTimeText(DateTime(2026, 11, 29, 18, 30, 12, 123, 456)),
      startsWith('Completion time: 2026-11-29T18:30:12.1234560'),
    );
  });
}
