import 'auth.dart';

/// Transport encryption policy, mirroring the `Encrypt` keyword of
/// Microsoft's drivers.
enum EncryptMode {
  /// Encrypt only if the server requires it. The login packet itself is
  /// still encrypted when the server supports TLS ("login-only" encryption).
  /// The server certificate is not validated.
  optional,

  /// Always encrypt the whole session (TDS 7.4, TLS negotiated after
  /// PRELOGIN). The certificate is validated unless
  /// [ConnectionOptions.trustServerCertificate] is set.
  mandatory,

  /// TDS 8.0 "strict" encryption: TLS is established before any TDS
  /// traffic. Requires SQL Server 2022+ or Azure SQL.
  strict,
}

/// Whether the session intends to write (affects Availability Group routing).
enum ApplicationIntent { readWrite, readOnly }

/// Everything needed to open a [SqlConnection].
class ConnectionOptions {
  const ConnectionOptions({
    required this.server,
    required this.authentication,
    this.database,
    this.encrypt = EncryptMode.mandatory,
    this.trustServerCertificate = false,
    this.hostNameInCertificate,
    this.connectTimeout = const Duration(seconds: 15),
    this.applicationName = 'SQLServerManage',
    this.workstationId,
    this.packetSize = 8000,
    this.applicationIntent = ApplicationIntent.readWrite,
    this.sessionSetupSql = defaultSessionSetupSql,
  });

  /// Server name as a user would type it in SSMS:
  /// `host`, `host,port`, `host\instance`, `tcp:host,port`, `.` or `(local)`.
  final String server;

  final SqlAuthentication authentication;

  /// Initial database. `null` uses the login's default database.
  final String? database;

  final EncryptMode encrypt;

  /// Accept any server certificate (self-signed, wrong host name, ...).
  final bool trustServerCertificate;

  /// Host name to validate the certificate against, if it differs from the
  /// host being connected to.
  final String? hostNameInCertificate;

  /// Limit for TCP connect + TLS + login.
  final Duration connectTimeout;

  final String applicationName;

  /// Client machine name reported to the server (`HOST_NAME()`).
  /// Defaults to the local host name.
  final String? workstationId;

  /// Requested TDS packet size (512-32767). The server may override it.
  final int packetSize;

  final ApplicationIntent applicationIntent;

  /// Batch executed right after login. The default matches the session
  /// options SSMS uses, so query behaviour is the same as in SSMS.
  /// Set to `null` to skip.
  final String? sessionSetupSql;

  static const String defaultSessionSetupSql = '''
SET ROWCOUNT 0;
SET TEXTSIZE 2147483647;
SET NOCOUNT OFF;
SET CONCAT_NULL_YIELDS_NULL ON;
SET ARITHABORT ON;
SET LOCK_TIMEOUT -1;
SET QUERY_GOVERNOR_COST_LIMIT 0;
SET DEADLOCK_PRIORITY NORMAL;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
SET ANSI_NULLS ON;
SET ANSI_NULL_DFLT_ON ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET CURSOR_CLOSE_ON_COMMIT OFF;
SET IMPLICIT_TRANSACTIONS OFF;
SET QUOTED_IDENTIFIER ON;''';

  ConnectionOptions copyWith({
    String? server,
    SqlAuthentication? authentication,
    String? database,
    bool clearDatabase = false,
    EncryptMode? encrypt,
    bool? trustServerCertificate,
    String? hostNameInCertificate,
    Duration? connectTimeout,
    String? applicationName,
    String? workstationId,
    int? packetSize,
    ApplicationIntent? applicationIntent,
    String? sessionSetupSql,
  }) {
    return ConnectionOptions(
      server: server ?? this.server,
      authentication: authentication ?? this.authentication,
      database: clearDatabase ? null : (database ?? this.database),
      encrypt: encrypt ?? this.encrypt,
      trustServerCertificate:
          trustServerCertificate ?? this.trustServerCertificate,
      hostNameInCertificate:
          hostNameInCertificate ?? this.hostNameInCertificate,
      connectTimeout: connectTimeout ?? this.connectTimeout,
      applicationName: applicationName ?? this.applicationName,
      workstationId: workstationId ?? this.workstationId,
      packetSize: packetSize ?? this.packetSize,
      applicationIntent: applicationIntent ?? this.applicationIntent,
      sessionSetupSql: sessionSetupSql ?? this.sessionSetupSql,
    );
  }
}
