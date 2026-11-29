# SQLServerManage app

The Flutter client: an SSMS-style workspace with a connect dialog, Object
Explorer, tabbed T-SQL query windows and a results grid. All database access
goes through the pure-Dart driver in [`../packages/sqlserver_tds`](../packages/sqlserver_tds),
so there is no ODBC, native driver or companion service to install.

Targets: Windows, macOS, Linux, Android, iOS. Web is deferred because browsers
can't open raw TCP sockets.

## Running

```bash
cd app
flutter pub get
flutter run -d linux     # or: -d windows, -d macos, or a phone/emulator id
```

Linux desktop builds need the GTK toolchain (`clang cmake ninja-build
pkg-config libgtk-3-dev`).

To try it against a throwaway server:

```bash
docker run -d --name mssql -e ACCEPT_EULA=Y -e 'MSSQL_SA_PASSWORD=Dev_Passw0rd!' \
  -p 1433:1433 mcr.microsoft.com/mssql/server:2022-latest
```

Then connect to `localhost,1433` as `sa` with **Trust server certificate**
checked (the container uses a self-signed certificate).

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Execute (selection or whole script) | F5, Ctrl+Enter, Ctrl+E |
| Cancel executing query | Alt+Break |
| New query | Ctrl+N |
| Copy grid selection / with headers | Ctrl+C / Ctrl+Shift+C |
| Find in editor | Ctrl+F |

## Layout

```
lib/
  main.dart                  ProviderScope + app
  src/app/                   MaterialApp
  src/theme/                 Material 3 light/dark themes, monospace stack
  src/data/                  DatabaseSession / SessionFactory (driver adapter) + providers
  src/connection/            Connect dialog, ConnectionProfile, recent connections
  src/workspace/             Workspace state (servers, query tabs) — Riverpod
  src/object_explorer/       Tree controller, catalog loader, scripting, panel
  src/query/                 Query tab controller, T-SQL editor, tab view
  src/results/               Results grid, Messages tab, value formatting
  src/shell/                 Main window, toolbar, document tabs, status bar
  src/widgets/               Split view
```

The UI never talks to `SqlConnection` directly: it uses `DatabaseSession`,
opened through `sessionFactoryProvider`. Widget tests override that provider
with an in-memory fake (`test/support/fake_session.dart`), so they don't need
a server.

## Tests

```bash
flutter analyze
flutter test
```

`test/live_server_test.dart` runs the Object Explorer, scripting and query
code against a real server and is skipped unless `MSSQL_TEST_SERVER` is set:

```bash
MSSQL_TEST_SERVER=localhost,1433 MSSQL_TEST_USER=sa \
MSSQL_TEST_PASSWORD='Dev_Passw0rd!' flutter test test/live_server_test.dart
```

`MSSQL_TEST_ENCRYPT` can be set to `optional`, `mandatory` (the default) or
`strict`.
