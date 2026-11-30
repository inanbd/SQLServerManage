import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/query/query_tab_controller.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'support/fake_admin.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

/// BACKUP/RESTORE report STATS progress, then completion messages.
List<QueryEvent> _responder(String sql, FakeDatabaseSession s) {
  final lower = sql.toLowerCase();
  if (lower.startsWith('backup') ||
      lower.contains('\nbackup ') ||
      lower.contains('restore database')) {
    SqlMessage info(String text) => SqlMessage(
      number: 3211,
      state: 1,
      severity: 0,
      message: text,
      isError: false,
    );
    return [
      MessageReceived(info('10 percent processed.')),
      MessageReceived(info('60 percent processed.')),
      MessageReceived(info('100 percent processed.')),
      const StatementCompleted(hasError: false, isFinal: true),
    ];
  }
  return fakeCatalogResponder(sql, s);
}

Future<void> _rightClick(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first, buttons: kSecondaryButton);
  await settle(tester, frames: 4);
}

Future<void> _menu(WidgetTester tester, List<String> path) async {
  for (final label in path) {
    await tester.tap(find.text(label).last);
    await settle(tester, frames: 4);
  }
}

Iterable<String> _allExecuted(FakeSessionFactory f) =>
    f.sessions.expand((s) => s.executed);

