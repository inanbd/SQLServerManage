import 'package:sqlserver_tds/sqlserver_tds.dart';

enum BackupType { full, differential, log }

class BackupOptions {
  const BackupOptions({
    required this.database,
    required this.destinations,
    this.type = BackupType.full,
    this.copyOnly = false,
    this.compression,
    this.checksum = true,
    this.verify = false,
    this.overwrite = false,
    this.name,
    this.description,
    this.expireDays,
    this.statsPercent = 10,
  });

  final String database;

  /// Server-side file paths (`/var/opt/mssql/backup/db.bak`,
  /// `D:\Backups\db.bak`) or `https://` URLs (backup to URL). Several
  /// destinations stripe the backup.
  final List<String> destinations;
  final BackupType type;
  final bool copyOnly;

  /// `true`/`false` force COMPRESSION/NO_COMPRESSION; `null` uses the
  /// server default.
  final bool? compression;
  final bool checksum;

  /// Add `RESTORE VERIFYONLY` after the backup.
  final bool verify;

  /// `INIT` (overwrite existing backup sets) instead of `NOINIT` (append).
  final bool overwrite;
  final String? name;
  final String? description;
  final int? expireDays;

  /// Progress message every N percent (`STATS = N`), 0 for none.
  final int statsPercent;
}

/// `DISK = N'...'` / `URL = N'...'` device list.
String backupDevices(List<String> paths) => paths
    .map((p) => p.toLowerCase().startsWith('https://')
        ? 'URL = ${quoteString(p)}'
        : 'DISK = ${quoteString(p)}')
    .join(', ');

/// `BACKUP DATABASE|LOG ...` (plus `RESTORE VERIFYONLY` when requested).
/// One batch, so progress messages stream while it runs.
String backupScript(BackupOptions options) {
  if (options.destinations.isEmpty) {
    throw ArgumentError.value(options.destinations, 'destinations', 'empty');
  }
  final db = quoteIdentifier(options.database);
  final what = options.type == BackupType.log ? 'LOG' : 'DATABASE';
  final defaultName = switch (options.type) {
    BackupType.full => '${options.database}-Full Database Backup',
    BackupType.differential =>
      '${options.database}-Differential Database Backup',
    BackupType.log => '${options.database}-Transaction Log Backup',
  };
  final w = <String>[
    if (options.copyOnly) 'COPY_ONLY',
    if (options.type == BackupType.differential) 'DIFFERENTIAL',
    if (options.compression == true) 'COMPRESSION',
    if (options.compression == false) 'NO_COMPRESSION',
    if (options.checksum) 'CHECKSUM',
    options.overwrite ? 'INIT' : 'NOINIT',
    if (options.overwrite) 'SKIP',
    'NAME = ${quoteString(options.name ?? defaultName)}',
    if (options.description != null)
      'DESCRIPTION = ${quoteString(options.description!)}',
    if (options.expireDays != null) 'RETAINDAYS = ${options.expireDays}',
    if (options.statsPercent > 0) 'STATS = ${options.statsPercent}',
  ];
  final b = StringBuffer(
      'BACKUP $what $db\nTO ${backupDevices(options.destinations)}\n'
      'WITH ${w.join(', ')};');
  if (options.verify) {
    final name = quoteString(options.database);
    b.write(
        '\n\nDECLARE @position int = (SELECT position FROM msdb.dbo.backupset '
        'WHERE backup_set_id = (SELECT MAX(backup_set_id) FROM msdb.dbo.backupset '
        'WHERE database_name = $name));\n'
        'IF @position IS NULL\n'
        "    THROW 50000, N'Verify failed: no backup information found.', 1;\n"
        'RESTORE VERIFYONLY FROM ${backupDevices(options.destinations)}\n'
        'WITH FILE = @position${options.checksum ? ', CHECKSUM' : ''};');
  }
  return b.toString();
}

/// Percent complete from a BACKUP/RESTORE `STATS` message
/// ("10 percent processed."), 100 for the "successfully processed"
/// message (3014), else `null`.
int? parseProgressMessage(SqlMessage message) {
  if (message.isError) return null;
  if (message.number == 3014) return 100;
  final m = RegExp(r'^\s*(\d+) percent processed').firstMatch(message.message);
  return m == null ? null : int.parse(m[1]!);
}

