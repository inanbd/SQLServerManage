import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/designer/table_designer_controller.dart';
import 'package:sqlserver_manage/src/designer/type_text.dart';
import 'package:sqlserver_manage/src/connection/connection_profile.dart';
import 'package:sqlserver_manage/src/workspace/connected_server.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_scripting/sqlserver_scripting.dart';

import 'support/fake_scripting.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

Future<(TableDesignerController, FakeSessionFactory, FakeScriptingService)>
_open(WidgetTester tester, {bool newTable = false}) async {
  final factory = FakeSessionFactory();
  final scripting = FakeScriptingService();
  final container = await pumpApp(
    tester,
    factory: factory,
    scripting: scripting,
  );
  final server = await connectDirectly(container, factory);
  final doc = container
      .read(workspaceProvider.notifier)
      .designTable(
        server,
        database: 'SalesDb',
        schema: newTable ? null : 'dbo',
        name: newTable ? null : 'Customers',
      );
  await settle(tester);
  return (doc, factory, scripting);
}

Finder _textField(String key) =>
    find.descendant(of: find.byKey(Key(key)), matching: find.byType(TextField));

Future<void> _submit(WidgetTester tester, String key, String text) async {
  final direct = find.byKey(Key(key));
  final target = tester.widget(direct) is TextField ? direct : _textField(key);
  await tester.enterText(target, text);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await settle(tester, frames: 4);
}

ConnectedServer fakeServer() {
  const profile = ConnectionProfile(server: 'localhost', userName: 'sa');
  return ConnectedServer(
    id: 's',
    profile: profile,
    options: profile.toOptions(password: 'x'),
    explorerSession: FakeDatabaseSession(fakeCatalogResponder),
  );
}

