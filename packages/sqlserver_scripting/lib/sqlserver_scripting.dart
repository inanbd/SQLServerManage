/// SQL Server object scripting in pure Dart.
///
/// * [SchemaReader]: reads table and module definitions from the catalog
/// * [Scripter]: CREATE/ALTER/DROP/SELECT/INSERT/UPDATE/DELETE/EXECUTE
///   scripts, like SSMS's "Script As"
/// * [diffTables]: table designer change scripts
/// * [RowEditor]: parameterized DML for "Edit Top 200 Rows"
/// * [generateScripts] / [scriptTableData]: the Generate Scripts wizard
/// * [sqlLiteral]: T-SQL literals for any value
library;

export 'package:sqlserver_tds/sqlserver_tds.dart' show SqlRunner;

export 'src/designer.dart';
export 'src/generate.dart';
export 'src/literals.dart';
export 'src/model.dart';
export 'src/row_editor.dart';
export 'src/schema_reader.dart';
export 'src/scripter.dart';
