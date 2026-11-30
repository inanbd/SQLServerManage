import 'package:sqlserver_tds/sqlserver_tds.dart';

/// What kind of server this is and which admin features apply.
class ServerCapabilities {
  const ServerCapabilities({
    required this.engineEdition,
    required this.majorVersion,
    required this.edition,
    required this.productVersion,
    required this.serverName,
    required this.isAgentRunning,
    required this.defaultBackupPath,
    required this.defaultDataPath,
    required this.defaultLogPath,
    required this.isSysAdmin,
  });

  /// `SERVERPROPERTY('EngineEdition')`: 2 Standard, 3 Enterprise/Developer,
  /// 4 Express, 5 Azure SQL Database, 8 Azure SQL Managed Instance, ...
  final int engineEdition;
  final int majorVersion;
  final String edition;
  final String productVersion;
  final String serverName;
  final bool isAgentRunning;
  final String? defaultBackupPath;
  final String? defaultDataPath;
  final String? defaultLogPath;
  final bool isSysAdmin;

  bool get isAzureSqlDatabase => engineEdition == 5;
  bool get isManagedInstance => engineEdition == 8;
  bool get isExpress => engineEdition == 4;

  /// BACKUP/RESTORE to disk (not available on Azure SQL Database; Managed
  /// Instance only backs up to URL).
  bool get supportsDiskBackup => !isAzureSqlDatabase && !isManagedInstance;

  /// SQL Server Agent exists (not on Azure SQL Database or Express).
  bool get hasAgent => !isAzureSqlDatabase && !isExpress;

  /// Server-level logins, server roles and server permissions.
  bool get hasServerSecurity => !isAzureSqlDatabase;

  /// Query Store (SQL Server 2016+ and Azure).
  bool get hasQueryStore => majorVersion >= 13 || isAzureSqlDatabase;

  /// Extended Events sessions are database scoped on Azure SQL Database.
  bool get databaseScopedXEvents => isAzureSqlDatabase;

  static Future<ServerCapabilities> detect(SqlRunner run) async {
    final r = await run('''
SELECT CAST(SERVERPROPERTY('EngineEdition') AS int) AS engine_edition,
       CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(128)) AS product_version,
       CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS edition,
       CAST(@@SERVERNAME AS nvarchar(256)) AS server_name,
       CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS nvarchar(260)) AS backup_path,
       CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(260)) AS data_path,
       CAST(SERVERPROPERTY('InstanceDefaultLogPath') AS nvarchar(260)) AS log_path,
       IS_SRVROLEMEMBER('sysadmin') AS is_sysadmin,
       (SELECT COUNT(*) FROM sys.dm_exec_sessions
         WHERE program_name LIKE N'SQLAgent%') AS agent_sessions;''');
    final m = r.first.maps.first;
    final version = (m['product_version'] as String?) ?? '0';
    String? path(Object? v) {
      final s = (v as String?)?.trim();
      if (s == null || s.isEmpty) return null;
      // Drop a trailing separator ("/var/opt/mssql/data/").
      return s.length > 1 && (s.endsWith('/') || s.endsWith('\\'))
          ? s.substring(0, s.length - 1)
          : s;
    }

    return ServerCapabilities(
      engineEdition: m['engine_edition'] as int? ?? 0,
      majorVersion: int.tryParse(version.split('.').first) ?? 0,
      edition: m['edition'] as String? ?? '',
      productVersion: version,
      serverName: m['server_name'] as String? ?? '',
      isAgentRunning: ((m['agent_sessions'] as int?) ?? 0) > 0,
      defaultBackupPath: path(m['backup_path']),
      defaultDataPath: path(m['data_path']),
      defaultLogPath: path(m['log_path']),
      isSysAdmin: m['is_sysadmin'] == 1,
    );
  }
}
