// Integration tests against a real SQL Server.
//
// Skipped unless MSSQL_SERVER and MSSQL_PASSWORD are set, e.g.:
//   docker compose -f tool/docker-compose.yml up -d
//   MSSQL_SERVER=localhost,1433 MSSQL_USER=sa MSSQL_PASSWORD='Dev_Passw0rd!' \
//     dart test test/integration_test.dart
@Tags(['integration'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

final _env = Platform.environment;
final _server = _env['MSSQL_SERVER'];
final _skip = (_server == null || _env['MSSQL_PASSWORD'] == null)
    ? 'Set MSSQL_SERVER / MSSQL_USER / MSSQL_PASSWORD to run'
    : null;

ConnectionOptions _options({EncryptMode encrypt = EncryptMode.mandatory}) =>
    ConnectionOptions(
      server: _server ?? 'localhost',
      authentication: SqlPasswordAuthentication(
          _env['MSSQL_USER'] ?? 'sa', _env['MSSQL_PASSWORD'] ?? ''),
      encrypt: encrypt,
      trustServerCertificate: true,
    );

void main() {
  late SqlConnection conn;

  setUp(() async {
    if (_skip != null) return;
    conn = await SqlConnection.connect(_options());
  });

  tearDown(() async {
    if (_skip != null) return;
    await conn.close();
  });

  test('logs in with TLS and reports server info', () async {
    expect(conn.serverInfo.productName, 'Microsoft SQL Server');
    expect(conn.serverInfo.majorVersion, greaterThanOrEqualTo(13));
    expect(conn.serverInfo.encrypted, isTrue);
    expect(conn.database, 'master');
    final spid = await conn.query('SELECT @@SPID');
    expect(spid.scalar, conn.serverInfo.spid);
  }, skip: _skip);

  test('login-only encryption (Encrypt=Optional)', () async {
    final c =
        await SqlConnection.connect(_options(encrypt: EncryptMode.optional));
    addTearDown(c.close);
    final r = await c.query(
        'SELECT encrypt_option FROM sys.dm_exec_connections WHERE session_id = @@SPID');
    expect(r.scalar, 'FALSE');
    expect((await c.query('SELECT 42')).scalar, 42);
  }, skip: _skip);

  test('bad password raises error 18456', () async {
    final bad = ConnectionOptions(
      server: _server ?? '',
      authentication: const SqlPasswordAuthentication('sa', 'wrong'),
      trustServerCertificate: true,
    );
    await expectLater(
      SqlConnection.connect(bad),
      throwsA(
          isA<SqlServerException>().having((e) => e.number, 'number', 18456)),
    );
  }, skip: _skip);

  test('decodes every common data type', () async {
    final r = await conn.query('''
SELECT
  CAST(255 AS tinyint) AS ti, CAST(-32768 AS smallint) AS si,
  CAST(-2147483648 AS int) AS i, CAST(9223372036854775807 AS bigint) AS bi,
  CAST(1 AS bit) AS b, CAST(1.5 AS real) AS r, CAST(-2.25 AS float) AS f,
  CAST(-123456789.1234 AS money) AS m, CAST(214748.3647 AS smallmoney) AS sm,
  CAST(-12345.678901 AS decimal(18,6)) AS dec, CAST(12345678901234567890123456789012345678 AS numeric(38,0)) AS num,
  CAST('2024-02-29' AS date) AS d, CAST('23:59:59.1234567' AS time(7)) AS t,
  CAST('1753-01-01 00:00:00.003' AS datetime) AS dt, CAST('2079-06-06 23:59' AS smalldatetime) AS sdt,
  CAST('9999-12-31 23:59:59.9999999' AS datetime2(7)) AS dt2,
  CAST('2024-01-02 03:04:05.12 +05:30' AS datetimeoffset(2)) AS dto,
  CAST('6F9619FF-8B86-D011-B42D-00C04FC964FF' AS uniqueidentifier) AS g,
  CAST('abc' AS char(5)) AS c, CAST('caf' + CHAR(233) AS varchar(10)) AS vc,
  N'Ünïcødé ✓' AS nv, CAST(N'x' AS nchar(3)) AS nc,
  CAST(0xDEADBEEF AS varbinary(10)) AS vb, CAST(0x01 AS binary(2)) AS bin,
  CAST(REPLICATE(CAST(N'ab' AS nvarchar(max)), 5000) AS nvarchar(max)) AS nmax,
  CAST(REPLICATE(CAST('z' AS varchar(max)), 10000) AS varchar(max)) AS vmax,
  CAST(0x0102 AS varbinary(max)) AS vbmax,
  CAST('<a b="1"/>' AS xml) AS x,
  CAST(42 AS sql_variant) AS var1, CAST(N'hi' AS sql_variant) AS var2,
  CAST(NULL AS int) AS n1, CAST(NULL AS nvarchar(max)) AS n2,
  CAST(NULL AS datetime2) AS n3, CAST(NULL AS decimal(5,2)) AS n4
''');
    final row = r.first.maps.single;
    expect(row['ti'], 255);
    expect(row['si'], -32768);
    expect(row['i'], -2147483648);
    expect(row['bi'], 9223372036854775807);
    expect(row['b'], true);
    expect(row['r'], 1.5);
    expect(row['f'], -2.25);
    expect(row['m'].toString(), '-123456789.1234');
    expect(row['sm'].toString(), '214748.3647');
    expect(row['dec'].toString(), '-12345.678901');
    expect(row['num'].toString(), '12345678901234567890123456789012345678');
    expect(row['d'].toString(), '2024-02-29');
    expect(row['t'].toString(), '23:59:59.1234567');
    expect(row['dt'].toString(), '1753-01-01 00:00:00.003');
    expect(row['sdt'].toString(), '2079-06-06 23:59:00');
    expect(row['dt2'].toString(), '9999-12-31 23:59:59.9999999');
    expect(row['dto'].toString(), '2024-01-02 03:04:05.12 +05:30');
    expect(row['g'], '6F9619FF-8B86-D011-B42D-00C04FC964FF');
    expect(row['c'], 'abc  ');
    expect(row['vc'], 'café');
    expect(row['nv'], 'Ünïcødé ✓');
    expect(row['nc'], 'x  ');
    expect(row['vb'], Uint8List.fromList([0xDE, 0xAD, 0xBE, 0xEF]));
    expect(row['bin'], Uint8List.fromList([0x01, 0x00]));
    expect(row['nmax'], 'ab' * 5000);
    expect(row['vmax'], 'z' * 10000);
    expect(row['vbmax'], Uint8List.fromList([1, 2]));
    expect(row['x'], '<a b="1"/>');
    expect(row['var1'], 42);
    expect(row['var2'], 'hi');
    expect(row['n1'], isNull);
    expect(row['n2'], isNull);
    expect(row['n3'], isNull);
    expect(row['n4'], isNull);

    final types = {for (final c in r.first.columns) c.name: c.typeName};
    expect(types['dec'], 'decimal(18,6)');
    expect(types['nmax'], 'nvarchar(max)');
    expect(types['vc'], 'varchar(10)');
    expect(types['nc'], 'nchar(3)');
    expect(types['dt2'], 'datetime2(7)');
    expect(types['g'], 'uniqueidentifier');
  }, skip: _skip);

  test('multiple result sets, row counts, PRINT and errors', () async {
    final r = await conn.query('''
CREATE TABLE #t (id int IDENTITY PRIMARY KEY, name nvarchar(20) NULL);
INSERT #t (name) VALUES (N'a'), (N'b'), (NULL);
SELECT * FROM #t ORDER BY id;
PRINT 'hello';
SELECT COUNT(*) AS c FROM #t;
SELECT 1/0 AS boom;
SELECT 'after error' AS still;
''', throwOnError: false);
    expect(r.resultSets.length, 4);
    expect(r.resultSets[0].rows.length, 3);
    expect(r.resultSets[0].rows[2][1], isNull);
    expect(r.resultSets[0].columns[0].isIdentity, isTrue);
    expect(r.resultSets[1].rows.single.single, 3);
    expect(r.resultSets[3].rows.single.single, 'after error');
    expect(r.rowCounts, containsAllInOrder([3, 3, 1]));
    expect(r.messages.where((m) => !m.isError).map((m) => m.message),
        contains('hello'));
    final err = r.errors.single;
    expect(err.number, 8134); // divide by zero
    expect(err.lineNumber, 6);
    expect(err.format(), startsWith('Msg 8134, Level 16, State 1, Line 6'));
  }, skip: _skip);

  test('query() throws SqlServerException on syntax errors', () async {
    await expectLater(conn.query('SELECT FROM WHERE'),
        throwsA(isA<SqlServerException>().having((e) => e.number, 'n', 156)));
    // The connection stays usable.
    expect((await conn.query('SELECT 7')).scalar, 7);
  }, skip: _skip);

  test('USE changes database and transactions are tracked', () async {
    final events = await conn.execute('USE tempdb').toList();
    expect(events.whereType<DatabaseChanged>().single.database, 'tempdb');
    expect(conn.database, 'tempdb');

    await conn.query('BEGIN TRANSACTION');
    expect(conn.inTransaction, isTrue);
    await conn.query('CREATE TABLE #x (a int); INSERT #x VALUES (1);');
    expect((await conn.query('SELECT @@TRANCOUNT')).scalar, 1);
    await conn.query('ROLLBACK');
    expect(conn.inTransaction, isFalse);
  }, skip: _skip);

  test('streams a large result set', () async {
    var rows = 0;
    var sets = 0;
    await for (final e in conn.execute('''
SELECT TOP (200000) a.object_id, a.name, CAST(a.object_id AS nvarchar(30)) AS s
FROM sys.all_objects a CROSS JOIN sys.all_objects b''')) {
      if (e is ResultSetStarted) sets++;
      if (e is RowsReceived) rows += e.rows.length;
    }
    expect(sets, 1);
    expect(rows, 200000);
  }, skip: _skip);

  test('cancel stops a running batch and the session stays usable', () async {
    final events = <QueryEvent>[];
    final sub =
        conn.execute("WAITFOR DELAY '00:00:30'; SELECT 1").listen(events.add);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(conn.isBusy, isTrue);
    final sw = Stopwatch()..start();
    await conn.cancel();
    await sub.asFuture<void>();
    expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    expect(events.last, isA<QueryCancelled>());
    expect((await conn.query('SELECT 5')).scalar, 5);
  }, skip: _skip);

  test('cancelling the subscription cancels the batch', () async {
    final first = Completer<void>();
    late StreamSubscription<QueryEvent> sub;
    sub = conn.execute('''
SELECT TOP (1000000) a.name FROM sys.all_objects a
CROSS JOIN sys.all_objects b CROSS JOIN sys.all_objects c''').listen((e) {
      if (e is RowsReceived && !first.isCompleted) first.complete();
    });
    await first.future;
    await sub.cancel();
    expect(conn.isBusy, isFalse);
    expect((await conn.query("SELECT N'ok'")).scalar, 'ok');
  }, skip: _skip);

  test('queued requests run in order', () async {
    final results = await Future.wait([
      for (var i = 0; i < 5; i++) conn.query('SELECT $i'),
    ]);
    expect([for (final r in results) r.scalar], [0, 1, 2, 3, 4]);
  }, skip: _skip);

  test('return status of a stored procedure', () async {
    await conn.query('''
CREATE OR ALTER PROCEDURE #p AS BEGIN SELECT 1 AS x; RETURN 3; END''');
    final r = await conn.query('EXEC #p');
    expect(r.returnStatus, 3);
    expect(r.scalar, 1);
  }, skip: _skip);

  test('TLS framing holds for random batch sizes and cancels', () async {
    // Exercises TLS record alignment: every size, every ring position.
    var seed = 42;
    int next(int max) =>
        (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % max;
    for (var i = 0; i < 150; i++) {
      final n = i % 10 == 0 ? next(40000) : next(3000);
      final r = await conn.query("SELECT LEN(N'${'y' * n}') AS n, $i AS i");
      expect(r.first.rows.single, [n, i]);
      if (i % 25 == 0) {
        final sub = conn.execute("WAITFOR DELAY '00:00:05'").listen((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await conn.cancel();
        await sub.asFuture<void>();
      }
    }
  }, skip: _skip);

  test('severity 20 error closes the connection', () async {
    await expectLater(
      conn.query("RAISERROR('fatal', 20, 1) WITH LOG"),
      throwsA(isA<SqlServerDriverException>()),
    );
    await conn.done.timeout(const Duration(seconds: 5));
    expect(conn.isOpen, isFalse);
  }, skip: _skip);
}
