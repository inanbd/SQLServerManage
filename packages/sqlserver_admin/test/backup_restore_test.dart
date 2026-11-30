// Backup and restore against a real SQL Server.
// Skipped unless MSSQL_SERVER and MSSQL_PASSWORD are set.
@Tags(['integration'])
library;

import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_tds/sqlserver_tds.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late SqlConnection admin;
  late ServerCapabilities caps;
  late String dir;

  setUpAll(() async {
    if (skipReason != null) return;
    admin = await connect();
    caps = await ServerCapabilities.detect(runnerOf(admin));
    dir = caps.defaultBackupPath!;
    for (final db in ['BkTest', 'BkCopy', 'BkCopy2']) {
      await dropDatabase(admin, db);
      await admin.query(
          'EXEC msdb.dbo.sp_delete_database_backuphistory '
          '@database_name = @db',
          parameters: {'db': db});
    }
  });

  tearDownAll(() async {
    if (skipReason != null) return;
    await admin.close();
  });

  test('server capabilities', () async {
    expect(caps.engineEdition, 3);
    expect(caps.majorVersion, greaterThanOrEqualTo(16));
    expect(caps.supportsDiskBackup, isTrue);
    expect(caps.hasAgent, isTrue);
    expect(caps.isAgentRunning, isTrue);
    expect(caps.isSysAdmin, isTrue);
    expect(caps.defaultBackupPath, isNot(endsWith('/')));
  }, skip: skipReason);

  test(
      'full + differential + log backups, point-in-time restore from '
      'history and restore from file headers', () async {
    await admin.query(
        'CREATE DATABASE BkTest; ALTER DATABASE BkTest SET RECOVERY FULL;');
    final db = await connect('BkTest');
    addTearDown(db.close);
    await db.query('CREATE TABLE dbo.T (i int); INSERT dbo.T VALUES (1);');

    // Runs a backup through the streaming API, collecting progress.
    Future<List<int>> backup(BackupOptions o) async {
      final progress = <int>[];
      await for (final e in admin.execute(backupScript(o))) {
        if (e is MessageReceived) {
          if (e.message.isError) throw SqlServerException([e.message]);
          final p = parseProgressMessage(e.message);
          if (p != null) progress.add(p);
        }
      }
      return progress;
    }

    final full = '$dir/BkTest_full.bak';
    final fullProgress = await backup(BackupOptions(
        database: 'BkTest',
        destinations: [full],
        overwrite: true,
        verify: true,
        statsPercent: 25));
    expect(fullProgress, contains(100));
    expect(fullProgress.where((p) => p < 100), isNotEmpty);

    await db.query('INSERT dbo.T VALUES (2);');
    await backup(BackupOptions(
        database: 'BkTest',
        type: BackupType.differential,
        destinations: ['$dir/BkTest_diff.bak'],
        overwrite: true));
    await db.query('INSERT dbo.T VALUES (3);');
    await backup(BackupOptions(
        database: 'BkTest',
        type: BackupType.log,
        destinations: ['$dir/BkTest_log1.trn'],
        overwrite: true));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    final pointInTime =
        ((await admin.query('SELECT SYSDATETIME()')).scalar as SqlDateTime)
            .toDateTime();
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    await db.query('INSERT dbo.T VALUES (4);');
    await backup(BackupOptions(
        database: 'BkTest',
        type: BackupType.log,
        destinations: ['$dir/BkTest_log2.trn'],
        overwrite: true));

    final history = await backupHistory(runnerOf(admin), 'BkTest');
    expect(history.map((h) => h.type), [
      BackupType.log,
      BackupType.log,
      BackupType.differential,
      BackupType.full,
    ]);
    expect(history.last.paths, [full]);

    // Point-in-time restore under a new name, files relocated.
    final files = await readBackupFileList(runnerOf(admin), full);
    expect(files.map((f) => f.isLog), [false, true]);
    final plan = (await planRestoreFromHistory(runnerOf(admin), 'BkTest',
            targetDatabase: 'BkCopy', pointInTime: pointInTime))
        .copyWith(
            relocate: relocateFiles(
                files, 'BkCopy', caps.defaultDataPath!, caps.defaultLogPath!));
    expect(plan.steps.map((s) => s.type), [
      BackupType.full,
      BackupType.differential,
      BackupType.log,
      BackupType.log,
    ]);
    expect(plan.stopAt, pointInTime);
    final script = restoreScript(plan);
    expect(script,
        contains("MOVE N'BkTest' TO N'${caps.defaultDataPath}/BkCopy.mdf'"));
    expect(script, contains('STOPAT'));
    final restoreProgress = <int>[];
    await for (final e in admin.execute(script)) {
      if (e is MessageReceived) {
        if (e.message.isError) fail(e.message.format());
        final p = parseProgressMessage(e.message);
        if (p != null) restoreProgress.add(p);
      }
    }
    expect(restoreProgress, contains(100));
    expect(
        (await admin.query('SELECT i FROM BkCopy.dbo.T ORDER BY i'))
            .first
            .rows
            .map((r) => r.single),
        [1, 2, 3]);

    // From the files' headers, no point in time: everything.
    final headers = <String, List<BackupHeader>>{};
    for (final f in [
      'BkTest_full.bak',
      'BkTest_diff.bak',
      'BkTest_log1.trn',
      'BkTest_log2.trn'
    ]) {
      headers['$dir/$f'] = await readBackupHeaders(runnerOf(admin), '$dir/$f');
    }
    expect(headers['$dir/BkTest_full.bak']!.single.databaseName, 'BkTest');
    final fromFiles = planRestoreFromHeaders('BkCopy2', headers).copyWith(
        relocate: relocateFiles(
            files, 'BkCopy2', caps.defaultDataPath!, caps.defaultLogPath!));
    expect(fromFiles.steps.length, 4);
    expect(fromFiles.stopAt, isNull);
    await admin.query(restoreScript(fromFiles));
    expect((await admin.query('SELECT COUNT(*) FROM BkCopy2.dbo.T')).scalar, 4);

    // Replace a database someone is using.
    final user = await connect('BkCopy');
    addTearDown(() => user.close().catchError((_) {}));
    await admin.query(restoreScript(fromFiles.copyWith(
        targetDatabase: 'BkCopy',
        relocate: relocateFiles(
            files, 'BkCopy', caps.defaultDataPath!, caps.defaultLogPath!),
        replace: true,
        closeExistingConnections: true)));
    expect((await admin.query('SELECT COUNT(*) FROM BkCopy.dbo.T')).scalar, 4);
    expect(
        (await admin.query(
                "SELECT user_access_desc FROM sys.databases WHERE name = 'BkCopy'"))
            .scalar,
        'MULTI_USER');

    for (final d in ['BkTest', 'BkCopy', 'BkCopy2']) {
      await dropDatabase(admin, d);
    }
  }, skip: skipReason);

  test('scripts', () {
    final s = backupScript(const BackupOptions(
        database: "O'Neil",
        destinations: [
          '/b/1.bak',
          'https://acct.blob.core.windows.net/c/2.bak'
        ],
        type: BackupType.differential,
        copyOnly: true,
        compression: true));
    expect(
        s,
        startsWith(
            "BACKUP DATABASE [O'Neil]\nTO DISK = N'/b/1.bak', URL = N'https://"));
    expect(
        s, contains('COPY_ONLY, DIFFERENTIAL, COMPRESSION, CHECKSUM, NOINIT'));
    expect(s, contains("NAME = N'O''Neil-Differential Database Backup'"));
    expect(
        parseProgressMessage(const SqlMessage(
            number: 3211,
            state: 1,
            severity: 0,
            message: '30 percent processed.',
            isError: false)),
        30);
  });
}
