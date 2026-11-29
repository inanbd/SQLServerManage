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

// Parameters run through sp_executesql (no string concatenation):
final orders = await conn.query(
  'SELECT * FROM dbo.Orders WHERE CustomerId = @id AND OrderDate >= @from',
  parameters: {'id': 42, 'from': const SqlDate(2024, 1, 1)},
);

await conn.cancel(); // stops a running batch (ATTENTION)
await conn.close();
```

## Features

- Login:
  - SQL Server authentication (`SqlPasswordAuthentication`)
  - Microsoft Entra ID access tokens (`EntraTokenAuthentication`); token
    acquisition lives in `packages/sqlserver_entra`
  - Windows authentication with explicit credentials (`NtlmAuthentication`):
    pure-Dart NTLMv2 with MIC, target SPN and TLS channel binding (Extended
    Protection), from any OS
  - Windows integrated authentication (`WindowsIntegratedAuthentication`):
    SSPI "Negotiate" (Kerberos, falling back to NTLM) through `dart:ffi`,
    Windows only
- Encryption: login-only, full TLS (TDS 7.4), TDS 8.0 strict.
- Named instances through SQL Browser; Azure SQL gateway redirects.
- Multiple result sets, messages with line numbers, row counts, return
  status, `USE` and transaction tracking.
- Parameterized queries through `sp_executesql`, with types inferred from
  Dart values (`int`, `double`, `bool`, `String`, `Uint8List`, `DateTime`,
  `SqlDecimal`, `SqlDate`, `SqlTime`, `SqlDateTime`, `SqlDateTimeOffset`,
  `null`).
- Types: integers, `bit`, `real`/`float`, `decimal`/`numeric`/`money` (exact,
  as `SqlDecimal`), `date`/`time`/`datetime`/`datetime2`/`smalldatetime`/
  `datetimeoffset` (exact, as `SqlDate`/`SqlTime`/`SqlDateTime`/
  `SqlDateTimeOffset`), `uniqueidentifier`, `char`/`varchar` (decoded by
  collation code page: Windows/OEM single-byte pages, Japanese 932,
  Chinese 936/950, Korean 949 and UTF-8 collations), `nchar`/`nvarchar`,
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

NTLM is additionally cross-checked against an independent implementation
(pyspnego) when `PYSPNEGO_PYTHON` points to a Python that has it:

```bash
python3 -m venv .venv && .venv/bin/pip install pyspnego
PYSPNEGO_PYTHON=.venv/bin/python dart test test/ntlm_interop_test.dart test/sspi_login_test.dart
```
