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

Linux desktop builds need the GTK toolchain and libsecret (`clang cmake
ninja-build pkg-config libgtk-3-dev libsecret-1-dev`); at runtime a Secret
Service provider (GNOME Keyring, KWallet) stores remembered passwords.

To try it against a throwaway server:

```bash
docker run -d --name mssql -e ACCEPT_EULA=Y -e 'MSSQL_SA_PASSWORD=Dev_Passw0rd!' \
  -p 1433:1433 mcr.microsoft.com/mssql/server:2022-latest
```

Then connect to `localhost,1433` as `sa` with **Trust server certificate**
checked (the container uses a self-signed certificate).

## Authentication

| Method | Platforms | Notes |
| --- | --- | --- |
| SQL Server Authentication | all | Login and password. |
| Microsoft Entra ID – Interactive | Windows, macOS, Linux | Opens the system browser and receives the redirect on `http://localhost:<port>` (authorization code + PKCE). |
| Microsoft Entra ID – Device code | all | Shows a code and `microsoft.com/devicelogin`, which you can open on any device; copy and cancel buttons are provided. |
| Microsoft Entra ID – Service principal | all | Application (client) ID, tenant and client secret. |
| Microsoft Entra ID – Access token | all | Paste a token for `https://database.windows.net/`. |
| Windows Authentication (NTLM) | all | `DOMAIN\user` (or `user@domain`) and password; NTLMv2 in the driver. |
| Windows Authentication (integrated) | Windows only | The current Windows user, through SSPI. |

The interactive and device code flows have an **Advanced** section for the
tenant (default `organizations`) and the client ID. The default client ID is
`2fd908ad-0664-4344-b9be-cd3e8b574c38`, the public client that
Microsoft.Data.SqlClient uses. Organisations can register their own public
client app (redirect URI `http://localhost`, delegated permission
*Azure SQL Database → user_impersonation*) and enter its ID here. Token
acquisition lives in [`../packages/sqlserver_entra`](../packages/sqlserver_entra).

After signing in, the account name appears in the Object Explorer and the
status bar. It is also saved with the profile, so the next connection
signs in silently with the cached refresh token until Entra ID requires
signing in again. Each new query tab gets a fresh access token through the
same cache.

### What is stored where

- **Shared preferences** (plain): recent connections and Registered
  Servers. This covers server, auth method, user name, database, encryption
  options, tenant and client ID, and a "remember" flag. Never secrets.
- **OS keychain** (via `flutter_secure_storage`): remembered passwords and
  client secrets (only when **Remember password** is checked), and Entra
  token-cache entries (access and refresh tokens).
  - macOS/iOS: Keychain. On macOS the legacy keychain is used, so no
    keychain-sharing entitlement or provisioning profile is needed.
  - Android: Keystore-backed encrypted storage.
  - Windows: Credential Manager / DPAPI.
  - Linux: Secret Service through libsecret.
- If the keychain is missing or locked, connecting still works. You get a
  "Password not remembered" message, and Entra tokens are cached in
  memory for the session only.

## Registered Servers

The left panel has two tabs: **Object Explorer** and **Registered
Servers**. Registered Servers keeps saved connections in groups. You can:
- create, rename or delete groups;
- register a server, from the panel or from an Object Explorer server
  node's **Register…** command;
- edit a registration (**Properties…**), move it between groups, or
  delete it (its remembered secret is deleted too).

Double-clicking a registration connects straight away when nothing needs
typing (a remembered secret, a cached Entra sign-in, or integrated auth).
Otherwise it opens the Connect dialog, prefilled. The data is stored as
versioned JSON (`registered_servers_v1`).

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
  src/auth/                  Entra sign-in service + keychain-backed token cache
  src/connection/            Connect dialog, ConnectionProfile, ConnectionService, recents
  src/platform/              HostPlatform (which auth methods a platform offers)
  src/registered_servers/    Registered Servers model, store, controller, panel
  src/security/              SecretStore (OS keychain) + in-memory fake
  src/workspace/             Workspace state (servers, query tabs) — Riverpod
  src/object_explorer/       Tree controller, catalog loader, scripting, panel
  src/query/                 Query tab controller, T-SQL editor, tab view
  src/results/               Results grid, Messages tab, value formatting
  src/shell/                 Main window, sidebar tabs, toolbar, document tabs, status bar
  src/widgets/               Split view
```

The UI never talks to `SqlConnection` directly: it uses `DatabaseSession`,
opened through `sessionFactoryProvider`. Widget tests override that provider
with an in-memory fake (`test/support/fake_session.dart`), so they don't need
a server. The keychain, Registered Servers store, Entra authenticator
(`test/support/fake_entra.dart`), browser launcher and host platform are
faked the same way, so no test opens a browser or reaches the network.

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
