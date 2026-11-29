# sqlserver_tds

A pure-Dart client for Microsoft SQL Server. It speaks TDS 7.4 and 8.0
directly over TCP, with no ODBC, native libraries or companion service. It
runs anywhere `dart:io` runs: Windows, macOS, Linux, Android and iOS.

```dart
import 'package:sqlserver_tds/sqlserver_tds.dart';

final conn = await SqlConnection.connect(ConnectionOptions(
  server: r'localhost,1433',            // also host\instance, tcp:host,port
  authentication: SqlPasswordAuthentication('sa', 'Dev_Passw0rd!'),
  database: 'master',
  encrypt: EncryptMode.mandatory,        // optional | mandatory | strict
  trustServerCertificate: true,          // dev servers with self-signed certs
));

// Collect everything:
final result = await conn.query('SELECT name, create_date FROM sys.databases');
for (final row in result.first.maps) {
  print('${row['name']}  ${row['create_date']}');
}

// Or stream it, SSMS-style:
await for (final event in conn.execute(script)) {
  switch (event) {
    case ResultSetStarted(:final columns): ...
    case RowsReceived(:final rows): ...
    case MessageReceived(:final message): print(message.format());
    case StatementCompleted(:final rowCount?): print('($rowCount rows affected)');
    default:
  }
}

await conn.cancel(); // stops a running batch (ATTENTION)
await conn.close();
```

## Features

- Login: SQL Server authentication, Entra ID access tokens
  (`EntraTokenAuthentication`). NTLM and integrated authentication are planned.
- Encryption: login-only, full TLS (TDS 7.4), TDS 8.0 strict.
- Named instances through SQL Browser; Azure SQL gateway redirects.
- Multiple result sets, messages with line numbers, row counts, return
  status, `USE` and transaction tracking.
- Types: integers, `bit`, `real`/`float`, `decimal`/`numeric`/`money` (exact,
  as `SqlDecimal`), `date`/`time`/`datetime`/`datetime2`/`smalldatetime`/
  `datetimeoffset` (exact, as `SqlDate`/`SqlTime`/`SqlDateTime`/
  `SqlDateTimeOffset`), `uniqueidentifier`, `char`/`varchar` (decoded by
  collation code page, including UTF-8 collations), `nchar`/`nvarchar`,
  `binary`/`varbinary`, `max` types, `text`/`ntext`/`image`, `xml`,
  `sql_variant`, and CLR types as raw bytes.
- Streaming with backpressure, cancellation, and a request queue (one
  request at a time per connection; no MARS).
- `splitBatches()` splits scripts on `GO` the way SSMS does.

## Tests

```bash
dart test test/unit_test.dart
```

Integration tests need a server. Start one with
`docker compose -f ../../tool/docker-compose.yml up -d`, then run:

```bash
MSSQL_SERVER=localhost,1433 MSSQL_USER=sa MSSQL_PASSWORD='Dev_Passw0rd!' dart test
```
