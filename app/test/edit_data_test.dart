import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/edit_data/edit_data_controller.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

final _customerColumns = [
  col('Id', 'int'),
  col('Name', 'nvarchar(100)'),
  col('Balance', 'decimal(18,2)'),
  col('Upper', 'nvarchar(100)'),
];

/// Answers the edit grid's SELECT and DML like SQL Server would (the
/// affected row comes back as the last result set).
List<QueryEvent> editResponder(String sql, FakeDatabaseSession s) {
  final params = s.executedParameters.last ?? const <String, Object?>{};
  if (sql.startsWith('SELECT TOP (200)') && sql.contains('[dbo].[Customers]')) {
    return resultSet(_customerColumns, [
      [1, 'Alice', SqlDecimal.parse('10.50'), 'ALICE'],
      [2, 'Bob', null, 'BOB'],
    ]);
  }
  if (sql.startsWith('SELECT TOP (200)') && sql.contains('[dbo].[Log]')) {
    return resultSet(
      [col('At', 'datetime'), col('Text', 'nvarchar(200)')],
      [
        [null, 'started'],
      ],
    );
  }
  if (sql.contains('UPDATE [dbo].[Customers]')) {
    final v = params['v0'];
    if (v == 'boom') {
      return [
        MessageReceived(
          serverError(
            "Conversion failed when converting the nvarchar value 'boom'.",
            number: 245,
          ),
        ),
        const StatementCompleted(hasError: true, isFinal: true),
      ];
    }
    final name = sql.contains('[Name] = CAST(@v0') ? v as String : 'Alice';
    return resultSet(_customerColumns, [
      [
        params['o0'],
        name,
        sql.contains('[Balance] = NULL') ? null : SqlDecimal.parse('10.50'),
        name.toUpperCase(),
      ],
    ]);
  }
  if (sql.contains('INSERT INTO [dbo].[Customers]')) {
    final name = params['v0'] as String;
    return resultSet(_customerColumns, [
      [3, name, null, name.toUpperCase()],
    ]);
  }
  if (sql.contains('DELETE FROM [dbo].[Customers]')) {
    return const [
      StatementCompleted(rowCount: 1, hasError: false, isFinal: true),
    ];
  }
  return fakeCatalogResponder(sql, s);
}

Future<(EditDataController, FakeSessionFactory)> _open(
  WidgetTester tester, {
  String table = 'Customers',
}) async {
  final factory = FakeSessionFactory(responder: editResponder);
  final container = await pumpApp(tester, factory: factory);
  final server = await connectDirectly(container, factory);
  final doc = container
      .read(workspaceProvider.notifier)
      .editTopRows(server, database: 'SalesDb', schema: 'dbo', name: table);
  await settle(tester);
  return (doc, factory);
}

FakeDatabaseSession _gridSession(FakeSessionFactory f) =>
    f.sessions.firstWhere((s) => s.database == 'SalesDb');

Future<void> _editCell(
  WidgetTester tester,
  int row,
  int col,
  String text,
) async {
  await tester.tap(find.byKey(Key('edit.cell.$row.$col')));
  await settle(tester);
  await tester.sendKeyEvent(LogicalKeyboardKey.f2);
  await tester.pump();
  await tester.enterText(find.byKey(const Key('edit.editor')), text);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await settle(tester);
}

