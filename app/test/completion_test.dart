import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/editor/editor_commands.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

/// Answers IntelliSense catalog queries with a small schema.
List<QueryEvent> intelliSenseResponder(String sql, FakeDatabaseSession s) {
  if (sql.contains('sys.all_columns')) {
    final cols = [
      for (final n in [
        'schema_name',
        'object_name',
        'object_type',
        'column_name',
        'type_name',
        'max_length',
        'precision',
        'scale',
        'is_nullable',
      ])
        col(n, 'sysname'),
    ];
    return [
      ...resultSet(cols, [
        ['dbo', 'Customers', 'U ', 'CustomerId', 'int', 4, 10, 0, false],
        ['dbo', 'Customers', 'U ', 'Name', 'nvarchar', 200, 0, 0, true],
        ['dbo', 'Orders', 'U ', 'OrderId', 'int', 4, 10, 0, false],
        ['dbo', 'Orders', 'U ', 'Total', 'decimal', 9, 10, 2, false],
      ]),
      ...resultSet(cols, const []),
      ...resultSet(cols, const []),
    ];
  }
  return fakeCatalogResponder(sql, s);
}

/// re_editor uses its desktop keyboard handling (shortcuts/actions) only
/// on desktop platforms; widget tests default to Android.
final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

void main() {
  testWidgets('Ctrl+Space lists tables once metadata loads; Enter accepts', (
    tester,
  ) async {
    final factory = FakeSessionFactory(responder: intelliSenseResponder);
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    final tab = container
        .read(workspaceProvider.notifier)
        .newQuery(server, database: 'SalesDb');
    await settle(tester);

    tab.editor.text = 'SELECT * FROM Ord';
    EditorCommands.select(tab.editor, 17, 17);
    await settle(tester, frames: 3);

    tab.editorFocus.requestFocus();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);

    expect(find.byKey(const Key('completion.popup')), findsOneWidget);
    expect(find.byKey(const Key('completion.item.dbo.Orders')), findsOneWidget);
    // Catalog queries ran on the tab's own session, in the tab's database.
    final session = factory.sessions.last;
    expect(session.database, 'SalesDb');
    expect(
      session.executed.where((s) => s.contains('[SalesDb].sys.all_columns')),
      isNotEmpty,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester, frames: 3);
    expect(tab.editor.text, endsWith('Orders'));
    expect(tab.editor.text, isNot(contains('\n')));
    expect(find.byKey(const Key('completion.popup')), findsNothing);
  }, variant: desktop);

  testWidgets('typing pops the list up; arrows move; Esc dismisses', (
    tester,
  ) async {
    final factory = FakeSessionFactory(responder: intelliSenseResponder);
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    final tab = container
        .read(workspaceProvider.notifier)
        .newQuery(server, database: 'SalesDb');
    await settle(tester);

    // Load the metadata first (as an earlier completion would have).
    await tab.loadIntelliSense();
    tab.editorFocus.requestFocus();

    tab.editor.text = 'SELECT c. FROM dbo.Customers AS c';
    EditorCommands.select(tab.editor, 9, 9); // after "c."
    tab.editor.replaceSelection('N'); // typed one character
    await settle(tester, frames: 5);

    expect(find.byKey(const Key('completion.popup')), findsOneWidget);
    expect(find.byKey(const Key('completion.item.Name')), findsOneWidget);
    expect(tab.completion.selectedItem?.label, 'Name');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester, frames: 3);
    expect(find.byKey(const Key('completion.popup')), findsNothing);
    expect(tab.editor.text, 'SELECT c.N FROM dbo.Customers AS c');

    // Member list for the alias after the dot (Ctrl+Space with no prefix).
    tab.editor.text = 'SELECT c. FROM dbo.Customers AS c';
    EditorCommands.select(tab.editor, 9, 9);
    completionCommandForTest(container);
    await settle(tester, frames: 5);
    expect(find.byKey(const Key('completion.item.CustomerId')), findsOneWidget);
    expect(find.byKey(const Key('completion.item.Name')), findsOneWidget);
    final first = tab.completion.selectedItem!.label;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester, frames: 2);
    expect(tab.completion.selectedItem!.label, isNot(first));
    await tester.tap(find.byKey(const Key('completion.item.CustomerId')));
    await settle(tester, frames: 3);
    expect(tab.editor.text, 'SELECT c.CustomerId FROM dbo.Customers AS c');
  }, variant: desktop);

  testWidgets('Refresh IntelliSense Cache forgets loaded metadata', (
    tester,
  ) async {
    final factory = FakeSessionFactory(responder: intelliSenseResponder);
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    final tab = container
        .read(workspaceProvider.notifier)
        .newQuery(server, database: 'SalesDb');
    await settle(tester);
    await tab.loadIntelliSense();
    expect(tab.schemaSnapshot.objectsIn('SalesDb'), isNotEmpty);
    tab.refreshIntelliSense();
    expect(tab.schemaSnapshot.objectsIn('SalesDb'), isEmpty);
  });
}

/// Runs the Ctrl+Space command for the active tab.
void completionCommandForTest(dynamic container) {
  final tab = (container.read(workspaceProvider) as WorkspaceState).activeTab;
  tab?.completion.trigger();
}
