import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:re_editor/re_editor.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import '../data/database_session.dart';
import '../results/result_models.dart';
import '../workspace/connected_server.dart';

/// State of one query window: its editor, its own session, and the results
/// of the last execution.
///
/// A `ChangeNotifier` rather than Riverpod state because rows stream in at a
/// high rate; notifications are throttled while a query runs.
class QueryTabController extends ChangeNotifier {
  QueryTabController({
    required this.id,
    required this.title,
    required this.server,
    required this.sessionFactory,
    String? database,
    String initialText = '',
  }) : database = database ?? server.options.database ?? 'master',
       editor = CodeLineEditingController.fromText(initialText);

  final String id;
  final String title;
  final ConnectedServer server;
  final SessionFactory sessionFactory;
  final CodeLineEditingController editor;

  /// Database the tab runs in. Follows `USE` and the toolbar dropdown.
  String database;

  DatabaseSession? _session;
  Future<DatabaseSession?>? _connecting;
  String? connectionError;

  ExecutionStatus status = ExecutionStatus.idle;
  final List<ResultSetBuffer> resultSets = [];
  final List<QueryMessage> messages = [];

  /// 0 = Results, 1 = Messages.
  int resultsTabIndex = 0;

  final Stopwatch _stopwatch = Stopwatch();
  Timer? _ticker;
  Timer? _notifyTimer;
  bool _cancelRequested = false;
  bool _disposed = false;

  /// Asks the editor view to move the caret to a 1-based line.
  void Function(int line)? revealLine;

  bool get isConnected => _session?.isOpen ?? false;
  bool get isRunning =>
      status == ExecutionStatus.executing ||
      status == ExecutionStatus.connecting;
  Duration get elapsed => _stopwatch.elapsed;

  int get totalRows => resultSets.fold(0, (sum, rs) => sum + rs.totalRows);

  /// Opens the tab's session if it is not open yet.
  Future<DatabaseSession?> ensureConnected() {
    final s = _session;
    if (s != null && s.isOpen) return Future.value(s);
    return _connecting ??= _connect().whenComplete(() => _connecting = null);
  }

  Future<DatabaseSession?> _connect() async {
    final previous = status;
    status = ExecutionStatus.connecting;
    connectionError = null;
    _notify();
    try {
      final session = await sessionFactory.open(
        server.options.copyWith(database: database),
      );
      if (_disposed) {
        await session.close();
        return null;
      }
      _session = session;
      database = session.database;
      status = previous == ExecutionStatus.connecting
          ? ExecutionStatus.idle
          : previous;
      // Notice when the server drops the connection.
      unawaited(
        session.done.then((_) {
          if (!_disposed && identical(_session, session)) {
            _session = null;
            _notify();
          }
        }),
      );
      _notify();
      return session;
    } catch (e) {
      connectionError = describeError(e);
      status = ExecutionStatus.failed;
      _notify();
      return null;
    }
  }

  /// Runs the selected text, or the whole editor when nothing is selected.
  Future<void> execute() async {
    if (isRunning) return;
    final selection = editor.selection;
    final hasSelection =
        !selection.isCollapsed && editor.selectedText.trim().isNotEmpty;
    final text = hasSelection ? editor.selectedText : editor.text;
    final lineOffset = hasSelection ? selection.startIndex : 0;
    await run(text, lineOffset: lineOffset);
  }

  /// Runs [script] (which may contain `GO` separators). [lineOffset] is the
  /// 0-based editor line where [script] starts, used to map error lines.
  Future<void> run(String script, {int lineOffset = 0}) async {
    if (isRunning) return;
    resultSets.clear();
    messages.clear();
    resultsTabIndex = 0;
    _cancelRequested = false;
    _stopwatch
      ..reset()
      ..start();
    _ticker = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _notify(),
    );

    final batches = splitBatches(script);
    var hadError = false;
    var producedOutput = false;

    final session = await ensureConnected();
    if (session == null) {
      _finish(ExecutionStatus.failed);
      messages.add(
        QueryMessage(
          connectionError ?? 'Not connected.',
          kind: MessageKind.error,
        ),
      );
      resultsTabIndex = 1;
      _notify();
      return;
    }

    status = ExecutionStatus.executing;
    _notify();

