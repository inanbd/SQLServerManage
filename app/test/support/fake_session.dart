import 'dart:async';

import 'package:sqlserver_manage/src/data/database_session.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

/// Produces the events for one batch. [session] lets responders read or
/// change the fake's current database.
typedef FakeResponder = List<QueryEvent> Function(
  String sql,
  FakeDatabaseSession session,
);

/// Opens [FakeDatabaseSession]s, or fails with [failure] if set.
class FakeSessionFactory extends SessionFactory {
  FakeSessionFactory({FakeResponder? responder, this.failure})
    : responder = responder ?? fakeCatalogResponder;

  final FakeResponder responder;
  Object? failure;
  final List<ConnectionOptions> opened = [];
  final List<FakeDatabaseSession> sessions = [];

  @override
  Future<DatabaseSession> open(ConnectionOptions options) async {
    opened.add(options);
    final error = failure;
    if (error != null) throw error;
    final session = FakeDatabaseSession(
      responder,
      database: options.database ?? 'master',
    );
    sessions.add(session);
    return session;
  }
}

/// In-memory stand-in for a SQL Server session.
class FakeDatabaseSession implements DatabaseSession {
  FakeDatabaseSession(this.responder, {this.database = 'master'});

  final FakeResponder responder;
  final List<String> executed = [];

  /// Parameters passed with each executed batch (null for plain batches).
  final List<Map<String, Object?>?> executedParameters = [];

  /// Statistics reported for every request.
  RequestStatistics statistics = const RequestStatistics(
    selectStatements: 1,
    rowsReturned: 2,
    dmlStatements: 0,
    rowsAffected: 0,
    transactions: 0,
    serverRoundtrips: 1,
    packetsSent: 1,
    packetsReceived: 2,
    bytesSent: 120,
    bytesReceived: 640,
    totalExecutionTime: Duration(milliseconds: 12),
    waitTimeOnServerReplies: Duration(milliseconds: 9),
  );

  @override
  RequestStatistics? lastRequestStatistics;
  final _done = Completer<void>();
  bool _busy = false;
  bool cancelRequested = false;

  @override
  String database;

  @override
  ServerInfo get serverInfo => const ServerInfo(
    productName: 'Microsoft SQL Server',
    majorVersion: 16,
    minorVersion: 0,
    buildNumber: 4135,
    tdsVersion: 0x74000004,
    spid: 52,
    encrypted: true,
  );

  @override
  bool get isOpen => !_done.isCompleted;

  @override
  bool get isBusy => _busy;

  @override
  Future<void> get done => _done.future;

  @override
  Stream<QueryEvent> execute(
    String sql, {
    Map<String, Object?>? parameters,
  }) async* {
    executed.add(sql);
    executedParameters.add(parameters);
    _busy = true;
    try {
      final use = RegExp(
        r'^\s*USE\s+\[?([^\];]+)\]?',
        caseSensitive: false,
      ).firstMatch(sql);
      if (use != null) {
        final previous = database;
        database = use.group(1)!;
        yield DatabaseChanged(database, previous);
        yield const StatementCompleted(hasError: false, isFinal: true);
        return;
      }
      for (final event in responder(sql, this)) {
        // Yield (via a microtask, not a timer, so tests that await
        // directly don't need to pump) to let a cancel request land.
        await Future<void>.microtask(() {});
        if (cancelRequested) {
          cancelRequested = false;
          yield const QueryCancelled();
          return;
        }
        yield event;
      }
    } finally {
      _busy = false;
      lastRequestStatistics = statistics;
    }
  }

  @override
  Future<BatchResult> query(
    String sql, {
    Map<String, Object?>? parameters,
    bool throwOnError = true,
  }) async {
    final sets = <ResultSet>[];
    final messages = <SqlMessage>[];
    final counts = <int>[];
    await for (final e in execute(sql, parameters: parameters)) {
      switch (e) {
        case ResultSetStarted(:final columns):
          sets.add(ResultSet(columns));
        case RowsReceived(:final rows):
          sets.last.rows.addAll(rows);
        case StatementCompleted(:final rowCount):
          if (rowCount != null) counts.add(rowCount);
        case MessageReceived(:final message):
          messages.add(message);
        default:
          break;
      }
    }
    final result = BatchResult(
      resultSets: sets,
      messages: messages,
      rowCounts: counts,
    );
    if (throwOnError && result.hasErrors) {
      throw SqlServerException(result.errors);
    }
    return result;
  }

  @override
  Future<void> cancel() async {
    if (_busy) cancelRequested = true;
  }

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }
}

SqlColumn col(String name, String type) =>
    SqlColumn(name: name, typeName: type, tdsType: 0);

List<QueryEvent> resultSet(
  List<SqlColumn> columns,
  List<List<Object?>> rows,
) => [
  ResultSetStarted(columns),
  if (rows.isNotEmpty) RowsReceived(rows),
  StatementCompleted(rowCount: rows.length, hasError: false, isFinal: false),
];

SqlMessage serverError(String text, {int number = 208, int line = 1}) =>
    SqlMessage(
      number: number,
      state: 1,
      severity: 16,
      message: text,
      lineNumber: line,
      isError: true,
    );

