import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/query/query_options.dart';
import 'package:sqlserver_manage/src/query/query_tab_controller.dart';
import 'package:sqlserver_manage/src/results/export.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_files.dart';
import 'support/fake_session.dart';
import 'support/fixtures.dart';
import 'support/test_app.dart';

const _planColumn = 'Microsoft SQL Server 2005 XML Showplan';

/// Behaves like a server for SHOWPLAN_XML / STATISTICS XML: plan result
/// sets instead of (estimated) or after (actual) the results.
FakeResponder planResponder({
  required String estimatedXml,
  required String actualXml,
}) {
  var showplan = false;
  var statisticsXml = false;
  List<QueryEvent> planSet(String xml) => [
    ResultSetStarted([col(_planColumn, 'nvarchar(max)')]),
    RowsReceived([
      [xml],
    ]),
    const StatementCompleted(rowCount: 1, hasError: false, isFinal: false),
  ];
  return (sql, s) {
    final upper = sql.toUpperCase();
    if (upper.contains('SET SHOWPLAN_XML ON')) showplan = true;
    if (upper.contains('SET SHOWPLAN_XML OFF')) showplan = false;
    if (upper.contains('SET STATISTICS XML ON')) statisticsXml = true;
    if (upper.contains('SET STATISTICS XML OFF')) statisticsXml = false;
    if (upper.startsWith('SET ')) {
      return const [StatementCompleted(hasError: false, isFinal: true)];
    }
    if (showplan) return planSet(estimatedXml);
    final results = fakeCatalogResponder(sql, s);
    return statisticsXml ? [...results, ...planSet(actualXml)] : results;
  };
}

Future<QueryTabController> openTab(
  WidgetTester tester, {
  FakeSessionFactory? factory,
  FakeFileService? files,
}) async {
  final f = factory ?? FakeSessionFactory();
  final container = await pumpApp(tester, factory: f, files: files);
  final server = await connectDirectly(container, f);
  final tab = container.read(workspaceProvider.notifier).newQuery(server);
  await settle(tester);
  return tab;
}

/// Taps a toolbar button, scrolling the toolbar to it first.
Future<void> tapToolbar(WidgetTester tester, String key) async {
  final finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester, frames: 2);
}