void main() {
  testWidgets('loads the top 200 rows into an editable grid', (tester) async {
    final (doc, factory) = await _open(tester);
    expect(doc.loadError, isNull);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('2 rows'), findsOneWidget);
    expect(find.text('dbo.Customers'), findsWidgets); // tab title
    // Read-only columns (identity, computed) can't be edited.
    expect(doc.canEdit(0, 0), isFalse);
    expect(doc.canEdit(0, 3), isFalse);
    expect(doc.canEdit(0, 1), isTrue);
    // New-row line at the end.
    expect(doc.rows.last.isNew, isTrue);
    expect(find.byKey(const Key('edit.noKeyBanner')), findsNothing);
    final sql = _gridSession(factory).executed.join('\n');
    expect(sql, contains('SELECT TOP (200) [Id], [Name], [Balance], [Upper]'));
  });

  testWidgets('editing a cell and pressing Enter commits an UPDATE', (
    tester,
  ) async {
    final (doc, factory) = await _open(tester);
    await _editCell(tester, 0, 1, 'Changed');

    final session = _gridSession(factory);
    final update = session.executed.lastWhere((s) => s.contains('UPDATE'));
    expect(update, contains('SET [Name] = CAST(@v0 AS nvarchar(100))'));
    expect(update, contains('WHERE [Id] = CAST(@o0 AS int)'));
    expect(session.executedParameters.last, {'v0': 'Changed', 'o0': 1});
    // The row shows what the server returned (computed column too).
    expect(find.text('Changed'), findsOneWidget);
    expect(find.text('CHANGED'), findsOneWidget);
    expect(doc.rows.first.isModified, isFalse);
    expect(doc.isDirty, isFalse);
  });

  testWidgets('typing in the new-row line inserts a row', (tester) async {
    final (doc, factory) = await _open(tester);
    await _editCell(tester, 2, 1, 'Carol');

    final session = _gridSession(factory);
    expect(
      session.executed.last,
      contains('INSERT INTO [dbo].[Customers] ([Name])'),
    );
    expect(session.executedParameters.last, {'v0': 'Carol'});
    expect(doc.rows[2].values, [3, 'Carol', null, 'CAROL']);
    expect(doc.rows.length, 4, reason: 'a fresh new-row line is added');
    expect(doc.rows.last.isNew, isTrue);
    expect(find.text('3 rows'), findsOneWidget);
  });

  testWidgets('Ctrl+0 sets NULL and leaving the row commits', (tester) async {
    final (doc, factory) = await _open(tester);
    await tester.tap(find.byKey(const Key('edit.cell.0.2')));
    await settle(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(doc.rows.first.pending, {2: null});
    expect(find.byKey(const Key('edit.rowModified.0')), findsOneWidget);
    expect(doc.displayTitle, 'dbo.Customers*');

    // Moving to another row commits the pending change.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    final update = _gridSession(factory).executed
        .lastWhere((s) => s.contains('UPDATE'));
    expect(update, contains('SET [Balance] = NULL'));
    expect(doc.rows.first.values[2], isNull);
    expect(doc.isDirty, isFalse);
  });

  testWidgets('a failed commit keeps the edit, shows the error, Esc reverts', (
    tester,
  ) async {
    final (doc, _) = await _open(tester);
    await _editCell(tester, 0, 1, 'boom');

    expect(doc.rows.first.isModified, isTrue);
    expect(doc.rows.first.error, contains('Conversion failed'));
    expect(find.byKey(const Key('edit.errorBanner')), findsOneWidget);
    expect(find.textContaining('No row was updated.'), findsOneWidget);
    expect(find.byKey(const Key('edit.rowError.0')), findsOneWidget);
    expect(find.text('boom'), findsOneWidget, reason: 'the edit is kept');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(doc.rows.first.isModified, isFalse);
    expect(find.text('Alice'), findsOneWidget);
  });

  testWidgets('Delete asks for confirmation, then deletes the row', (
    tester,
  ) async {
    final (doc, factory) = await _open(tester);
    await tester.tap(find.byKey(const Key('edit.cell.1.1')));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(tester);
    expect(find.text('Delete row'), findsOneWidget);
    await tester.tap(find.byKey(const Key('edit.confirmDelete')));
    await settle(tester);

    final session = _gridSession(factory);
    final delete = session.executed.last;
    expect(delete, contains('DELETE FROM [dbo].[Customers]'));
    expect(session.executedParameters.last, {'o0': 2});
    expect(doc.dataRowCount, 1);
    expect(find.text('Bob'), findsNothing);
  });

  testWidgets('tables without a key show a warning banner', (tester) async {
    await _open(tester, table: 'Log');
    expect(find.byKey(const Key('edit.noKeyBanner')), findsOneWidget);
    expect(find.text('started'), findsOneWidget);
  });

  testWidgets('the SQL pane re-runs an edited SELECT', (tester) async {
    final (doc, factory) = await _open(tester);
    await tester.tap(find.byKey(const Key('edit.toggleSql')));
    await tester.pump();
    final pane = find.byKey(const Key('edit.sqlPane'));
    expect(pane, findsOneWidget);
    await tester.enterText(
      pane,
      'SELECT TOP (200) [Id], [Name], [Balance], [Upper] '
      'FROM [dbo].[Customers] WHERE [Id] = 1;',
    );
    await tester.tap(find.byKey(const Key('edit.runSql')));
    await settle(tester);
    expect(_gridSession(factory).executed.last, contains('WHERE [Id] = 1'));
    expect(doc.sql, contains('WHERE [Id] = 1'));
  });

  testWidgets('opening the same table twice reuses the tab', (tester) async {
    final factory = FakeSessionFactory(responder: editResponder);
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    final ws = container.read(workspaceProvider.notifier);
    final a = ws.editTopRows(
      server,
      database: 'SalesDb',
      schema: 'dbo',
      name: 'Customers',
    );
    final b = ws.editTopRows(
      server,
      database: 'SalesDb',
      schema: 'dbo',
      name: 'Customers',
    );
    await settle(tester);
    expect(identical(a, b), isTrue);
    expect(container.read(workspaceProvider).tabs, hasLength(1));
  });

  test('cell editor text matches the grid formatting', () {
    expect(EditDataController.editText(null), '');
    expect(EditDataController.editText(SqlDecimal.parse('1.50')), '1.50');
    expect(EditDataController.editText(true), '1');
    expect(EditDataController.editText('x'), 'x');
  });
}
