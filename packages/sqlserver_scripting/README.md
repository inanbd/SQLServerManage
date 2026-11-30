# sqlserver_scripting

SQL Server object scripting in pure Dart, built on `sqlserver_tds`. The
SQLServerManage app uses it for Script As, Edit Top 200 Rows, the Table
Designer and the Generate Scripts wizard.

| API | What it does |
|---|---|
| `SchemaReader` | Reads full table definitions in one round trip: columns (alias types, identity, computed, defaults, collation, sparse, rowguidcol, descriptions), keys, indexes (filtered, descending, included columns), foreign keys, check constraints and triggers. It also reads modules, procedure parameters, the object list and dependency order. |
| `Scripter` / `scriptObject` | CREATE, ALTER, DROP, DROP And CREATE, SELECT, INSERT, UPDATE, DELETE and EXECUTE scripts for tables, views, procedures, functions, triggers, schemas, sequences, synonyms and alias types. Options cover existence checks, indexes, keys, triggers, descriptions, collation and `USE`. |
| `diffTables` | Table Designer change scripts. Changes are made in place where possible: renames, type changes on indexed columns, defaults, constraints, descriptions. The table is rebuilt with its data copied when needed (column reorder, identity or computed changes), with data-loss warnings. |
| `RowEditor` | Edit Top 200 Rows DML. Values are converted with `CAST` to the column type. Rows are matched by key and `rowversion`, or by every value when there is no key. Each change runs in a transaction that rolls back unless exactly one row changed. The affected row is returned even on tables with triggers. |
| `generateScripts` / `scriptTableData` | Generate Scripts: schema and/or data in dependency order, re-runnable DROP sections (circular foreign keys included), progress reporting and cancellation. |
| `sqlLiteral` | T-SQL literals for every value type the driver returns. Dates use ISO 8601, which reads the same under any language setting. |

## Tests

```bash
dart test test/unit_test.dart
MSSQL_SERVER=localhost,1433 MSSQL_USER=sa MSSQL_PASSWORD='Dev_Passw0rd!' dart test
```

The integration tests are round trips. For example, they script every object
type, run the script in an empty database, read the objects back and compare
them; they apply designer changes and compare the result; and they edit rows
and check what the server stored.
