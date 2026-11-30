import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/designer/table_designer_controller.dart';
import 'package:sqlserver_manage/src/edit_data/edit_data_controller.dart';
import 'package:sqlserver_manage/src/query/query_tab_controller.dart';
import 'package:sqlserver_manage/src/scripting/generate_scripts_wizard.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';

import 'support/fake_files.dart';
import 'support/fake_scripting.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

class _Harness {
  _Harness(this.container, this.factory, this.scripting, this.files);
  final dynamic container;
  final FakeSessionFactory factory;
  final FakeScriptingService scripting;
  final FakeFileService files;

  WorkspaceState get workspace => container.read(workspaceProvider);

  /// Sessions connected to SalesDb (scripting / delete / rename).
  Iterable<FakeDatabaseSession> get dbSessions =>
      factory.sessions.where((s) => s.database == 'SalesDb');
}

Future<_Harness> _start(WidgetTester tester) async {
  final factory = FakeSessionFactory();
  final scripting = FakeScriptingService();
  final files = FakeFileService();
  final container = await pumpApp(
    tester,
    factory: factory,
    scripting: scripting,
    files: files,
  );
  await connectDirectly(container, factory);
  await settle(tester);
  await tester.tap(find.text('Databases'));
  await settle(tester);
  await tester.tap(find.text('SalesDb'));
  await settle(tester);
  return _Harness(container, factory, scripting, files);
}

Future<void> _rightClick(WidgetTester tester, String text) async {
  // The explorer comes first in the tree (tabs may repeat the name).
  await tester.tap(find.text(text).first, buttons: kSecondaryButton);
  await settle(tester, frames: 4);
}

Future<void> _menu(WidgetTester tester, List<String> path) async {
  for (final label in path) {
    await tester.tap(find.text(label).last);
    await settle(tester, frames: 4);
  }
}

List<String> _clipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

