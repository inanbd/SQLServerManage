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

## Query experience

- **T-SQL highlighting** driven by `tsql_language`'s lexer (keywords,
  functions, types, `@variables`, `@@system` variables, strings, comments,
  numbers, `[bracketed]` identifiers), in light and dark palettes.
- **IntelliSense**: tables, views, columns, procedures, functions, schemas,
  databases, aliases and variables, ranked for the cursor's context. It pops
  up while typing (after a letter, `.`, `@` or `[`) and on Ctrl+Space. Up/Down
  move, Enter/Tab accept, Esc dismisses. Metadata loads lazily per server and
  database, on the tab's own session, and never blocks typing. It refreshes
  after `USE` and on *Refresh IntelliSense Cache*.
- **Editor commands**: find/replace, go to line, comment/uncomment, format
  (whitespace and keyword case only), upper/lower case.
- **Files**: open/save `.sql` files; tab titles show `*` for unsaved
  changes; the app asks before closing a dirty tab or quitting.
- **Results to Grid / Text / File**. Text mode sizes columns by their types,
  as SSMS does. File mode writes `.rpt` (text) or `.csv` while rows stream.
  The grid context menu saves a result set as CSV, TSV or JSON, or copies it
  as INSERT statements.
- **Execution plans**: *Display Estimated Execution Plan* compiles without
  running (`SET SHOWPLAN_XML`). *Include Actual Execution Plan* adds an
  *Execution plan* tab after running (`SET STATISTICS XML`). Plans are drawn
  like SSMS: root on the left, Material icons per operator family, cost %,
  "actual of estimated" rows (red when off by more than 10x), arrows scaled
  by row count, missing-index hints with a copyable `CREATE INDEX`, tooltips,
  a properties panel, zoom/pan, and save/open `.sqlplan` files.
- **Client statistics**: per execution (summed over its batches), the last
  10 trials plus the average.
- **Query options** per tab: SET options, isolation level, lock timeout,
  deadlock priority, ROWCOUNT, TEXTSIZE, STATISTICS IO/TIME, an execution
  time-out, and maximum characters per grid cell or text column. Changes are
  sent as one SET batch before the tab's next execution.
- **SQLCMD mode**: `:setvar`, `$(var)`, `:r` (relative to the saved file),
  `:on error exit|ignore`, `GO n`. Problems are listed in Messages and
  nothing runs.

## Data and schema editing

All of these come from the Object Explorer's context menu (right-click, or
long-press on touch screens) and use `packages/sqlserver_scripting`.

- **Edit Top 200 Rows** (tables): an editable grid on its own session.
  Double-click, F2 or start typing to edit a cell; Ctrl+0 sets NULL.
  Changes are committed when you leave the row or press Enter, as one
  parameterized UPDATE (or INSERT on the trailing `*` row) that must affect
  exactly one row; server-generated values (identity, defaults, computed
  columns, rowversion) come back into the grid. A failed commit keeps your
  edit, marks the row and shows the server's message; Esc reverts the row.
  Delete removes the selected row after confirmation. Identity, computed and
  rowversion columns are read-only. Tables without a primary or unique key
  get a warning: rows are matched by all their values. The SQL pane shows
  the SELECT behind the grid and can run an edited one.
- **Design** (tables) and **New Table…** (Tables folder): a column grid
  (name, data type such as `nvarchar(50)` or `decimal(18, 2)`, allow nulls)
  with a properties panel (default, identity, computed formula, collation,
  description, RowGuidCol, sparse), table name/schema/description, Set
  Primary Key, Indexes/Keys…, Relationships… (foreign keys) and Check
  Constraints… dialogs, and column insert/delete/reorder. *Generate Change
  Script* shows the script with Copy/Save. Save (Ctrl+S) lists data-loss and
  rebuild warnings for confirmation, runs every statement in one transaction
  (rolled back on error), re-reads the table and refreshes the Object
  Explorer. Renaming a column updates computed columns, check constraints,
  keys and index filters that use it (rebuilding the table when a computed
  column depends on it). Columns referenced by schema-bound views or
  functions in other objects can't be renamed; the save fails and nothing
  changes.
