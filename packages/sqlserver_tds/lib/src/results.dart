/// Public result types: column metadata, server messages, query events and
/// collected batch results.
library;

/// Metadata for one result-set column.
class SqlColumn {
  const SqlColumn({
    required this.name,
    required this.typeName,
    required this.tdsType,
    this.maxLength,
    this.precision,
    this.scale,
    this.nullable = true,
    this.isIdentity = false,
    this.isComputed = false,
    this.isUpdatable = false,
    this.collationName,
  });

  /// Column name; empty for unnamed expressions (`SELECT 1`).
  final String name;

  /// SQL type as it would be declared, e.g. `nvarchar(50)`,
  /// `decimal(18,2)`, `varchar(max)`, `datetime2(7)`.
  final String typeName;

  /// Raw TDS type byte, for callers that need exact type information.
  final int tdsType;

  /// Declared length in bytes, -1 for `max` types, `null` if not applicable.
  final int? maxLength;
  final int? precision;
  final int? scale;
  final bool nullable;
  final bool isIdentity;
  final bool isComputed;
  final bool isUpdatable;
  final String? collationName;

  @override
  String toString() => '$name $typeName';
}

/// An error or informational message sent by the server
/// (`RAISERROR`, `PRINT`, `THROW`, compile errors, ...).
class SqlMessage {
  const SqlMessage({
    required this.number,
    required this.state,
    required this.severity,
    required this.message,
    this.serverName = '',
    this.procedureName = '',
    this.lineNumber = 0,
    required this.isError,
  });

  final int number;
  final int state;

  /// Severity ("class"). 0-10 informational, 11-16 user errors,
  /// 17+ resource/system errors, 20+ fatal to the connection.
  final int severity;
  final String message;
  final String serverName;
  final String procedureName;
  final int lineNumber;

  /// `true` when sent as an ERROR token (severity > 10).
  final bool isError;

  /// Formats the message the way SSMS's Messages tab does.
  String format() {
    if (!isError) return message; // PRINT / informational: text only
    final proc = procedureName.isEmpty ? '' : ', Procedure $procedureName';
    return 'Msg $number, Level $severity, State $state$proc, '
        'Line $lineNumber\n$message';
  }

  @override
  String toString() => format();
}

/// A complete result set.
class ResultSet {
  ResultSet(this.columns, [List<List<Object?>>? rows]) : rows = rows ?? [];

  final List<SqlColumn> columns;
  final List<List<Object?>> rows;

  int columnIndex(String name) {
    final lower = name.toLowerCase();
    return columns.indexWhere((c) => c.name.toLowerCase() == lower);
  }

  /// Rows as maps keyed by column name (later duplicates win).
  Iterable<Map<String, Object?>> get maps sync* {
    for (final row in rows) {
      yield {
        for (var i = 0; i < columns.length; i++) columns[i].name: row[i],
      };
    }
  }
}

/// Everything a batch produced, collected by [SqlConnection.query].
class BatchResult {
  BatchResult({
    required this.resultSets,
    required this.messages,
    required this.rowCounts,
    this.returnStatus,
    this.cancelled = false,
  });

  final List<ResultSet> resultSets;

  /// Errors and informational messages, in arrival order.
  final List<SqlMessage> messages;

  /// Row counts for each statement that reported one.
  final List<int> rowCounts;
  final int? returnStatus;
  final bool cancelled;

  List<SqlMessage> get errors => [
        for (final m in messages)
          if (m.isError) m,
      ];

  bool get hasErrors => messages.any((m) => m.isError);

  /// First result set, or an empty one.
  ResultSet get first =>
      resultSets.isEmpty ? ResultSet(const []) : resultSets.first;

  /// Convenience for single-value queries.
  Object? get scalar {
    if (resultSets.isEmpty || resultSets.first.rows.isEmpty) return null;
    final row = resultSets.first.rows.first;
    return row.isEmpty ? null : row.first;
  }
}

/// Client statistics for one request, as in SSMS's "Include Client
/// Statistics" (see [SqlConnection.lastRequestStatistics]).
class RequestStatistics {
  const RequestStatistics({
    required this.selectStatements,
    required this.rowsReturned,
    required this.dmlStatements,
    required this.rowsAffected,
    required this.transactions,
    required this.serverRoundtrips,
    required this.packetsSent,
    required this.packetsReceived,
    required this.bytesSent,
    required this.bytesReceived,
    required this.totalExecutionTime,
    required this.waitTimeOnServerReplies,
  });

  /// Number of SELECT statements and the rows they returned.
  final int selectStatements;
  final int rowsReturned;

  /// Number of INSERT, UPDATE and DELETE statements and rows they affected.
  final int dmlStatements;
  final int rowsAffected;

  /// Transactions started during the request.
  final int transactions;
  final int serverRoundtrips;
  final int packetsSent;
  final int packetsReceived;
  final int bytesSent;
  final int bytesReceived;

  /// From sending the request to receiving the end of the response.
  final Duration totalExecutionTime;

  /// From sending the request to the first response packet.
  final Duration waitTimeOnServerReplies;

  /// Time spent processing the response on the client side.
  Duration get clientProcessingTime =>
      totalExecutionTime - waitTimeOnServerReplies;
}

/// Events streamed by [SqlConnection.execute], in server order.
sealed class QueryEvent {
  const QueryEvent();
}

/// A new result set begins; rows that follow belong to it.
final class ResultSetStarted extends QueryEvent {
  const ResultSetStarted(this.columns);
  final List<SqlColumn> columns;
}

/// One or more rows for the current result set.
final class RowsReceived extends QueryEvent {
  const RowsReceived(this.rows);
  final List<List<Object?>> rows;
}

/// A statement finished. [rowCount] is set when the server reported one
/// (it is omitted under `SET NOCOUNT ON`).
final class StatementCompleted extends QueryEvent {
  const StatementCompleted({
    this.rowCount,
    required this.hasError,
    required this.isFinal,
  });

  final int? rowCount;
  final bool hasError;

  /// No more statements follow in this batch.
  final bool isFinal;
}

/// An error or informational message.
final class MessageReceived extends QueryEvent {
  const MessageReceived(this.message);
  final SqlMessage message;
}

/// The session's current database changed (e.g. `USE [db]`).
final class DatabaseChanged extends QueryEvent {
  const DatabaseChanged(this.database, this.previous);
  final String database;
  final String previous;
}

/// A transaction began, committed or rolled back.
final class TransactionStateChanged extends QueryEvent {
  const TransactionStateChanged(this.inTransaction);
  final bool inTransaction;
}

/// Return status of a stored procedure (`RETURN n`).
final class ReturnStatusReceived extends QueryEvent {
  const ReturnStatusReceived(this.value);
  final int value;
}

/// The batch was cancelled by [SqlConnection.cancel]; no more events follow.
final class QueryCancelled extends QueryEvent {
  const QueryCancelled();
}
