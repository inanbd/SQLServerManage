// Shared helpers for the integration tests.
import 'dart:io';

import 'package:sqlserver_tds/sqlserver_tds.dart';

final env = Platform.environment;
final skipReason =
    (env['MSSQL_SERVER'] == null || env['MSSQL_PASSWORD'] == null)
        ? 'Set MSSQL_SERVER / MSSQL_USER / MSSQL_PASSWORD to run'
        : null;

ConnectionOptions options({String? database, String? user, String? password}) =>
    ConnectionOptions(
      server: env['MSSQL_SERVER']!,
      authentication: SqlPasswordAuthentication(
          user ?? env['MSSQL_USER'] ?? 'sa',
          password ?? env['MSSQL_PASSWORD']!),
      database: database,
      trustServerCertificate: true,
    );

Future<SqlConnection> connect([String? database]) =>
    SqlConnection.connect(options(database: database));

SqlRunner runnerOf(SqlConnection c) =>
    (sql, {parameters}) => c.query(sql, parameters: parameters);

/// Drops (if present) and creates [name].
Future<void> recreateDatabase(SqlConnection admin, String name) =>
    admin.query("IF DB_ID(N'$name') IS NOT NULL BEGIN "
        'ALTER DATABASE [$name] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; '
        'DROP DATABASE [$name]; END; CREATE DATABASE [$name];');

Future<void> dropDatabase(SqlConnection admin, String name) =>
    admin.query("IF DB_ID(N'$name') IS NOT NULL BEGIN "
        'ALTER DATABASE [$name] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; '
        'DROP DATABASE [$name]; END;');
