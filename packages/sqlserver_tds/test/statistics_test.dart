// Client statistics (SqlConnection.lastRequestStatistics).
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
  test('counts statements, rows, packets, bytes and time', () async {
    final conn = await SqlConnection.connect(ConnectionOptions(
      server: _env['MSSQL_SERVER']!,
      authentication: SqlPasswordAuthentication(
          _env['MSSQL_USER'] ?? 'sa', _env['MSSQL_PASSWORD']!),
      trustServerCertificate: true,
    ));
    addTearDown(conn.close);
    await conn.query('''
CREATE TABLE #s (v int);
BEGIN TRAN;
INSERT #s VALUES (1), (2), (3);
UPDATE #s SET v = v + 1 WHERE v > 1;
COMMIT;
SELECT v FROM #s;
SELECT TOP (500) a.name FROM sys.all_objects a CROSS JOIN sys.all_objects b;''');
    final s = conn.lastRequestStatistics!;
    expect(s.selectStatements, 2);
    expect(s.rowsReturned, 503);
    expect(s.dmlStatements, 2);
    expect(s.rowsAffected, 5);
    expect(s.transactions, 1);
    expect(s.serverRoundtrips, 1);
    expect(s.packetsSent, greaterThanOrEqualTo(1));
    expect(s.packetsReceived, greaterThanOrEqualTo(1));
    expect(s.bytesSent, greaterThan(100));
    expect(s.bytesReceived, greaterThan(5000));
    expect(
        s.totalExecutionTime, greaterThanOrEqualTo(s.waitTimeOnServerReplies));
    expect(s.clientProcessingTime, greaterThanOrEqualTo(Duration.zero));

    await conn.query('SELECT 1');
    expect(conn.lastRequestStatistics!.rowsReturned, 1);
  }, skip: _skip);
}
