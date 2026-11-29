# SQLServerManage

A Flutter take on SQL Server Management Studio: one app for Windows, macOS,
Linux, Android and iOS. It talks to SQL Server through **a pure-Dart TDS
driver**, so there are no ODBC drivers, native libraries or companion services
to install.

| Part | Path | Status |
|---|---|---|
| TDS driver | [`packages/sqlserver_tds`](packages/sqlserver_tds) | Usable: SQL and Entra token login, TLS, all common types, streaming, cancel |
| Flutter app | [`app/`](app) | Vertical slice: connect dialog, Object Explorer, tabbed T-SQL editor, results grid and messages |

- [Architecture](docs/ARCHITECTURE.md)
- [Roadmap and decisions](docs/ROADMAP.md)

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
