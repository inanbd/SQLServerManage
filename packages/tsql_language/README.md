# tsql_language

T-SQL language services in pure Dart, with no Flutter dependency and no
database access. The SQLServerManage app uses them for its editor and
execution plans.

| API | What it does |
|---|---|
| `tokenizeTsql(sql)` | Lexer: keywords, built-in functions, data types, `@variables`, `@@system` variables, strings (`N'..'`), `[bracket]`/`"quoted"` identifiers, nested block comments, numbers, operators. Lossless: the token texts concatenate back to the input. |
| `completeTsql(text, offset, snapshot)` | Schema-aware completion over a `SchemaSnapshot`: objects after `FROM`/`JOIN`/`UPDATE`/`INTO`/`APPLY`, columns of tables and aliases in scope, members after `alias.`, `schema.` and `db.schema.`, procedures after `EXEC`, databases after `USE`, CTEs, temp tables, variables, functions and keywords. Scope is the current `GO` batch. `pendingDatabase` asks the caller to load metadata for a database it has not seen yet. |
| `formatTsql(sql)` | Clause-per-line layout with indentation, subqueries, `CASE`, `BEGIN`/`END` and `TRY`/`CATCH`. Only whitespace and the case of reserved keywords and built-in functions change; output that would change anything else is rejected, and the input is returned unchanged. |
| `preprocessSqlcmd(script)` | SQLCMD mode: `:setvar`, `$(var)`, `:on error`, `:r`, `:exit`, `:reset`, `GO n`. Command lines become empty lines, so server error line numbers still map to the editor. |
| `ShowPlan.parse(xml)` | Estimated (`SET SHOWPLAN_XML ON`) and actual (`SET STATISTICS XML ON`) plans: statements with their share of the batch cost, an operator tree with own cost and cost %, estimated vs actual rows and executions, objects, indexes, predicates, seek predicates, warnings, missing-index suggestions with a `CREATE INDEX` statement, and display-ready properties. |
| `toggleLineComment(text, start, end)` | SSMS-style comment/uncomment of the selected lines. |

## Tests

```bash
dart test
```

The showplan tests use plans captured from SQL Server 2022
(`test/fixtures/*.sqlplan`).