- **Script *Object* as** (tables, views, procedures, functions, triggers,
  sequences, synonyms, user-defined types, schemas): CREATE, ALTER, DROP,
  DROP And CREATE, SELECT, INSERT, UPDATE, DELETE and EXECUTE, as offered
  for each type, to a new query window, a file or the clipboard.
- **Delete** shows the DROP script and runs it after confirmation;
  **Rename** (tables and columns) uses `sp_rename`.
- **Tasks → Generate Scripts…** (databases): the whole database or chosen
  objects; schema only, data only, or both; IF NOT EXISTS, DROP first, USE
  DATABASE, and which of indexes, foreign keys, checks, defaults, triggers,
  descriptions and collations to include; output to a new query window, a
  file or the clipboard, with progress and Cancel.

The Object Explorer also lists Triggers under each table, Sequences,
Synonyms and User-Defined Data Types under Programmability, and Schemas
under each database's Security folder.

## Administration and performance

These use `packages/sqlserver_admin`. Every dialog has a **Script** menu
(*Script Action to New Query Window* / *to Clipboard*) that shows the T-SQL
it would run; passwords are masked in shown scripts and sent only when you
press OK. Features the server doesn't have are hidden: no Back Up/Restore,
SQL Server Agent or Server Roles on Azure SQL Database, no Agent on Express;
Managed Instance backs up to URL only; Extended Events sessions are database
scoped on Azure SQL Database.

- **Back Up…** (database → Tasks): full, differential or log, copy-only,
  several destinations (default `<backup folder>/<db>.bak`/`.trn`),
  append/overwrite, compression, checksum, verify, name, description and
  expiry, plus the database's backup history. Runs on its own session with
  a progress bar (from `STATS`) and Stop.