/// Answers the Object Explorer's catalog queries with a small fixed
/// catalog, and user queries with canned results.
List<QueryEvent> fakeCatalogResponder(String sql, FakeDatabaseSession s) {
  final lower = sql.toLowerCase();
  if (lower.contains('from sys.databases')) {
    final rows = [
      for (final name in ['master', 'model', 'msdb', 'SalesDb', 'tempdb'])
        [name, 'ONLINE'],
    ];
    return lower.contains('state_desc')
        ? resultSet([
            col('name', 'nvarchar(128)'),
            col('state_desc', 'nvarchar(60)'),
          ], rows)
        : resultSet(
            [col('name', 'nvarchar(128)')],
            [
              for (final r in rows) [r[0]],
            ],
          );
  }
  if (lower.contains('.sys.tables')) {
    return resultSet(
      [
        col('schema_name', 'sysname'),
        col('name', 'sysname'),
        col('type', 'char(2)'),
      ],
      [
        ['dbo', 'Customers', 'U '],
        ['dbo', 'Orders', 'U '],
      ],
    );
  }
  if (lower.contains('.sys.views')) {
    return resultSet(
      [
        col('schema_name', 'sysname'),
        col('name', 'sysname'),
        col('type', 'char(2)'),
      ],
      [
        ['dbo', 'ActiveCustomers', 'V '],
      ],
    );
  }
  if (lower.contains('.sys.sequences')) {
    return resultSet(
      [
        col('schema_name', 'sysname'),
        col('name', 'sysname'),
        col('type', 'char(2)'),
      ],
      [
        ['dbo', 'OrderNumbers', 'SO'],
      ],
    );
  }
  if (lower.contains('.sys.synonyms')) {
    return resultSet([
      col('schema_name', 'sysname'),
      col('name', 'sysname'),
      col('type', 'char(2)'),
    ], const []);
  }
  if (lower.contains('is_table_type')) {
    return resultSet([
      col('schema_name', 'sysname'),
      col('name', 'sysname'),
    ], const []);
  }
  if (lower.contains('.sys.triggers')) {
    return resultSet(
      [col('name', 'sysname'), col('is_disabled', 'bit')],
      [
        ['trCustomersAudit', false],
      ],
    );
  }
  if (lower.contains('schema_id = 1 or')) {
    return resultSet(
      [col('name', 'sysname')],
      [
        ['dbo'],
        ['sales'],
      ],
    );
  }
  if (lower.contains('.sys.procedures') || lower.contains('.sys.objects')) {
    return resultSet([
      col('schema_name', 'sysname'),
      col('name', 'sysname'),
      col('type', 'char(2)'),
    ], const []);
  }
  if (lower.contains('is_pk')) {
    return resultSet(
      [
        col('name', 'sysname'),
        col('type_name', 'sysname'),
        col('max_length', 'smallint'),
        col('precision', 'tinyint'),
        col('scale', 'tinyint'),
        col('is_nullable', 'bit'),
        col('is_computed', 'bit'),
        col('is_pk', 'bit'),
        col('is_fk', 'bit'),
      ],
      [
        ['Id', 'int', 4, 10, 0, false, false, true, false],
        ['Name', 'nvarchar', 200, 0, 0, true, false, false, false],
      ],
    );
  }
  if (lower.contains('sys.columns as c') && lower.contains('select c.name\n')) {
    // "Select Top 1000 Rows" asks for column names only.
    return resultSet(
      [col('name', 'sysname')],
      [
        ['Id'],
        ['Name'],
      ],
    );
  }
  if (lower.contains('sys.server_principals') && lower.contains("type = 'r'")) {
    return resultSet(
      [col('name', 'sysname'), col('is_fixed_role', 'bit')],
      [
        ['dbcreator', true],
        ['public', false],
        ['sysadmin', true],
      ],
    );
  }
  if (lower.contains('.sys.database_principals') &&
      lower.contains("type = 'r'")) {
    return resultSet(
      [col('name', 'sysname'), col('is_fixed_role', 'bit')],
      [
        ['db_datareader', true],
        ['public', false],
        ['reporting', false],
      ],
    );
  }
  if (lower.contains('.sys.database_principals')) {
    return resultSet(
      [col('name', 'sysname'), col('type_desc', 'nvarchar(60)')],
      [
        ['app_user', 'SQL_USER'],
        ['dbo', 'SQL_USER'],
        ['guest', 'SQL_USER'],
      ],
    );
  }
  if (lower.contains('msdb.dbo.sysjobs')) {
    return resultSet(
      [
        col('name', 'sysname'),
        col('enabled', 'tinyint'),
        col('is_running', 'bit'),
        col('last_run_status', 'int'),
      ],
      [
        ['Nightly backup', 1, false, 1],
        ['Purge history', 0, false, null],
        ['Reindex', 1, true, 0],
      ],
    );
  }
  if (lower.contains('sys.server_event_sessions')) {
    return resultSet(
      [col('name', 'sysname'), col('is_running', 'bit')],
      [
        ['system_health', true],
        ['trace_app', false],
      ],
    );
  }
  if (lower.contains('sys.server_principals')) {
    return resultSet(
      [
        col('name', 'sysname'),
        col('type_desc', 'nvarchar(60)'),
        col('is_disabled', 'bit'),
      ],
      [
        ['sa', 'SQL_LOGIN', false],
      ],
    );
  }
  if (lower.contains('missing_table')) {
    return [
      MessageReceived(
        serverError("Invalid object name 'missing_table'.", line: 3),
      ),
      const StatementCompleted(hasError: true, isFinal: true),
    ];
  }
  if (lower.contains('print')) {
    return [
      const MessageReceived(
        SqlMessage(
          number: 0,
          state: 1,
          severity: 0,
          message: 'hello',
          isError: false,
        ),
      ),
      const StatementCompleted(hasError: false, isFinal: true),
    ];
  }
  if (lower.contains('select')) {
    return resultSet(
      [
        col('Id', 'int'),
        col('Name', 'nvarchar(50)'),
        col('Price', 'decimal(10,2)'),
      ],
      [
        [1, 'Widget', SqlDecimal.parse('9.99')],
        [2, null, SqlDecimal.parse('15.00')],
      ],
    );
  }
  return const [StatementCompleted(hasError: false, isFinal: true)];
}
