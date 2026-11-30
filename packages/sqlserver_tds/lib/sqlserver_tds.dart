/// Pure-Dart Microsoft SQL Server client (TDS 7.4 / 8.0).
///
/// ```dart
/// final conn = await SqlConnection.connect(ConnectionOptions(
///   server: 'localhost,1433',
///   authentication: SqlPasswordAuthentication('sa', 'secret'),
///   trustServerCertificate: true,
/// ));
/// final result = await conn.query('SELECT name FROM sys.databases');
/// for (final row in result.first.rows) print(row[0]);
/// await conn.close();
/// ```
library;

export 'src/auth.dart';
export 'src/connection.dart' show SqlConnection, ServerInfo;
export 'src/exceptions.dart';
export 'src/options.dart';
export 'src/results.dart';
export 'src/runner.dart';
export 'src/server_name.dart' show ServerAddress;
export 'src/sql_text.dart';
export 'src/values.dart';
