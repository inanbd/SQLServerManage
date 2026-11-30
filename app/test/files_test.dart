import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_files.dart';
import 'support/fixtures.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

void main() {
  testWidgets('open a .sql file, edit (dirty *), save, reopen reuses tab', (
    tester,
  ) async {
    final files = FakeFileService()
      ..files['/work/report.sql'] = 'SELECT 1;'
      ..openAnswers.add('/work/report.sql');
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory, files: files);
    await connectDirectly(container, factory);

    await ctrl(tester, LogicalKeyboardKey.keyO);
    await settle(tester);
    final tab = container.read(workspaceProvider).activeTab!;
    expect(tab.filePath, '/work/report.sql');
    expect(tab.editor.text, 'SELECT 1;');
    expect(tab.isDirty, isFalse);
    expect(find.text('report.sql'), findsOneWidget);

    tab.editor.text = 'SELECT 2;';
    await settle(tester, frames: 2);
    expect(tab.isDirty, isTrue);
    expect(find.text('report.sql*'), findsOneWidget);

    await ctrl(tester, LogicalKeyboardKey.keyS);
    await settle(tester);
    expect(files.files['/work/report.sql'], 'SELECT 2;');
    expect(tab.isDirty, isFalse);
    expect(find.text('report.sql'), findsOneWidget);
    expect(files.savePrompts, isEmpty); // saved in place, no dialog

    // Opening the same file again activates the existing tab.
    files.openAnswers.add('/work/report.sql');
    await ctrl(tester, LogicalKeyboardKey.keyO);
    await settle(tester);
    expect(container.read(workspaceProvider).tabs, hasLength(1));
  });

  testWidgets('save of an untitled tab asks for a path', (tester) async {
    final files = FakeFileService()..saveAnswers.add('/work/new');
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory, files: files);
    final server = await connectDirectly(container, factory);
    final tab = container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester);
    tab.editor.text = 'PRINT 1';
    await settle(tester, frames: 2);
    expect(find.text('SQLQuery1.sql*'), findsOneWidget);

    await ctrl(tester, LogicalKeyboardKey.keyS);
    await settle(tester);
    expect(files.savePrompts, ['SQLQuery1.sql']);
    expect(files.files['/work/new.sql'], 'PRINT 1');
    expect(find.text('new.sql'), findsOneWidget);
  });

  testWidgets('closing a dirty tab asks: Cancel keeps it, Don\'t Save closes', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    final tab = container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester);
    tab.editor.text = 'SELECT 1';
    await settle(tester, frames: 2);

    await tester.tap(find.byTooltip('Close').first);
    await settle(tester);
    expect(find.byKey(const Key('dialog.saveChanges')), findsOneWidget);
    await tester.tap(find.byKey(const Key('dialog.saveChanges.cancel')));
    await settle(tester);
    expect(container.read(workspaceProvider).tabs, hasLength(1));

    await tester.tap(find.byTooltip('Close').first);
    await settle(tester);
    await tester.tap(find.byKey(const Key('dialog.saveChanges.discard')));
    await settle(tester);
    expect(container.read(workspaceProvider).tabs, isEmpty);
  });

  testWidgets('opening a .sqlplan shows the plan viewer', (tester) async {
    final xml = planFixture('estimated_join.sqlplan');
    final files = FakeFileService()
      ..files['/plans/q.sqlplan'] = xml
      ..openAnswers.add('/plans/q.sqlplan');
    final factory = FakeSessionFactory();
    await pumpApp(tester, factory: factory, files: files);
    await ctrl(tester, LogicalKeyboardKey.keyO);
    await settle(tester);
    expect(find.text('q.sqlplan'), findsOneWidget);
    expect(find.byKey(const Key('plan.header.1')), findsOneWidget);
  });
}
