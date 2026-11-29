import 'package:sqlserver_tds/sqlserver_tds.dart';

/// Rows of one result set as they stream in. Keeps at most [rowLimit] rows
/// in memory but counts all of them.
class ResultSetBuffer {
  ResultSetBuffer(this.columns, {this.rowLimit = defaultRowLimit});

  static const int defaultRowLimit = 100000;

  final List<SqlColumn> columns;
  final int rowLimit;
  final List<List<Object?>> rows = [];
  int totalRows = 0;

  bool get truncated => totalRows > rows.length;

  void addRows(List<List<Object?>> batch) {
    totalRows += batch.length;
    final room = rowLimit - rows.length;
    if (room <= 0) return;
    rows.addAll(batch.length <= room ? batch : batch.sublist(0, room));
  }
}

enum MessageKind { info, error, rowCount, system }

/// One line (or block) of the Messages tab.
class QueryMessage {
  const QueryMessage(this.text, {this.kind = MessageKind.info, this.line});

  final String text;
  final MessageKind kind;

  /// 1-based editor line the message refers to, if any.
  final int? line;

  bool get isError => kind == MessageKind.error;
}

/// Overall outcome of an execution, shown in the status bar.
enum ExecutionStatus {
  idle,
  connecting,
  executing,
  succeeded,
  completedWithErrors,
  cancelled,
  failed;

  String get label => switch (this) {
        idle => 'Ready',
        connecting => 'Connecting…',
        executing => 'Executing query…',
        succeeded => 'Query executed successfully.',
        completedWithErrors => 'Query completed with errors.',
        cancelled => 'Query was cancelled.',
        failed => 'Query failed.',
      };
}

/// SSMS-style row count message: "(1 row affected)" / "(3 rows affected)".
String rowsAffectedText(int count) =>
    count == 1 ? '(1 row affected)' : '($count rows affected)';

/// SSMS's "Completion time" stamp, e.g.
/// `Completion time: 2026-11-29T18:30:12.1234567+01:00`.
String completionTimeText(DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  final offset = now.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final abs = offset.abs();
  final fraction =
      (now.millisecond * 10000 + now.microsecond * 10).toString().padLeft(7, '0');
  return 'Completion time: ${now.year.toString().padLeft(4, '0')}-'
      '${two(now.month)}-${two(now.day)}T${two(now.hour)}:${two(now.minute)}:'
      '${two(now.second)}.$fraction$sign${two(abs.inHours)}:'
      '${two(abs.inMinutes % 60)}';
}

/// Formats a duration as SSMS's status bar does: `00:00:01`.
String formatElapsed(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
}
