import 'package:sqlserver_tds/sqlserver_tds.dart';

import 'backup.dart';

/// One backup set inside a backup file (`RESTORE HEADERONLY`).
class BackupHeader {
  const BackupHeader({
    required this.position,
    required this.type,
    required this.databaseName,
    required this.start,
    required this.finish,
    required this.firstLsn,
    required this.lastLsn,
    required this.databaseBackupLsn,
    required this.isCopyOnly,
    this.name,
    this.serverName,
    this.checkpointLsn,
  });

  final int position;
  final BackupType type;
  final String databaseName;
  final DateTime start;
  final DateTime finish;
  final String firstLsn;
  final String lastLsn;
  final String? databaseBackupLsn;
  final String? checkpointLsn;
  final bool isCopyOnly;
  final String? name;
  final String? serverName;
}

/// A database file inside a backup set (`RESTORE FILELISTONLY`).
class BackupFileInfo {
  const BackupFileInfo({
    required this.logicalName,
    required this.physicalName,
    required this.isLog,
    required this.sizeBytes,
  });

  final String logicalName;
  final String physicalName;
  final bool isLog;
  final int sizeBytes;
}

String? _lsn(Object? v) => v?.toString();

DateTime _date(Object? v) => switch (v) {
      SqlDateTime() => v.toDateTime(),
      DateTime() => v,
      _ => DateTime.fromMillisecondsSinceEpoch(0),
    };

Future<List<BackupHeader>> readBackupHeaders(SqlRunner run, String path) async {
  final r = await run('RESTORE HEADERONLY FROM ${backupDevices([path])};');
  final out = <BackupHeader>[];
  for (final m in r.first.maps) {
    final type = switch (m['BackupType']) {
      1 => BackupType.full,
      2 => BackupType.log,
      5 => BackupType.differential,
      _ => null, // file/partial backups are not supported
    };
    if (type == null) continue;
    out.add(BackupHeader(
      position: m['Position'] as int,
      type: type,
      databaseName: m['DatabaseName'] as String,
      start: _date(m['BackupStartDate']),
      finish: _date(m['BackupFinishDate']),
      firstLsn: _lsn(m['FirstLSN'])!,
      lastLsn: _lsn(m['LastLSN'])!,
      databaseBackupLsn: _lsn(m['DatabaseBackupLSN']),
      checkpointLsn: _lsn(m['CheckpointLSN']),
      isCopyOnly: m['IsCopyOnly'] == true || m['IsCopyOnly'] == 1,
      name: m['BackupName'] as String?,
      serverName: m['ServerName'] as String?,
    ));
  }
  return out;
}

Future<List<BackupFileInfo>> readBackupFileList(SqlRunner run, String path,
    {int position = 1}) async {
  final r = await run('RESTORE FILELISTONLY FROM ${backupDevices([
        path
      ])} WITH FILE = $position;');
  return [
    for (final m in r.first.maps)
      BackupFileInfo(
        logicalName: m['LogicalName'] as String,
        physicalName: m['PhysicalName'] as String,
        isLog: (m['Type'] as String?)?.trim() == 'L',
        sizeBytes: switch (m['Size']) {
          int v => v,
          SqlDecimal v => v.unscaled.toInt(),
          _ => 0,
        },
      ),
  ];
}

/// One `RESTORE` in a restore sequence.
class RestoreStep {
  const RestoreStep({
    required this.type,
    required this.paths,
    required this.position,
    required this.finish,
    this.description,
  });

  final BackupType type;
  final List<String> paths;
  final int position;

  /// When the backup finished (for display and STOPAT checks).
  final DateTime finish;
  final String? description;
}

enum RecoveryState {
  /// `WITH RECOVERY`: database is usable afterwards.
  recovery,

  /// `WITH NORECOVERY`: more backups can be restored.
  noRecovery,
}

class RestorePlan {
  const RestorePlan({
    required this.targetDatabase,
    required this.steps,
    this.relocate = const {},
    this.replace = false,
    this.recovery = RecoveryState.recovery,
    this.stopAt,
    this.closeExistingConnections = false,
    this.keepReplication = false,
    this.statsPercent = 10,
  });

  final String targetDatabase;

  /// Full first, then at most one differential, then logs, in order.
  final List<RestoreStep> steps;

  /// Logical file name -> new physical path (`MOVE`).
  final Map<String, String> relocate;

  /// `REPLACE`: overwrite an existing database.
  final bool replace;
  final RecoveryState recovery;

  /// Point in time for the last log restore (`STOPAT`).
  final DateTime? stopAt;