Future<void> ctrl(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

void main() {
  group('exports', () {
    final columns = [
      col('Id', 'int'),
      col('Name', 'nvarchar(50)'),
      col('Price', 'decimal(10,2)'),
    ];
    final rows = <List<Object?>>[
      [1, 'Widget, "large"', SqlDecimal.parse('9.99')],
      [2, null, SqlDecimal.parse('15.00')],
    ];

    test('CSV quotes fields and leaves NULL empty', () {
      expect(
        ResultExport.csv(columns, rows),
        'Id,Name,Price\r\n1,"Widget, ""large""",9.99\r\n2,,15.00\r\n',
      );
    });

    test('TSV and JSON', () {
      expect(
        ResultExport.tsv(columns, rows).split('\r\n')[2],
        '2\tNULL\t15.00',
      );
      final json = jsonDecode(ResultExport.json(columns, rows)) as List;
      expect(json.first, {'Id': 1, 'Name': 'Widget, "large"', 'Price': '9.99'});
      expect((json.last as Map)['Name'], isNull);
    });

    test('INSERT statements', () {
      final sql = ResultExport.inserts(columns, rows, table: '[dbo].[T]');
      expect(
        sql.split('\n').first,
        "INSERT INTO [dbo].[T] ([Id], [Name], [Price]) VALUES "
        "(1, N'Widget, \"large\"', 9.99);",
      );
      expect(sql, contains('(2, NULL, 15.00)'));
    });

    test('Results to Text pads columns by type and name', () {
      final f = TextResultFormatter(columns, maxChars: 20);
      final lines = f.header().split('\n');
      expect(lines[0], startsWith('         Id Name'));
      expect(lines[1], startsWith('----------- ----'));
      expect(f.row(rows[0]), startsWith('          1 Widget, "large"'));
      expect(f.row(rows[1]), contains('NULL'));
    });
  });

  group('query options', () {
    test('defaults send nothing; changes become SET statements', () {
      expect(QueryOptions.defaults.setBatch(QueryOptions.defaults), isEmpty);
      final changed = QueryOptions.defaults.copyWith(
        nocount: true,
        isolationLevel: IsolationLevel.snapshot,
        lockTimeout: 5000,
        statisticsIo: true,
      );
      expect(changed.setBatch(QueryOptions.defaults).split('\n'), [
        'SET NOCOUNT ON;',
        'SET STATISTICS IO ON;',
        'SET TRANSACTION ISOLATION LEVEL SNAPSHOT;',
        'SET LOCK_TIMEOUT 5000;',
      ]);
      expect(changed.setBatch().split('\n'), hasLength(16));
    });

    testWidgets('changed options are applied before the next execution', (
      tester,
    ) async {
      final factory = FakeSessionFactory();
      final tab = await openTab(tester, factory: factory);
      tab.setOptions(tab.options.copyWith(nocount: true, xactAbort: true));
      tab.editor.text = 'SELECT 1';
      await tab.execute();
      await settle(tester);
      final executed = factory.sessions.last.executed;
      final setIndex = executed.indexWhere((s) => s.contains('SET NOCOUNT ON'));
      expect(setIndex, isNot(-1));
      expect(executed[setIndex], contains('SET XACT_ABORT ON;'));
      expect(executed.indexOf('SELECT 1'), greaterThan(setIndex));
      // Not sent again when nothing changed.
      await tab.execute();
      expect(
        factory.sessions.last.executed.where((s) => s.contains('NOCOUNT')),
        hasLength(1),
      );
    });

    testWidgets('Query Options dialog edits the tab options', (tester) async {
      final tab = await openTab(tester);
      await tapToolbar(tester, 'toolbar.options');
      await settle(tester);
      await tester.tap(find.byKey(const Key('options.SET NOCOUNT')));
      await tester.tap(find.byKey(const Key('dialog.queryOptions.ok')));
      await settle(tester);
      expect(tab.options.nocount, isTrue);
    });
  });

  testWidgets('Results to Text renders fixed-width text with messages', (
    tester,
  ) async {
    final tab = await openTab(tester);
    await ctrl(tester, LogicalKeyboardKey.keyT);
    expect(tab.resultsMode, ResultsMode.text);
    tab.editor.text = 'SELECT Id, Name, Price FROM dbo.Products;';
    await tab.execute();
    await settle(tester);
    expect(find.byKey(const Key('results.text')), findsOneWidget);
    expect(tab.textLines.first, startsWith('         Id Name'));
    expect(tab.textLines, contains('(2 rows affected)'));
    expect(find.textContaining('Widget'), findsOneWidget);

    await ctrl(tester, LogicalKeyboardKey.keyD);
    expect(tab.resultsMode, ResultsMode.grid);
  });

  testWidgets('Results to File streams CSV to the chosen path', (tester) async {
    final files = FakeFileService()..saveAnswers.add('/out/results.csv');
    final tab = await openTab(tester, files: files);
    await ctrl(tester, LogicalKeyboardKey.keyF, shift: true);
    expect(tab.resultsMode, ResultsMode.file);
    tab.editor.text = 'SELECT Id, Name, Price FROM dbo.Products;';
    await tester.tap(find.byKey(const Key('toolbar.execute')));
    await settle(tester);
    expect(
      files.files['/out/results.csv'],
      'Id,Name,Price\r\n1,Widget,9.99\r\n2,,15.00\r\n',
    );
    expect(tab.view, ResultsView.messages);
    expect(
      tab.messages.map((m) => m.text),
      contains('Results were saved to /out/results.csv.'),
    );
  });

  testWidgets('estimated plan (Ctrl+L) shows the plan, not results', (
    tester,
  ) async {
    final factory = FakeSessionFactory(
      responder: planResponder(
        estimatedXml: planFixture('estimated_missing_index.sqlplan'),
        actualXml: planFixture('actual_join.sqlplan'),
      ),
    );
    final tab = await openTab(tester, factory: factory);
    tab.editor.text = 'SELECT * FROM dbo.OrderLines;';
    await ctrl(tester, LogicalKeyboardKey.keyL);
    await settle(tester);

    expect(tab.plans, hasLength(1));
    expect(tab.resultSets, isEmpty);
    expect(tab.view, ResultsView.plan);
    expect(
      find.text('Query 1: Query cost (relative to the batch): 100%'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('plan.missingIndex')), findsOneWidget);
    expect(find.textContaining('Missing Index (Impact'), findsOneWidget);
    // SHOWPLAN was switched off again afterwards.
    final executed = factory.sessions.last.executed;
    expect(executed.first, 'SET SHOWPLAN_XML ON;');
    expect(executed.last, 'SET SHOWPLAN_XML OFF;');
    // No "(1 row affected)" for the plan result set.
    expect(tab.messages.where((m) => m.text.contains('affected')), isEmpty);
  });

  testWidgets('actual plan (Ctrl+M) keeps results and adds the plan tab', (
    tester,
  ) async {
    final factory = FakeSessionFactory(
      responder: planResponder(
        estimatedXml: planFixture('estimated_join.sqlplan'),
        actualXml: planFixture('actual_join.sqlplan'),
      ),
    );
    final tab = await openTab(tester, factory: factory);
    await ctrl(tester, LogicalKeyboardKey.keyM);
    expect(tab.includeActualPlan, isTrue);
    tab.editor.text = 'SELECT Id, Name FROM dbo.Customers;';
    await tab.execute();
    await settle(tester);

    expect(tab.resultSets, hasLength(1));
    expect(tab.plans, hasLength(1));
    expect(tab.plans.first.plan!.isActual, isTrue);
    expect(find.byKey(const Key('results.tab.plan')), findsOneWidget);
    await tester.tap(find.byKey(const Key('results.tab.plan')));
    await settle(tester);
    expect(find.text('Actual execution plan'), findsOneWidget);
    // "actual of estimated" row counts on operators.
    expect(find.textContaining(' of '), findsWidgets);

    // Selecting an operator fills the properties panel.
    final root = tab.plans.first.plan!.statements.first.root!;
    await tester.tap(find.byKey(Key('plan.node.${root.id}')));
    await settle(tester);
    expect(find.text('Properties: ${root.physicalOp}'), findsOneWidget);
  });

  testWidgets('client statistics keep a column per trial plus average', (
    tester,
  ) async {
    final tab = await openTab(tester);
    await tapToolbar(tester, 'toolbar.clientStats');
    expect(tab.includeClientStatistics, isTrue);
    tab.editor.text = 'SELECT 1\nGO\nSELECT 2';
    await tab.execute();
    await tab.execute();
    await settle(tester);

    expect(tab.trials, hasLength(2));
    // Two batches per execution: statistics are summed.
    expect(tab.trials.last.selectStatements, 2);
    expect(tab.trials.last.bytesReceived, 1280);
    await tester.tap(find.byKey(const Key('results.tab.statistics')));
    await settle(tester);
    expect(find.text('Trial 2'), findsOneWidget);
    expect(find.text('Trial 1'), findsOneWidget);
    expect(find.text('Average'), findsOneWidget);
    expect(find.text('Bytes received from server'), findsOneWidget);
    expect(find.text('1280.0000'), findsOneWidget);
  });

  testWidgets('SQLCMD mode substitutes variables and reports problems', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final tab = await openTab(tester, factory: factory);
    await tapToolbar(tester, 'toolbar.sqlcmd');
    expect(tab.sqlcmdMode, isTrue);

    tab.editor.text = ':setvar Tbl Products\nSELECT * FROM \$(Tbl);';
    await tab.execute();
    await settle(tester);
    expect(
      factory.sessions.last.executed,
      contains('\nSELECT * FROM Products;'),
    );

    tab.editor.text = 'SELECT \$(Missing);\n:connect other';
    await tab.execute();
    await settle(tester);
    expect(tab.view, ResultsView.messages);
    expect(tab.status.name, 'failed');
    expect(
      find.textContaining("'Missing' scripting variable not defined."),
      findsOneWidget,
    );
    expect(find.textContaining(':connect'), findsWidgets);
    expect(
      factory.sessions.last.executed.where((s) => s.contains('Missing')),
      isEmpty,
    );
  });

  testWidgets('SQLCMD :on error exit stops after the failing batch', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final tab = await openTab(tester, factory: factory);
    tab.toggleSqlcmdMode();
    tab.editor.text =
        ':on error exit\nSELECT * FROM missing_table;\nGO\nPRINT 2';
    await tab.execute();
    await settle(tester);
    expect(
      factory.sessions.last.executed.where((s) => s.contains('PRINT')),
      isEmpty,
    );
    expect(
      tab.messages.map((m) => m.text),
      contains(contains(':on error exit')),
    );
  });

  testWidgets('Ctrl+K chords: comment, uncomment, format', (tester) async {
    final tab = await openTab(tester);
    tab.editor.text = 'select a from t';
    tab.editorFocus.requestFocus();
    await settle(tester, frames: 2);
    Future<void> chord(LogicalKeyboardKey second) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyEvent(second);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester, frames: 2);
    }

    await chord(LogicalKeyboardKey.keyC);
    expect(tab.editor.text, '--select a from t');
    await chord(LogicalKeyboardKey.keyU);
    expect(tab.editor.text, 'select a from t');
    tab.setResultsMode(ResultsMode.text);
    await chord(LogicalKeyboardKey.keyD);
    expect(tab.editor.text, contains('SELECT'));
    // Ctrl+D inside the chord formats; it doesn't switch to grid results.
    expect(tab.resultsMode, ResultsMode.text);
  });
}