void main() {
  testWidgets('Back Up: defaults, log type, script and run with progress', (
    tester,
  ) async {
    final factory = FakeSessionFactory(responder: _responder);
    final admin = FakeAdminService()
      ..backupSets = [
        BackupSetInfo(
          backupSetId: 7,
          database: 'SalesDb',
          type: BackupType.full,
          start: DateTime(2026, 11, 1, 2),
          finish: DateTime(2026, 11, 1, 2, 1),
          sizeBytes: 5 * 1024 * 1024,
          firstLsn: '1000',
          lastLsn: '2000',
          databaseBackupLsn: null,
          isCopyOnly: false,
          paths: const ['/var/opt/mssql/data/SalesDb.bak'],
          position: 1,
          name: 'SalesDb-Full',
        ),
      ];
    final container = await pumpApp(tester, factory: factory, admin: admin);
    await connectDirectly(container, factory);
    await settle(tester);
    await tester.tap(find.text('Databases'));
    await settle(tester);

    await _rightClick(tester, 'SalesDb');
    await _menu(tester, ['Tasks', 'Back Up…']);
    await settle(tester);
    expect(find.byKey(const Key('backup.dialog')), findsOneWidget);
    expect(
      find.text('/var/opt/mssql/data/SalesDb.bak'),
      findsWidgets,
      reason: 'default destination in the default backup folder',
    );

    // Transaction log: the default file switches to .trn.
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('backup.type')),
        matching: find.text('Log'),
      ),
    );
    await settle(tester, frames: 4);
    expect(find.text('/var/opt/mssql/data/SalesDb.trn'), findsWidgets);

    // Script to a new query window.
    await tester.tap(find.byKey(const Key('admin.script')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.script.query')));
    await settle(tester);
    final tab = container.read(workspaceProvider).activeTab!;
    expect(tab.editor.text, contains('BACKUP LOG [SalesDb]'));
    expect(
      tab.editor.text,
      contains("TO DISK = N'/var/opt/mssql/data/SalesDb.trn'"),
    );
    expect(find.byKey(const Key('backup.dialog')), findsNothing);

    // Again, full backup with history page, then OK runs it.
    await _rightClick(tester, 'SalesDb');
    await _menu(tester, ['Tasks', 'Back Up…']);
    await settle(tester);
    await tester.tap(find.byKey(const Key('admin.page.History')));
    await settle(tester, frames: 4);
    expect(
      find.descendant(
        of: find.byKey(const Key('backup.history')),
        matching: find.text('/var/opt/mssql/data/SalesDb.bak'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('admin.page.Backup Options')));
    await settle(tester, frames: 4);
    await tester.enterText(find.byKey(const Key('backup.name')), 'Nightly');
    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    expect(find.byKey(const Key('backup.dialog')), findsNothing);
    final backup = _allExecuted(factory).lastWhere((s) => s.contains('BACKUP'));
    expect(backup, contains('BACKUP DATABASE [SalesDb]'));
    expect(backup, contains("NAME = N'Nightly'"));
    expect(backup, contains('STATS = 10'));
    expect(find.textContaining('completed successfully'), findsOneWidget);
    expect(admin.calls, contains('backupHistory:SalesDb'));
  });

  testWidgets('Restore from device: headers, plan, files, options, run', (
    tester,
  ) async {
    final factory = FakeSessionFactory(responder: _responder);
    const path = '/var/opt/mssql/data/SalesDb.bak';
    final admin = FakeAdminService()
      ..headers = {
        path: [
          BackupHeader(
            position: 1,
            type: BackupType.full,
            databaseName: 'SalesDb',
            start: DateTime(2026, 11, 1, 2),
            finish: DateTime(2026, 11, 1, 2, 1),
            firstLsn: '1000',
            lastLsn: '2000',
            databaseBackupLsn: '0',
            checkpointLsn: '1500',
            isCopyOnly: false,
            name: 'SalesDb-Full',
          ),
          BackupHeader(
            position: 2,
            type: BackupType.log,
            databaseName: 'SalesDb',
            start: DateTime(2026, 11, 1, 3),
            finish: DateTime(2026, 11, 1, 3, 1),
            firstLsn: '2000',
            lastLsn: '3000',
            databaseBackupLsn: '1500',
            checkpointLsn: '1500',
            isCopyOnly: false,
            name: 'SalesDb-Log',
          ),
        ],
      };
    final container = await pumpApp(tester, factory: factory, admin: admin);
    await connectDirectly(container, factory);
    await settle(tester);

    await _rightClick(tester, 'Databases');
    await _menu(tester, ['Restore Database…']);
    await settle(tester);
    expect(find.byKey(const Key('restore.dialog')), findsOneWidget);

    await tester.tap(find.byKey(const Key('restore.source.device')));
    await settle(tester, frames: 4);
    await tester.enterText(find.byKey(const Key('restore.devicePath')), path);
    await tester.tap(find.byKey(const Key('restore.addDevice')));
    await settle(tester);
    expect(admin.calls, contains('readBackupHeaders:$path'));
    expect(find.byKey(const Key('restore.step.0')), findsOneWidget);
    expect(find.byKey(const Key('restore.step.1')), findsOneWidget);

    // Restore as a copy: new name, files relocated.
    await tester.enterText(
      find.byKey(const Key('restore.target')),
      'SalesCopy',
    );
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('admin.page.Files')));
    await settle(tester, frames: 4);
    expect(find.byKey(const Key('restore.file.SalesDb')), findsOneWidget);
    expect(find.byKey(const Key('restore.file.SalesDb_log')), findsOneWidget);

    await tester.tap(find.byKey(const Key('admin.page.Options')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('restore.closeConnections')));
    await settle(tester, frames: 4);

    await tester.tap(find.byKey(const Key('admin.ok')));
    await settle(tester);
    expect(find.byKey(const Key('restore.dialog')), findsNothing);
    final restore = _allExecuted(factory)
        .where((s) => s.contains('RESTORE'))
        .join('\n');
    expect(restore, contains('RESTORE DATABASE [SalesCopy]'));
    expect(restore, contains('RESTORE LOG [SalesCopy]'));
    expect(restore, contains('MOVE'));
    expect(find.textContaining('restored successfully'), findsOneWidget);
  });

  testWidgets('Backup and Restore are hidden on Azure SQL Database', (
    tester,
  ) async {
    List<QueryEvent> azure(String sql, FakeDatabaseSession s) {
      if (sql.contains("SERVERPROPERTY('EngineEdition')")) {
        return resultSet(
          [col('engine_edition', 'int'), col('major_version', 'int')],
          [
            [5, 12],
          ],
        );
      }
      return fakeCatalogResponder(sql, s);
    }

    final factory = FakeSessionFactory(responder: azure);
    final container = await pumpApp(tester, factory: factory);
    await connectDirectly(container, factory);
    await settle(tester);
    expect(find.text('SQL Server Agent'), findsNothing);
    await tester.tap(find.text('Databases'));
    await settle(tester);
    await _rightClick(tester, 'SalesDb');
    await tester.tap(find.text('Tasks').last);
    await settle(tester, frames: 4);
    expect(find.text('Back Up…'), findsNothing);
    expect(find.text('Generate Scripts…'), findsOneWidget);
    expect(
      container.read(workspaceProvider).tabs.whereType<QueryTabController>(),
      isEmpty,
    );
  });
}
