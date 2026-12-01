# QueryKite

QueryKite is a Flutter take on SQL Server Management Studio: one app for
Windows, macOS, Linux, Android and iOS. It talks to SQL Server through **a
pure-Dart TDS driver**, so there are no ODBC drivers, native libraries or
companion services to install.

| Part | Path | Status |
|---|---|---|
| TDS driver | [`packages/sqlserver_tds`](packages/sqlserver_tds) | SQL, Entra token, NTLM and Windows integrated logins; TLS; parameters; all common types incl. CJK code pages; streaming, cancel |
| Entra ID sign-in | [`packages/sqlserver_entra`](packages/sqlserver_entra) | Interactive (PKCE), device code, service principal, refresh tokens |
| T-SQL language services | [`packages/tsql_language`](packages/tsql_language) | Lexer, IntelliSense engine, formatter, SQLCMD preprocessor, showplan parser |
| Scripting | [`packages/sqlserver_scripting`](packages/sqlserver_scripting) | Script As, Table Designer change scripts, row-edit DML, Generate Scripts, data scripting |
| Administration | [`packages/sqlserver_admin`](packages/sqlserver_admin) | Backup and restore planning, logins/users/roles/permissions, Activity Monitor, SQL Agent, Query Store, Extended Events |
| Flutter app | [`app/`](app) | Every auth mode, keychain storage, Registered Servers, Object Explorer, T-SQL editor with IntelliSense, results grid/text/file, graphical execution plans, client statistics, query options, SQLCMD mode, Edit Top 200 Rows, Table Designer, Script As, Generate Scripts, backup/restore, security, Activity Monitor, Agent jobs, Query Store, Extended Events |

- [Architecture](docs/ARCHITECTURE.md)
- [Roadmap and decisions](docs/ROADMAP.md)

## Install on Android

Download the APK from the [latest release](https://github.com/inanbd/SQLServerManage/releases/latest),
open it on the phone and allow installing from that source when Android asks.

## Development

Start a local SQL Server 2022 (Docker):

```bash
docker compose -f tool/docker-compose.yml up -d
```

Run the driver tests:

```bash
cd packages/sqlserver_tds
dart test test/unit_test.dart
MSSQL_SERVER=localhost,1433 MSSQL_USER=sa MSSQL_PASSWORD='Dev_Passw0rd!' dart test
```

Run the app (desktop):

```bash
cd app
flutter run -d linux   # or windows / macos, or a device id
```

Connect to `localhost,1433` as `sa` / `Dev_Passw0rd!` with **Trust server
certificate** checked.

## Contributors

See [AUTHORS](AUTHORS). Created by **inanbd**.

SQL Server is a trademark of Microsoft. QueryKite is an independent project,
not affiliated with or endorsed by Microsoft.
