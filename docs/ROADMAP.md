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

- [ ] NTLMv2 (pure Dart: MD4, HMAC-MD5, NEGOTIATE/CHALLENGE/AUTHENTICATE, SSPI tokens)
- [ ] Entra ID sign-in flows in the app: interactive browser (PKCE), device code, and service principal; token cache
- [ ] Windows integrated auth via SSPI (`secur32.dll` through `dart:ffi`), Windows only
- [ ] Secure password storage (OS keychain), connection groups (Registered Servers)
- [ ] Double-byte code pages (932, 936, 949, 950) for legacy `varchar` data
- [ ] RPC requests with parameters (`sp_executesql`) for safe parameterised queries

## Phase 3: query experience

- [ ] T-SQL-specific highlighting grammar (currently highlight.js generic SQL)
- [ ] IntelliSense: schema-aware completion (tables, columns, procedures)
- [ ] Results to text / to file (CSV, JSON), save and open `.sql` files
- [ ] Estimated and actual graphical execution plans (showplan XML)
- [ ] Client statistics, query options (SET options per tab), SQLCMD mode basics
- [ ] Find/replace, go to line, comment/uncomment, formatting

## Phase 4: data and schema editing

- [ ] Edit Top 200 Rows (grid editing with generated DML, using RPC parameters)
- [ ] Table designer (columns, keys, indexes, constraints) with change scripts
- [ ] Script As CREATE/ALTER/DROP/SELECT/INSERT for all object types
- [ ] Generate Scripts wizard (schema and data)

## Phase 5: administration and performance

- [ ] Backup and restore dialogs (on-prem); Azure equivalents where applicable
- [ ] Logins, users, roles and permissions management
- [ ] Activity Monitor (sessions, waits, expensive queries, data I/O)
- [ ] SQL Server Agent jobs (on-prem and Managed Instance)
- [ ] Query Store reports, Extended Events viewer

## Phase 6: web

- [ ] `sqlserver_tds` relay server (Dart) with authentication and connection pooling
- [ ] WebSocket session protocol; web build of the app