- **Restore Database…** (Databases folder) / **Tasks → Restore → Database…**:
  from the database's backup history or from backup files (`RESTORE
  HEADERONLY`); the restore plan (full, differential, logs) with
  checkboxes, point in time (STOPAT), target name; *Files* relocates data
  and log files (`MOVE`); *Options*: REPLACE, RECOVERY/NORECOVERY, close
  existing connections. Progress and Stop; the Object Explorer refreshes.
- **Security**: Logins and Server Roles under the server, Users and Roles
  under each database. *New Login…* / *Properties* (SQL, Windows or Entra
  login, password and policy, default database/language, server roles,
  server permissions, enabled/disabled, unlock), *New User…* (for a login,
  with password, without login, Entra; default schema; role membership),
  role dialogs with members. The *Securables* page lists explicit
  permissions; add the database, a schema or an object and tick
  Grant / With Grant / Deny per permission. *Delete* shows the DROP script
  first.
- **Activity Monitor** (toolbar or the server's context menu): Overview
  graphs (% processor time, waiting tasks, database I/O, batch requests/sec),
  Processes (sortable, filterable; blocked sessions and head blockers
  highlighted; Details, Kill Process with confirmation), Resource Waits,
  Data File I/O and Recent Expensive Queries (sortable; *Show Execution
  Plan* opens the graphical plan, *Edit Query Text* opens a query window).
  Refreshes every 1, 5, 10 or 30 seconds; pause/resume and refresh now.
- **SQL Server Agent**: Jobs with status icons (running, failed, disabled);
  *Start Job at Step…*, *Stop Job*, *Enable/Disable*, *View History*
  (runs with their step rows and messages), *Delete*, *Properties* and
  *New Job…* (General, Steps with add/edit/reorder and success/failure
  actions, Schedules: one time, daily, weekly, monthly, at Agent start, when
  idle, repeating during the day). *Job Activity Monitor* lists every job's
  status, last outcome and next run.
- **Query Store** (under each database): *Properties* (operation mode,
  capture mode, size, stale threshold, interval); *Top Resource Consuming
  Queries* (metric, total/avg/max, period; bar chart and grid) and
  *Regressed Queries* (recent vs. history window). Selecting a query shows
  its plans (chart, grid, graphical plan) with *Force Plan* / *Unforce
  Plan*.
- **Extended Events** (Management → Extended Events → Sessions): *New
  Session…* (templates, events, filters on database, duration, session id
  and SQL text; start now and watch live), *Start/Stop Session*, *Delete*,
  and *Watch Live Data*: a live grid polled every second with stop/resume
  data feed, clear, filter and a details pane for the selected event.

## Keyboard shortcuts

On macOS, Cmd works wherever Ctrl is listed.

| Action | Shortcut |
| --- | --- |
| Execute (selection or whole script) | F5, Ctrl+Enter, Ctrl+E |
| Cancel executing query | Alt+Break |
| New query | Ctrl+N |
| Open file (`.sql`, `.sqlplan`) | Ctrl+O |
| Save | Ctrl+S |
| Display estimated execution plan | Ctrl+L |
| Include actual execution plan | Ctrl+M |
| Include client statistics | Shift+Alt+S |
| Results to grid / text / file | Ctrl+D / Ctrl+T / Ctrl+Shift+F |
| IntelliSense: list members | Ctrl+Space |
| Refresh IntelliSense cache | Ctrl+Shift+R |
| Find / replace | Ctrl+F / Ctrl+H |
| Go to line | Ctrl+G |
| Comment / uncomment selected lines | Ctrl+K, Ctrl+C / Ctrl+K, Ctrl+U |
| Toggle line comment | Ctrl+/ |
| Format document or selection | Ctrl+K, Ctrl+D |
| Make uppercase / lowercase | Ctrl+Shift+U / Ctrl+Shift+L |
| Copy grid selection / with headers | Ctrl+C / Ctrl+Shift+C |
| Edit rows: edit cell / set NULL / commit row / revert row / delete row | F2 or typing / Ctrl+0 / Enter / Esc / Delete |
| Table designer: save | Ctrl+S |

All commands are also in the toolbar's **File**, **Edit** and **Query**
menus. *SQLCMD Mode* and *Query Options…* are there and on the toolbar.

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
  src/workspace/             Workspace state (servers, documents) — Riverpod
  src/object_explorer/       Tree controller, catalog loader, context menu, panel
  src/scripting/             ScriptingService (sqlserver_scripting), Generate Scripts wizard
  src/admin/                 AdminService (sqlserver_admin), admin dialogs, Activity Monitor,
                             Agent, Query Store and Extended Events documents, charts
  src/edit_data/             Edit Top 200 Rows controller and grid
  src/designer/              Table designer controller, view, dialogs, type parsing
  src/query/                 Query tab controller, T-SQL editor, tab view
  src/editor/                T-SQL highlighter, editor commands, find panel
  src/intellisense/          Metadata cache and completion controller
  src/files/                 File dialogs/IO behind FileService
  src/plans/                 Showplan layout and graphical plan view
  src/stats/                 Client statistics trials
  src/results/               Results grid/text, exports, Messages tab
  src/shell/                 Main window, sidebar tabs, toolbar, document tabs, status bar
  src/widgets/               Split view, prompt dialog, dialog sizing
```

The UI never talks to `SqlConnection` directly: it uses `DatabaseSession`,
opened through `sessionFactoryProvider`. Widget tests override that provider
with an in-memory fake (`test/support/fake_session.dart`), so they don't need
a server. The keychain, Registered Servers store, Entra authenticator
(`test/support/fake_entra.dart`), browser launcher and host platform are
faked the same way, so no test opens a browser or reaches the network.
Scripting goes through `ScriptingService` (`scriptingServiceProvider`);
tests use `test/support/fake_scripting.dart`, which fakes catalog reads and
uses the real package for pure parts (actions per type, table diffs, row
DML). Administration goes through `AdminService` (`adminServiceProvider`);
`test/support/fake_admin.dart` fakes its readers (capabilities, history,
logins, Activity Monitor samples, jobs, Query Store, XE events) and keeps
the package's script builders, so tests check the exact T-SQL.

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

`test/live_phase4_test.dart` edits rows, saves designer changes (including a
failing change that must roll back), creates a table and generates scripts
in a scratch database through the real `sqlserver_scripting` package; it is
skipped the same way.

`test/live_phase5_test.dart` backs up and restores a scratch database as a
copy, creates and alters a login, user, role and permissions, samples
Activity Monitor, creates/runs/edits/deletes an Agent job (skipped if Agent
isn't running), drives the Query Store reports including force/unforce,
and runs an Extended Events session with live data; it is skipped the same
way.

`MSSQL_TEST_ENCRYPT` can be set to `optional`, `mandatory` (the default) or
`strict`.
