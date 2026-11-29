// Integration tests for parameterized queries (sp_executesql).
// Skipped unless MSSQL_SERVER and MSSQL_PASSWORD are set.
@Tags(['integration'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

final _env = Platform.environment;
final _skip = (_env['MSSQL_SERVER'] == null || _env['MSSQL_PASSWORD'] == null)
    ? 'Set MSSQL_SERVER / MSSQL_USER / MSSQL_PASSWORD to run'
    : null;

void main() {
  late SqlConnection conn;

  setUp(() async {
    if (_skip != null) return;
    conn = await SqlConnection.connect(ConnectionOptions(
      server: _env['MSSQL_SERVER']!,
      authentication: SqlPasswordAuthentication(
          _env['MSSQL_USER'] ?? 'sa', _env['MSSQL_PASSWORD']!),
      trustServerCertificate: true,
    ));
  });

  tearDown(() async {
    if (_skip != null) return;
    await conn.close();
  });

  test('every parameter type round-trips', () async {
    final params = <String, Object?>{
      'i': 42,
      'big': 9007199254740993,
      'neg': -5,
      'f': 1.25,
      'b': true,
      's': "O'Brien ✓",
      'long': 'x' * 5000,
      'bin': Uint8List.fromList([1, 2, 255]),
      'binmax': Uint8List(9000),
      'dec': SqlDecimal.parse('-1234.5678'),
      'd': const SqlDate(2024, 2, 29),
      't': const SqlTime(13, 14, 15, nanosecond: 123456700),
      'dt2': SqlDateTime(const SqlDate(1999, 12, 31),
          const SqlTime(23, 59, 59, nanosecond: 999999900)),
      'dart': DateTime(2020, 5, 6, 7, 8, 9, 10),
      'dto': SqlDateTimeOffset(
          SqlDateTime(const SqlDate(2024, 1, 1), const SqlTime(0, 30, 0)), 120),
      'nul': null,
    };
    final r = await conn.query(
        'SELECT @i AS i, @big AS big, @neg AS neg, @f AS f, @b AS b, @s AS s, '
        'LEN(@long) AS long_len, @bin AS bin, '
        'DATALENGTH(@binmax) AS binmax_len, @dec AS dec, @d AS d, @t AS t, '
        '@dt2 AS dt2, @dart AS dart, @dto AS dto, @nul AS nul, '
        "SQL_VARIANT_PROPERTY(@big, 'BaseType') AS big_type",
        parameters: params);
    final row = r.first.maps.single;
    expect(row['i'], 42);
    expect(row['big'], 9007199254740993);
    expect(row['big_type'], 'bigint');
    expect(row['neg'], -5);
    expect(row['f'], 1.25);
    expect(row['b'], true);
    expect(row['s'], "O'Brien ✓");
    expect(row['long_len'], 5000);
    expect(row['bin'], Uint8List.fromList([1, 2, 255]));
    expect(row['binmax_len'], 9000);
    expect(row['dec'].toString(), '-1234.5678');
    expect(row['d'].toString(), '2024-02-29');
    expect(row['t'].toString(), '13:14:15.1234567');
    expect(row['dt2'].toString(), '1999-12-31 23:59:59.9999999');
    expect(row['dart'].toString(), '2020-05-06 07:08:09.0100000');
    expect(row['dto'].toString(), '2024-01-01 00:30:00.0000000 +02:00');
    expect(row['nul'], isNull);
  }, skip: _skip);

  test('parameters prevent injection; DML reports row counts', () async {
    await conn.query('CREATE TABLE #p (name nvarchar(50))');
    const evil = "x'); DROP TABLE #p; --";
    final ins = await conn
        .query('INSERT #p VALUES (@name)', parameters: {'@name': evil});
    expect(ins.rowCounts, [1]);
    final sel = await conn
        .query('SELECT name FROM #p WHERE name = @n', parameters: {'n': evil});
    expect(sel.scalar, evil);
  }, skip: _skip);

  test('invalid parameters fail before anything is sent', () async {
    expect(() => conn.execute('SELECT 1', parameters: {'bad name': 1}),
        throwsArgumentError);
    expect(() => conn.execute('SELECT 1', parameters: {'x': Object()}),
        throwsArgumentError);
    expect((await conn.query('SELECT 1')).scalar, 1);
  }, skip: _skip);

  test('parameterized queries inside a transaction', () async {
    await conn.query('CREATE TABLE #t (v int)');
    await conn.query('BEGIN TRAN');
    await conn.query('INSERT #t VALUES (@v)', parameters: {'v': 7});
    expect(
        (await conn.query('SELECT COUNT(*) FROM #t WHERE v = @v',
                parameters: {'v': 7}))
            .scalar,
        1);
    await conn.query('ROLLBACK');
    expect((await conn.query('SELECT COUNT(*) FROM #t')).scalar, 0);
  }, skip: _skip);
}
