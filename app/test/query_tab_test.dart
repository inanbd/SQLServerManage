import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

void main() {
  testWidgets('executing a query renders the grid and the Messages tab', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);

    final tab = container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester);
    tab.editor.text = 'SELECT Id, Name, Price FROM dbo.Products;';

    await tester.tap(find.byKey(const Key('toolbar.execute')));
    await settle(tester);

    // Grid: headers, values, NULL rendering, row numbers.
    expect(find.text('Price'), findsOneWidget);
    expect(find.text('Widget'), findsOneWidget);
    expect(find.text('9.99'), findsOneWidget);
    expect(find.text('NULL'), findsOneWidget);
    expect(find.text('2'), findsWidgets);
    expect(find.text('2 rows'), findsOneWidget);
    expect(find.text('Query executed successfully.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('results.tab.messages')));
    await settle(tester);
    expect(find.text('(2 rows affected)'), findsOneWidget);
    expect(find.textContaining('Completion time: '), findsOneWidget);
  });

  testWidgets('errors are mapped to editor lines across GO batches', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    final tab = container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester);

    // The second batch starts on editor line 3; the server reports line 3
    // of the batch, which is editor line 5.
    tab.editor.text =
        'PRINT 1\nGO\n\n-- second batch\nSELECT * FROM missing_table;';
    await tester.tap(find.byKey(const Key('toolbar.execute')));
    await settle(tester);

    expect(tab.messages.map((m) => m.text), contains('hello'));
    expect(
      find.textContaining('Msg 208, Level 16, State 1, Line 5'),
      findsOneWidget,
    );
    expect(
      find.textContaining("Invalid object name 'missing_table'."),
      findsOneWidget,
    );
    expect(find.text('Query completed with errors.'), findsOneWidget);
    // Two batches were sent separately.
    final session = factory.sessions.last;
    expect(session.executed.where((s) => s.contains('PRINT')), hasLength(1));
    expect(
      session.executed.where((s) => s.contains('missing_table')),
      hasLength(1),
    );
  });

  testWidgets('USE updates the tab database and the status bar', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    final tab = container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester);

    tab.editor.text = 'USE [SalesDb];';
    await tester.tap(find.byKey(const Key('toolbar.execute')));
    await settle(tester);

    expect(tab.database, 'SalesDb');
    expect(
      find.descendant(
        of: find.byKey(const Key('status.database')),
        matching: find.text('SalesDb'),
      ),
      findsOneWidget,
    );
    expect(tab.messages.first.text, 'Commands completed successfully.');
  });
}
