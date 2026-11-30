# Roadmap

## Decisions so far

| Topic | Decision |
|---|---|
| Platforms | Desktop (Windows, macOS, Linux) first; mobile (iOS, Android) with an adaptive layout; web deferred |
| Connectivity | Pure-Dart TDS driver, no native drivers or companion service |
| Web | Deferred. Planned: a Dart relay that hosts the same driver, reached over WebSocket |
| Authentication | SQL Server auth, Microsoft Entra ID, Windows NTLM, Windows integrated |
| Server targets | SQL Server 2016–2019, SQL Server 2022+, Azure SQL Database / Managed Instance |
| Feature scope | Object Explorer, query editor + results, data and schema editing, admin and performance |

## Phase 1: vertical slice (this milestone)

Driver
- [x] TCP, packet framing, PRELOGIN, LOGIN7 (TDS 7.4)
- [x] TLS: mandatory, login-only (optional), TDS 8.0 strict (implemented; see note)
- [x] SQL Server authentication
- [x] Entra ID access-token login (FEDAUTH / SECURITYTOKEN), token supplied by the app
- [x] Azure routing (ENVCHANGE redirect)
- [x] Named instances via SQL Browser (SSRP)
- [x] SQL batches, multiple result sets, messages, row counts, return status
- [x] All common data types incl. `max` types, xml, sql_variant, datetimeoffset
- [x] varchar decoding for single-byte Windows/OEM code pages and UTF-8 collations
- [x] Streaming with backpressure; cancel via ATTENTION
- [x] Unit tests and integration tests against SQL Server 2022

App
- [x] Connect dialog (SQL login, pasted Entra token), recent connections (no passwords stored)
- [x] Object Explorer (databases, tables, views, procedures, functions, columns, logins)
  with New Query, Select Top 1000 Rows, Script as CREATE, Refresh
- [x] Tabbed T-SQL editor with highlighting, GO batches, execute selection, cancel
- [x] Results grid (virtualized, copy) and Messages tab with error line mapping
- [x] Adaptive layout: Object Explorer becomes a drawer on narrow screens