  /// Put the target in SINGLE_USER WITH ROLLBACK IMMEDIATE first and back
  /// to MULTI_USER afterwards.
  final bool closeExistingConnections;
  final bool keepReplication;
  final int statsPercent;

  RestorePlan copyWith({
    String? targetDatabase,
    List<RestoreStep>? steps,
    Map<String, String>? relocate,
    bool? replace,
    RecoveryState? recovery,
    DateTime? stopAt,
    bool clearStopAt = false,
    bool? closeExistingConnections,
  }) =>
      RestorePlan(
        targetDatabase: targetDatabase ?? this.targetDatabase,
        steps: steps ?? this.steps,
        relocate: relocate ?? this.relocate,
        replace: replace ?? this.replace,
        recovery: recovery ?? this.recovery,
        stopAt: clearStopAt ? null : (stopAt ?? this.stopAt),
        closeExistingConnections:
            closeExistingConnections ?? this.closeExistingConnections,
        keepReplication: keepReplication,
        statsPercent: statsPercent,
      );
}

/// A backup set from either msdb history or a file header.
class _Candidate {
  _Candidate(
      this.type,
      this.paths,
      this.position,
      this.finish,
      this.firstLsn,
      this.lastLsn,
      this.databaseBackupLsn,
      this.checkpointLsn,
      this.isCopyOnly,
      this.name);

  final BackupType type;
  final List<String> paths;
  final int position;
  final DateTime finish;
  final BigInt firstLsn;
  final BigInt lastLsn;
  final BigInt? databaseBackupLsn;
  final BigInt? checkpointLsn;
  final bool isCopyOnly;
  final String? name;

  RestoreStep get step => RestoreStep(
      type: type,
      paths: paths,
      position: position,
      finish: finish,
      description: name);
}

BigInt? _big(String? s) => s == null || s.isEmpty ? null : BigInt.tryParse(s);

List<RestoreStep> _chooseChain(List<_Candidate> all, DateTime? pointInTime) {
  // msdb keeps finish times to the second; break ties by LSN.
  final sorted = [...all]..sort((a, b) {
      final t = a.finish.compareTo(b.finish);
      return t != 0 ? t : a.lastLsn.compareTo(b.lastLsn);
    });
  bool before(_Candidate c) =>
      pointInTime == null || !c.finish.isAfter(pointInTime);

  // Latest full (prefer regular over copy-only).
  _Candidate? full;
  for (final c in sorted.reversed) {
    if (c.type == BackupType.full && before(c) && !c.isCopyOnly) {
      full = c;
      break;
    }
  }
  full ??= sorted.reversed.cast<_Candidate?>().firstWhere(
      (c) => c!.type == BackupType.full && before(c),
      orElse: () => null);
  if (full == null) {
    throw StateError(pointInTime == null
        ? 'No full backup found.'
        : 'No full backup finished before $pointInTime.');
  }
  final steps = [full.step];
  var base = full;

  // Latest differential based on that full backup.
  for (final c in sorted.reversed) {
    if (c.type == BackupType.differential &&
        before(c) &&
        c.databaseBackupLsn != null &&
        c.databaseBackupLsn == full.checkpointLsn &&
        c.lastLsn > full.lastLsn) {
      steps.add(c.step);
      base = c;
      break;
    }
  }

  // Unbroken log chain after the base.
  final logs = sorted
      .where((c) => c.type == BackupType.log && !c.isCopyOnly)
      .toList()
    ..sort((a, b) => a.firstLsn.compareTo(b.firstLsn));
  var last = base.lastLsn;
  var started = false;
  for (final l in logs) {
    final fits = started
        ? l.firstLsn == last
        : l.firstLsn <= base.lastLsn && l.lastLsn > base.lastLsn;
    if (!fits) {
      if (started && l.firstLsn > last) break; // gap in the chain
      continue;
    }
    steps.add(l.step);
    started = true;
    last = l.lastLsn;
    if (pointInTime != null && !l.finish.isBefore(pointInTime)) break;
  }
  // A point in time after the last log backup restores everything.
  return steps;
}

/// Restore sequence for [database] from msdb backup history: the latest
/// full backup (before [pointInTime] if given), the latest differential
/// based on it, and the unbroken chain of log backups after that (up to
/// and including the one covering [pointInTime]). Copy-only backups are
/// skipped except as a fallback full backup.
Future<RestorePlan> planRestoreFromHistory(SqlRunner run, String database,
    {String? targetDatabase, DateTime? pointInTime}) async {
  final history = await backupHistory(run, database, limit: 1000);
  final steps = _chooseChain([
    for (final h in history)
      _Candidate(
          h.type,
          h.paths,
          h.position,
          h.finish,
          _big(h.firstLsn)!,
          _big(h.lastLsn)!,
          _big(h.databaseBackupLsn),
          _big(h.checkpointLsn),
          h.isCopyOnly,
          h.name),
  ], pointInTime);
  return RestorePlan(
    targetDatabase: targetDatabase ?? database,
    steps: steps,
    stopAt: _stopAtFor(steps, pointInTime),
  );
}