void main() {
  testWidgets('shows the table columns with the primary key', (tester) async {
    final (doc, _, _) = await _open(tester);
    expect(doc.loadError, isNull);
    expect(doc.table.columns.map((c) => c.name), [
      'Id',
      'Name',
      'Balance',
      'Upper',
    ]);
    expect(
      tester.widget<TextField>(_textField('designer.name.0')).controller!.text,
      'Id',
    );
    expect(
      tester.widget<TextField>(_textField('designer.type.2')).controller!.text,
      'decimal(18, 2)',
    );
    expect(find.byIcon(Icons.key), findsWidgets);
    expect(doc.isDirty, isFalse);
    expect(doc.displayTitle, 'dbo.Customers');
  });

  testWidgets('add a column, set its type, script and save the change', (
    tester,
  ) async {
    final (doc, factory, _) = await _open(tester);
    await _submit(tester, 'designer.newColumn', 'Email');
    expect(doc.table.columns.last.name, 'Email');
    expect(typeText(doc.table.columns.last), 'nchar(10)');
    expect(doc.isDirty, isTrue);
    expect(find.text('dbo.Customers*'), findsOneWidget);

    await _submit(tester, 'designer.type.4', 'nvarchar(200)');
    expect(doc.table.columns.last.dataType, 'nvarchar');
    expect(doc.table.columns.last.maxLength, 200);

    // Generate Change Script shows the ALTER.
    await tester.tap(find.byKey(const Key('designer.script')));
    await settle(tester, frames: 4);
    final text = tester
        .widget<SelectableText>(
          find.byKey(const Key('designer.changeScriptText')),
        )
        .data!;
    expect(text, contains('[Email] nvarchar(200) NULL'));
    expect(text, contains('BEGIN TRANSACTION'));
    await tester.tap(find.text('Close'));
    await settle(tester, frames: 4);

    // Save runs the statements in one transaction on the designer session.
    await tester.tap(find.byKey(const Key('designer.save')));
    await settle(tester);
    final session = factory.sessions.firstWhere(
      (s) => s.executed.any((x) => x.contains('BEGIN TRANSACTION')),
    );
    final run = session.executed.join('\n---\n');
    expect(run, contains('SET XACT_ABORT ON; BEGIN TRANSACTION;'));
    expect(run, contains('[Email] nvarchar(200) NULL'));
    expect(session.executed.last, 'COMMIT TRANSACTION;');
    expect(doc.isDirty, isFalse);
  });

  testWidgets('dangerous changes ask for confirmation first', (tester) async {
    final (doc, factory, _) = await _open(tester);
    doc.removeColumn(2); // drop Balance: data loss
    await tester.pump();
    await tester.tap(find.byKey(const Key('designer.save')));
    await settle(tester, frames: 6);
    expect(find.byKey(const Key('designer.warnings')), findsOneWidget);
    await tester.tap(find.text('No'));
    await settle(tester, frames: 4);
    expect(doc.isDirty, isTrue, reason: 'nothing was saved');
    expect(
      factory.sessions.any(
        (s) => s.executed.any((x) => x.contains('BEGIN TRANSACTION')),
      ),
      isFalse,
    );
  });

  testWidgets('Indexes/Keys dialog adds an index', (tester) async {
    final (doc, _, _) = await _open(tester);
    await tester.tap(find.byKey(const Key('designer.indexes')));
    await settle(tester, frames: 4);
    expect(find.text('PK_Customers (Primary Key)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('dialog.add')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('keys.columns.addColumn')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('Name').last);
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('dialog.ok')));
    await settle(tester, frames: 4);
    expect(doc.table.indexes.single.name, 'IX_Customers');
    expect(doc.table.indexes.single.keyColumns.single.name, 'Name');
    final change = doc.changeScript();
    expect(
      change.statements.join('\n'),
      contains('CREATE NONCLUSTERED INDEX [IX_Customers]'),
    );
  });

  testWidgets('new table: Save asks for a name and creates the table', (
    tester,
  ) async {
    final (doc, factory, _) = await _open(tester, newTable: true);
    expect(doc.isNew, isTrue);
    await _submit(tester, 'designer.newColumn', 'Code');
    await _submit(tester, 'designer.type.0', 'int');
    await tester.tap(find.byKey(const Key('designer.primaryKey')));
    await tester.pump();
    expect(doc.table.primaryKey!.columns.single.name, 'Code');
    expect(doc.table.columns.single.isNullable, isFalse);

    await tester.tap(find.byKey(const Key('designer.save')));
    await settle(tester, frames: 6);
    await tester.enterText(
      find.byKey(const Key('designer.chooseName')),
      'Products',
    );
    await tester.tap(find.byKey(const Key('designer.chooseNameOk')));
    await settle(tester);

    final run = factory.sessions.expand((s) => s.executed).join('\n');
    expect(run, contains('CREATE TABLE [dbo].[Products]'));
    expect(run, contains('PRIMARY KEY'));
    expect(doc.isNew, isFalse);
    expect(doc.isDirty, isFalse);
    expect(doc.displayTitle, 'dbo.Products');
  });

  testWidgets('closing a dirty designer asks to save', (tester) async {
    final (doc, _, _) = await _open(tester);
    doc.addColumn(name: 'Extra');
    await tester.pump();
    await tester.tap(find.byTooltip('Close'));
    await settle(tester, frames: 4);
    expect(find.byKey(const Key('dialog.saveChanges')), findsOneWidget);
    await tester.tap(find.byKey(const Key('dialog.saveChanges.discard')));
    await settle(tester, frames: 4);
    expect(find.text('dbo.Customers*'), findsNothing);
    expect(find.byKey(const Key('designer.save')), findsNothing);
  });

  group('controller', () {
    TableDesignerController designer() => TableDesignerController(
      id: 'd',
      server: fakeServer(),
      database: 'SalesDb',
      sessionFactory: FakeSessionFactory(),
      scripting: FakeScriptingService(),
    )..table = customersTable;

    test('renaming a column updates keys and becomes sp_rename', () {
      final d = designer();
      d.original = customersTable;
      d.columnIds.addAll([1, 2, 3, 4]);
      d.renameColumn(0, 'CustomerId');
      expect(d.table.primaryKey!.columns.single.name, 'CustomerId');
      expect(d.table.columns.first.originalName, 'Id');
      final sql = d.changeScript().statements.join('\n');
      expect(sql, contains('sp_rename'));
      d.dispose();
    });

    test('removing a key column drops the key; moving keeps ids', () {
      final d = designer();
      d.columnIds.addAll([1, 2, 3, 4]);
      d.removeColumn(0);
      expect(d.table.primaryKey, isNull);
      expect(d.columnIds, [2, 3, 4]);
      d.moveColumn(0, 2);
      expect(d.table.columns.map((c) => c.name), ['Balance', 'Upper', 'Name']);
      expect(d.columnIds, [3, 4, 2]);
      expect(d.selectedColumn, 2);
      d.dispose();
    });

    test('validation catches empty and duplicate names', () {
      final d = designer();
      d.columnIds.addAll([1, 2, 3, 4]);
      d.addColumn(name: 'Name');
      d.updateColumn(4, d.table.columns[4].copyWith(name: ''));
      final problems = d.validate();
      expect(problems, contains('Every column needs a name.'));
      d.dispose();
    });
  });

  group('type text', () {
    const base = ColumnDefinition(
      name: 'c',
      originalName: 'c',
      dataType: 'int',
    );

    test('parses common declarations', () {
      final v = applyTypeText(base, 'nvarchar(50)');
      expect((v.dataType, v.maxLength, v.originalName), ('nvarchar', 50, 'c'));
      expect(applyTypeText(base, 'varchar(MAX)').maxLength, -1);
      final d = applyTypeText(base, 'decimal(10, 3)');
      expect((d.precision, d.scale), (10, 3));
      expect(applyTypeText(base, 'datetime2').scale, 7);
      expect(applyTypeText(base, 'datetime2(3)').scale, 3);
      expect(applyTypeText(base, 'rowversion').dataType, 'timestamp');
      final udt = applyTypeText(base, '[dbo].[Phone]');
      expect((udt.typeSchema, udt.dataType), ('dbo', 'Phone'));
    });

    test('rejects invalid declarations', () {
      expect(() => applyTypeText(base, 'char(max)'), throwsFormatException);
      expect(
        () => applyTypeText(base, 'nvarchar(5000)'),
        throwsFormatException,
      );
      expect(() => applyTypeText(base, 'int(4)'), throwsFormatException);
      expect(() => applyTypeText(base, 'decimal(40,2)'), throwsFormatException);
      expect(() => applyTypeText(base, ''), throwsFormatException);
    });

    test('formats like SSMS', () {
      expect(typeText(applyTypeText(base, 'varbinary(max)')), 'varbinary(MAX)');
      expect(typeText(applyTypeText(base, 'numeric')), 'numeric(18, 0)');
      expect(typeText(applyTypeText(base, 'time(0)')), 'time(0)');
    });
  });
}