    try {
      outer:
      for (final batch in batches) {
        if (batch.repeat > 1) {
          messages.add(
            const QueryMessage(
              'Beginning execution loop',
              kind: MessageKind.system,
            ),
          );
        }
        for (var i = 0; i < batch.repeat; i++) {
          await for (final event in session.execute(batch.text)) {
            switch (event) {
              case ResultSetStarted(:final columns):
                resultSets.add(ResultSetBuffer(columns));
                producedOutput = true;
              case RowsReceived(:final rows):
                if (resultSets.isNotEmpty) resultSets.last.addRows(rows);
              case StatementCompleted(:final rowCount):
                if (rowCount != null) {
                  messages.add(
                    QueryMessage(
                      rowsAffectedText(rowCount),
                      kind: MessageKind.rowCount,
                    ),
                  );
                  producedOutput = true;
                }
              case MessageReceived(:final message):
                if (_isHiddenInfo(message)) break;
                producedOutput = true;
                if (message.isError) hadError = true;
                messages.add(_toQueryMessage(message, batch, lineOffset));
              case DatabaseChanged(database: final db):
                database = db;
              case TransactionStateChanged():
              case ReturnStatusReceived():
                break;
              case QueryCancelled():
                _cancelRequested = true;
            }
            _scheduleNotify();
          }
          if (_cancelRequested) break outer;
        }
        if (batch.repeat > 1) {
          messages.add(
            QueryMessage(
              'Batch execution completed ${batch.repeat} times.',
              kind: MessageKind.system,
            ),
          );
        }
      }
    } catch (e) {
      hadError = true;
      producedOutput = true;
      messages.add(QueryMessage(describeError(e), kind: MessageKind.error));
      if (!session.isOpen) _session = null;
    }

    if (_cancelRequested) {
      messages.add(
        const QueryMessage(
          'Query was cancelled by user.',
          kind: MessageKind.error,
        ),
      );
      _finish(ExecutionStatus.cancelled);
    } else if (hadError) {
      _finish(ExecutionStatus.completedWithErrors);
    } else {
      if (!producedOutput) {
        messages.add(const QueryMessage('Commands completed successfully.'));
      }
      _finish(ExecutionStatus.succeeded);
    }
    messages
      ..add(const QueryMessage('', kind: MessageKind.system))
      ..add(
        QueryMessage(
          completionTimeText(DateTime.now()),
          kind: MessageKind.system,
        ),
      );
    resultsTabIndex = resultSets.isEmpty ? 1 : 0;
    _notify();
  }

  /// Stops the running query.
  Future<void> cancel() async {
    if (status != ExecutionStatus.executing) return;
    _cancelRequested = true;
    await _session?.cancel();
  }

  /// Switches the tab's database (`USE`), or just remembers it when the tab
  /// is not connected yet.
  Future<void> changeDatabase(String newDatabase) async {
    if (isRunning || newDatabase == database) return;
    final session = _session;
    if (session == null || !session.isOpen) {
      database = newDatabase;
      _notify();
      return;
    }
    try {
      final result = await session.query(
        'USE ${quoteIdentifier(newDatabase)};',
        throwOnError: false,
      );
      for (final m in result.errors) {
        messages.add(QueryMessage(m.format(), kind: MessageKind.error));
      }
      if (result.hasErrors) resultsTabIndex = 1;
    } catch (e) {
      messages.add(QueryMessage(describeError(e), kind: MessageKind.error));
      resultsTabIndex = 1;
    }
    database = session.database;
    _notify();
  }

  void setResultsTab(int index) {
    if (resultsTabIndex == index) return;
    resultsTabIndex = index;
    _notify();
  }

  void _finish(ExecutionStatus result) {
    _stopwatch.stop();
    _ticker?.cancel();
    _ticker = null;
    status = result;
  }

  /// SSMS does not show these informational messages in the Messages tab.
  static bool _isHiddenInfo(SqlMessage m) =>
      !m.isError && (m.number == 5701 || m.number == 5703);

  QueryMessage _toQueryMessage(SqlMessage m, SqlBatch batch, int lineOffset) {
    if (!m.isError) return QueryMessage(m.message);
    // Server line numbers are 1-based within the batch.
    final editorLine = m.lineNumber > 0
        ? lineOffset + batch.startLine + m.lineNumber
        : null;
    final mapped = SqlMessage(
      number: m.number,
      state: m.state,
      severity: m.severity,
      message: m.message,
      serverName: m.serverName,
      procedureName: m.procedureName,
      lineNumber: editorLine ?? m.lineNumber,
      isError: true,
    );
    return QueryMessage(
      mapped.format(),
      kind: MessageKind.error,
      line: m.procedureName.isEmpty ? editorLine : null,
    );
  }

  /// Coalesces bursts of row events into at most ~12 rebuilds per second.
  void _scheduleNotify() {
    if (_notifyTimer != null) return;
    _notifyTimer = Timer(const Duration(milliseconds: 80), () {
      _notifyTimer = null;
      _notify();
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Closes the session. The controller can't be used afterwards.
  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _notifyTimer?.cancel();
    final session = _session;
    _session = null;
    if (session != null) unawaited(_closeQuietly(session));
    editor.dispose();
    super.dispose();
  }

  static Future<void> _closeQuietly(DatabaseSession session) async {
    try {
      if (session.isBusy) await session.cancel();
      await session.close();
    } catch (_) {}
  }
}
