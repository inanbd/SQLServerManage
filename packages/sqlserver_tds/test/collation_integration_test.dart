// varchar data in double-byte collations, decoded by code page.
// Skipped unless MSSQL_SERVER and MSSQL_PASSWORD are set.
@Tags(['integration'])
library;

import 'dart:io';

import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

final _env = Platform.environment;
final _skip = (_env['MSSQL_SERVER'] == null || _env['MSSQL_PASSWORD'] == null)
    ? 'Set MSSQL_SERVER / MSSQL_USER / MSSQL_PASSWORD to run'
    : null;

void main() {
  test('varchar columns in CJK, Cyrillic and UTF-8 collations', () async {
    final conn = await SqlConnection.connect(ConnectionOptions(
      server: _env['MSSQL_SERVER']!,
      authentication: SqlPasswordAuthentication(
          _env['MSSQL_USER'] ?? 'sa', _env['MSSQL_PASSWORD']!),
      trustServerCertificate: true,
    ));
    addTearDown(conn.close);
    const samples = {
      'Japanese_CI_AS': '日本語ｱ テスト',
      'Chinese_PRC_CI_AS': '中文简体测试',
      'Korean_Wansung_CI_AS': '한국어 테스트',
      'Chinese_Taiwan_Stroke_CI_AS': '繁體中文測試',
      'Cyrillic_General_CI_AS': 'Привет',
      'Latin1_General_100_CI_AS_SC_UTF8': 'naïve ✓ 😀',
    };
    for (final entry in samples.entries) {
      final r = await conn.query(
          'SELECT CAST(@v COLLATE ${entry.key} AS varchar(100)) '
          'COLLATE ${entry.key} AS v',
          parameters: {'v': entry.value});
      expect(r.scalar, entry.value, reason: entry.key);
    }
  }, skip: _skip);
}