> TDS 8.0 strict mode could not be verified end-to-end in CI: SQL Server 2022
> *in Docker* rejects strict connections with error 17821 even with a valid
> certificate (see microsoft/mssql-docker#878). It needs testing against
> Windows SQL Server 2022 or Azure SQL.

## Phase 2: authentication and connection management

- [x] NTLMv2 in pure Dart (MD4, NTOWFv2, MIC, target SPN, TLS channel binding
      for Extended Protection), carried as SSPI tokens during login
- [x] Windows integrated authentication via SSPI Negotiate (`secur32.dll`
      through `dart:ffi`), Windows only
- [x] Entra ID sign-in (`packages/sqlserver_entra`): interactive browser with
      PKCE and a loopback redirect (desktop), device code (all platforms),
      service principal, refresh tokens, and a token cache
- [x] Secrets (passwords, client secrets, refresh tokens) in the OS keychain
      with "Remember password"; Registered Servers with groups
- [x] Double-byte code pages (932, 936, 949, 950) for legacy `varchar` data
- [x] Parameterized queries (`sp_executesql`)

How each piece was verified:

| Feature | Verification |
|---|---|
| NTLM | MS-NLMP and RFC 1320 test vectors; cross-checked with pyspnego (incl. MIC and channel bindings); login round trips against a fake TDS server. **Not yet tested against a domain-joined SQL Server.** |
| Windows integrated | Compiles; struct layouts checked. **Not yet run on Windows.** |
| Entra ID | Every flow tested against a mock authority. The real endpoints accept our device-code and authorize requests. **Full sign-in to Azure SQL not yet tested** (needs a tenant). |
| Keychain | Fakes and the unavailable-keychain path. **Real OS keychains not yet exercised.** |
| Parameters, CJK code pages | Integration tests against SQL Server 2022. |

Default Entra client ID: the public client used by Microsoft.Data.SqlClient
(`2fd908ad-0664-4344-b9be-cd3e8b574c38`). Organisations can register their
own public client (redirect `http://localhost`) and set it under
*Advanced (Entra ID)* in the connect dialog.

## Phase 3: query experience

- [x] T-SQL highlighting from a real T-SQL lexer (`packages/tsql_language`)
- [x] IntelliSense: schema-aware completion (tables, views, columns, aliases,
      procedures, functions, databases, variables), metadata loaded lazily
      per database
- [x] Results to grid / text / file; export a result set as CSV, TSV or
      JSON; open and save `.sql` files with dirty tracking
- [x] Estimated and actual graphical execution plans with costs, actual vs
      estimated rows, properties, missing-index hints; open/save `.sqlplan`
- [x] Client statistics (last 10 trials + average), per-tab Query Options
      (SET options, execution time-out), SQLCMD mode (`:setvar`, `$(var)`,
      `:r`, `:on error`)
- [x] Find/replace, go to line, comment/uncomment, format, upper/lower case

Not yet exercised: the native file dialogs (tests use a fake file service),
Windows/macOS/mobile builds, and keyboard navigation of the completion
popup on Android/iOS (tap works).

## Phase 4: data and schema editing

- [x] Edit Top 200 Rows: editable grid with parameterized single-row DML
      (key/rowversion matching, one-row guarantee, server values returned)
- [x] Table Designer: columns, keys, indexes, foreign keys, checks,
      descriptions; change scripts that alter in place or rebuild with data
      copy; save in one transaction
- [x] Script As CREATE/ALTER/DROP/DROP And CREATE/SELECT/INSERT/UPDATE/
      DELETE/EXECUTE for tables, views, procedures, functions, triggers,
      schemas, sequences, synonyms and user-defined types
- [x] Generate Scripts wizard (schema and/or data, dependency order,
      re-runnable drops, progress, cancel)
- [x] Object Explorer: Delete and Rename, Triggers, Sequences, Synonyms,
      User-Defined Data Types and Schemas folders

Verified with round-trip integration tests in `packages/sqlserver_scripting`
and live app tests against SQL Server 2022. Not yet exercised: native file
dialogs and clipboard on devices, Windows/macOS/mobile builds, and the
long-press context menu on a real touch screen.

## Phase 5: administration and performance

- [x] Backup and restore dialogs: full/differential/log, copy-only,
      compression, checksum, verify, URL destinations, STATS progress;
      restore plans from msdb history or backup headers (full, matching
      differential, unbroken log chain, point in time), file relocation.
      Azure SQL Database hides disk backup; Managed Instance offers URL only
- [x] Logins, users, roles and permissions: properties dialogs that script
      only what changed, orphaned users, role membership, securable
      grant/deny/revoke grid; passwords masked in displayed scripts
- [x] Activity Monitor: overview charts, processes with blocking chains and
      head blockers, kill process, waits by category, data file I/O,
      recent expensive queries with plans
- [x] SQL Server Agent: jobs and job activity, history, new job wizard
      (steps and schedules), start/stop/enable/delete
- [x] Query Store: options, Top Resource Consuming and Regressed Queries,
      plan comparison, force/unforce
- [x] Extended Events: sessions (server or database scoped), new session,
      start/stop/drop, live data viewer

Each action shows its T-SQL before it runs. Verified with integration tests
in `packages/sqlserver_admin` (real backups and restores including point in
time, logging in as created logins, a live blocking chain, running Agent
jobs, forced Query Store plans, live Extended Events) and live app tests
against SQL Server 2022. Not yet exercised: Azure SQL Database and Managed
Instance (covered with fakes only), cancelling a backup mid-way, native
file dialogs, and Windows/macOS/mobile builds. Known behaviour: dropping a
role that still has members fails with error 15144, as in SSMS; a new job's
next run time stays empty until Agent refreshes its schedule cache (about
20 minutes).

## Phase 6: web

- [ ] `sqlserver_tds` relay server (Dart) with authentication and connection pooling
- [ ] WebSocket session protocol; web build of the app
