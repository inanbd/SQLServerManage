# sqlserver_admin

SQL Server administration in pure Dart, built on `sqlserver_tds`. Readers
take a `SqlRunner`. Actions return T-SQL scripts, so the UI can show them
before running, like SSMS's Script button.

| Area | API |
|---|---|
| Capabilities | `ServerCapabilities.detect`: engine edition (on-premises, Azure SQL Database, Managed Instance), version, default paths, whether Agent is running, sysadmin |
| Backup | `backupScript` (full, differential, log; copy-only, compression, checksum, verify, URL destinations), `parseProgressMessage` for `STATS` progress, `backupHistory` from msdb |
| Restore | `readBackupHeaders`, `readBackupFileList`, `planRestoreFromHistory` and `planRestoreFromHeaders` (latest full, then the matching differential, then the unbroken log chain, with optional point in time), `relocateFiles`, `restoreScript` (MOVE, REPLACE, recovery state, STOPAT, close existing connections) |
| Security | Logins, users, server and database roles, permissions: readers plus create/alter/drop/membership/grant/deny/revoke scripts. `maskSecrets` hides passwords when displaying a script |
| Activity Monitor | `ActivityMonitor.refresh`: processes with blocking chains and head blockers, wait categories, data file I/O and overview rates computed between samples. Also `expensiveQueries`, `queryPlanXml` and `killSessionScript` |
| SQL Agent | `listJobs`, `readJob`, `jobHistory`, `createJobScript` (steps and schedules), start/stop/enable/delete scripts, `describeSchedule` |
| Query Store | Options and setup, `topQueries` (any metric and aggregate), `regressedQueries`, `queryPlans` with per-interval statistics, force/unforce plan |
| Extended Events | `listXeSessions`, `createXeSessionScript` (events, actions and filters; ring buffer target), start/stop/drop, `parseRingBuffer`, `XeLiveReader` for de-duplicated live polling |

## Tests

```bash
MSSQL_SERVER=localhost,1433 MSSQL_USER=sa MSSQL_PASSWORD='Dev_Passw0rd!' dart test
```

The integration tests do the real thing:
- backup and restore, including a point-in-time restore checked row by row;
- logging in as the logins they create, to confirm permissions are enforced;
- building a blocking chain and killing the head blocker;
- running Agent jobs, which needs `MSSQL_AGENT_ENABLED=true` in Docker;
- forcing Query Store plans;
- watching Extended Events live.