/// Restore sequence from the backup sets in [headersByPath] (as read from
/// files), choosing the same chain as [planRestoreFromHistory].
RestorePlan planRestoreFromHeaders(
    String targetDatabase, Map<String, List<BackupHeader>> headersByPath,
    {DateTime? pointInTime}) {
  final steps = _chooseChain([
    for (final entry in headersByPath.entries)
      for (final h in entry.value)
        _Candidate(
            h.type,
            [entry.key],
            h.position,
            h.finish,
            _big(h.firstLsn)!,
            _big(h.lastLsn)!,
            _big(h.databaseBackupLsn),
            _big(h.checkpointLsn),
            h.isCopyOnly,
            h.name),
  ], pointInTime);
  return RestorePlan(
    targetDatabase: targetDatabase,
    steps: steps,
    stopAt: _stopAtFor(steps, pointInTime),
  );
}

/// STOPAT only applies when the chain ends with a log backup that
/// finished after the point in time.
DateTime? _stopAtFor(List<RestoreStep> steps, DateTime? pointInTime) =>
    pointInTime != null &&
            steps.last.type == BackupType.log &&
            !steps.last.finish.isBefore(pointInTime)
        ? pointInTime
        : null;

/// `MOVE` targets that put every file of [files] into [dataPath] /
/// [logPath] named after [targetDatabase] (like SSMS's "Relocate all
/// files to folder").
Map<String, String> relocateFiles(List<BackupFileInfo> files,
    String targetDatabase, String dataPath, String logPath) {
  String join(String dir, String name) {
    final sep = dir.contains('\\') && !dir.contains('/') ? '\\' : '/';
    return dir.endsWith(sep) ? '$dir$name' : '$dir$sep$name';
  }

  final out = <String, String>{};
  var firstData = true, firstLog = true;
  for (final f in files) {
    String name;
    if (f.isLog) {
      name = firstLog
          ? '${targetDatabase}_log.ldf'
          : '${targetDatabase}_${f.logicalName}.ldf';
      firstLog = false;
      out[f.logicalName] = join(logPath, name);
    } else {
      name = firstData
          ? '$targetDatabase.mdf'
          : '${targetDatabase}_${f.logicalName}.ndf';
      firstData = false;
      out[f.logicalName] = join(dataPath, name);
    }
  }
  return out;
}

String _iso(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)}'
      'T${two(t.hour)}:${two(t.minute)}:${two(t.second)}'
      '.${t.millisecond.toString().padLeft(3, '0')}';
}

/// The RESTORE statements for [plan] (run in `master`).
String restoreScript(RestorePlan plan) {
  if (plan.steps.isEmpty) {
    throw ArgumentError.value(plan.steps, 'steps', 'Nothing to restore');
  }
  final db = quoteIdentifier(plan.targetDatabase);
  final b = StringBuffer('USE [master];\n');
  if (plan.closeExistingConnections) {
    b.write('IF DB_ID(${quoteString(plan.targetDatabase)}) IS NOT NULL\n'
        '    ALTER DATABASE $db SET SINGLE_USER WITH ROLLBACK IMMEDIATE;\n');
  }
  for (var i = 0; i < plan.steps.length; i++) {
    final step = plan.steps[i];
    final isLast = i == plan.steps.length - 1;
    final what = step.type == BackupType.log ? 'LOG' : 'DATABASE';
    final w = <String>[
      'FILE = ${step.position}',
      if (i == 0)
        for (final e in plan.relocate.entries)
          'MOVE ${quoteString(e.key)} TO ${quoteString(e.value)}',
      if (i == 0 && plan.replace) 'REPLACE',
      if (plan.keepReplication && isLast) 'KEEP_REPLICATION',
      isLast && plan.recovery == RecoveryState.recovery
          ? 'RECOVERY'
          : 'NORECOVERY',
      if (isLast && plan.stopAt != null && step.type == BackupType.log)
        "STOPAT = N'${_iso(plan.stopAt!)}'",
      if (plan.statsPercent > 0) 'STATS = ${plan.statsPercent}',
    ];
    b.write('RESTORE $what $db FROM ${backupDevices(step.paths)}\n'
        'WITH ${w.join(', ')};\n');
  }
  if (plan.closeExistingConnections) {
    b.write('ALTER DATABASE $db SET MULTI_USER;\n');
  }
  return b.toString();
}
