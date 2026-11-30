/// SQL Server administration in pure Dart.
///
/// Readers take a [SqlRunner]; actions are returned as T-SQL scripts so a
/// UI can show them before running (like SSMS's "Script" button). Long
/// operations (backup, restore) report progress through `STATS` messages,
/// see [parseProgressMessage].
library;

export 'package:sqlserver_tds/sqlserver_tds.dart' show SqlRunner;

export 'src/activity.dart';
export 'src/agent.dart';
export 'src/backup.dart';
export 'src/capabilities.dart';
export 'src/query_store.dart';
export 'src/restore.dart';
export 'src/security.dart';
export 'src/xevents.dart';
