/// T-SQL language services in pure Dart.
///
/// * [tokenizeTsql]: lexer for highlighting and analysis
/// * [completeTsql]: schema-aware completion over a [SchemaSnapshot]
/// * [formatTsql]: whitespace/keyword-case formatter that never changes
///   the meaning of a script
/// * [preprocessSqlcmd]: SQLCMD mode (`:setvar`, `$(var)`, `:r`, `GO n`)
/// * [ShowPlan.parse]: showplan XML (estimated or actual) into a plan tree
/// * [toggleLineComment]: editor helper
library;

export 'src/completion.dart';
export 'src/editing.dart';
export 'src/formatter.dart';
export 'src/keywords.dart';
export 'src/lexer.dart';
export 'src/schema.dart';
export 'src/showplan.dart';
export 'src/sqlcmd.dart';
