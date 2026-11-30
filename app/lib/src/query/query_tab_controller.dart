import 'dart:async';

import 'package:flutter/widgets.dart' show FocusNode;
import 'package:flutter/foundation.dart';
import 'package:re_editor/re_editor.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:tsql_language/tsql_language.dart';

import '../data/database_session.dart';
import '../editor/tsql_highlighter.dart';
import '../files/file_service.dart';
import '../intellisense/completion_controller.dart';
import '../intellisense/schema_cache.dart';
import '../plans/plan_document.dart';
import '../results/export.dart';
import '../results/result_models.dart';
import '../stats/client_statistics.dart';
import '../workspace/connected_server.dart';
import '../workspace/document.dart';
import 'query_options.dart';

/// Where results go (SSMS: Results to Grid / Text / File).
enum ResultsMode { grid, text, file }

/// Tabs of the results pane.
enum ResultsView { results, messages, plan, statistics }

/// State of one query window: its editor and file, its own session, its
/// options, and the results of the last execution.
///
/// A `ChangeNotifier` rather than Riverpod state because rows stream in at a
/// high rate; notifications are throttled while a query runs.
class QueryTabController extends ChangeNotifier
    implements CompletionHost, WorkspaceDocument {
  QueryTabController({
    required this.id,
    required this.title,
    required this.server,
    required this.sessionFactory,
    String? database,
    String initialText = '',
    this.filePath,
    IntelliSenseCache? intelliSense,
    this.fileService,
  }) : database = database ?? server.options.database ?? 'master',
       editor = createTsqlEditingController(initialText),
       intelliSense = intelliSense ?? IntelliSenseCache(),
       _savedText = initialText {
    find = CodeFindController(editor);
    _lastLines = editor.codeLines;
    editor.addListener(_onEditorChanged);
  }

  @override
  final String id;

  /// Untitled name (`SQLQuery1.sql`), used until the tab is saved.
  final String title;
  @override
  final ConnectedServer server;
  final SessionFactory sessionFactory;
  @override
  final CodeLineEditingController editor;
  late final CodeFindController find;

  /// Focus of the editor (commands return focus here).
  final FocusNode editorFocus = FocusNode(debugLabel: 'SqlEditor');
  final IntelliSenseCache intelliSense;
  final FileService? fileService;

  /// Database the tab runs in. Follows `USE` and the toolbar dropdown.
  @override
  String database;

  // ------------------------------------------------------------------ file

  /// Path of the `.sql` file the tab was opened from or saved to.
  String? filePath;
  String _savedText;
  bool _dirty = false;
  CodeLines? _lastLines;

  /// Unsaved changes since the tab was opened or last saved.
  @override
  bool get isDirty => _dirty;

  @override
  bool get isBusy => isRunning;

  @override
  String get tooltip =>
      '$displayTitle - ${server.profile.server}.$database'
      ' (${server.loginName})';

  /// File name (or untitled name), with `*` when there are unsaved changes.
  @override
  String get displayTitle {
    final name = filePath == null ? title : baseName(filePath!);
    return _dirty ? '$name*' : name;
  }

  /// Suggested file name for "Save As".
  String get suggestedFileName =>
      filePath == null ? title : baseName(filePath!);

  /// Records that the editor text was saved to [path].
  void markSaved(String path, [String? text]) {
    filePath = path;
    _savedText = text ?? editor.text;
    _dirty = false;
    _notify();
  }

  void _onEditorChanged() {
    final lines = editor.codeLines;
    if (identical(lines, _lastLines)) return; // selection-only change
    _lastLines = lines;
    final dirty = editor.text != _savedText;
    if (dirty != _dirty) {
      _dirty = dirty;
      _notify();
    }
  }

  // -------------------------------------------------------------- options

  ResultsMode resultsMode = ResultsMode.grid;

  /// Target file for [ResultsMode.file], chosen before each execution.
  String? resultsFilePath;

  bool includeActualPlan = false;
  bool includeClientStatistics = false;
  bool sqlcmdMode = false;

  /// Variables for SQLCMD mode (besides those set with `:setvar`).
  Map<String, String> sqlcmdVariables = const {};

  QueryOptions options = QueryOptions.defaults;

  /// Options currently in effect on the session.
  QueryOptions _appliedOptions = QueryOptions.defaults;

  void setResultsMode(ResultsMode mode) {
    if (resultsMode == mode) return;
    resultsMode = mode;
    _notify();
  }

  void toggleActualPlan() {
    includeActualPlan = !includeActualPlan;
    _notify();
  }

  void toggleClientStatistics() {
    includeClientStatistics = !includeClientStatistics;
    if (!includeClientStatistics && view == ResultsView.statistics) {
      view = ResultsView.results;
    }
    _notify();
  }

  void toggleSqlcmdMode() {
    sqlcmdMode = !sqlcmdMode;
    _notify();
  }

  void setOptions(QueryOptions value) {
    options = value;
    _notify();
  }

  // -------------------------------------------------------------- session

  DatabaseSession? _session;
  Future<DatabaseSession?>? _connecting;
  String? connectionError;

  bool get isConnected => _session?.isOpen ?? false;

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
      _appliedOptions = QueryOptions.defaults;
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

  // ---------------------------------------------------------- IntelliSense

  /// What completion knows right now (never waits for loading).
  @override
  SchemaSnapshot get schemaSnapshot =>
      intelliSense.snapshot(server.id, database);

  /// Loads metadata for the current database (or [otherDatabase]).
  @override
  Future<void> loadIntelliSense({String? otherDatabase}) => intelliSense
      .ensureLoaded(server.id, otherDatabase ?? database, ensureConnected);

  /// "Refresh IntelliSense Cache" (Ctrl+Shift+R).
  void refreshIntelliSense() => intelliSense.refresh(server.id);

  CompletionController? _completion;

  /// IntelliSense for this tab's editor.
  CompletionController get completion =>
      _completion ??= CompletionController(this);

  // ------------------------------------------------------------- results

  ExecutionStatus status = ExecutionStatus.idle;
  final List<ResultSetBuffer> resultSets = [];
  final List<QueryMessage> messages = [];

  /// Results to Text output, one entry per line.
  final List<String> textLines = [];

  /// Showplan documents from the last execution.
  final List<PlanDocument> plans = [];

  /// Client statistics, newest last (at most [maxTrials]).
  final List<ClientStatisticsTrial> trials = [];
  static const maxTrials = 10;

  ResultsView view = ResultsView.results;

  /// Whether the last execution only produced an estimated plan.
  bool lastRunWasEstimatedPlan = false;

  final Stopwatch _stopwatch = Stopwatch();
  Timer? _ticker;
  Timer? _notifyTimer;
  Timer? _timeoutTimer;
  bool _cancelRequested = false;
  bool _timedOut = false;
  bool _disposed = false;

  /// Asks the editor view to move the caret to a 1-based line.
  void Function(int line)? revealLine;

  bool get isRunning =>
      status == ExecutionStatus.executing ||
      status == ExecutionStatus.connecting;
  Duration get elapsed => _stopwatch.elapsed;

  int get totalRows => resultSets.fold(0, (sum, rs) => sum + rs.totalRows);

  void setView(ResultsView value) {
    if (view == value) return;
    view = value;
    _notify();
  }

  /// The text to run: the selection, or the whole editor.
  (String, int) _scriptToRun() {
    final selection = editor.selection;
    final hasSelection =
        !selection.isCollapsed && editor.selectedText.trim().isNotEmpty;
    final text = hasSelection ? editor.selectedText : editor.text;
    final lineOffset = hasSelection ? selection.startIndex : 0;
    return (text, lineOffset);
  }

  /// Runs the selected text, or the whole editor when nothing is selected.
  Future<void> execute() async {
    if (isRunning) return;
    final (text, lineOffset) = _scriptToRun();
    await run(text, lineOffset: lineOffset);
  }

  /// "Display Estimated Execution Plan" (Ctrl+L) for the selection or the
  /// whole editor: compiles without executing.
  Future<void> displayEstimatedPlan() async {
    if (isRunning) return;
    final (text, lineOffset) = _scriptToRun();
    await run(text, lineOffset: lineOffset, estimatedPlan: true);
  }

  /// Runs [script] (which may contain `GO` separators). [lineOffset] is the
  /// 0-based editor line where [script] starts, used to map error lines.
  Future<void> run(
    String script, {
    int lineOffset = 0,
    bool estimatedPlan = false,
  }) async {
    if (isRunning) return;
    resultSets.clear();
    messages.clear();
    textLines.clear();
    plans.clear();
    view = ResultsView.results;
    lastRunWasEstimatedPlan = estimatedPlan;
    _cancelRequested = false;
    _timedOut = false;
    _stopwatch
      ..reset()
      ..start();
    _ticker = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _notify(),
    );

    // ---- Batches (GO / SQLCMD)
    final batches = <_Batch>[];
    var exitOnError = false;
    if (sqlcmdMode) {
      final dir = filePath == null ? '' : dirName(filePath!);
      final files = fileService;
      final result = preprocessSqlcmd(
        script,
        variables: sqlcmdVariables,
        readFile: files == null
            ? null
            : (path) => files.readTextSync(_resolvePath(dir, path)),
      );
      if (result.problems.isNotEmpty) {
        for (final p in result.problems) {
          messages.add(
            QueryMessage(
              'SQLCMD: Line ${lineOffset + p.line + 1}: ${p.message}',
              kind: MessageKind.error,
              line: lineOffset + p.line + 1,
            ),
          );
        }
        _finish(ExecutionStatus.failed);
        view = ResultsView.messages;
        _notify();
        return;
      }
      exitOnError = result.onError == SqlcmdErrorAction.exit;
      batches.addAll([
        for (final b in result.batches) _Batch(b.text, b.startLine, b.repeat),
      ]);
    } else {
      batches.addAll([
        for (final b in splitBatches(script))
          _Batch(b.text, b.startLine, b.repeat),
      ]);
    }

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
      view = ResultsView.messages;
      _notify();
      return;
    }

    status = ExecutionStatus.executing;
    _notify();

    final timeout = options.executionTimeoutSeconds;
    if (timeout > 0) {
      _timeoutTimer = Timer(Duration(seconds: timeout), () {
        if (status != ExecutionStatus.executing) return;
        _timedOut = true;
        unawaited(cancel());
      });
    }

    final trial = includeClientStatistics && !estimatedPlan
        ? ClientStatisticsTrial(DateTime.now())
        : null;
    TextFileWriter? file;
    final toFile = resultsMode == ResultsMode.file && !estimatedPlan;
    final csvFile =
        toFile && (resultsFilePath ?? '').toLowerCase().endsWith('.csv');
    final toText = resultsMode == ResultsMode.text && !estimatedPlan;
    TextResultFormatter? textFormatter;
    TextResultFormatter? fileFormatter;
    var skipPlanRowCount = false;
    var inPlanSet = false;

    void output(String line) {
      if (toText) textLines.add(line);
    }

    try {
      // ---- Results to File target
      if (toFile) {
        final path = resultsFilePath;
        if (path == null || fileService == null) {
          throw StateError('No results file was chosen.');
        }
        file = await fileService!.openWriter(path);
      }

      // ---- Query options changed since the last run
      final setBatch = options.setBatch(_appliedOptions);
      if (setBatch.isNotEmpty) {
        final r = await session.query(setBatch, throwOnError: false);
        for (final m in r.errors) {
          messages.add(QueryMessage(m.format(), kind: MessageKind.error));
          hadError = true;
        }
        _appliedOptions = options;
      }

      final planSwitch = estimatedPlan
          ? 'SHOWPLAN_XML'
          : (includeActualPlan ? 'STATISTICS XML' : null);
      if (planSwitch != null) {
        await session.query('SET $planSwitch ON;');
      }
      try {
        outer:
        for (final batch in batches) {
          final repeat = estimatedPlan ? 1 : batch.repeat;
          if (repeat > 1) {
            messages.add(
              const QueryMessage(
                'Beginning execution loop',
                kind: MessageKind.system,
              ),
            );
          }
          var batchHadError = false;
          for (var i = 0; i < repeat; i++) {
            await for (final event in session.execute(batch.text)) {
              switch (event) {
                case ResultSetStarted(:final columns):
                  inPlanSet =
                      (estimatedPlan || includeActualPlan) &&
                      columns.length == 1 &&
                      columns.first.name.contains('Showplan');
                  if (inPlanSet) {
                    skipPlanRowCount = true;
                    break;
                  }
                  producedOutput = true;
                  final buffer = ResultSetBuffer(columns);
                  resultSets.add(buffer);
                  if (toText) {
                    textFormatter = TextResultFormatter(
                      columns,
                      maxChars: options.maxCharsText,
                    );
                    if (textLines.isNotEmpty) output('');
                    textLines.addAll(
                      textFormatter.header().trimRight().split('\n'),
                    );
                  }
                  if (file != null) {
                    if (resultSets.length > 1) file.write('\r\n');
                    if (csvFile) {
                      file.write(ResultExport.csv(columns, const []));
                    } else {
                      fileFormatter = TextResultFormatter(
                        columns,
                        maxChars: options.maxCharsText,
                      );
                      file.write(fileFormatter.header());
                    }
                  }
                case RowsReceived(:final rows):
                  if (inPlanSet) {
                    for (final row in rows) {
                      final xml = row.isEmpty ? null : row.first;
                      if (ShowPlan.looksLikeShowPlan(xml)) {
                        plans.add(PlanDocument(xml as String));
                      }
                    }
                    break;
                  }
                  if (resultSets.isNotEmpty) resultSets.last.addRows(rows);
                  if (toText && textFormatter != null) {
                    for (final row in rows) {
                      output(textFormatter.row(row).trimRight());
                    }
                  }
                  if (file != null) {
                    final columns = resultSets.last.columns;
                    final b = StringBuffer();
                    for (final row in rows) {
                      if (csvFile) {
                        final csv = ResultExport.csv(columns, [row]);
                        b.write(csv.substring(csv.indexOf('\r\n') + 2));
                      } else if (fileFormatter != null) {
                        b.write(fileFormatter.row(row));
                      }
                    }
                    file.write(b.toString());
                  }
                case StatementCompleted(:final rowCount):
                  inPlanSet = false;
                  if (rowCount != null) {
                    if (skipPlanRowCount) {
                      skipPlanRowCount = false;
                      break;
                    }
                    final text = rowsAffectedText(rowCount);
                    messages.add(
                      QueryMessage(text, kind: MessageKind.rowCount),
                    );
                    if (toText) {
                      output('');
                      output(text);
                    }
                    producedOutput = true;
                  }
                case MessageReceived(:final message):
                  if (_isHiddenInfo(message)) break;
                  producedOutput = true;
                  if (message.isError) {
                    hadError = true;
                    batchHadError = true;
                  }
                  final m = _toQueryMessage(message, batch, lineOffset);
                  messages.add(m);
                  if (toText) {
                    output('');
                    textLines.addAll(m.text.split('\n'));
                  }
                case DatabaseChanged(database: final db):
                  database = db;
                  if (intelliSense.isActive(server.id)) {
                    unawaited(loadIntelliSense());
                  }
                case TransactionStateChanged():
                case ReturnStatusReceived():
                  break;
                case QueryCancelled():
                  _cancelRequested = true;
              }
              _scheduleNotify();
            }
            final stats = session.lastRequestStatistics;
            if (trial != null && stats != null) trial.add(stats);
            if (_cancelRequested) break outer;
          }
          if (repeat > 1) {
            messages.add(
              QueryMessage(
                'Batch execution completed $repeat times.',
                kind: MessageKind.system,
              ),
            );
          }
          if (exitOnError && batchHadError) {
            messages.add(
              const QueryMessage(
                'SQLCMD: execution stopped because of ":on error exit".',
                kind: MessageKind.error,
              ),
            );
            break outer;
          }
        }
      } finally {
        if (planSwitch != null && session.isOpen) {
          try {
            await session.query('SET $planSwitch OFF;');
          } catch (_) {}
        }
      }
    } catch (e) {
      hadError = true;
      producedOutput = true;
      messages.add(QueryMessage(describeError(e), kind: MessageKind.error));
      if (!session.isOpen) _session = null;
    } finally {
      _timeoutTimer?.cancel();
      _timeoutTimer = null;
      if (file != null) {
        try {
          await file.close();
          messages.add(
            QueryMessage(
              'Results were saved to $resultsFilePath.',
              kind: MessageKind.system,
            ),
          );
        } catch (e) {
          messages.add(QueryMessage(describeError(e), kind: MessageKind.error));
        }
      }
    }

    if (trial != null) {
      trials.add(trial);
      if (trials.length > maxTrials) trials.removeAt(0);
    }

    if (_cancelRequested) {
      messages.add(
        QueryMessage(
          _timedOut
              ? 'Execution Timeout Expired. The timeout period elapsed prior '
                    'to completion of the operation.'
              : 'Query was cancelled by user.',
          kind: MessageKind.error,
        ),
      );
      _finish(ExecutionStatus.cancelled);
    } else if (hadError) {
      _finish(ExecutionStatus.completedWithErrors);
    } else {
      if (!producedOutput && !estimatedPlan) {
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
    if (estimatedPlan && plans.isNotEmpty) {
      view = ResultsView.plan;
    } else if (toFile) {
      view = ResultsView.messages;
    } else if (resultSets.isNotEmpty) {
      view = ResultsView.results;
    } else {
      view = ResultsView.messages;
    }
    _notify();
  }

  static String _resolvePath(String dir, String path) {
    final absolute =
        path.startsWith('/') ||
        path.startsWith(r'\') ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);
    if (absolute || dir.isEmpty) return path;
    return '$dir/$path';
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
      if (result.hasErrors) view = ResultsView.messages;
    } catch (e) {
      messages.add(QueryMessage(describeError(e), kind: MessageKind.error));
      view = ResultsView.messages;
    }
    database = session.database;
    if (intelliSense.isActive(server.id)) unawaited(loadIntelliSense());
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

  QueryMessage _toQueryMessage(SqlMessage m, _Batch batch, int lineOffset) {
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
    _timeoutTimer?.cancel();
    editor.removeListener(_onEditorChanged);
    final session = _session;
    _session = null;
    if (session != null) unawaited(_closeQuietly(session));
    _completion?.dispose();
    editorFocus.dispose();
    find.dispose();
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

class _Batch {
  const _Batch(this.text, this.startLine, this.repeat);
  final String text;
  final int startLine;
  final int repeat;
}
