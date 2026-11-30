import 'package:flutter_test/flutter_test.dart';
import 'package:sqlserver_manage/src/object_explorer/explorer_loader.dart';
import 'package:sqlserver_manage/src/object_explorer/explorer_node.dart';
import 'package:sqlserver_manage/src/object_explorer/scripting.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

void main() {
  testWidgets('expands Databases, tables and columns lazily', (tester) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    await connectDirectly(container, factory);
    await settle(tester);

    expect(
      find.text('localhost,1433 (SQL Server 16.0.4135 - sa)'),
      findsOneWidget,
    );
    expect(find.text('Databases'), findsOneWidget);
    expect(find.text('Security'), findsOneWidget);

    await tester.tap(find.text('Databases'));
    await settle(tester);
    expect(find.text('System Databases'), findsOneWidget);
    expect(find.text('SalesDb'), findsOneWidget);
    expect(
      find.text('master'),
      findsNothing,
      reason: 'system DBs are in a folder',
    );

    await tester.tap(find.text('SalesDb'));
    await settle(tester);
    await tester.tap(find.text('Tables'));
    await settle(tester);
    expect(find.text('dbo.Customers'), findsOneWidget);

    await tester.tap(find.text('dbo.Customers'));
    await settle(tester);
    await tester.tap(find.text('Columns'));
    await settle(tester);
    expect(find.text('Id (PK, int, not null)'), findsOneWidget);
    expect(find.text('Name (nvarchar(100), null)'), findsOneWidget);

    // Database-scoped queries use three-part names.
    final explorerSql = factory.sessions.first.executed.join('\n');
    expect(explorerSql, contains('[SalesDb].sys.tables'));
  });

  testWidgets('Select Top 1000 Rows opens a tab and runs it', (tester) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(tester, factory: factory);
    final server = await connectDirectly(container, factory);
    await settle(tester);

    final node = ExplorerNode(
      id: 't',
      kind: ExplorerNodeKind.table,
      label: 'dbo.Customers',
      database: 'SalesDb',
      schema: 'dbo',
      name: 'Customers',
    );
    final script = await ExplorerScripts(server.explorerSession)
        .selectTopRows(node);
    expect(script, contains('SELECT TOP (1000) [Id]\n      ,[Name]'));
    expect(script, contains('FROM [SalesDb].[dbo].[Customers]'));

    final tab = container
        .read(workspaceProvider.notifier)
        .newQuery(server, database: 'SalesDb', text: script, execute: true);
    await settle(tester);
    expect(tab.resultSets, hasLength(1));
    expect(find.text('Widget'), findsOneWidget);
  });

  test('formats column types like SSMS', () {
    expect(formatColumnType('nvarchar', -1, 0, 0), 'nvarchar(max)');
    expect(formatColumnType('nchar', 20, 0, 0), 'nchar(10)');
    expect(formatColumnType('varbinary', 16, 0, 0), 'varbinary(16)');
    expect(formatColumnType('decimal', 9, 18, 2), 'decimal(18,2)');
    expect(formatColumnType('datetime2', 8, 27, 7), 'datetime2(7)');
    expect(formatColumnType('int', 4, 10, 0), 'int');
    expect(
      columnLabel(
        name: 'CustomerId',
        typeName: 'int',
        maxLength: 4,
        precision: 10,
        scale: 0,
        nullable: false,
        isForeignKey: true,
      ),
      'CustomerId (FK, int, not null)',
    );
  });
}