/// A backup set recorded in msdb.
class BackupSetInfo {
  const BackupSetInfo({
    required this.backupSetId,
    required this.database,
    required this.type,
    required this.start,
    required this.finish,
    required this.sizeBytes,
    required this.firstLsn,
    required this.lastLsn,
    required this.databaseBackupLsn,
    required this.isCopyOnly,
    required this.paths,
    required this.position,
    this.name,
    this.compressedSizeBytes,
    this.checkpointLsn,
  });

  final int backupSetId;
  final String database;
  final BackupType type;
  final DateTime start;
  final DateTime finish;
  final int sizeBytes;
  final int? compressedSizeBytes;

  /// LSNs as decimal strings (numeric(25,0)).
  final String firstLsn;
  final String lastLsn;
  final String? databaseBackupLsn;

  /// Checkpoint LSN; differentials based on this full backup have it as
  /// their [databaseBackupLsn].
  final String? checkpointLsn;
  final bool isCopyOnly;

  /// Media family paths of this backup set.
  final List<String> paths;

  /// `FILE = n` position within the media.
  final int position;
  final String? name;
}

const _historySql = '''
SELECT TOP (@limit) bs.backup_set_id, bs.database_name, bs.type,
       bs.backup_start_date, bs.backup_finish_date,
       CAST(bs.backup_size AS bigint) AS backup_size,
       CAST(bs.compressed_backup_size AS bigint) AS compressed_size,
       CAST(bs.first_lsn AS varchar(30)) AS first_lsn,
       CAST(bs.last_lsn AS varchar(30)) AS last_lsn,
       CAST(bs.database_backup_lsn AS varchar(30)) AS database_backup_lsn,
       CAST(bs.checkpoint_lsn AS varchar(30)) AS checkpoint_lsn,
       bs.is_copy_only, bs.position, bs.name, bs.media_set_id
FROM msdb.dbo.backupset bs
WHERE bs.database_name = @db AND bs.type IN ('D', 'I', 'L')
ORDER BY bs.backup_finish_date DESC, bs.backup_set_id DESC;
SELECT mf.media_set_id, mf.physical_device_name
FROM msdb.dbo.backupmediafamily mf
WHERE mf.media_set_id IN (SELECT media_set_id FROM msdb.dbo.backupset
                          WHERE database_name = @db)
ORDER BY mf.media_set_id, mf.family_sequence_number;''';

/// Backup sets of [database] from msdb, newest first (full, differential
/// and log backups only).
Future<List<BackupSetInfo>> backupHistory(SqlRunner run, String database,
    {int limit = 100}) async {
  final r =
      await run(_historySql, parameters: {'db': database, 'limit': limit});
  final paths = <int, List<String>>{};
  for (final m in r.resultSets[1].maps) {
    (paths[m['media_set_id'] as int] ??= [])
        .add(m['physical_device_name'] as String);
  }
  return [
    for (final m in r.first.maps)
      BackupSetInfo(
        backupSetId: m['backup_set_id'] as int,
        database: m['database_name'] as String,
        type: switch (m['type']) {
          'I' => BackupType.differential,
          'L' => BackupType.log,
          _ => BackupType.full,
        },
        start: (m['backup_start_date'] as SqlDateTime).toDateTime(),
        finish: (m['backup_finish_date'] as SqlDateTime).toDateTime(),
        sizeBytes: m['backup_size'] as int? ?? 0,
        compressedSizeBytes: m['compressed_size'] as int?,
        firstLsn: m['first_lsn'] as String,
        lastLsn: m['last_lsn'] as String,
        databaseBackupLsn: m['database_backup_lsn'] as String?,
        checkpointLsn: m['checkpoint_lsn'] as String?,
        isCopyOnly: m['is_copy_only'] == true,
        paths: paths[m['media_set_id'] as int] ?? const [],
        position: m['position'] as int? ?? 1,
        name: m['name'] as String?,
      ),
  ];
}