void main() {
  testWidgets('new folders: triggers, sequences, schemas', (tester) async {
    await _start(tester);
    await tester.tap(find.text('Tables'));
    await settle(tester);
    await tester.tap(find.text('dbo.Customers'));
    await settle(tester);
    await tester.tap(find.text('Triggers'));
    await settle(tester);
    expect(find.text('trCustomersAudit'), findsOneWidget);

    await tester.tap(find.text('Programmability'));
    await settle(tester);
    expect(find.text('Sequences'), findsOneWidget);
    expect(find.text('Synonyms'), findsOneWidget);
    expect(find.text('User-Defined Data Types'), findsOneWidget);
    await tester.tap(find.text('Sequences'));
    await settle(tester);
    expect(find.text('dbo.OrderNumbers'), findsOneWidget);

    await tester.tap(find.text('Security').first);
    await settle(tester);
    await tester.tap(find.text('Schemas'));
    await settle(tester);
    expect(find.text('sales'), findsOneWidget);
  });

  testWidgets('Script Table as CREATE To New Query Editor Window', (
    tester,
  ) async {
    final h = await _start(tester);
    await tester.tap(find.text('Tables'));
    await settle(tester);
    await _rightClick(tester, 'dbo.Customers');
    expect(find.text('Edit Top 200 Rows'), findsOneWidget);
    await _menu(tester, ['Script Table as']);
    // Tables have no ALTER in SSMS; the real action list is used.
    expect(find.text('CREATE To'), findsOneWidget);
    expect(find.text('DROP And CREATE To'), findsOneWidget);
    expect(find.text('SELECT To'), findsOneWidget);
    expect(find.text('ALTER To'), findsNothing);
    await _menu(tester, ['CREATE To', 'New Query Editor Window']);

    final (object, action, options) = h.scripting.scripted.single;
    expect(
      object,
      const ObjectRef('dbo', 'Customers', ScriptableObjectType.table),
    );
    expect(action, ScriptAction.create);
    expect(options.useDatabase, 'SalesDb');
    final tab = h.workspace.activeTab!;
    expect(tab.editor.text, contains('-- create dbo.Customers'));
    expect(tab.database, 'SalesDb');
  });

  testWidgets('Script View as ALTER To Clipboard and File', (tester) async {
    final h = await _start(tester);
    final copied = _clipboard(tester);
    await tester.tap(find.text('Views'));
    await settle(tester);
    await _rightClick(tester, 'dbo.ActiveCustomers');
    await _menu(tester, ['Script View as', 'ALTER To', 'Clipboard']);
    expect(copied.single, contains('-- alter dbo.ActiveCustomers'));

    h.files.saveAnswers.add('/scripts/view.sql');
    await _rightClick(tester, 'dbo.ActiveCustomers');
    await _menu(tester, ['Script View as', 'CREATE To', 'File…']);
    expect(h.files.savePrompts.last, 'ActiveCustomers.sql');
    expect(h.files.files['/scripts/view.sql'], contains('-- create'));
  });

  testWidgets('Delete shows the DROP script and runs it after confirming', (
    tester,
  ) async {
    final h = await _start(tester);
    await tester.tap(find.text('Views'));
    await settle(tester);
    await _rightClick(tester, 'dbo.ActiveCustomers');
    await _menu(tester, ['Delete']);
    expect(find.byKey(const Key('oe.deleteDialog')), findsOneWidget);
    expect(find.text('DROP VIEW [dbo].[ActiveCustomers];\nGO'), findsOneWidget);
    await tester.tap(find.byKey(const Key('oe.confirmDelete')));
    await settle(tester);
    final executed = h.dbSessions.expand((s) => s.executed);
    expect(executed, contains('DROP VIEW [dbo].[ActiveCustomers];'));
  });

  testWidgets('Rename table and column use sp_rename', (tester) async {
    final h = await _start(tester);
    await tester.tap(find.text('Tables'));
    await settle(tester);
    await _rightClick(tester, 'dbo.Customers');
    await _menu(tester, ['Rename']);
    await tester.enterText(find.byKey(const Key('oe.renameField')), 'Clients');
    await tester.tap(find.byKey(const Key('oe.renameOk')));
    await settle(tester);
    var session = h.dbSessions.last;
    expect(
      session.executed.last,
      'EXEC sp_rename @objname = @o, @newname = @n;',
    );
    expect(session.executedParameters.last, {
      'o': '[dbo].[Customers]',
      'n': 'Clients',
    });

    await tester.tap(find.text('dbo.Customers'));
    await settle(tester);
    await tester.tap(find.text('Columns'));
    await settle(tester);
    await _rightClick(tester, 'Id (PK, int, not null)');
    await _menu(tester, ['Rename']);
    await tester.enterText(
      find.byKey(const Key('oe.renameField')),
      'CustomerId',
    );
    await tester.tap(find.byKey(const Key('oe.renameOk')));
    await settle(tester);
    session = h.dbSessions.last;
    expect(session.executed.last, contains("@objtype = N'COLUMN'"));
    expect(session.executedParameters.last, {
      'o': '[dbo].[Customers].[Id]',
      'n': 'CustomerId',
    });
  });

  testWidgets('Edit Top 200 Rows, Design and New Table open documents', (
    tester,
  ) async {
    final h = await _start(tester);
    await tester.tap(find.text('Tables'));
    await settle(tester);
    await _rightClick(tester, 'dbo.Customers');
    await _menu(tester, ['Edit Top 200 Rows']);
    expect(h.workspace.activeDocument, isA<EditDataController>());

    await _rightClick(tester, 'dbo.Customers');
    await _menu(tester, ['Design']);
    final designer = h.workspace.activeDocument as TableDesignerController;
    expect(designer.originalName, 'Customers');

    await _rightClick(tester, 'Tables');
    await _menu(tester, ['New Table…']);
    final created = h.workspace.activeDocument as TableDesignerController;
    expect(created.isNew, isTrue);
    expect(h.workspace.tabs, hasLength(3));
    expect(h.workspace.activeTab, isNull, reason: 'not a query window');
  });

  testWidgets('Generate Scripts wizard: specific objects, options, output', (
    tester,
  ) async {
    final h = await _start(tester);
    await _rightClick(tester, 'SalesDb');
    await _menu(tester, ['Tasks', 'Generate Scripts…']);
    expect(find.byKey(const Key('gs.dialog')), findsOneWidget);
    expect(find.text('5 objects will be scripted.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('gs.specific')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('gs.object.dbo.Orders')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('gs.next')));
    await settle(tester, frames: 4);

    // Options.
    await tester.tap(find.byKey(const Key('gs.content')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('Schema and data').last);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('gs.opt.ifNotExists')));
    await tester.ensureVisible(find.byKey(const Key('gs.opt.triggers')));
    await tester.tap(find.byKey(const Key('gs.opt.triggers')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('gs.next')));
    await settle(tester, frames: 4);
    expect(find.byKey(const Key('gs.summary')), findsOneWidget);
    expect(
      find.text('Types of data to script: Schema and data'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('gs.next')));
    await settle(tester);
    expect(find.byKey(const Key('gs.result')), findsOneWidget);
    await tester.tap(find.byKey(const Key('gs.finish')));
    await settle(tester, frames: 4);

    final (objects, options) = h.scripting.generated.single;
    expect(objects.map((o) => o.name), isNot(contains('Orders')));
    expect(objects, hasLength(4));
    expect(options.content, ScriptContent.schemaAndData);
    expect(options.scriptOptions.ifNotExists, isTrue);
    expect(options.scriptOptions.includeTriggers, isFalse);
    expect(options.scriptOptions.useDatabase, 'SalesDb');
    final tab = h.workspace.activeTab as QueryTabController;
    expect(tab.editor.text, contains('-- create dbo.Customers'));
  });

  testWidgets('Generate Scripts can be cancelled and saved to a file', (
    tester,
  ) async {
    final h = await _start(tester);
    h.scripting.generateGate = Completer<void>();
    await _rightClick(tester, 'SalesDb');
    await _menu(tester, ['Tasks', 'Generate Scripts…']);
    await tester.tap(find.byKey(const Key('gs.next')));
    await settle(tester, frames: 4);
    await tester.ensureVisible(find.byKey(const Key('gs.output.file')));
    await tester.tap(find.byKey(const Key('gs.output.file')));
    await settle(tester, frames: 4);
    h.files.saveAnswers.add('/out/SalesDb.sql');
    await tester.tap(find.byKey(const Key('gs.next')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('gs.next')));
    await settle(tester, frames: 4);
    expect(find.byKey(const Key('gs.stop')), findsOneWidget);
    await tester.tap(find.byKey(const Key('gs.stop')));
    h.scripting.generateGate!.complete();
    await settle(tester);
    expect(find.text('Scripting was cancelled.'), findsOneWidget);
    expect(h.files.files.containsKey('/out/SalesDb.sql'), isFalse);
    await tester.tap(find.byKey(const Key('gs.finish')));
    await settle(tester, frames: 4);
  });

  test('wizard choices map to GenerateScriptsOptions', () {
    final c = GenerateScriptsChoices()
      ..content = ScriptContent.dataOnly
      ..includeDrops = true
      ..useDatabase = false
      ..includeCollation = false;
    final o = c.toOptions('Sales');
    expect(o.content, ScriptContent.dataOnly);
    expect(o.includeDrops, isTrue);
    expect(o.scriptOptions.useDatabase, isNull);
    expect(o.scriptOptions.includeCollation, isFalse);
    expect(o.scriptOptions.includeIndexes, isTrue);
    expect(
      GenerateScriptsChoices().toOptions('Sales').scriptOptions.useDatabase,
      'Sales',
    );
  });
}
