// Connects to a server and runs a query.
//
//   MSSQL_SERVER=localhost,1433 MSSQL_USER=sa MSSQL_PASSWORD=... \
//     dart run example/example.dart "SELECT @@VERSION"
import 'dart:io';

import 'package:sqlserver_tds/sqlserver_tds.dart';

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  final encrypt =
      EncryptMode.values.byName(env['MSSQL_ENCRYPT'] ?? 'mandatory');
  final conn = await SqlConnection.connect(ConnectionOptions(
    server: env['MSSQL_SERVER'] ?? 'localhost',
    authentication: SqlPasswordAuthentication(
        env['MSSQL_USER'] ?? 'sa', env['MSSQL_PASSWORD'] ?? ''),
    encrypt: encrypt,
    trustServerCertificate: true,
  ));
  final info = conn.serverInfo;
  print('Connected: ${info.productName} ${info.version}, spid ${info.spid}, '
      'db ${conn.database}, encrypted ${info.encrypted}');
  final sql = args.isEmpty ? 'SELECT @@VERSION AS version' : args.join(' ');
  final result = await conn.query(sql, throwOnError: false);
  for (final set in result.resultSets) {
    print(set.columns.map((c) => '${c.name} ${c.typeName}').join(' | '));
    for (final row in set.rows) {
      print(row.join(' | '));
    }
  }
  for (final m in result.messages) {
    print(m.format());
  }
  await conn.close();
}
